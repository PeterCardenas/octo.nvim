--- Decides whether a gh argument vector only reads data.
--- Every request passes through here as the exact argv gh would receive. Anything that is
--- not proven to be a read is a mutation, so unknown input can never gain read privileges.
local graphql_document = require "octo.gh.graphql_document"

local M = {}

---@class octo.gh.Classification
---@field kind "read"|"mutation"
---@field reason string why the request is not a read, or which rule proved that it is
---@field command string gh command path, e.g. "api" or "pr view"
---@field endpoint? string REST endpoint, for non-GraphQL API requests
---@field fields? table<string, string> API fields by name
---@field documents? octo.gh.GraphqlDocument[] parsed GraphQL queries
---@field hostname? string value of an explicit --hostname
---@field repo? string value of an explicit --repo
---@field repos? string[] every --repo, for commands that accept several
---@field owner? string value of an explicit --owner
---@field owners? string[] every --owner, for commands that accept several
---@field terms? string[] every argument that is not a flag, including the values of flags
---@field positionals? string[] positional arguments after the command path

--- Subcommands that only read from GitHub. Commands that change local state, such as
--- `pr checkout`, are deliberately absent.
---@type table<string, true>
local read_subcommands = {
  ["auth status"] = true,
  ["gist list"] = true,
  ["gist view"] = true,
  ["issue list"] = true,
  ["issue status"] = true,
  ["issue view"] = true,
  ["label list"] = true,
  ["pr checks"] = true,
  ["pr diff"] = true,
  ["pr list"] = true,
  ["pr status"] = true,
  ["pr view"] = true,
  ["project field-list"] = true,
  ["project item-list"] = true,
  ["project list"] = true,
  ["project view"] = true,
  ["release list"] = true,
  ["release view"] = true,
  ["repo list"] = true,
  ["repo view"] = true,
  ["run list"] = true,
  ["run view"] = true,
  ["search code"] = true,
  ["search commits"] = true,
  ["search issues"] = true,
  ["search prs"] = true,
  ["search repos"] = true,
  ["workflow list"] = true,
  ["workflow view"] = true,
}

---@type table<string, true|"value">
local api_flags = {
  cache = "value",
  field = "value",
  header = "value",
  hostname = "value",
  include = true,
  input = "value",
  jq = "value",
  method = "value",
  paginate = true,
  preview = "value",
  ["raw-field"] = "value",
  silent = true,
  slurp = true,
  template = "value",
  verbose = true,
}

---@type table<string, string>
local api_short_flags = {
  F = "field",
  H = "header",
  X = "method",
  f = "raw-field",
  i = "include",
  p = "preview",
  q = "jq",
  t = "template",
}

