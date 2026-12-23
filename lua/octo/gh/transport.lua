--- Runs gh processes. This module knows nothing about accounts: callers supply the complete
--- environment, and the default environment is gh's own active account.
local config = require "octo.config"
local _, Job = pcall(require, "plenary.job")

local M = {}

---@type string[]
M.accept_headers = {
  "application/vnd.github.v3+json",
  "application/vnd.github.squirrel-girl-preview+json",
  "application/vnd.github.comfort-fade-preview+json",
  "application/vnd.github.bane-preview+json",
}

---@alias octo.gh.Env table<string, string|integer>

---@type octo.gh.Env
local env_vars = {
  PATH = vim.env["PATH"],
  GH_CONFIG_DIR = vim.env["GH_CONFIG_DIR"],
  GITHUB_TOKEN = vim.env["GITHUB_TOKEN"],
  XDG_CONFIG_HOME = vim.env["XDG_CONFIG_HOME"],
  XDG_DATA_HOME = vim.env["XDG_DATA_HOME"],
  XDG_STATE_HOME = vim.env["XDG_STATE_HOME"],
  AppData = vim.env["AppData"],
  LocalAppData = vim.env["LocalAppData"],
  HOME = vim.env["HOME"],
  NO_COLOR = 1,
  http_proxy = vim.env["http_proxy"],
  https_proxy = vim.env["https_proxy"],
  no_proxy = vim.env["no_proxy"],
  SSH_AUTH_SOCK = vim.env["SSH_AUTH_SOCK"],
  DBUS_SESSION_BUS_ADDRESS = vim.env["DBUS_SESSION_BUS_ADDRESS"],
}

---Environment that makes gh use its active account. Always a fresh table, so a caller that
---adds credentials to its copy cannot leak them into another request.
---@return octo.gh.Env
function M.active_env()
  local gh_env = config.values.gh_env
  if type(gh_env) == "function" then
    gh_env = gh_env()
  end
  if type(gh_env) ~= "table" then
    return vim.deepcopy(env_vars)
  end
  return vim.tbl_deep_extend("force", env_vars, gh_env)
end

---@type string[]
M.token_variables = { "GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN" }

---Environment for `vim.system`, which adds to Neovim's own instead of replacing it like plenary.
---Whatever would select another account or host is blanked, which gh treats as unset.
---`clear_env` is no alternative: before Neovim 0.12 it silently dropped the given environment.
---@param env octo.gh.Env
---@return octo.gh.Env
function M.system_env(env)
  local system_env = { GH_HOST = "", GH_REPO = "", GH_DEBUG = "" }
  for _, variable in ipairs(M.token_variables) do
    system_env[variable] = ""
  end
  return vim.tbl_extend("force", system_env, env)
end

---@param hostname string?
---@return string
function M.resolve_hostname(hostname)
  local utils = require "octo.utils"
  if not utils.is_blank(hostname) then
    return hostname --[[@as string]]
  end
  return utils.get_default_host()
end

---Collect paginated `gh api --paginate` output into a JSON array, replicating
---the `--slurp` flag introduced in gh CLI v2.29.0. Older distributions (e.g.
---Debian stable) ship versions that predate this flag, causing octo to hang on
---"Loading..." because the gh call errors immediately and never resolves.
---`gh api --paginate` emits each page as a compact JSON value on its own line,
---so splitting on newlines and re-wrapping produces the same result as --slurp.
---@param output string raw stdout from `gh api --paginate`
---@return string JSON array of all pages
local function native_slurp(output)
  local pages = {}
  for line in (output .. "\n"):gmatch "([^\n]+)\n?" do
    line = vim.trim(line)
    if #line > 0 then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok then
        table.insert(pages, decoded)
      end
    end
  end
  return vim.json.encode(pages)
end

---@class octo.gh.Request
---@field args (string|number)[]
---@field mode "sync"|"async"
---@field cb? fun(stdout: string, stderr: string, status: integer)
---@field stream_cb? fun(stdout: string, stderr: string)
---@field headers? string[]
---@field hostname? string explicit host, nil when the caller did not name one
---@field debug? boolean
---@field raw_output? boolean keep stdout byte-exact instead of splitting it into lines
---@field timeout? integer

