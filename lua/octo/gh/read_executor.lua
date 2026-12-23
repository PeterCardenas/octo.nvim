--- Runs proven reads as an account that can see what they are about.
local classify = require "octo.gh.classify"
local identity = require "octo.gh.identity"
local notify = require "octo.notify"
local request_scope = require "octo.gh.request_scope"
local transport = require "octo.gh.transport"

local M = {}

---@class octo.gh.ReadRequest: octo.gh.Request
---@field classification octo.gh.Classification
---@field scope? octo.gh.DeclaredScope
---@field auth_context? octo.AuthContext identity already resolved by the caller
---@field direct? fun(hostname: string, credentials: octo.gh.Credentials?, callback: fun(output: string), fallback: fun()) faster transport for the same read

---@param message string
---@return boolean
local function is_rate_limit(message)
  message = message:lower()
  return message:find("rate limit", 1, true) ~= nil
    or message:find("rate_limited", 1, true) ~= nil
    or message:find("abuse detection", 1, true) ~= nil
end

---@class octo.gh.GraphqlError
---@field type? string
---@field path? (string|integer)[]

---Whether a finished read was refused because the account cannot see its repository, as opposed
---to a missing issue, an exhausted rate limit or a network failure.
---@param stdout string
---@param stderr string
---@param status integer?
---@return boolean
local function is_access_denial(stdout, stderr, status)
  if status == 0 or is_rate_limit(stderr) then
    return false
  end
  if stdout:find('"errors"', 1, true) then
    ---@type boolean, { errors?: octo.gh.GraphqlError[] }
    local ok, response = pcall(vim.json.decode, stdout)
    local errors = ok and type(response) == "table" and response.errors or nil
    if type(errors) == "table" then
      for _, err in ipairs(errors) do
        local path = type(err) == "table" and type(err.path) == "table" and err.path or {}
        -- Only a refused root field is about the repository; deeper errors concern its contents.
        if
          (err.type == "NOT_FOUND" or err.type == "FORBIDDEN")
          and #path == 1
          and (path[1] == "repository" or path[1] == "node")
        then
          return true
        end
      end
      return false
    end
  end
  local code = stderr:match "HTTP (%d%d%d)"
  return code == "401"
    or code == "403"
    or code == "404"
    or stderr:find("Could not resolve to a Repository", 1, true) ~= nil
    or stderr:find("Could not resolve to a node", 1, true) ~= nil
end

---@param request octo.gh.ReadRequest
---@param hostname string
---@param env octo.gh.Env
---@param credentials octo.gh.Credentials?
---@param callback fun(stdout: string, stderr: string?, status: integer)
local function run_once(request, hostname, env, credentials, callback)
  local function run_gh()
    transport.run(request, hostname, credentials and credentials.env or env, callback)
  end
  if request.direct and request.mode ~= "sync" then
    request.direct(hostname, credentials, function(output)
      callback(output, nil, 0)
    end, run_gh)
  else
    run_gh()
  end
end

---@param scope octo.gh.RequestScope
---@param hostname string? explicit host
---@param env octo.gh.Env
---@return octo.gh.ResolveRequest
local function new_resolve_request(scope, hostname, env)
  return {
    repos = scope.repos,
    owners = scope.owners,
    hostname = hostname,
    default_hostname = hostname or transport.resolve_hostname(nil),
    env = env,
  }
end