---Parse `gh api` arguments the way gh's flag library does.
---@param args string[]
---@return { name: string, value: string }[]? flags nil when any argument is not understood
---@return string[]|string positionals_or_reason
local function parse_api_args(args)
  local flags = {} ---@type { name: string, value: string }[]
  local positionals = {} ---@type string[]
  local index = 2
  while index <= #args do
    local arg = args[index]
    if arg == "--" then
      vim.list_extend(positionals, args, index + 1)
      break
    elseif vim.startswith(arg, "--") then
      local name, value = arg:match "^%-%-([^=]+)=(.*)$"
      name = name or arg:sub(3)
      local flag = api_flags[name]
      if not flag then
        return nil, "unknown gh api flag --" .. name
      elseif flag == "value" then
        if not value then
          index = index + 1
          value = args[index]
        end
        if not value then
          return nil, "missing value for --" .. name
        end
        flags[#flags + 1] = { name = name, value = value }
      elseif value and value ~= "true" and value ~= "false" then
        return nil, "unexpected value for --" .. name
      end
    elseif #arg > 1 and vim.startswith(arg, "-") then
      local cursor = 2
      while cursor <= #arg do
        local short = arg:sub(cursor, cursor)
        local name = api_short_flags[short]
        if not name then
          return nil, "unknown gh api flag -" .. short
        end
        if api_flags[name] == "value" then
          local attached = arg:sub(cursor + 1)
          local value = attached:match "^=?(.*)$" ---@type string?
          if attached == "" then
            index = index + 1
            value = args[index]
          end
          if not value then
            return nil, "missing value for -" .. short
          end
          flags[#flags + 1] = { name = name, value = value }
          break
        end
        cursor = cursor + 1
      end
    else
      positionals[#positionals + 1] = arg
    end
    index = index + 1
  end
  return flags, positionals
end

---@param header string
---@return boolean
local function overrides_method(header)
  return header:lower():match "^%s*x%-http%-method" ~= nil or header:lower():match "^%s*x%-method%-override" ~= nil
end

---@param endpoint string
---@return boolean
local function is_graphql_endpoint(endpoint)
  local path = endpoint:gsub("[?#].*$", ""):gsub("^%a+://[^/]+", ""):gsub("^/+", ""):gsub("/+$", ""):lower()
  return path == "graphql" or path == "api/graphql"
end

---@param args string[]
---@param headers string[]
---@return octo.gh.Classification
local function classify_api(args, headers)
  local function mutation(reason)
    return { kind = "mutation", reason = reason, command = "api" }
  end

  local flags, positionals = parse_api_args(args)
  if not flags then
    return mutation(positionals --[[@as string]])
  end
  if #positionals ~= 1 then
    return mutation "gh api needs exactly one endpoint"
  end
  local endpoint = positionals[1]
  local methods = {} ---@type string[]
  local queries = {} ---@type string[]
  local fields = {} ---@type table<string, string>
  local hostname ---@type string?
  local all_headers = {} ---@type string[]
  vim.list_extend(all_headers, headers)
  for _, flag in ipairs(flags) do
    if flag.name == "input" then
      return mutation "gh api request has a body from --input"
    elseif flag.name == "method" then
      methods[#methods + 1] = flag.value
    elseif flag.name == "header" then
      all_headers[#all_headers + 1] = flag.value
    elseif flag.name == "hostname" then
      hostname = flag.value
    elseif flag.name == "field" or flag.name == "raw-field" then
      local name, value = flag.value:match "^([^=]*)=(.*)$"
      if not name then
        return mutation "gh api field is not key=value"
      end
      fields[name] = value
      if name:match "^query" then
        if name ~= "query" or (flag.name == "field" and vim.startswith(value, "@")) then
          queries[#queries + 1] = ""
        else
          queries[#queries + 1] = value
        end
      end
    end
  end
  for _, header in ipairs(all_headers) do
    if overrides_method(header) then
      return mutation "gh api request overrides its method with a header"
    end
  end

  if is_graphql_endpoint(endpoint) then
    for _, method in ipairs(methods) do
      if method ~= "POST" then
        return mutation("unexpected GraphQL method " .. method)
      end
    end
    if #queries == 0 then
      return mutation "GraphQL request has no query field"
    end
    local documents = {} ---@type octo.gh.GraphqlDocument[]
    for _, query in ipairs(queries) do
      local document, reason = graphql_document.parse_query(query)
      if not document then
        return mutation(reason --[[@as string]])
      end
      documents[#documents + 1] = document
    end
    return {
      kind = "read",
      reason = "every GraphQL operation is a query",
      command = "api",
      documents = documents,
      fields = fields,
      hostname = hostname,
    }
  end

  -- gh switches to POST as soon as a field is present, so only an explicit method counts.
  if #methods == 0 then
    return mutation "gh api request has no explicit method"
  end
  for _, method in ipairs(methods) do
    if method ~= "GET" and method ~= "HEAD" then
      return mutation("REST method " .. method)
    end
  end
  return {
    kind = "read",
    reason = "explicit REST " .. methods[#methods],
    command = "api",
    endpoint = endpoint,
    fields = fields,
    hostname = hostname,
  }
end

---@param args string[]
---@param long string
---@param short? string
---@return string[] values in order; gh uses the last one unless the flag may repeat
local function find_flag_values(args, long, short)
  local values = {} ---@type string[]
  for index = 3, #args do
    local arg = args[index]
    if arg == "--" then
      break
    elseif arg == "--" .. long or (short and arg == "-" .. short) then
      values[#values + 1] = args[index + 1]
    else
      local value = arg:match("^%-%-" .. long .. "=(.*)$")
      if not value and short then
        value = arg:match("^%-" .. short .. "=?(.+)$")
      end
      values[#values + 1] = value
    end
  end
  return values
end

---@param raw_args (string|number)[] exact gh arguments, without the gh executable
---@param headers? string[] headers the gateway adds to the request
---@return octo.gh.Classification
function M.classify(raw_args, headers)
  local args = vim.tbl_map(tostring, raw_args) ---@type string[]
  if args[1] == "api" then
    return classify_api(args, headers or {})
  end
  if #args == 1 and args[1] == "--version" then
    return { kind = "read", reason = "gh version", command = "--version" }
  end
  local command = (args[1] or "") .. " " .. (args[2] or "")
  if not read_subcommands[command] then
    return { kind = "mutation", reason = "gh " .. command .. " is not a known read", command = command }
  end
  local hostnames = find_flag_values(args, "hostname", "h")
  local repos = find_flag_values(args, "repo", "R")
  local owners = find_flag_values(args, "owner")
  local terms = {} ---@type string[]
  local after_terminator = false
  for index = 3, #args do
    if args[index] == "--" then
      after_terminator = true
    elseif after_terminator or not vim.startswith(args[index], "-") then
      terms[#terms + 1] = args[index]
    end
  end
  local positionals = {} ---@type string[]
  -- Without each command's flag table, only leading positionals are unambiguous.
  for index = 3, #args do
    if vim.startswith(args[index], "-") then
      break
    end
    positionals[#positionals + 1] = args[index]
  end
  return {
    kind = "read",
    reason = "gh " .. command .. " is a read-only subcommand",
    command = command,
    hostname = hostnames[#hostnames],
    repo = repos[#repos],
    repos = repos,
    owner = owners[#owners],
    owners = owners,
    positionals = positionals,
    terms = terms,
  }
end

return M
