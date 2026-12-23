--- Resolves which logged-in gh account can see a repository.
--- An association is established with one cheap request per account (never by retrying the real
--- read), cached, and shared by concurrent reads. Only the read path may use this module:
--- mutations always run as gh's active account.
local config = require "octo.config"
local transport = require "octo.gh.transport"

local M = {}

-- With nobody able to see a repository, access may be granted at any moment; keep that answer briefly.
local denied_ttl_ms = 60 * 1000
-- When gh's hosts file cannot be watched for account switches, re-read the account list this often.
local unwatched_accounts_ttl_ms = 60 * 1000

---@class octo.gh.Identity
---@field key string
---@field host string
---@field login string empty when gh cannot tell, e.g. for an invalid environment token
---@field active boolean whether gh uses this account by default on its host

---@class octo.gh.Credentials
---@field hostname string
---@field token string?
---@field env octo.gh.Env

---@class octo.gh.Resolution
---@field hostname string
---@field identity octo.gh.Identity? nil when gh reports no account for the host
---@field credentials octo.gh.Credentials? only for accounts gh would not use by default
---@field verified boolean whether the account was proven to have access
---@field cached boolean whether that proof came from the cache

---@class octo.gh.ResolveRequest
---@field repos string[]
---@field owners string[]
---@field hostname? string explicit host; candidates are restricted to it
---@field default_hostname string host to prefer when none is explicit
---@field env octo.gh.Env

---@alias octo.gh.Access "yes"|"no"|"unknown"

--- One gh process whose result is shared by everyone who asks for it.
---@class octo.gh.Flight
---@field result? vim.SystemCompleted
---@field delivered boolean
---@field waiters fun(result: vim.SystemCompleted)[]

--- Everything learned under one gh configuration. It is replaced, never edited, when the
--- environment or account list changes, so late answers cannot land in the new state.
---@class octo.gh.IdentityState
---@field signature string
---@field watched boolean
---@field identities? octo.gh.Identity[]
---@field identities_expire? integer
---@field no_refresh boolean whether this gh understands --no-refresh
---@field flights table<string, octo.gh.Flight>
---@field tokens table<string, string>
---@field access table<string, { access: "yes"|"no", expires?: integer }>
---@field associations table<string, octo.gh.Identity>

local state ---@type octo.gh.IdentityState?

---@return integer
local function now_ms()
  return math.floor(vim.uv.hrtime() / 1e6)
end

