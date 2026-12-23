local config = require "octo.config"
local fragments = require "octo.gh.fragments"
local queries = require "octo.gh.queries"
local mutations = require "octo.gh.mutations"
local classify = require "octo.gh.classify"
local identity = require "octo.gh.identity"
local mutation_executor = require "octo.gh.mutation_executor"
local read_executor = require "octo.gh.read_executor"
local transport = require "octo.gh.transport"
local _, Job = pcall(require, "plenary.job")
local vim = vim

---@class octo.GH
---@field api octo.GH.api
---@field [string] {
---  [string]: (fun(opts?: { opts?: RunOpts, [string]: any }): string?, string?),
---}
local M = {}

---@param stdout string?
---@param stderr string?
---@return string?
local function parse_user_name(stdout, stderr)
  return string.match(stderr or "", "Logged in to [^%s]+ as ([^%s]+)")
    or string.match(stderr or "", "Logged in to [^%s]+ account ([^%s]+)")
    or string.match(stdout or "", "Logged in to [^%s]+ as ([^%s]+)")
    or string.match(stdout or "", "Logged in to [^%s]+ account ([^%s]+)")
end

---@param stdout string?
---@param stderr string?
---@return string[]
local function parse_scopes(stdout, stderr)
  local all_scopes = string.match(stdout or "", " Token scopes: (.*)")
    or string.match(stderr or "", " Token scopes: (.*)")
    or ""

  local parsed_scopes = {} ---@type string[]
  for _, split_scope in ipairs(vim.split(all_scopes, ", ", { trimempty = true })) do
    local scope = string.gsub(split_scope, "'", "")
    table.insert(parsed_scopes, scope)
  end

  return parsed_scopes
end

local function is_github_enterprise_cloud_hostname(hostname)
  return hostname:lower():match "^.+%.ghe%.com$" ~= nil
end

---@type table<string, { token: string, signature: string, expires: integer? }>
local auth_tokens = {}
---@type table<string, fun(token: string?, env: table<string, string|integer>)[]>
local auth_token_waiters = {}
-- An account switch goes unnoticed when gh's hosts file cannot be watched.
local unwatched_token_ttl_ns = 60 * 1e9

