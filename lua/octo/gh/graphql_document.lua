--- GraphQL document parser used to prove that a request only reads data.
--- It implements the executable-document grammar and rejects everything else, so an
--- unparseable document is never mistaken for a query.
local M = {}

---@class octo.gh.GraphqlValue
---@field kind "variable"|"string"|"other"
---@field value? string variable name or decoded string literal

---@class octo.gh.GraphqlRootField
---@field name string
---@field arguments table<string, octo.gh.GraphqlValue>

---@class octo.gh.GraphqlOperation
---@field type "query"|"mutation"|"subscription"
---@field root_fields octo.gh.GraphqlRootField[]

---@class octo.gh.GraphqlDocument
---@field operations octo.gh.GraphqlOperation[]

---@class octo.gh.GraphqlToken
---@field kind "name"|"punctuator"|"string"|"number"|"eof"
---@field value string

local punctuators = "[!%$&%(%):=@%[%]{|}]"

---@param source string
---@return octo.gh.GraphqlToken[]
local function tokenize(source)
  local tokens = {} ---@type octo.gh.GraphqlToken[]
  local position = source:sub(1, 3) == "\239\187\191" and 4 or 1
  local length = #source

  local function push(kind, value)
    tokens[#tokens + 1] = { kind = kind, value = value }
  end

  while true do
    position = source:find("[^%s,]", position) or length + 1
    if position > length then
      break
    end
    local char = source:sub(position, position)
    if char == "#" then
      position = source:find("[\r\n]", position) or length + 1
    elseif source:find("^[%a_]", position) then
      local _, last = source:find("^[%w_]+", position)
      push("name", source:sub(position, last))
      position = last + 1
    elseif source:sub(position, position + 2) == '"""' then
      local cursor = position + 3
      while true do
        local quote = source:find('"""', cursor, true)
        if not quote then
          error("unterminated block string", 0)
        end
        if source:sub(quote - 1, quote - 1) == "\\" and quote > cursor then
          cursor = quote + 3
        else
          push("string", source:sub(position + 3, quote - 1))
          position = quote + 3
          break
        end
      end
    elseif char == '"' then
      local cursor = position + 1
      while true do
        local special = source:find('["\\\r\n]', cursor)
        local found = special and source:sub(special, special)
        if found == '"' then
          push("string", source:sub(position + 1, special - 1))
          position = special + 1
          break
        elseif found == "\\" then
          cursor = special + 2
        else
          error("unterminated string", 0)
        end
      end
    elseif source:find("^%.%.%.", position) then
      push("punctuator", "...")
      position = position + 3
    elseif source:find("^" .. punctuators, position) then
      push("punctuator", char)
      position = position + 1
    elseif source:find("^%-?%d", position) then
      local _, last = source:find("^%-?[%d%.eE+%-]+", position)
      push("number", source:sub(position, last))
      position = last + 1
    else
      error("unexpected character", 0)
    end
  end
  push("eof", "")
  return tokens
end

---@param source string
---@return octo.gh.GraphqlDocument
local function parse(source)
  local tokens = tokenize(source)
  local index = 1

  local function peek(kind, value)
    local token = tokens[index]
    return token.kind == kind and (value == nil or token.value == value)
  end

  local function accept(kind, value)
    if peek(kind, value) then
      index = index + 1
      return tokens[index - 1].value
    end
  end

  local function expect(kind, value)
    local found = accept(kind, value)
    if not found then
      error(string.format("expected %s, found %q", value or kind, tokens[index].value), 0)
    end
    return found
  end

  local parse_value ---@type fun(): octo.gh.GraphqlValue
  parse_value = function()
    if accept("punctuator", "$") then
      return { kind = "variable", value = expect "name" }
    elseif peek "string" then
      return { kind = "string", value = expect "string" }
    elseif accept("punctuator", "[") then
      while not accept("punctuator", "]") do
        parse_value()
      end
    elseif accept("punctuator", "{") then
      while not accept("punctuator", "}") do
        expect "name"
        expect("punctuator", ":")
        parse_value()
      end
    elseif not accept "number" then
      expect "name"
    end
    return { kind = "other" }
  end

  ---@return table<string, octo.gh.GraphqlValue>
  local function parse_arguments()
    local arguments = {} ---@type table<string, octo.gh.GraphqlValue>
    if accept("punctuator", "(") then
      repeat
        local name = expect "name"
        expect("punctuator", ":")
        arguments[name] = parse_value()
      until accept("punctuator", ")")
    end
    return arguments
  end

  local function parse_directives()
    while accept("punctuator", "@") do
      expect "name"
      parse_arguments()
    end
  end

  local function parse_type()
    if accept("punctuator", "[") then
      parse_type()
      expect("punctuator", "]")
    else
      expect "name"
    end
    accept("punctuator", "!")
  end

  local function parse_variable_definitions()
    if accept("punctuator", "(") then
      repeat
        expect("punctuator", "$")
        expect "name"
        expect("punctuator", ":")
        parse_type()
        if accept("punctuator", "=") then
          parse_value()
        end
        parse_directives()
      until accept("punctuator", ")")
    end
  end

  ---@param root_fields? octo.gh.GraphqlRootField[] collects this level's fields when present
  local function parse_selection_set(root_fields)
    expect("punctuator", "{")
    repeat
      if accept("punctuator", "...") then
        if peek "name" and tokens[index].value ~= "on" then
          expect "name"
          parse_directives()
        else
          if accept("name", "on") then
            expect "name"
          end
          parse_directives()
          -- An inline fragment does not add a level: its fields still belong to this one.
          parse_selection_set(root_fields)
        end
      else
        local name = expect "name"
        if accept("punctuator", ":") then
          name = expect "name"
        end
        local arguments = parse_arguments()
        parse_directives()
        if peek("punctuator", "{") then
          parse_selection_set()
        end
        if root_fields then
          root_fields[#root_fields + 1] = { name = name, arguments = arguments }
        end
      end
    until accept("punctuator", "}")
  end

  local operations = {} ---@type octo.gh.GraphqlOperation[]
  while not peek "eof" do
    if peek("punctuator", "{") then
      local operation = { type = "query", root_fields = {} }
      parse_selection_set(operation.root_fields)
      operations[#operations + 1] = operation
    elseif accept("name", "fragment") then
      if peek("name", "on") then
        error("fragment has no name", 0)
      end
      expect "name"
      expect("name", "on")
      expect "name"
      parse_directives()
      parse_selection_set()
    else
      local operation_type = expect "name"
      if operation_type ~= "query" and operation_type ~= "mutation" and operation_type ~= "subscription" then
        error("not an executable definition: " .. operation_type, 0)
      end
      accept "name"
      parse_variable_definitions()
      parse_directives()
      local operation = { type = operation_type, root_fields = {} }
      parse_selection_set(operation.root_fields)
      operations[#operations + 1] = operation
    end
  end
  if #operations == 0 then
    error("document has no operation", 0)
  end
  return { operations = operations }
end

-- Built-in queries are large and repeated; mutations embed user text, so only proven
-- queries are remembered and the memo stays small.
local max_remembered = 128
local remembered = {} ---@type table<string, octo.gh.GraphqlDocument>
local remembered_count = 0

---Parse a document and prove that every operation in it is a query.
---@param source string
---@return octo.gh.GraphqlDocument? document nil unless every operation is a query
---@return string? reason
function M.parse_query(source)
  if remembered[source] then
    return remembered[source]
  end
  local ok, document = pcall(parse, source)
  if not ok then
    return nil, "unparseable GraphQL document: " .. tostring(document)
  end
  for _, operation in ipairs(document.operations) do
    if operation.type ~= "query" then
      return nil, "GraphQL document contains a " .. operation.type
    end
  end
  if remembered_count >= max_remembered then
    remembered, remembered_count = {}, 0
  end
  remembered[source] = document
  remembered_count = remembered_count + 1
  return document
end

return M
