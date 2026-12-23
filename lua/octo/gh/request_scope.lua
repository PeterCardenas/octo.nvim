--- Determines what a read is about: some repositories, an owner, or only the account itself.
--- The answer comes from the caller's declaration or from the request's own variables, path,
--- flags and search qualifiers. It is never inferred from the current directory.
local M = {}

--- Declared by callers in `opts.scope` when the request itself does not name its repository.
--- `"account"` states that the read concerns the active account and no repository.
--- `"mutation-preflight"` states that the read asks what a following mutation may do to a
--- repository; it runs as the active account because the mutation will.
---@alias octo.gh.DeclaredScope "account"|"mutation-preflight"|{ repo?: string, owner?: string }

---@class octo.gh.RequestScope
---@field repos string[] lower-case owner/name
---@field owners string[] lower-case logins
---@field hostname? string host named by the request itself, e.g. --repo HOST/OWNER/NAME

local name_pattern = "[%w_.-]+"

---@param value any
---@return string? repo lower-case owner/name
---@return string? hostname
local function parse_repo(value)
  if type(value) ~= "string" then
    return
  end
  local target = value:gsub("%.git$", "") ---@type string
  local owner, name = target:match("^(" .. name_pattern .. ")/(" .. name_pattern .. ")$")
  if owner then
    return (owner .. "/" .. name):lower()
  end
  local hostname ---@type string?
  hostname, owner, name = target:match("^(" .. name_pattern .. ")/(" .. name_pattern .. ")/(" .. name_pattern .. ")$")
  if not owner then
    hostname, owner, name = target:match("^https?://([^/]+)/(" .. name_pattern .. ")/(" .. name_pattern .. ")")
  end
  if owner then
    return (owner .. "/" .. name):lower(), hostname
  end
end