---@param env octo.gh.Env
---@return string
local function env_signature(env)
  local keys = vim.tbl_keys(env) ---@type string[]
  table.sort(keys)
  local values = {} ---@type string[]
  for _, key in ipairs(keys) do
    values[#values + 1] = key .. "\31" .. tostring(env[key])
  end
  -- Neovim before 0.12 cannot hash strings containing NUL, so use the ASCII separators instead.
  return vim.fn.sha256(table.concat(values, "\30"))
end

---`gh auth switch`, login and logout all rewrite gh's hosts file.
---@param env octo.gh.Env
---@return string? version nil when the file cannot be found
local function hosts_file_version(env)
  local directory = env.GH_CONFIG_DIR
    or (env.XDG_CONFIG_HOME and env.XDG_CONFIG_HOME .. "/gh")
    or (env.AppData and env.AppData .. "/GitHub CLI")
    or (env.HOME and env.HOME .. "/.config/gh")
  local stat = directory and vim.uv.fs_stat(directory .. "/hosts.yml")
  return stat and table.concat({ stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, ":") or nil
end

---Identifies a gh configuration: everything learned about accounts is only valid under it.
---@param env octo.gh.Env
---@return string signature
---@return boolean watched whether an account switch changes the signature
function M.signature(env)
  local version = hosts_file_version(env)
  return table.concat({ config.values.gh_cmd, env_signature(env), version or "" }, "\0"), version ~= nil
end

---@param env octo.gh.Env
---@return octo.gh.IdentityState
local function current_state(env)
  local signature, watched = M.signature(env)
  if not state or state.signature ~= signature then
    state = {
      signature = signature,
      watched = watched,
      no_refresh = false,
      flights = {},
      tokens = {},
      access = {},
      associations = {},
    }
  end
  return state
end

---@param flight octo.gh.Flight
local function deliver(flight)
  if flight.delivered then
    return
  end
  flight.delivered = true
  local waiters = flight.waiters
  flight.waiters = {}
  local first_error ---@type string?
  for _, waiter in ipairs(waiters) do
    -- One reader's failing callback must not strand the others.
    ---@type boolean, string?
    local ok, err = xpcall(waiter, debug.traceback, flight.result)
    first_error = first_error or (not ok and err or nil)
  end
  if first_error then
    error(first_error, 0)
  end
end

---@param args string[]
---@param env octo.gh.Env
---@param may_kill boolean
---@return octo.gh.Flight
local function launch(args, env, may_kill)
  ---@type octo.gh.Flight
  local flight = { delivered = false, waiters = {} }
  local timer = vim.uv.new_timer()
  local process ---@type vim.SystemObj?
  -- Runs in a fast context so that a synchronous read can wait for it without processing
  -- unrelated scheduled callbacks; waiters are called from the main loop.
  local function finish(result)
    if flight.result then
      return
    end
    flight.result = result
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    vim.schedule(function()
      deliver(flight)
    end)
  end

  local ok, child = pcall(
    vim.system,
    vim.list_extend({ config.values.gh_cmd }, args),
    { env = transport.system_env(env), text = true },
    finish
  )
  if not ok then
    finish { code = 127, signal = 0, stdout = "", stderr = tostring(child) }
    return flight
  end
  process = child
  if timer then
    timer:start(config.values.timeout, 0, function()
      -- gh may be rotating a stored credential; interrupting that can lose the login.
      if may_kill and process then
        pcall(process.kill, process, 15)
      end
      finish { code = 124, signal = 15, stdout = "", stderr = "gh command timed out" }
    end)
  end
  return flight
end

---Join or start the shared process for a key and forget it once it has an answer, so that
---only what the caller chooses to remember outlives it.
---@param current octo.gh.IdentityState
---@param key string
---@param sync boolean
---@param start fun(): octo.gh.Flight
---@param callback fun(result: vim.SystemCompleted)
local function share(current, key, sync, start, callback)
  local flight = current.flights[key]
  if not flight or flight.delivered then
    flight = start()
    current.flights[key] = flight
  end
  local function receive(result)
    if current.flights[key] == flight then
      current.flights[key] = nil
    end
    callback(result)
  end
  if sync then
    vim.wait(config.values.timeout + 1000, function()
      return flight.result ~= nil
    end, 5, true)
    receive(flight.result or { code = 124, signal = 0, stdout = "", stderr = "gh command timed out" })
  else
    flight.waiters[#flight.waiters + 1] = receive
  end
end

---@param result vim.SystemCompleted
---@return boolean
local function is_unsupported(result)
  local stderr = (result.stderr or ""):lower()
  return result.code ~= 0
    and (stderr:find("unknown flag", 1, true) ~= nil or stderr:find("unknown json field", 1, true) ~= nil)
end

---@param host string
---@param login string
---@param active boolean
---@return octo.gh.Identity
local function new_identity(host, login, active)
  host = host:lower()
  return {
    -- An environment token and a stored login of the same user are different credentials.
    key = table.concat({ host, active and "active" or "stored", login:lower() }, "\0"),
    host = host,
    login = login,
    active = active,
  }
end

---@class octo.gh.StatusAccount
---@field login? string
---@field active? boolean

---@param output string
---@return octo.gh.Identity[]?
local function parse_status_json(output)
  ---@type boolean, { hosts?: table<string, octo.gh.StatusAccount[]> }
  local ok, decoded = pcall(vim.json.decode, output)
  if not ok or type(decoded) ~= "table" or type(decoded.hosts) ~= "table" then
    return
  end
  local identities = {} ---@type octo.gh.Identity[]
  for host, accounts in pairs(decoded.hosts) do
    for _, account in ipairs(type(accounts) == "table" and accounts or {}) do
      local login = type(account.login) == "string" and account.login or ""
      if account.active == true or login ~= "" then
        identities[#identities + 1] = new_identity(host, login, account.active == true)
      end
    end
  end
  return identities
end

---@class octo.gh.StatusEntry
---@field host string
---@field login string
---@field active? boolean

---Parse the human-readable status of gh versions without `--json`.
---@param output string
---@return octo.gh.Identity[]
local function parse_status_text(output)
  local entries = {} ---@type octo.gh.StatusEntry[]
  local entry ---@type octo.gh.StatusEntry?
  for line in output:gmatch "[^\r\n]+" do
    local host, login = line:match "[Ll]ogged in to (%S+) account (%S+)"
    if not host then
      host, login = line:match "log in to (%S+) account (%S+)"
    end
    if not host then
      host, login = line:match "[Ll]ogged in to (%S+) as (%S+)"
    end
    if not host then
      host = line:match "log in to (%S+) using token"
      login = host and ""
    end
    if host then
      entry = { host = host, login = login }
      entries[#entries + 1] = entry
    elseif entry and line:find("Active account: ", 1, true) then
      entry.active = line:find("Active account: true", 1, true) ~= nil
    end
  end
  local identities = {} ---@type octo.gh.Identity[]
  for _, parsed in ipairs(entries) do
    -- gh had one account per host before it reported which one is active.
    identities[#identities + 1] = new_identity(parsed.host, parsed.login, parsed.active ~= false)
  end
  return identities
end

---@param current octo.gh.IdentityState
---@param env octo.gh.Env
---@param sync boolean
---@param callback fun(identities: octo.gh.Identity[]?) nil when gh could not answer
local function with_identities(current, env, sync, callback)
  if current.identities and (not current.identities_expire or now_ms() < current.identities_expire) then
    callback(current.identities)
    return
  end

  ---@param identities octo.gh.Identity[]?
  local function finish(identities)
    if identities then
      table.sort(identities, function(left, right)
        if left.host ~= right.host then
          return left.host < right.host
        elseif left.active ~= right.active then
          return left.active
        end
        return left.login:lower() < right.login:lower()
      end)
      if current.identities and not vim.deep_equal(current.identities, identities) then
        current.tokens, current.access, current.associations = {}, {}, {}
      end
      current.identities = identities
      current.identities_expire = not current.watched and now_ms() + unwatched_accounts_ttl_ms or nil
    end
    callback(identities)
  end

  share(current, "status --no-refresh", sync, function()
    return launch({ "auth", "status", "--json", "hosts", "--no-refresh" }, env, true)
  end, function(result)
    if not is_unsupported(result) then
      current.no_refresh = result.code == 0
      finish(parse_status_json(result.stdout or ""))
      return
    end
    share(current, "status --json", sync, function()
      return launch({ "auth", "status", "--json", "hosts" }, env, false)
    end, function(json_result)
      if not is_unsupported(json_result) then
        finish(parse_status_json(json_result.stdout or ""))
        return
      end
      share(current, "status", sync, function()
        return launch({ "auth", "status" }, env, false)
      end, function(text_result)
        local output = (text_result.stdout or "") .. "\n" .. (text_result.stderr or "")
        local identities = parse_status_text(output)
        finish((text_result.code == 0 or #identities > 0) and identities or nil)
      end)
    end)
  end)
end

---Environment in which gh uses exactly this token for the host. Every inherited token is
---removed first; otherwise each account would silently use the same one.
---@param env octo.gh.Env
---@param hostname string
---@param token string?
---@return octo.gh.Env
function M.env_with_token(env, hostname, token)
  env = vim.deepcopy(env)
  for _, variable in ipairs(transport.token_variables) do
    env[variable] = nil
  end
  if not token then
    return env
  end
  local host = hostname:lower()
  if host == "github.com" or host == "github.localhost" or host:match "^.+%.ghe%.com$" then
    env.GH_TOKEN = token
  else
    env.GH_ENTERPRISE_TOKEN = token
  end
  return env
end

---@param current octo.gh.IdentityState
---@param identity octo.gh.Identity
---@param env octo.gh.Env
---@param sync boolean
---@param callback fun(credentials: octo.gh.Credentials?, available: boolean) no credentials for the active account
local function with_credentials(current, identity, env, sync, callback)
  if identity.active then
    callback(nil, true)
    return
  end
  local function finish(token)
    if not token then
      callback(nil, false)
      return
    end
    current.tokens[identity.key] = token
    callback({
      hostname = identity.host,
      token = token,
      env = M.env_with_token(env, identity.host, token),
    }, true)
  end
  if current.tokens[identity.key] then
    finish(current.tokens[identity.key])
    return
  end
  share(current, "token\0" .. identity.key, sync, function()
    local args = { "auth", "token", "--hostname", identity.host, "--user", identity.login }
    if current.no_refresh then
      args[#args + 1] = "--no-refresh"
    end
    return launch(args, M.env_with_token(env, identity.host, nil), current.no_refresh)
  end, function(result)
    local token = result.code == 0 and vim.trim(result.stdout or "") or ""
    finish(token ~= "" and not token:find "[\r\n]" and token or nil)
  end)
end

---@param text string
---@return boolean
local function mentions_rate_limit(text)
  text = text:lower()
  return text:find("rate limit", 1, true) ~= nil
    or text:find("rate_limit", 1, true) ~= nil
    or text:find("abuse detection", 1, true) ~= nil
end

---Interpret `gh api --include --silent`. Anything but a definite answer stays unknown.
---@param result vim.SystemCompleted
---@return octo.gh.Access
local function read_probe(result)
  local headers = (result.stdout or ""):gsub("\r", "")
  local status = tonumber(headers:match "^HTTP/%S+%s+(%d+)")
    or tonumber((result.stderr or ""):match "%(HTTP (%d+)%)")
    or 0
  if result.code == 0 and (status == 0 or (status >= 200 and status < 300)) then
    return "yes"
  elseif status == 404 or status == 401 then
    return "no"
  elseif status == 403 then
    local lower = headers:lower()
    if
      mentions_rate_limit(result.stderr or "")
      or lower:find "\nretry%-after:"
      or lower:find "\nx%-ratelimit%-remaining: 0\n"
    then
      return "unknown"
    end
    return "no"
  end
  return "unknown"
end

---@param identity octo.gh.Identity
---@param target string "repo:owner/name" or "owner:login"
---@return string
local function access_key(identity, target)
  return identity.key .. "\0" .. target
end

---@param current octo.gh.IdentityState
---@param identity octo.gh.Identity
---@param target string
---@param env octo.gh.Env
---@param sync boolean
---@param callback fun(access: octo.gh.Access)
local function check_access(current, identity, target, env, sync, callback)
  local kind, name = target:match "^(%a+):(.+)$"
  if kind == "owner" and name == identity.login:lower() then
    callback "yes"
    return
  end
  local key = access_key(identity, target)
  local known = current.access[key]
  if known and (not known.expires or now_ms() < known.expires) then
    callback(known.access)
    return
  end
  with_credentials(current, identity, env, sync, function(credentials, available)
    if not available then
      callback "unknown"
      return
    end
    share(current, key, sync, function()
      local endpoint = (kind == "repo" and "repos/" or "user/memberships/orgs/") .. name ---@type string
      return launch(
        { "api", "--method", "GET", endpoint, "--include", "--silent", "--hostname", identity.host },
        credentials and credentials.env or env,
        true
      )
    end, function(result)
      local access = read_probe(result)
      if access == "yes" then
        current.access[key] = { access = "yes" }
      elseif access == "no" then
        current.access[key] = { access = "no", expires = now_ms() + denied_ttl_ms }
      end
      callback(access)
    end)
  end)
end

---@param identities octo.gh.Identity[]
---@param request octo.gh.ResolveRequest
---@return octo.gh.Identity[] candidates in order of preference
---@return octo.gh.Identity? active account that runs the read when nobody is proven to have access
local function select_candidates(identities, request)
  local preferred_host = (request.hostname or request.default_hostname):lower()
  local candidates = {} ---@type octo.gh.Identity[]
  local active ---@type octo.gh.Identity?
  for _, identity in ipairs(identities) do
    if identity.host == preferred_host then
      candidates[#candidates + 1] = identity
      active = active or (identity.active and identity or nil)
    end
  end
  if not request.hostname then
    local is_logged_in = #candidates > 0
    for _, identity in ipairs(identities) do
      if identity.host ~= preferred_host then
        candidates[#candidates + 1] = identity
        -- The default can be a host gh does not know, such as an SSH alias in a git remote.
        if not is_logged_in then
          active = active or (identity.active and identity or nil)
        end
      end
    end
  end
  return candidates, active
end

---@param request octo.gh.ResolveRequest
---@return string[] targets
local function request_targets(request)
  local targets = {} ---@type string[]
  for _, repo in ipairs(request.repos) do
    targets[#targets + 1] = "repo:" .. repo:lower()
  end
  for _, owner in ipairs(request.owners) do
    targets[#targets + 1] = "owner:" .. owner:lower()
  end
  table.sort(targets)
  return targets
end

---@param scope string
---@param targets string[]
---@return string
local function association_key(scope, targets)
  return scope .. "\0" .. table.concat(targets, "\0")
end

---Find the account that should run a read about the given repositories and owners.
---The callback runs exactly once: synchronously in sync mode or when everything is cached.
---@param request octo.gh.ResolveRequest
---@param sync boolean
---@param callback fun(resolution: octo.gh.Resolution)
---@param attempt? integer
function M.resolve(request, sync, callback, attempt)
  attempt = attempt or 1
  local env = request.env
  local current = current_state(env)
  local preferred_hostname = request.hostname or request.default_hostname
  local targets = request_targets(request)
  local host_scope = (request.hostname and "host:" or "any:") .. preferred_hostname:lower()
  local key = association_key(host_scope, targets)

  ---@param identity octo.gh.Identity?
  ---@param verified boolean
  ---@param cached boolean
  ---@param credentials octo.gh.Credentials?
  local function finish(identity, verified, cached, credentials)
    if attempt < 3 and M.signature(env) ~= current.signature then
      M.resolve(request, sync, callback, attempt + 1)
      return
    end
    local hostname = preferred_hostname
    if identity and identity.host ~= preferred_hostname:lower() then
      hostname = identity.host
    end
    callback {
      hostname = hostname,
      identity = identity,
      credentials = credentials,
      verified = verified,
      cached = cached,
    }
  end

  with_identities(current, env, sync, function(identities)
    -- Looked up only now: refreshing an expired account list drops associations after a switch.
    local associated = current.associations[key]
    if associated then
      with_credentials(current, associated, env, sync, function(credentials, available)
        if available then
          finish(associated, true, true, credentials)
        else
          finish(nil, false, false)
        end
      end)
      return
    end

    local candidates, active = select_candidates(identities or {}, request)
    if #targets == 0 or #candidates == 0 or (#candidates == 1 and candidates[1] == active) then
      finish(active, false, false)
      return
    end

    local definitive = true
    local try_candidate ---@type fun(index: integer)
    try_candidate = function(index)
      local identity = candidates[index]
      if not identity then
        -- Nobody has access: gh's active account reports the original error.
        finish(active, false, false)
        return
      end
      local try_target ---@type fun(target_index: integer)
      try_target = function(target_index)
        if targets[target_index] then
          check_access(current, identity, targets[target_index], env, sync, function(access)
            if access == "yes" then
              try_target(target_index + 1)
            elseif access == "unknown" and identity == active then
              -- The active account comes first whenever it has access, so an outage or an
              -- exhausted rate limit must not hand its reads to another account.
              finish(active, false, false)
            else
              definitive = definitive and access == "no"
              try_candidate(index + 1)
            end
          end)
          return
        end
        if definitive then
          current.associations[key] = identity
          -- Follow-up reads name the host explicitly, and the preference order within it is the same.
          current.associations[association_key("host:" .. identity.host, targets)] = identity
        end
        with_credentials(current, identity, env, sync, function(credentials)
          finish(identity, true, false, credentials)
        end)
      end
      try_target(1)
    end
    try_candidate(1)
  end)
end

---Forget that an account can see these repositories and owners after it was denied access.
---@param request octo.gh.ResolveRequest
---@param identity_key string
function M.forget(request, identity_key)
  local current = current_state(request.env)
  for _, target in ipairs(request_targets(request)) do
    current.access[identity_key .. "\0" .. target] = nil
    for key, identity in pairs(current.associations) do
      if identity.key == identity_key and vim.tbl_contains(vim.split(key, "\0", { plain = true }), target) then
        current.associations[key] = nil
      end
    end
  end
  -- The denial may mean that the token was rotated.
  current.tokens[identity_key] = nil
end

---Load the account list ahead of the first read.
---@param env octo.gh.Env
function M.warm(env)
  with_identities(current_state(env), env, false, function() end)
end

return M