---@param hostname string
---@param callback fun(token: string?, env: table<string, string|integer>): nil
local function get_auth_token(hostname, callback)
  local env = transport.active_env()
  local signature, watched = identity.signature(env)
  local cached = auth_tokens[hostname]
  if cached and (cached.signature ~= signature or (cached.expires and vim.uv.hrtime() > cached.expires)) then
    auth_tokens[hostname] = nil
    cached = nil
  end
  if cached then
    callback(cached.token, env)
    return
  end

  local waiter_key = hostname .. "\0" .. signature
  local waiting = auth_token_waiters[waiter_key]
  if waiting then
    waiting[#waiting + 1] = callback
    return
  end
  auth_token_waiters[waiter_key] = { callback }

  local finished = false
  local timer = vim.uv.new_timer()
  local function finish(token)
    if finished then
      return
    end
    finished = true
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    if token and identity.signature(transport.active_env()) == signature then
      auth_tokens[hostname] = {
        token = token,
        signature = signature,
        expires = not watched and vim.uv.hrtime() + unwatched_token_ttl_ns or nil,
      }
    end
    local callbacks = auth_token_waiters[waiter_key]
    auth_token_waiters[waiter_key] = nil
    for _, waiter in ipairs(callbacks or {}) do
      waiter(token, env)
    end
  end

  local ok = pcall(
    vim.system,
    { config.values.gh_cmd, "auth", "token", "--hostname", hostname },
    { env = transport.system_env(env), text = true },
    vim.schedule_wrap(function(result)
      local token = result.code == 0 and vim.trim(result.stdout or "") or nil
      if token and (token == "" or token:find "[\r\n]") then
        token = nil
      end
      finish(token)
    end)
  )
  if not ok then
    finish(nil)
    return
  end
  if timer then
    -- Only stop waiting: gh may be rotating the stored credential, and killing it can lose the login.
    timer:start(
      config.values.timeout,
      0,
      vim.schedule_wrap(function()
        finish(nil)
      end)
    )
  end
end

---@class octo.gh.AuthAssociation
---@field request octo.gh.ResolveRequest
---@field identity_key string

---@class octo.AuthContext
---@field hostname string
---@field token string?
---@field fingerprint string?
---@field env table<string, string|integer>
---@field association? octo.gh.AuthAssociation why this account was chosen, to forget it when it loses access

---@param hostname string
---@param env octo.gh.Env
---@param callback fun(token: string?): nil
local function read_active_token(hostname, env, callback)
  local completed = false
  local timer = vim.uv.new_timer()
  local function finish(token)
    if completed then
      return
    end
    completed = true
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    callback(token)
  end

  local ok = pcall(
    vim.system,
    { config.values.gh_cmd, "auth", "token", "--hostname", hostname },
    {
      env = transport.system_env(env),
      text = true,
    },
    vim.schedule_wrap(function(result)
      local token = result.code == 0 and vim.trim(result.stdout or "") or nil
      if token and (token == "" or token:find "[\r\n]") then
        token = nil
      end
      finish(token)
    end)
  )
  if not ok then
    finish(nil)
    return
  end
  if timer then
    -- Only stop waiting: gh may be rotating the stored credential, and killing it can lose the login.
    timer:start(
      config.values.timeout,
      0,
      vim.schedule_wrap(function()
        finish(nil)
      end)
    )
  end
end

---Resolve the gh account for one load: the account that can see the repository, or gh's active
---account when no repository is given. Unlike the request-level token cache, the active token is
---deliberately read for every load so an account switch cannot reuse old credentials.
---@param hostname string? explicit host; nil lets the repository be found on any logged-in host
---@param callback fun(context: octo.AuthContext): nil
---@param repo? string
function M.get_auth_context(hostname, callback, repo)
  ---@param resolved_hostname string
  ---@param env octo.gh.Env
  ---@param token string?
  ---@param association octo.gh.AuthAssociation?
  local function finish(resolved_hostname, env, token, association)
    callback {
      hostname = resolved_hostname,
      token = token,
      fingerprint = token and vim.fn.sha256(token) or nil,
      env = env,
      association = association,
    }
  end

  if require("octo.utils").is_blank(hostname) then
    hostname = nil
  end
  if not repo then
    local env = transport.active_env()
    local resolved_hostname = transport.resolve_hostname(hostname)
    read_active_token(resolved_hostname, env, function(token)
      finish(resolved_hostname, env, token)
    end)
    return
  end
  read_executor.resolve_repo(hostname, repo, function(resolution, association, env)
    if resolution.credentials then
      finish(resolution.hostname, env, resolution.credentials.token, association)
      return
    end
    read_active_token(resolution.hostname, env, function(token)
      finish(resolution.hostname, env, token, association)
    end)
  end)
end

---uses GH to get the name of the authenticated user
---@param remote_hostname string?
function M.get_user_name(remote_hostname)
  if remote_hostname == nil then
    remote_hostname = require("octo.utils").get_remote_host()
  end

  ---@diagnostic disable-next-line: missing-fields
  local job = Job:new {
    enable_recording = true,
    command = config.values.gh_cmd,
    args = { "auth", "status", "--hostname", remote_hostname },
    env = transport.active_env(),
  }
  job:sync(config.values.timeout)
  local stderr = table.concat(job:stderr_result(), "\n")
  local stdout = table.concat(job:result(), "\n")
  local user_name = parse_user_name(stdout, stderr)

  if user_name then
    return user_name
  else
    require("octo.utils").error(stderr)
  end
end

local scopes = {} ---@type string[]

---@param test_scopes string[]
function M.has_scope(test_scopes)
  for _, test_scope in ipairs(test_scopes) do
    if vim.tbl_contains(scopes, test_scope) then
      return true
    end
  end

  return false
end

function M.setup()
  fragments.setup()
  queries.setup()
  mutations.setup()
  _G.octo_pv2_fragment = ""
  ---@diagnostic disable-next-line: missing-fields
  Job:new({
    enable_recording = true,
    command = config.values.gh_cmd,
    args = { "auth", "status" },
    env = transport.active_env(),
    on_exit = vim.schedule_wrap(function(j_self, _, _)
      local use_proj_v2 = config.values.default_to_projects_v2
      local stderr = table.concat(j_self:stderr_result(), "\n")
      local stdout = table.concat(j_self:result(), "\n")
      local user_name = parse_user_name(stdout, stderr)
      scopes = parse_scopes(stdout, stderr)

      if user_name and not vim.g.octo_viewer then
        vim.g.octo_viewer = user_name
      end

      if use_proj_v2 then
        if M.has_scope { "read:project", "project" } then
          _G.octo_pv2_fragment = fragments.projects_v2
        elseif not config.values.suppress_missing_scope.projects_v2 then
          require("octo.utils").error "Cannot request Projects v2: Missing scope 'read:project' or 'project'"
        end
      end
    end),
  }):start()
  local hostname = config.values.github_hostname
  if require("octo.utils").is_blank(hostname) then
    hostname = require("octo.utils").get_remote_host()
  end
  get_auth_token(hostname or "github.com", function() end)
  identity.warm(transport.active_env())
end

---Create a callback function for the job
---@param opts? { success?: fun(output: string): nil; failure?: fun(stderr: string): nil }
---@return fun(output: string, stderr: string): nil
function M.create_callback(opts)
  opts = opts or {}

  local utils = require "octo.utils"

  opts.success = opts.success or utils.info
  opts.failure = opts.failure or utils.error

  return function(output, stderr)
    if stderr and not utils.is_blank(stderr) then
      opts.failure(stderr)
    elseif output then
      opts.success(output)
    end
  end
end

---@class RunOpts
---@field args? string[]
---@field mode? "sync" | "async"
---@field cb? fun(stdout: string, stderr: string, status: integer)
---@field stream_cb? fun(stdout: string, stderr: string)
---@field headers? string[]
---@field hostname? string
---@field scope? octo.gh.DeclaredScope what a read is about, when its variables, path or --repo do not say
---@field auth_context? octo.AuthContext account already resolved for a whole load; ignored by mutations
---@field raw_output? boolean return stdout byte-exact instead of line by line
---@field timeout? integer milliseconds, defaults to the configured timeout
---@field debug? boolean
---@field [string] any

---Classify a request and hand it to the only executor allowed to run it. Reads may run as
---whichever account can see their repository; everything else runs once as the active account.
---@param args (string|number)[] exact gh arguments
---@param opts RunOpts
---@param direct? fun(hostname: string, credentials: octo.gh.Credentials?, callback: fun(output: string), fallback: fun())
---@return string? output
---@return string? stderr
---@return integer? status
local function dispatch(args, opts, direct)
  local is_blank = require("octo.utils").is_blank
  local is_sync = opts.mode == "sync"
  -- An asynchronous read starts only after its account is resolved. Copies keep the caller from
  -- changing a request between its classification and its launch.
  args = vim.list_slice(args)
  local headers = opts.headers and vim.list_slice(opts.headers) or nil
  local classification = classify.classify(args, headers)
  ---@type octo.gh.Request
  local request = {
    args = args,
    mode = opts.mode or "async",
    stream_cb = opts.stream_cb,
    headers = headers,
    hostname = not is_blank(opts.hostname) and opts.hostname or nil,
    debug = opts.debug,
    raw_output = opts.raw_output,
    timeout = opts.timeout,
  }

  local output, stderr, status ---@type string?, string?, integer?
  local function finish(stdout, err, code)
    output, stderr, status = stdout, err, code
    if not is_sync and opts.cb then
      opts.cb(stdout, err, code)
    end
  end

  if classification.kind == "read" then
    ---@cast request octo.gh.ReadRequest
    request.classification = classification
    request.hostname = request.hostname or classification.hostname
    request.scope = opts.scope
    request.auth_context = opts.auth_context
    request.direct = direct
    read_executor.execute(request, finish)
  else
    -- Only the host of an authentication context survives here, never its account.
    local context_hostname = opts.auth_context and opts.auth_context.hostname
    if request.hostname and context_hostname and request.hostname ~= context_hostname then
      finish("", "Request hostname conflicts with its authentication context", 1)
    else
      request.hostname = request.hostname or context_hostname
      mutation_executor.execute(request, finish)
    end
  end
  if is_sync then
    return output, stderr, status
  end
end

---@param key string
local function create_flag(key)
  if #key == 1 then
    return "-" .. key
  else
    return "--" .. key
  end
end

---@param args string[]
---@param flag string
---@param parameter string
---@param key string
---@param value any
function M.insert_input(args, flag, parameter, key, value)
  if type(value) == "boolean" then
    value = tostring(value)
  end

  if type(value) == "table" then
    for k, v in
      pairs(value --[[@as table<any, any>]])
    do
      local new_parameter = type(key) == "number" and parameter .. "[]" or parameter .. "[" .. key .. "]"
      M.insert_input(args, flag, new_parameter, k, v)
    end
  elseif type(key) == "number" then
    table.insert(args, flag)
    table.insert(args, parameter .. "[]=" .. value)
  else
    table.insert(args, flag)
    table.insert(args, parameter .. "[" .. key .. "]=" .. value)
  end
end

---Insert the options into the args table
---@param args string[] the arguments table
---@param options table<any, any> the options to insert
---@param replace? table<string, string> key value pairs to replace in the key of the options
---@return string[] new_args the updated args table
function M.insert_args(args, options, replace)
  replace = replace or {}

  for key, value in pairs(options) do
    if type(key) == "number" then
      table.insert(args, value)
    else
      for k, v in pairs(replace) do
        key = string.gsub(key, k, v)
      end

      local flag = create_flag(key)

      if type(value) == "table" then
        for k, v in
          pairs(value --[[@as table<any, any>]])
        do
          if type(v) == "table" then
            for kk, vv in
              pairs(v --[[@as table<any, any>]])
            do
              M.insert_input(args, flag, k, kk, vv)
            end
          elseif type(v) == "boolean" then
            if v then
              table.insert(args, flag)
              table.insert(args, k .. "=" .. tostring(v))
            end
          else
            table.insert(args, flag)
            table.insert(args, k .. "=" .. v)
          end
        end
      elseif type(value) == "boolean" then
        if value then
          table.insert(args, flag)
        end
      else
        table.insert(args, flag)
        table.insert(args, value)
      end
    end
  end

  return args
end

---@class GraphQLOpts
---@field query? string
---@field fields? table
---@field paginate? boolean
---@field slurp? boolean
---@field F? table field
---@field f? table<string, any> raw-field
---@field jq? string

---Create the arguments for the graphql query
---@param opts GraphQLOpts
---@return table|nil
function M.create_graphql_opts(opts)
  -- add query to the existing raw-field
  local f = opts.f or {}
  local query = opts.query or f.query
  if not query then
    return
  end
  opts.query = nil

  f.query = query
  opts.f = f

  -- Join F and fields together
  local F = opts.F or {}
  local fields = opts.fields or {}

  opts.fields = nil

  opts.F = vim.tbl_extend("force", F, fields)

  return opts
end

---@param hostname string
---@param path string
---@param graphql_request boolean
---@return string?
local function direct_api_url(hostname, path, graphql_request)
  if hostname:find "[/\\?#%s]" then
    return nil
  end
  if graphql_request then
    if hostname:lower() == "github.com" then
      return "https://api.github.com/graphql"
    elseif is_github_enterprise_cloud_hostname(hostname) then
      return "https://api." .. hostname .. "/graphql"
    end
    return "https://" .. hostname .. "/api/graphql"
  end
  if not vim.startswith(path, "/") or vim.startswith(path, "//") then
    return nil
  end
  if hostname:lower() == "github.com" then
    return "https://api.github.com" .. path
  elseif is_github_enterprise_cloud_hostname(hostname) then
    return "https://api." .. hostname .. path
  end
  return "https://" .. hostname .. "/api/v3" .. path
end

---@param value string
---@return string
local function quote_curl_config(value)
  value = value:gsub("[\r\n]", "")
  value = value:gsub("\\", "\\\\"):gsub('"', '\\"')
  return '"' .. value .. '"'
end

local function contains_control_characters(value)
  if type(value) == "string" then
    for index = 1, #value do
      local byte = value:byte(index)
      if byte and byte < 32 and byte ~= 9 and byte ~= 10 and byte ~= 13 then
        return true
      end
    end
  elseif type(value) == "table" then
    for key, child in pairs(value) do
      if contains_control_characters(key) or contains_control_characters(child) then
        return true
      end
    end
  end
  return false
end

---@param hostname string
---@param url string
---@param method "GET"|"POST"
---@param body string?
---@param request_headers string[]?
---@param expects_json boolean
---@param callback fun(output: string): nil
---@param fallback fun(): nil
local function is_bad_credentials(output)
  local ok, response = pcall(vim.json.decode, output or "")
  if not ok or type(response) ~= "table" then
    return false
  end
  local function has_bad_credentials(message)
    return type(message) == "string" and message:lower():find("bad credentials", 1, true) ~= nil
  end
  if has_bad_credentials(response.message) then
    return true
  end
  if type(response.errors) == "table" then
    for _, error in ipairs(response.errors) do
      if type(error) == "table" and has_bad_credentials(error.message) then
        return true
      end
    end
  end
  return false
end

--- gh's line-oriented stdout removes one final line separator; match that for raw diffs.
---@param output string
---@return string
local function normalize_diff_output(output)
  if output:sub(-2) == "\r\n" then
    return output:sub(1, -3)
  end
  if output:sub(-1) == "\n" then
    return output:sub(1, -2)
  end
  return output
end

local function request_with_curl(
  hostname,
  url,
  method,
  body,
  request_headers,
  expects_json,
  callback,
  fallback,
  retry_auth,
  credentials
)
  if vim.fn.executable "curl" ~= 1 then
    fallback()
    return
  end

  local function with_token(token, env)
    if not token then
      fallback()
      return
    end

    local config_lines = {
      "silent",
      "show-error",
      "compressed",
      "http2",
      "fail-with-body",
      "request = " .. quote_curl_config(method),
      "url = " .. quote_curl_config(url),
      "header = " .. quote_curl_config("Authorization: Bearer " .. token),
    }
    if method == "POST" then
      table.insert(config_lines, 'header = "Content-Type: application/json"')
      table.insert(config_lines, 'header = "X-Github-Next-Global-ID: 1"')
      table.insert(
        config_lines,
        "header = " .. quote_curl_config("Accept: " .. table.concat(transport.accept_headers, ";"))
      )
    elseif expects_json then
      table.insert(
        config_lines,
        "header = " .. quote_curl_config("Accept: " .. table.concat(transport.accept_headers, ";"))
      )
    end
    for _, header in ipairs(request_headers or {}) do
      table.insert(config_lines, "header = " .. quote_curl_config(header))
    end
    if body then
      table.insert(config_lines, "data-binary = " .. quote_curl_config(body))
    end

    local args = { "curl", "-q", "--config", "-" }
    local finished = false
    local process ---@type vim.SystemObj?
    local timer = vim.uv.new_timer()
    local function settle(result)
      if finished then
        return
      end
      finished = true
      if timer then
        timer:stop()
        timer:close()
        timer = nil
      end
      if not result then
        fallback()
        return
      end
      local output = result.stdout or ""
      local auth_failure = (result.stderr or ""):find("401", 1, true) ~= nil or is_bad_credentials(output)
      if auth_failure then
        if not retry_auth and not credentials then
          auth_tokens[hostname] = nil
          request_with_curl(hostname, url, method, body, request_headers, expects_json, callback, fallback, true)
        else
          fallback()
        end
        return
      end
      if result.code ~= 0 then
        fallback()
        return
      end
      if expects_json then
        local decoded_ok, decoded = pcall(vim.json.decode, output)
        if
          not decoded_ok
          or (type(decoded) == "table" and decoded.errors ~= nil)
          or contains_control_characters(decoded)
        then
          fallback()
          return
        end
      end
      callback(output)
    end
    local launched, child = pcall(
      vim.system,
      args,
      { stdin = table.concat(config_lines, "\n"), env = env, text = true },
      vim.schedule_wrap(settle)
    )
    if not launched then
      settle(nil)
      return
    end
    process = child
    if timer then
      timer:start(
        config.values.timeout,
        0,
        vim.schedule_wrap(function()
          if process then
            pcall(process.kill, process, 15)
          end
          settle(nil)
        end)
      )
    end
  end

  if credentials then
    with_token(credentials.token, credentials.env)
  else
    get_auth_token(hostname, with_token)
  end
end

local direct_graphql_query_names = {
  "discussion_fast",
  "discussion_full_recent",
  "issue_fast",
  "issue_timeline_page",
  "pull_diff_fingerprint",
  "pull_request_checks",
  "pull_request_fast_full",
  "pull_request_fast",
  "pull_request_review_metadata",
  "pull_request_review_threads",
  "pull_request_rulesets",
  "pull_request_timeline_page",
}

---@param query string
---@return boolean
local function is_allowlisted_direct_query(query)
  for _, name in ipairs(direct_graphql_query_names) do
    local allowed_query = queries[name]
    if allowed_query == query then
      return true
    end
    if type(allowed_query) == "string" and allowed_query:find "%%s" then
      local ok, expanded_query = pcall(string.format, allowed_query, _G.octo_pv2_fragment or "")
      if ok and expanded_query == query then
        return true
      end
    end
  end
  return false
end

---@alias octo.gh.DirectRead fun(hostname: string, credentials: octo.gh.Credentials?, callback: fun(output: string), fallback: fun())

---@param graphql_opts table
---@param run_opts RunOpts
---@return octo.gh.DirectRead? direct nil when curl cannot reproduce what gh would do
local function graphql_direct_read(graphql_opts, run_opts)
  if
    type(run_opts.cb) ~= "function"
    or run_opts.mode == "sync"
    or run_opts.stream_cb
    or run_opts.debug
    or graphql_opts.paginate
    or graphql_opts.slurp
    or (graphql_opts.jq ~= nil and graphql_opts.jq ~= ".")
  then
    return
  end
  for key in pairs(graphql_opts) do
    if key ~= "f" and key ~= "F" and key ~= "jq" and key ~= "paginate" and key ~= "slurp" then
      return
    end
  end
  local fields = graphql_opts.F
  local raw_fields = graphql_opts.f
  if type(fields) ~= "table" or type(raw_fields) ~= "table" or vim.tbl_count(raw_fields) ~= 1 then
    return
  end
  local query = raw_fields.query
  if type(query) ~= "string" or not is_allowlisted_direct_query(query) then
    return
  end
  local ok, body = pcall(vim.json.encode, { query = query, variables = fields })
  if not ok or type(body) ~= "string" then
    return
  end
  local request_headers = vim.list_slice(run_opts.headers or {})

  return function(hostname, credentials, callback, fallback)
    local url = direct_api_url(hostname, "/graphql", true)
    if not url then
      fallback()
      return
    end
    request_with_curl(hostname, url, "POST", body, request_headers, true, callback, fallback, false, credentials)
  end
end

---@param method Method?
---@param opts table
---@param run_opts RunOpts
---@return octo.gh.DirectRead? direct nil when curl cannot reproduce what gh would do
local function rest_direct_read(method, opts, run_opts)
  if
    method ~= "GET"
    or type(run_opts.cb) ~= "function"
    or run_opts.mode == "sync"
    or run_opts.stream_cb
    or run_opts.debug
    or opts.jq ~= nil
    or opts.paginate
    or opts.slurp
    or opts.F
    or opts.f
  then
    return
  end
  local path = opts[1]
  if type(path) ~= "string" then
    return
  end

  local expects_json = true
  local diff_response = false
  local request_headers = vim.list_slice(run_opts.headers or {})
  for _, header in ipairs(request_headers) do
    if header:find("application/vnd.github.v3.diff", 1, true) then
      expects_json = false
      diff_response = true
    elseif header:find("application/vnd.github.v3.raw", 1, true) then
      return
    end
  end

  return function(hostname, credentials, callback, fallback)
    local url = direct_api_url(hostname, path, false)
    if not url then
      fallback()
      return
    end
    request_with_curl(hostname, url, "GET", nil, request_headers, expects_json, function(output)
      callback(diff_response and normalize_diff_output(output) or output)
    end, fallback, false, credentials)
  end
end

--- The gh.api commands
---@class octo.GH.api
M.api = {}

---@class ApiGraphqlOpts: GraphQLOpts
---@field opts? RunOpts

---Run a graphql query
---@param opts? ApiGraphqlOpts the options for the graphql query
---@return string? output
---@return string? stderr
function M.api.graphql(opts)
  opts = opts or {}
  local run_opts = opts.opts or {}

  opts.opts = nil
  local graphql_opts = M.create_graphql_opts(opts)

  if not graphql_opts then
    local utils = require "octo.utils"
    utils.error "Provide query directly or in the f table."
    return
  end

  local args = { "api", "graphql" }
  args = M.insert_args(args, graphql_opts, { ["_"] = "-" })

  return dispatch(args, run_opts, graphql_direct_read(graphql_opts, run_opts))
end

---Mapping between format keys and their values
---@alias FormatTable table<string, string | number>

---Format the endpoint with the format table
---@param endpoint string the endpoint to format
---@param format FormatTable the format table
local function format_endpoint(endpoint, format)
  for key, value in pairs(format) do
    endpoint = endpoint:gsub("{" .. key .. "}", value)
  end
  return endpoint
end

---@alias Method "GET"|"POST"|"PATCH"|"DELETE"|"PUT"

---@class CreateRestArgsOpts
---@field [1] string The endpoint to call
---@field format FormatTable?

---@param method Method? the rest method
---@param opts CreateRestArgsOpts the options for the rest command
---@return string[]|nil
function M.create_rest_args(method, opts)
  local format = opts.format or {}

  local endpoint = opts[1]
  if not endpoint then
    return
  end
  endpoint = format_endpoint(endpoint, format)
  opts[1] = endpoint

  local args = { "api" }
  if method ~= nil then
    table.insert(args, "--method")
    table.insert(args, method)
  end

  opts.format = nil
  return M.insert_args(args, opts, { ["_"] = "-" })
end

---@class RestOpts : CreateRestArgsOpts
---@field opts? RunOpts

---Run a rest command
---@param method Method? the rest method
---@param opts RestOpts
local function rest(method, opts)
  local run_opts = opts.opts or {}

  opts.opts = nil
  local args = M.create_rest_args(method, opts)
  if not args then
    local utils = require "octo.utils"
    utils.error "Endpoint is required"
    return
  end

  return dispatch(args, run_opts, rest_direct_read(method, opts, run_opts))
end

---@param opts RestOpts
function M.api.get(opts)
  return rest("GET", opts)
end

---@param opts RestOpts
function M.api.post(opts)
  return rest("POST", opts)
end

---@param opts RestOpts
function M.api.patch(opts)
  return rest("PATCH", opts)
end

---@param opts RestOpts
function M.api.delete(opts)
  return rest("DELETE", opts)
end

---@param opts RestOpts
function M.api.put(opts)
  return rest("PUT", opts)
end

---Call the api without specifying the method. GitHub CLI determines the method based on the arguments
setmetatable(M.api, {
  __call = function(_, opts)
    return rest(nil, opts)
  end,
})

local function create_subcommand(command)
  local subcommand = {}
  subcommand.command = command

  setmetatable(subcommand, {
    __call = function(_, opts)
      --- Allow for backwards compatibility with the old API gh.run { ... }
      if command == "run" then
        return dispatch(opts.args, opts)
      end
    end,
    __index = function(t, key)
      return function(opts) ---@param opts? { opts?: RunOpts }
        opts = opts or {}

        local run_opts = opts.opts or {}

        key = string.gsub(key, "_", "-")

        local args = {
          t.command,
          key,
        }

        opts.opts = nil
        args = M.insert_args(args, opts, { ["_"] = "-" })

        return dispatch(args, run_opts)
      end
    end,
  })

  return subcommand
end

setmetatable(M, {
  __index = function(_, key)
    return create_subcommand(key)
  end,
})

return M