---@param request octo.gh.Request
---@param hostname string?
---@return string[] args
---@return boolean do_slurp
local function build_args(request, hostname)
  -- Strip --slurp and handle it natively so octo works with gh CLI < 2.29.0.
  local do_slurp = false
  local args = {} ---@type (string|number)[]
  for _, arg in ipairs(request.args) do
    if arg == "--slurp" then
      do_slurp = true
    else
      args[#args + 1] = arg
    end
  end
  if args[1] == "api" then
    local has_accept = false
    for _, arg in ipairs(args) do
      has_accept = has_accept or tostring(arg):lower():match "^accept:" ~= nil
    end
    if not has_accept then
      vim.list_extend(args, { "-H", "Accept: " .. table.concat(M.accept_headers, ";") })
    end
    if args[2] == "graphql" then
      vim.list_extend(args, { "-H", "X-Github-Next-Global-ID: 1" })
    end
    vim.list_extend(args, { "--hostname", hostname })
  end
  for _, header in ipairs(request.headers or {}) do
    vim.list_extend(args, { "-H", header })
  end
  return args, do_slurp
end

---@param request octo.gh.Request
---@param args string[]
---@param env octo.gh.Env
---@param callback fun(stdout: string, stderr: string, status: integer)
local function run_raw(request, args, env, callback)
  local timeout = request.timeout or config.values.timeout
  local on_exit = request.mode ~= "sync"
      and vim.schedule_wrap(function(result)
        callback(result.stdout or "", result.stderr or "", result.code)
      end)
    or nil
  local ok, process = pcall(
    vim.system,
    vim.list_extend({ config.values.gh_cmd }, vim.tbl_map(tostring, args)),
    { env = M.system_env(env), text = false, timeout = timeout },
    on_exit
  )
  if not ok or not process then
    callback("", tostring(process), 127)
  elseif request.mode == "sync" then
    local result = process:wait()
    callback(result.stdout or "", result.stderr or "", result.code)
  end
end

---Run one gh process. The callback runs exactly once, before returning in sync mode.
---@param request octo.gh.Request
---@param hostname string? host for `gh api` requests
---@param env octo.gh.Env
---@param callback fun(stdout: string, stderr: string, status: integer)
function M.run(request, hostname, env, callback)
  local args, do_slurp = build_args(request, hostname)
  if request.debug then
    env.GH_DEBUG = "1"
  end
  if request.raw_output then
    run_raw(request, args, env, callback)
    return
  end

  local timeout = request.timeout or config.values.timeout
  local is_async = request.mode ~= "sync"
  local async_finished = false
  local timer ---@type uv.uv_timer_t|nil
  local job ---@type Job
  local function close_async_timer()
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
  end

  local function timeout_async_job()
    if async_finished then
      return
    end
    async_finished = true
    close_async_timer()
    if job.pid then
      pcall(vim.uv.kill, job.pid, 15)
    end
    pcall(job.shutdown, job, 124, 15)
    callback("", "gh command timed out", 124)
  end

  ---@return string stdout
  ---@return string stderr
  local function collect(finished_job)
    local output = table.concat(finished_job:result(), "\n")
    if do_slurp then
      output = native_slurp(output)
    end
    return output, table.concat(finished_job:stderr_result(), "\n")
  end

  ---@diagnostic disable-next-line: missing-fields
  job = Job:new {
    enable_recording = true,
    command = config.values.gh_cmd,
    args = args,
    on_stdout = vim.schedule_wrap(function(err, data, _)
      if is_async and not async_finished and data and data ~= "" and timer then
        timer:stop()
        timer:start(timeout, 0, vim.schedule_wrap(timeout_async_job))
      end
      if is_async and request.stream_cb then
        request.stream_cb(data, err)
      end
    end),
    on_exit = vim.schedule_wrap(function(finished_job, status, _)
      if not is_async or async_finished then
        return
      end
      async_finished = true
      close_async_timer()
      local stdout, stderr = collect(finished_job)
      callback(stdout, stderr, status)
    end),
    env = env,
  }
  if not is_async then
    job:sync(timeout)
    local stdout, stderr = collect(job)
    callback(stdout, stderr, job.code)
  else
    timer = vim.uv.new_timer()
    job:start()
    if not async_finished and timer then
      timer:start(timeout, 0, vim.schedule_wrap(timeout_async_job))
    end
  end
end

return M