---@param list string[]
---@param value string
local function add_unique(list, value)
  if not vim.tbl_contains(list, value) then
    list[#list + 1] = value
  end
end

---@param text string
---@return string
local function decode_url(text)
  return (text:gsub("%+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---Collect repo:, org: and user: qualifiers of a GitHub search. Quoted phrases and excluded
---(`-repo:`) qualifiers do not restrict the search to a repository.
---@param search string
---@param scope octo.gh.RequestScope
local function add_search_qualifiers(search, scope)
  local position = 1
  while true do
    local first = search:find("[^%s%(%)]", position)
    if not first then
      return
    end
    local cursor, quoted = first, false
    while cursor <= #search do
      local char = search:sub(cursor, cursor)
      if char == '"' then
        quoted = not quoted
      elseif not quoted and char:find "[%s%(%)]" then
        break
      end
      cursor = cursor + 1
    end
    local qualifier, value = search:sub(first, cursor - 1):match '^(%a+):"?([^"]+)"?$'
    local kind = qualifier and qualifier:lower() or nil
    if kind == "repo" then
      local repo = parse_repo(value)
      if repo then
        add_unique(scope.repos, repo)
      end
    elseif (kind == "org" or kind == "user" or kind == "owner") and value:match("^" .. name_pattern .. "$") then
      add_unique(scope.owners, value:lower())
    end
    position = cursor
  end
end

---@param argument octo.gh.GraphqlValue?
---@param fields table<string, string>
---@return string?
local function argument_value(argument, fields)
  if not argument then
    return
  elseif argument.kind == "variable" then
    return fields[argument.value]
  elseif argument.kind == "string" then
    return argument.value
  end
end

---@param request octo.gh.Classification
---@param scope octo.gh.RequestScope
---@return boolean known whether the request says what it is about
local function add_graphql_scope(request, scope)
  local known = false
  local fields = request.fields or {}
  for _, document in ipairs(request.documents) do
    for _, operation in ipairs(document.operations) do
      for _, field in ipairs(operation.root_fields) do
        if field.name == "repository" then
          local owner = argument_value(field.arguments.owner, fields)
          local name = argument_value(field.arguments.name, fields)
          local repo = owner and name and parse_repo(owner .. "/" .. name)
          if not repo then
            return false
          end
          add_unique(scope.repos, repo)
          known = true
        elseif field.name == "search" then
          local search = argument_value(field.arguments.query, fields)
          if not search then
            return false
          end
          add_search_qualifiers(search, scope)
          known = true
        end
      end
    end
  end
  return known
end

---@param endpoint string
---@return string? hostname account host of an absolute API URL
local function endpoint_hostname(endpoint)
  local host = endpoint:match "^https?://([^/]+)"
  if host then
    return host:lower():match "^api%.(.+)$" or host:lower()
  end
end

---@param request octo.gh.Classification
---@param scope octo.gh.RequestScope
---@return boolean known
local function add_rest_scope(request, scope)
  local path = request.endpoint:gsub("^%a+://[^/]+", ""):gsub("^/+", ""):gsub("^api/v3/", "")
  local owner, name, rest = path:match("^repos/(" .. name_pattern .. ")/(" .. name_pattern .. ")(.*)$")
  if owner and (rest == "" or rest:match "^[/?#]") then
    add_unique(scope.repos, (owner .. "/" .. name):lower())
    return true
  end
  if path:match "^search/" then
    local search = path:match "[?&]q=([^&#]*)"
    search = search and decode_url(search) or (request.fields or {}).q
    if search then
      add_search_qualifiers(search, scope)
      return true
    end
  end
  return false
end

---@param request octo.gh.Classification
---@param scope octo.gh.RequestScope
---@return boolean known
local function add_subcommand_scope(request, scope)
  if vim.startswith(request.command, "search ") then
    -- Unlike other commands, a search accepts several repositories and owners.
    for _, value in ipairs(request.repos or {}) do
      for _, target in ipairs(vim.split(value, ",", { trimempty = true })) do
        local repo = parse_repo(target)
        if not repo then
          return false
        end
        add_unique(scope.repos, repo)
      end
    end
    for _, value in ipairs(request.owners or {}) do
      for _, owner in ipairs(vim.split(value, ",", { trimempty = true })) do
        if owner:match("^" .. name_pattern .. "$") then
          add_unique(scope.owners, owner:lower())
        end
      end
    end
    -- Search text may follow flags. A flag's value cannot be told apart from it, but only looks
    -- like a qualifier if it is one.
    add_search_qualifiers(table.concat(request.terms or {}, " "), scope)
    return true
  end
  local positional = request.positionals and request.positionals[1]
  local target = request.repo
  if not target and request.command == "repo view" then
    target = positional
  elseif not target and positional and positional:match "^https?://" then
    target = positional
  end
  local repo, hostname = parse_repo(target)
  if repo then
    add_unique(scope.repos, repo)
    scope.hostname = hostname
    return true
  end
  local owner = request.owner
  if request.command == "repo list" then
    owner = owner or positional
  end
  if owner and owner:match("^" .. name_pattern .. "$") then
    add_unique(scope.owners, owner:lower())
    return true
  end
  return false
end

---@param declared octo.gh.DeclaredScope
---@param scope octo.gh.RequestScope
---@return boolean valid
local function add_declared_scope(declared, scope)
  if type(declared) ~= "table" then
    return false
  end
  local valid = false
  if declared.repo ~= nil then
    local repo, hostname = parse_repo(declared.repo)
    if not repo then
      return false
    end
    add_unique(scope.repos, repo)
    scope.hostname = hostname or scope.hostname
    valid = true
  end
  if declared.owner ~= nil then
    if type(declared.owner) ~= "string" or not declared.owner:match("^" .. name_pattern .. "$") then
      return false
    end
    add_unique(scope.owners, declared.owner:lower())
    valid = true
  end
  return valid
end

---@param request octo.gh.Classification
---@return octo.gh.RequestScope? scope what the request itself says
local function named_scope(request)
  ---@type octo.gh.RequestScope
  local scope = { repos = {}, owners = {}, hostname = request.endpoint and endpoint_hostname(request.endpoint) }
  local known ---@type boolean
  if request.documents then
    known = add_graphql_scope(request, scope)
  elseif request.endpoint then
    known = add_rest_scope(request, scope)
  else
    known = add_subcommand_scope(request, scope)
  end
  return known and scope or nil
end

---@param request octo.gh.Classification a proven read
---@param declared? octo.gh.DeclaredScope
---@return octo.gh.RequestScope? scope empty lists mean the account itself; nil means nobody said
---@return string? contradiction why the declaration cannot be right
function M.of(request, declared)
  if declared == nil then
    return named_scope(request)
  end
  ---@type octo.gh.RequestScope
  local scope = { repos = {}, owners = {}, hostname = request.endpoint and endpoint_hostname(request.endpoint) }
  if declared == "mutation-preflight" then
    return scope
  elseif declared == "account" then
    local named = named_scope(request)
    if named and #named.repos > 0 then
      return named,
        string.format('a read about %s is declared as "account"; using the repository', table.concat(named.repos, ", "))
    end
    return scope
  end
  return add_declared_scope(declared, scope) and scope or nil
end

return M