---@param request octo.gh.ReadRequest
---@param callback fun(stdout: string, stderr: string?, status: integer)
local function execute_pinned(request, callback)
  local context = request.auth_context --[[@as octo.AuthContext]]
  if type(context.hostname) ~= "string" or context.hostname == "" then
    callback("", "Authentication context has no GitHub hostname", 1)
    return
  elseif request.hostname and request.hostname ~= context.hostname then
    callback("", "Request hostname conflicts with its authentication context", 1)
    return
  end
  local env = vim.tbl_deep_extend("force", transport.active_env(), context.env)
  -- Subcommands take no --hostname; this is how they learn which host the load belongs to.
  env.GH_HOST = context.hostname
  ---@type octo.gh.Credentials
  local credentials = {
    hostname = context.hostname,
    token = context.token,
    env = context.token and identity.env_with_token(env, context.hostname, context.token) or env,
  }
  run_once(request, context.hostname, env, credentials, function(stdout, stderr, status)
    if context.association and is_access_denial(stdout, stderr or "", status) then
      -- Replaying only this read would mix accounts within one load; the next load resolves again.
      identity.forget(context.association.request, context.association.identity_key)
    end
    callback(stdout, stderr, status)
  end)
end

---@param request octo.gh.ReadRequest
---@param callback fun(stdout: string, stderr: string?, status: integer)
function M.execute(request, callback)
  assert(classify.classify(request.args, request.headers).kind == "read", "octo.gh: refusing to resolve a mutation")

  if request.auth_context then
    execute_pinned(request, callback)
    return
  end

  local scope, contradiction = request_scope.of(request.classification, request.scope)
  if contradiction then
    notify.error("octo.gh: " .. contradiction)
  end
  if not scope then
    notify.error(
      string.format(
        "octo.gh: cannot tell which repository this read is about, using the active account (%s). "
          .. 'Pass opts.scope = { repo = "owner/name" }, or "account" if it concerns no repository.',
        request.classification.endpoint or request.classification.command
      )
    )
    scope = { repos = {}, owners = {} }
  end

  local env = transport.active_env()
  if #scope.repos == 0 and #scope.owners == 0 then
    run_once(request, transport.resolve_hostname(scope.hostname or request.hostname), env, nil, callback)
    return
  end

  local sync = request.mode == "sync"
  local to_resolve = new_resolve_request(scope, scope.hostname or request.hostname, env)

  ---@param resolution octo.gh.Resolution
  ---@param finish fun(stdout: string, stderr: string?, status: integer)
  local function run_resolved(resolution, finish)
    local credentials = resolution.credentials
    local run_env = credentials and credentials.env or env
    if resolution.verified or to_resolve.hostname then
      -- Subcommands take no --hostname; this is how they learn which host the repository is on.
      run_env = vim.deepcopy(run_env)
      run_env.GH_HOST = resolution.hostname
    end
    if credentials then
      credentials.env = run_env
    end
    run_once(request, resolution.hostname, run_env, credentials, finish)
  end

  identity.resolve(to_resolve, sync, function(resolution)
    run_resolved(resolution, function(stdout, stderr, status)
      if not resolution.cached or not is_access_denial(stdout, stderr or "", status) then
        callback(stdout, stderr, status)
        return
      end
      local stale = resolution.identity --[[@as octo.gh.Identity]]
      identity.forget(to_resolve, stale.key)
      identity.resolve(to_resolve, sync, function(replacement)
        -- Streamed output cannot be taken back, so a streaming read is never replayed.
        if request.stream_cb or not replacement.verified or replacement.identity.key == stale.key then
          callback(stdout, stderr, status)
          return
        end
        run_resolved(replacement, callback)
      end)
    end)
  end)
end

---Resolve the account for a whole load, so that all of its reads and its cache entries belong
---to one identity.
---@param hostname string? explicit host
---@param repo string
---@param callback fun(resolution: octo.gh.Resolution, association: octo.gh.AuthAssociation?, env: octo.gh.Env)
function M.resolve_repo(hostname, repo, callback)
  local env = transport.active_env()
  local to_resolve = new_resolve_request({ repos = { repo }, owners = {} }, hostname, env)
  identity.resolve(to_resolve, false, function(resolution)
    local association ---@type octo.gh.AuthAssociation?
    if resolution.verified and resolution.identity then
      association = { request = to_resolve, identity_key = resolution.identity.key }
    end
    callback(resolution, association, env)
  end)
end

return M
