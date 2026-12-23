--- Proves that GitHub is only reached through the gateway in lua/octo/gh.
---
--- Run with `nvim --clean --headless -l scripts/lint_gh_gateway.lua [repository root]`.
---
--- Outside the gateway's launchers the check fails closed. It lists what the plugin may use, and
--- anything else is a violation:
--- * a process launch must write its command inline, and only `git` and `unzip` may run;
--- * Ex commands must be known in full, use a listed command and name no terminal;
--- * globals, Lua modules, their members, `vim.*` functions and options must be listed here;
--- * `require` and tables that hold launchers may not be passed around;
--- * modules that know about accounts are private to the gateway, and the mutation executor may only
---   require the transport;
--- * reads must name their repository or declare a scope.
---
--- It reads this repository's code. It cannot see what a listed plugin function does internally,
--- or data that only exists at runtime: a buffer renamed to a computed `term://` name and then
--- reloaded, or a computed git argument that starts with a dash.
local M = {}

local root = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))

--- Files that may start gh or curl themselves.
local launcher_files = {
  ["lua/octo/gh/identity.lua"] = true,
  ["lua/octo/gh/init.lua"] = true,
  ["lua/octo/gh/transport.lua"] = true,
}

--- The only other file that may use plenary's jobs, and only to run git.
local git_file = "lua/octo/git.lua"

--- Gateway modules that anyone may use. Everything else below octo.gh is private.
local public_gateway_modules = {
  ["octo.gh"] = true,
  ["octo.gh.fragments"] = true,
  ["octo.gh.graphql"] = true,
  ["octo.gh.headers"] = true,
  ["octo.gh.mutations"] = true,
  ["octo.gh.parser"] = true,
  ["octo.gh.queries"] = true,
}

--- Private gateway modules and the only files that may name them.
---@type table<string, table<string, true>>
local internal_modules = {
  ["octo.gh.classify"] = { ["lua/octo/gh/init.lua"] = true, ["lua/octo/gh/read_executor.lua"] = true },
  ["octo.gh.graphql_document"] = { ["lua/octo/gh/classify.lua"] = true },
  ["octo.gh.identity"] = { ["lua/octo/gh/init.lua"] = true, ["lua/octo/gh/read_executor.lua"] = true },
  ["octo.gh.mutation_executor"] = { ["lua/octo/gh/init.lua"] = true },
  ["octo.gh.read_executor"] = { ["lua/octo/gh/init.lua"] = true },
  ["octo.gh.request_scope"] = { ["lua/octo/gh/read_executor.lua"] = true },
  ["octo.gh.transport"] = {
    ["lua/octo/gh/identity.lua"] = true,
    ["lua/octo/gh/init.lua"] = true,
    ["lua/octo/gh/mutation_executor.lua"] = true,
    ["lua/octo/gh/read_executor.lua"] = true,
  },
}

--- Files whose complete set of dependencies is fixed.
---@type table<string, table<string, true>>
local allowed_requires = {
  ["lua/octo/gh/mutation_executor.lua"] = { ["octo.gh.transport"] = true },
  ["lua/octo/gh/transport.lua"] = { ["octo.config"] = true, ["octo.utils"] = true, ["plenary.job"] = true },
}

--- Files that declare a read as the preflight of a mutation, which skips account selection.
local preflight_files = { ["lua/octo/attachments.lua"] = true }

---@param names string
---@return table<string, true>
local function set(names)
  local result = {}
  for name in names:gmatch "%S+" do
    result[name] = true
  end
  return result
end

local allowed_programs = set "git unzip"

local allowed_git_subcommands = set "branch cat-file config log push remote rev-parse show"
--- Others, such as `--receive-pack` or `--ext-diff`, can name a program.
local allowed_git_options = set [[
  --abbrev-ref --get --get-regexp --is-inside-work-tree --pretty=%B --show-current --show-toplevel
  --symbolic-full-name -1 -t -v
]]

--- Global variables that may be used. Other plugins define globals too, such as `FzfLua`.
local reviewed_globals = set [[
  OctoLastCmdOpts Snacks _ _G __is_log assert coroutine debug error getmetatable io ipairs math next octo_buffers
  octo_omnifunc octo_pv2_fragment octo_repo_issues os package pairs pcall print require select self setmetatable
  string table tonumber tostring type unpack vim xpcall
]]

--- Members that can neither launch a process nor evaluate code or keys. Those that can are in
--- `launchers`, where their arguments are checked. A module of another plugin is only usable if it
--- is listed here. `require "snacks"` and the global `Snacks` are the same table.
---@type table<string, table<string, true>>
local reviewed_members = {
  Snacks = set "image picker",
  ["Snacks.image"] = set "config placement supports supports_file supports_terminal terminal",
  ["Snacks.notify"] = {},
  ["Snacks.picker"] = set "util",
  ["Snacks.picker.util"] = set "align",
  ["Snacks.picker.util.async"] = {},
  ["require:blink.cmp"] = set "is_menu_visible",
  ["require:fzf-lua"] = set "utils",
  ["require:fzf-lua.previewer.builtin"] = set "buffer_or_file",
  ["require:fzf-lua.utils"] = set "ansi_escseq ansi_from_hl strip_ansi_coloring",
  ["require:img-clip.clipboard"] = set "save_image_async",
  ["require:nvim-web-devicons"] = set "get_icon",
  ["require:plenary.log"] = set "new",
  ["require:telescope"] = set "register_extension",
  ["require:telescope.actions"] = set "_close close select_default",
  ["require:telescope.actions.set"] = set "select",
  ["require:telescope.actions.state"] = set "get_current_picker get_selected_entry",
  ["require:telescope.config"] = set "values",
  ["require:telescope.config.values"] = set "generic_sorter",
  ["require:telescope.finders"] = set "new_dynamic new_table",
  ["require:telescope.pickers"] = set "new",
  ["require:telescope.pickers.entry_display"] = set "create",
  ["require:telescope.previewers"] = set "new_buffer_previewer",
  ["require:telescope.sorters"] = set "get_fuzzy_file",
  ["require:telescope.state"] = set "get_global_key",
  ["require:telescope.themes"] = set "get_dropdown",
  ["require:telescope.utils"] = set "make_default_callable",
  ["require:octo.git"] = {},
  ["require:plenary.job"] = {},
  debug = {},
  io = set "open",
  os = set "clock date difftime getenv remove time",
  package = set "config",
  ["require:plenary"] = {},
  vim = set [[
    NIL api b base64 bo cmd deep_equal deepcopy defer_fn diagnostic diff empty_dict env filetype fn fs g go health hl
    in_fast_event inspect is_callable isarray islist iter json keymap list_contains list_extend list_slice log loop
    lpeg mpack notify notify_once o on_key opt opt_global opt_local pesc print re regex schedule schedule_wrap
    split startswith endswith stricmp t tbl_contains tbl_count tbl_deep_extend tbl_extend tbl_filter tbl_flatten
    tbl_get tbl_isempty tbl_islist tbl_keys tbl_map tbl_values text treesitter trim type_idx types ui uri_decode
    uri_encode uri_from_bufnr uri_from_fname uri_to_bufnr uri_to_fname uv v val_idx validate version w wait wo
  ]],
  ["vim.fn"] = set [[
    abs bufexists bufload bufname bufnr byteidx char2nr col complete confirm cursor delete empty escape
    executable exists filereadable fnameescape fnamemodify foldclosed foldclosedend foldlevel getbufinfo
    getbufline getchar getcharstr getcmdline getcursorcharpos getcwd getline getpos getreg getwininfo glob2regpat has
    hlID hlexists indent input inputlist inputrestore inputsave isdirectory join keys len line localtime match
    matchstr max min mkdir mode nr2char readfile reltime reltimestr screencol screenrow setpos setreg sha256
    sign_define sign_place sign_unplace split stdpath strcharpart strchars strdisplaywidth strftime strlen synID synIDattr
    synIDtrans tempname tolower toupper trim values visualmode win_findbuf win_getid win_gettype win_id2win
    winheight winrestview winsaveview winwidth writefile
  ]],
  ["vim.uv"] = set [[
    close cwd fs_chmod fs_close fs_fstat fs_fsync fs_lstat fs_mkdir fs_open fs_read fs_rename fs_scandir
    fs_scandir_next fs_stat fs_unlink fs_utime fs_write hrtime is_active is_closing new_timer now os_getenv os_getpid
    os_homedir os_uname timer_again timer_start timer_stop
  ]],
}

--- Vim API functions follow naming conventions, so harmless ones are reviewed by pattern.
local reviewed_api_patterns = {
  "^nvim_buf_",
  "^nvim_clear_",
  "^nvim_create_augroup$",
  "^nvim_create_buf$",
  "^nvim_create_namespace$",
  "^nvim_del_",
  "^nvim_echo$",
  "^nvim_get_",
  "^nvim_list_",
  "^nvim_open_win$",
  "^nvim_replace_termcodes$",
  "^nvim_set_current_",
  "^nvim_set_hl",
  "^nvim_strwidth$",
  "^nvim_tabpage_",
  "^nvim_win_",
  "^nvim__redraw$",
}

--- Options that may be set. Others, such as `shell` or `keywordprg`, name a program or an
--- expression that Vim will run.
local reviewed_options = set [[
  bufhidden buflisted buftype conceallevel cursorbind cursorline diff filetype foldcolumn foldmethod modifiable
  modified number omnifunc readonly relativenumber scrollbind signcolumn swapfile syntax undolevels wrap
]]

--- Ex commands that run nothing, whatever their argument, once `+command`, backticks and terminal
--- names are ruled out.
local reviewed_ex_commands = set [[
  buffer close diffoff diffthis doau doautocmd e edit filetype fold foldopen hi highlight resize sbuffer sb sign sp
  split startinsert stopinsert syntax tabclose vsp vsplit wincmd
]]
local ex_modifiers = set "aboveleft belowright silent tab vert vertical"

--- Options fzf-lua pickers and fzf may be given. Others, such as `preview`, `keymap` and `--bind`,
--- hold shell commands.
local fzf_picker_options = set [[
  actions exec_empty_query func_async_callback fzf_opts previewer prompt query_delay silent winopts
]]
local fzf_flags = set "--delimiter --header --info --multi --no-multi --with-nth"

--- Fields that hold a command in fzf-lua options or plenary jobs.
local command_fields = set "cmd command keymap preview"

--- Options `Snacks.picker.pick` may be given. Notably absent are `source` and `cmd`.
local snacks_pick_options = set [[
  actions confirm finder format items layout limit live preview show_empty title win
]]

local gh_commands = set [[
  alias api auth browse cache co codespace config extension gist issue label org pr project release repo ruleset
  run search secret ssh-key status variable workflow
]]

--- Reviewed exceptions: launches whose command is dynamic but cannot be gh or curl.
--- `source` is the exact text of the flagged expression; an entry that matches nothing is an error.
---@type { file: string, source: string, reason: string }[]
M.allowlist = {
  {
    file = "lua/octo/health.lua",
    source = "pcall(require, mod)",
    reason = "checks whether one of three literal picker plugins is installed",
  },
  {
    file = "lua/octo/model/octo-buffer.lua",
    source = "vim.opt_local.statuscolumn",
    reason = "calls this plugin's own Lua function",
  },
  {
    file = "lua/octo/model/octo-buffer.lua",
    source = "vim.opt_local.foldtext",
    reason = "calls this plugin's own Lua function",
  },
  {
    file = "lua/octo/navigation.lua",
    source = 'os.execute("open " .. quoted_url)',
    reason = "opens a quoted URL in the browser",
  },
  {
    file = "lua/octo/navigation.lua",
    source = 'os.execute("xdg-open " .. quoted_url)',
    reason = "opens a quoted URL in the browser",
  },
  {
    file = "lua/octo/navigation.lua",
    source = 'os.execute("start " .. url)',
    reason = "opens a URL in the browser on Windows",
  },
  {
    file = "lua/octo/reviews/file-entry.lua",
    source = 'vim.api.nvim_set_option_value(k, v, { win = id, scope = "local" })',
    reason = "sets the window options listed in FileEntry.winopts",
  },
  {
    file = "lua/octo/reviews/file-panel.lua",
    source = 'vim.api.nvim_set_option_value(k, v, { win = self.winid, scope = "local" })',
    reason = "sets the window options listed in FilePanel.winopts",
  },
  {
    file = "lua/octo/reviews/file-panel.lua",
    source = "vim.api.nvim_set_option_value(k, v, { buf = bn })",
    reason = "sets the buffer options listed in FilePanel.bufopts",
  },
  {
    file = "lua/octo/reviews/file-entry.lua",
    source = "vim.fn.bufadd(opts.path)",
    reason = "path of a file tracked by git, which cannot contain the `//` of a terminal name",
  },
  {
    file = "lua/octo/reviews/layout.lua",
    source = "vim.wo[id][k]",
    reason = "restores the window options listed in win_reset_opts",
  },
  {
    file = "lua/octo/utils.lua",
    source = "vim.cmd(prefix .. vim.fn.fnameescape(name))",
    reason = "utils.open_name only edits or splits, escapes the name and refuses newlines and terminals",
  },
  {
    file = "lua/octo/utils.lua",
    source = "vim.fn.system(merge_config_cmd)",
    reason = "git config lookup for a branch name reported by git",
  },
  {
    file = "lua/octo/utils.lua",
    source = "vim.keymap.set(mode, value.lhs, mappings[action], mapping_opts)",
    reason = "maps keys to the functions in lua/octo/mappings.lua",
  },
  {
    file = "lua/octo/utils.lua",
    source = 'vim.fn.feedkeys(vim.api.nvim_replace_termcodes(cmd, true, true, true), "n")',
    reason = "types `:Octo search` for the user to finish",
  },
}

---@alias LaunchKind "command"|"shell"|"job"|"git"|"ex"|"keys"|"autocmd"|"option"|"opener"|"name"|"fzf"|"snacks"|"forbidden"

--- `argument` is the position of the value that gets run, 1 unless given.
---@type table<string, { kind: LaunchKind, argument?: integer }>
local launchers = {
  ["vim.system"] = { kind = "command" },
  ["vim.fn.system"] = { kind = "command" },
  ["vim.fn.systemlist"] = { kind = "command" },
  ["vim.fn.jobstart"] = { kind = "command" },
  ["vim.fn.termopen"] = { kind = "command" },
  ["io.popen"] = { kind = "shell" },
  ["os.execute"] = { kind = "shell" },
  ["require:octo.git.run"] = { kind = "git" },
  ["require:octo.git.start"] = { kind = "git" },
  ["vim.cmd"] = { kind = "ex" },
  ["vim.api.nvim_command"] = { kind = "ex" },
  ["vim.api.nvim_exec"] = { kind = "ex" },
  ["vim.api.nvim_exec2"] = { kind = "ex" },
  ["vim.fn.execute"] = { kind = "ex" },
  ["vim.fn.feedkeys"] = { kind = "keys" },
  ["vim.api.nvim_feedkeys"] = { kind = "keys" },
  ["vim.api.nvim_input"] = { kind = "keys" },
  ["vim.keymap.set"] = { kind = "keys", argument = 3 },
  ["vim.api.nvim_set_keymap"] = { kind = "keys", argument = 3 },
  ["vim.api.nvim_buf_set_keymap"] = { kind = "keys", argument = 4 },
  ["vim.api.nvim_create_user_command"] = { kind = "ex", argument = 2 },
  ["vim.api.nvim_buf_create_user_command"] = { kind = "ex", argument = 3 },
  ["vim.api.nvim_create_autocmd"] = { kind = "autocmd", argument = 2 },
  ["vim.api.nvim_set_option_value"] = { kind = "option" },
  ["vim.api.nvim_buf_set_option"] = { kind = "option", argument = 2 },
  ["vim.api.nvim_win_set_option"] = { kind = "option", argument = 2 },
  ["vim.fn.bufadd"] = { kind = "name" },
  ["vim.fn.expand"] = { kind = "name" },
  ["require:plenary.job:new"] = { kind = "job" },
  ["require:fzf-lua.fzf_exec"] = { kind = "fzf" },
  ["require:fzf-lua.fzf_live"] = { kind = "fzf" },
  ["Snacks.picker.pick"] = { kind = "snacks" },
  ["vim.ui.open"] = { kind = "opener" },
  dofile = { kind = "forbidden" },
  getfenv = { kind = "forbidden" },
  load = { kind = "forbidden" },
  loadfile = { kind = "forbidden" },
  loadstring = { kind = "forbidden" },
  setfenv = { kind = "forbidden" },
}

--- Launchers recognized by name wherever they come from, e.g. picker libraries.
---@type table<string, LaunchKind>
local launcher_names = {
  fzf_exec = "fzf",
  fzf_live = "fzf",
  get_os_command_output = "forbidden",
  job_maker = "forbidden",
  jobstart = "forbidden",
  new_async_job = "forbidden",
  new_job = "forbidden",
  new_oneshot_job = "forbidden",
  new_termopen_previewer = "forbidden",
  popen = "forbidden",
  spawn = "forbidden",
  system = "forbidden",
  systemlist = "forbidden",
  termopen = "forbidden",
}

--- Functions and tables that must not be passed around, because that would hide how they are used.
--- Every table in `reviewed_members` is treated the same way.
local launcher_modules = set "_G debug package.loaded require require:octo.gh vim.api vim.keymap vim.ui"

--- Tables of options, optionally indexed by a buffer or window.
local option_tables = set "vim.bo vim.go vim.o vim.opt vim.opt_global vim.opt_local vim.wo"

local scope_node_types = {
  block = true,
  chunk = true,
  for_statement = true,
  function_declaration = true,
  function_definition = true,
}

---@class LintBinding
---@field values { node: TSNode, index: integer }[]
---@field opaque boolean the value cannot be known, e.g. a parameter
---@field is_function boolean

---@class LintFile
---@field path string
---@field source string
---@field violations { line: integer, message: string, source: string }[]
---@field bindings table<string, LintBinding> by identifier node id

---@param node TSNode
---@param source string
---@return string
local function text(node, source)
  return vim.treesitter.get_node_text(node, source)
end

---@param node TSNode
---@param name string
---@return TSNode?
local function field(node, name)
  return node:field(name)[1]
end

---@param node TSNode
---@return TSNode[]
local function named_children(node)
  local children = {}
  for child in node:iter_children() do
    if child:named() and child:type() ~= "comment" then
      children[#children + 1] = child
    end
  end
  return children
end

local escapes = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v" }

---@param raw string contents of a quoted Lua string
---@return string
local function unescape(raw)
  local parts = {} ---@type string[]
  local position = 1
  while position <= #raw do
    local plain = raw:match("^[^\\]+", position)
    if plain then
      parts[#parts + 1] = plain
      position = position + #plain
    else
      local escape = raw:match("^%d%d?%d?", position + 1)
        or raw:match("^x%x%x", position + 1)
        or raw:match("^u{%x+}", position + 1)
        or raw:match("^z%s*", position + 1)
        or raw:sub(position + 1, position + 1)
      local kind = escape:sub(1, 1)
      if kind:match "%d" then
        parts[#parts + 1] = string.char(tonumber(escape) % 256)
      elseif #escape > 1 and kind == "x" then
        parts[#parts + 1] = string.char(tonumber(escape:sub(2), 16))
      elseif #escape > 1 and kind == "u" then
        parts[#parts + 1] = vim.fn.nr2char(tonumber(escape:sub(3, -2), 16))
      elseif kind ~= "z" then
        parts[#parts + 1] = escapes[escape] or escape
      end
      position = position + 1 + #escape
    end
  end
  return table.concat(parts)
end

---@param node TSNode
---@param source string
---@return string?
local function string_literal(node, source)
  if node:type() ~= "string" then
    return
  end
  local content = field(node, "content")
  if not content then
    return ""
  end
  local value = text(content, source)
  local delimiter = select(3, node:start()) + 1
  return source:sub(delimiter, delimiter) == "[" and value or unescape(value)
end

---Associate every identifier with the local variable it refers to.
---@param file LintFile
---@param tree_root TSNode
local function bind_identifiers(file, tree_root)
  local source = file.source

  local function declare(scope, name_node, binding)
    scope.names[text(name_node, source)] = binding
    file.bindings[name_node:id()] = binding
  end

  local function lookup(scope, name)
    while scope do
      if scope.names[name] then
        return scope.names[name]
      end
      scope = scope.parent
    end
  end

  local visit ---@type fun(node: TSNode, scope: table)

  local function visit_children(node, scope)
    for _, child in ipairs(named_children(node)) do
      visit(child, scope)
    end
  end

  ---@param assignment TSNode
  ---@return TSNode[] names
  ---@return { node: TSNode, index: integer }[] values one per name
  local function assignment_parts(assignment)
    local names, expressions = {}, {}
    for _, child in ipairs(named_children(assignment)) do
      if child:type() == "variable_list" then
        names = child:field "name"
      elseif child:type() == "expression_list" then
        expressions = named_children(child)
      end
    end
    local values = {}
    for index in ipairs(names) do
      local expression = expressions[math.min(index, #expressions)]
      values[index] = expression and { node = expression, index = math.max(1, index - #expressions + 1) } or nil
    end
    return names, values
  end

  visit = function(node, scope)
    local node_type = node:type()
    if node_type == "variable_declaration" then
      local child = named_children(node)[1]
      local names, values
      if child:type() == "assignment_statement" then
        names, values = assignment_parts(child)
        for _, part in ipairs(named_children(child)) do
          if part:type() == "expression_list" then
            visit(part, scope)
          end
        end
      else
        names, values = child:field "name", {}
      end
      for index, name in ipairs(names) do
        declare(scope, name, { values = { values[index] }, opaque = false, is_function = false })
      end
      return
    elseif node_type == "assignment_statement" then
      visit_children(node, scope)
      local names, values = assignment_parts(node)
      for index, name in ipairs(names) do
        if name:type() == "identifier" then
          local binding = lookup(scope, text(name, source))
          if binding and values[index] then
            binding.values[#binding.values + 1] = values[index]
          end
        end
      end
      return
    elseif node_type == "function_declaration" then
      local name = field(node, "name")
      if name and name:type() == "identifier" then
        local binding = lookup(scope, text(name, source))
        if text(node, source):match "^local" then
          declare(scope, name, { values = {}, opaque = false, is_function = true })
        elseif binding then
          file.bindings[name:id()] = binding
          binding.is_function = true
        end
      end
    elseif node_type == "identifier" then
      file.bindings[node:id()] = lookup(scope, text(node, source))
      return
    end

    if scope_node_types[node_type] then
      scope = { names = {}, parent = scope }
    end
    if node_type == "for_statement" then
      for _, child in ipairs(named_children(node)) do
        if child:type() == "for_generic_clause" or child:type() == "for_numeric_clause" then
          visit_children(child, scope)
          for _, clause_child in ipairs(named_children(child)) do
            local names = clause_child:type() == "variable_list" and clause_child:field "name" or {}
            for _, name in ipairs(names) do
              declare(scope, name, { values = {}, opaque = true, is_function = false })
            end
          end
          local counter = child:type() == "for_numeric_clause" and field(child, "name")
          if counter then
            declare(scope, counter, { values = {}, opaque = true, is_function = false })
          end
        end
      end
    end
    local parameters = field(node, "parameters")
    if parameters then
      for _, parameter in ipairs(named_children(parameters)) do
        if parameter:type() == "identifier" then
          declare(scope, parameter, { values = {}, opaque = true, is_function = false })
        end
      end
    end
    for _, child in ipairs(named_children(node)) do
      if child:type() ~= "for_generic_clause" and child:type() ~= "for_numeric_clause" and child ~= parameters then
        visit(child, scope)
      end
    end
  end

  visit(tree_root, { names = {} })
end

---@param call TSNode
---@return TSNode[]
local function call_arguments(call)
  local arguments = field(call, "arguments")
  return arguments and named_children(arguments) or {}
end

local constant_string ---@type fun(file: LintFile, node: TSNode?): string?

---@param module string
---@return string
local function module_path(module)
  if module == "luv" then
    return "vim.uv"
  elseif module == "snacks" or vim.startswith(module, "snacks.") then
    return "Snacks" .. module:sub(#"snacks" + 1)
  end
  return "require:" .. module
end

---Every global path a value may stand for, e.g. "vim.fn.system" or "require:plenary.job:new".
---@param file LintFile
---@param node TSNode?
---@param index? integer which result of a multi-value expression
---@param seen? table<LintBinding, true>
---@return string[]
local function paths(file, node, index, seen)
  if not node then
    return {}
  end
  seen = seen or {}
  local node_type = node:type()
  local found = {} ---@type string[]

  local function add_members(base, suffix)
    for _, path in ipairs(paths(file, base, 1, seen)) do
      path = path == "_G" and suffix ~= "[?]" and suffix:sub(2) or path .. suffix
      found[#found + 1] = (path:gsub("^vim%.loop", "vim.uv"))
    end
  end

  if node_type == "identifier" then
    local binding = file.bindings[node:id()]
    if not binding then
      return { text(node, file.source) }
    elseif not seen[binding] then
      seen[binding] = true
      for _, value in ipairs(binding.values) do
        vim.list_extend(found, paths(file, value.node, value.index, seen))
      end
      seen[binding] = nil
    end
  elseif node_type == "parenthesized_expression" then
    return paths(file, named_children(node)[1], 1, seen)
  elseif node_type == "dot_index_expression" then
    add_members(field(node, "table"), "." .. text(field(node, "field"), file.source))
  elseif node_type == "method_index_expression" then
    add_members(field(node, "table"), ":" .. text(field(node, "method"), file.source))
  elseif node_type == "bracket_index_expression" then
    local key = constant_string(file, field(node, "field"))
    add_members(field(node, "table"), key and "." .. key or "[?]")
  elseif node_type == "binary_expression" then
    vim.list_extend(found, paths(file, field(node, "left"), 1, seen))
    vim.list_extend(found, paths(file, field(node, "right"), 1, seen))
  elseif node_type == "function_call" then
    local arguments = call_arguments(node)
    local callee = paths(file, field(node, "name"), 1, seen)
    local module = arguments[1]
    if
      vim.tbl_contains(callee, "pcall")
      and index == 2
      and vim.tbl_contains(paths(file, module, 1, seen), "require")
    then
      callee, module = { "require" }, arguments[2]
    elseif index ~= nil and index ~= 1 then
      return {}
    end
    local name = constant_string(file, module)
    if vim.tbl_contains(callee, "require") and name then
      return { module_path(name) }
    end
  end
  return found
end

---@param file LintFile
---@param node TSNode a binary expression
---@return string
local function binary_operator(file, node)
  local left, right = field(node, "left"), field(node, "right")
  return vim.trim(file.source:sub(select(3, left:end_()) + 1, select(3, right:start())))
end

---@class LintValue
---@field kind "string"|"table"|"function"|"unknown"
---@field text? string known text, from the start
---@field complete? boolean whether `text` is the whole string
---@field node? TSNode

---Every value an expression may evaluate to.
---@param file LintFile
---@param node TSNode?
---@param seen? table<LintBinding, true>
---@return LintValue[]
local function values(file, node, seen)
  local unknown = { { kind = "unknown" } }
  if not node then
    return unknown
  end
  seen = seen or {}
  local node_type = node:type()
  if node_type == "string" then
    return { { kind = "string", text = string_literal(node, file.source), complete = true } }
  elseif node_type == "number" then
    -- Which number it is cannot change what gets run.
    return { { kind = "string", text = "0", complete = true } }
  elseif node_type == "table_constructor" then
    return { { kind = "table", node = node } }
  elseif node_type == "function_definition" then
    return { { kind = "function" } }
  elseif node_type == "parenthesized_expression" then
    return values(file, named_children(node)[1], seen)
  elseif node_type == "identifier" then
    local binding = file.bindings[node:id()]
    if not binding or binding.opaque or seen[binding] or (#binding.values == 0 and not binding.is_function) then
      return unknown
    end
    seen[binding] = true
    local found = binding.is_function and { { kind = "function" } } or {}
    for _, value in ipairs(binding.values) do
      vim.list_extend(found, value.index == 1 and values(file, value.node, seen) or unknown)
    end
    seen[binding] = nil
    return found
  elseif node_type == "binary_expression" then
    local left, right = field(node, "left"), field(node, "right")
    local operator = binary_operator(file, node)
    if operator == ".." then
      local found = {}
      for _, first in ipairs(values(file, left, seen)) do
        if first.kind ~= "string" then
          return unknown
        elseif not first.complete then
          found[#found + 1] = first
        else
          for _, second in ipairs(values(file, right, seen)) do
            local known = second.kind == "string"
            found[#found + 1] = {
              kind = "string",
              text = first.text .. (known and second.text or ""),
              complete = known and second.complete or false,
            }
          end
        end
      end
      return found
    elseif operator == "or" or operator == "and" then
      return vim.list_extend(values(file, left, seen), values(file, right, seen))
    elseif operator:match "^[%+%-%*/%%%^]$" then
      return { { kind = "string", text = "0", complete = true } }
    end
  elseif node_type == "function_call" then
    local callee = paths(file, field(node, "name"))
    local arguments = call_arguments(node)
    if vim.tbl_contains(callee, "string.format") then
      local found = {}
      for _, format in ipairs(values(file, arguments[1], seen)) do
        if format.kind ~= "string" then
          return unknown
        end
        -- A number cannot change which command runs, so only other directives end the known text.
        local known = format.text:gsub("%%%d*d", "0"):match "^[^%%]*"
        found[#found + 1] = {
          kind = "string",
          text = known,
          complete = format.complete and not format.text:gsub("%%%d*d", "0"):find "%%",
        }
      end
      return found
    end
  end
  return unknown
end

---The one string an expression evaluates to, nil when that is not certain.
constant_string = function(file, node)
  local found = values(file, node)
  if #found == 1 and found[1].kind == "string" and found[1].complete then
    return found[1].text
  end
end

---@param entry TSNode a field of a table constructor
---@param file LintFile
---@return string? name nil for positional entries and names that are not known
---@return boolean is_known
local function field_name(file, entry)
  local name = field(entry, "name")
  if not name then
    return nil, true
  elseif text(entry, file.source):match "^%[" then
    local known = constant_string(file, name)
    return known, known ~= nil
  end
  return text(name, file.source), true
end

--- Name under which `table_fields` returns an entry whose key is only known at runtime.
local unknown_key = "[?]"

---@param file LintFile
---@param table_node TSNode
---@return TSNode[] positional
---@return table<string, TSNode> named
local function table_fields(file, table_node)
  local positional, named = {}, {}
  for _, entry in ipairs(named_children(table_node)) do
    if entry:type() == "field" then
      local name, is_known = field_name(file, entry)
      if name or not is_known then
        named[name or unknown_key] = field(entry, "value")
      else
        positional[#positional + 1] = field(entry, "value")
      end
    end
  end
  return positional, named
end

---@param file LintFile
---@param node TSNode
---@param message string
local function report(file, node, message)
  file.violations[#file.violations + 1] = {
    line = node:start() + 1,
    message = message,
    source = text(node, file.source),
  }
end

---@param program string
---@return string? problem
local function check_program(program)
  if not allowed_programs[vim.fs.basename(program)] or program:find "%s" then
    return string.format("launches `%s`; only %s may run outside the gateway", program, "git and unzip")
  end
end

---@param program string
---@param arguments string[] text of the known arguments, "" for the others
---@return string? problem
local function check_git_arguments(program, arguments)
  if vim.fs.basename(program) ~= "git" then
    return
  end
  -- Options before the subcommand, such as `-c alias.x=!command`, and subcommands such as `bisect`
  -- can make git run anything.
  if not allowed_git_subcommands[arguments[1]] then
    return "launches git without one of the reviewed subcommands first"
  end
  for _, argument in ipairs(arguments) do
    if vim.startswith(argument, "-") and not allowed_git_options[argument] then
      return "gives git the option `" .. argument .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua"
    end
  end
end

---@param file LintFile
---@param nodes TSNode[]
---@return string[]
local function known_arguments(file, nodes)
  local arguments = {} ---@type string[]
  for index, node in ipairs(nodes) do
    arguments[index] = ""
    for _, value in ipairs(values(file, node)) do
      -- An option hidden in one of several possible values must not be overlooked.
      if value.kind == "string" and not vim.startswith(arguments[index], "-") then
        arguments[index] = value.text
      end
    end
  end
  return arguments
end

---@param command LintValue
---@return string? problem
local function check_shell(command)
  if command.kind ~= "string" or not command.complete then
    return "launches a shell command that cannot be resolved statically"
  end
  if command.text:find "[`]" or command.text:find "[%$<>]%(" then
    return "launches a shell command with a command substitution"
  end
  for segment in (command.text .. "\n"):gmatch "([^|;&\n]*)[|;&\n]" do
    local program, rest = segment:match "^%s*(%S+)%s*(.*)$"
    local problem = program
      and (check_program(program) or check_git_arguments(program, vim.split(rest:gsub("[\"']", ""), "%s+")))
    if problem then
      return problem
    end
  end
end

---The elements of a table written directly at the place that uses it. A table held in a variable
---is refused: it can change between its creation and its use in ways that cannot be followed.
---@param file LintFile
---@param node TSNode?
---@return TSNode[]? positional
---@return table<string, TSNode>? named
local function inline_table(file, node)
  if node and node:type() == "table_constructor" then
    return table_fields(file, node)
  end
end

---@param file LintFile
---@param node TSNode?
---@return string? problem
local function check_command(file, node)
  local positional, named = inline_table(file, node)
  if not positional then
    for _, value in ipairs(values(file, node)) do
      if value.kind == "table" then
        return "launches a command list that is not written inline"
      end
      local problem = check_shell(value)
      if problem then
        return problem
      end
    end
    return
  elseif
    next(named --[[@as table]])
  then
    return "launches a command list with named entries"
  end
  for _, value in ipairs(values(file, positional[1])) do
    if value.kind ~= "string" or not value.complete then
      return "launches a program that cannot be resolved statically"
    end
    local problem = check_program(value.text)
      or check_git_arguments(value.text, known_arguments(file, vim.list_slice(positional, 2)))
    if problem then
      return problem
    end
  end
end

---@param keys string
---@return string? problem
local function check_keys(keys)
  -- `:` and `!` start commands, `=` evaluates, `@` runs a register, `K` runs 'keywordprg' and `Q`
  -- enters Ex mode.
  if keys:find "[:!@=KQ|%c]" or keys:lower():find "<cmd>" or keys:lower():find "<plug>" then
    return "types keys that can run a command"
  end
end

---@param options string arguments of :set or :setlocal
---@return string? problem
local function check_set(options)
  for option in options:gmatch "%S+" do
    local name = option:match "^%l+"
    if not name or not (reviewed_options[name] or reviewed_options[name:gsub("^no", "")]) then
      return "sets the option `" .. option .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua"
    end
  end
end

---@param command string complete text of one or more Ex commands
---@return string? problem
local function check_ex_text(command)
  -- A backslash keeps `|` part of a pattern.
  for segment in (command:gsub("\\|", "") .. "\n"):gmatch "([^|\n]*)[|\n]" do
    local rest = segment:gsub("^[%s:%d,%%%.%$]+", "")
    local name, bang ---@type string?, string?
    repeat
      name, bang, rest = rest:match "^(%a+)(!?)%s*(.*)$"
    until not ex_modifiers[name]
    if segment:find("`", 1, true) or segment:lower():find("term:", 1, true) then
      return "opens a terminal or a backtick command"
    elseif name == "set" or name == "setlocal" then
      local problem = check_set(rest)
      if problem then
        return problem
      end
    elseif name == "normal" then
      local problem = check_keys(rest)
      if problem then
        return problem
      end
    elseif name == "exe" or name == "exec" or name == "execute" then
      local quoted = rest:match '^"([^"]*)"$'
      local problem = quoted and check_ex_text(quoted) or not quoted and "evaluates an expression"
      if problem then
        return problem
      end
    elseif name and not reviewed_ex_commands[name] then
      return "runs the Ex command `" .. name .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua"
    elseif name == "syntax" and rest:match "^include" then
      return "sources a script through an Ex command"
    elseif name and rest:find "%f[^%s%z]%+[^%d]" then
      return "passes `+command` to an Ex command"
    elseif not name and segment:find "[^%s:%d,%%%.%$]" and not segment:match '^%s*"' then
      return "runs an Ex command that is not understood"
    end
  end
end

---@param command LintValue
---@return string? problem
local function check_ex_command(command)
  if command.kind == "function" then
    return
  elseif command.kind ~= "string" or not command.complete then
    return "runs an Ex command that cannot be resolved statically"
  end
  return check_ex_text(command.text)
end

---@param file LintFile
---@param name string method of vim.cmd
---@param arguments TSNode[]
---@return string? problem
local function check_ex_method(file, name, arguments)
  local words = { name } ---@type string[]
  for _, argument in ipairs(arguments) do
    local word = constant_string(file, argument)
    if not word then
      return "runs an Ex command that cannot be resolved statically"
    end
    words[#words + 1] = word
  end
  return check_ex_text(table.concat(words, " "))
end

---@param file LintFile
---@param node TSNode?
---@return string? problem
local function check_job(file, node)
  local positional, named = inline_table(file, node)
  if file.path ~= git_file then
    return "launches a job outside " .. git_file
  elseif not positional or #positional > 0 or constant_string(file, named.command) ~= "git" then
    return "launches a job that is not written inline as a git command"
  end
  for name in pairs(named) do
    if not vim.tbl_contains({ "args", "command", "cwd", "enable_recording", "on_exit" }, name) then
      return "launches a job with the option `" .. name .. "`"
    end
  end
end

---@param file LintFile
---@param node TSNode?
---@param seen? table<LintBinding, true>
---@return string? problem
local function check_fzf_options(file, node, seen)
  if not node then
    return
  end
  seen = seen or {}
  if node:type() == "table_constructor" then
    for _, entry in ipairs(named_children(node)) do
      local name, is_known = field_name(file, entry)
      if not is_known or not (fzf_picker_options[name] or fzf_flags[name]) then
        return "gives a picker an option that may hold a command"
      elseif name == "fzf_opts" then
        local problem = check_fzf_options(file, field(entry, "value"), seen)
        if problem then
          return problem
        end
      elseif name == "previewer" then
        for _, value in ipairs(values(file, field(entry, "value"))) do
          if value.kind == "string" or value.kind == "table" then
            return "gives a picker a previewer that may hold a command"
          end
        end
      end
    end
    return
  elseif node:type() == "identifier" then
    local binding = file.bindings[node:id()]
    if binding and not binding.opaque and #binding.values > 0 and not seen[binding] then
      seen[binding] = true
      for _, value in ipairs(binding.values) do
        local problem = check_fzf_options(file, value.node, seen)
        if problem then
          return problem
        end
      end
      return
    end
  elseif node:type() == "function_call" then
    local callee = paths(file, field(node, "name"))
    if vim.tbl_contains(callee, "vim.tbl_deep_extend") or vim.tbl_contains(callee, "vim.tbl_extend") then
      for index, argument in ipairs(call_arguments(node)) do
        local problem = index > 1 and check_fzf_options(file, argument, seen) or nil
        if problem then
          return problem
        end
      end
      return
    end
  else
    for _, path in ipairs(paths(file, node)) do
      -- Shared options from this plugin's own modules are checked where they are written.
      if vim.startswith(path, "require:octo.") then
        return
      end
    end
  end
  return "gives a picker options that cannot be resolved statically"
end

---@param file LintFile
---@param node TSNode?
---@return string? problem
local function check_snacks_pick(file, node)
  if not node or node:type() ~= "table_constructor" then
    return "opens a Snacks picker whose options are not written inline"
  end
  for _, entry in ipairs(named_children(node)) do
    local name = field_name(file, entry)
    if not name or not snacks_pick_options[name] then
      return "gives a Snacks picker an option that may name a source or a command"
    elseif name == "finder" or name == "preview" then
      for _, value in ipairs(values(file, field(entry, "value"))) do
        if value.kind ~= "function" then
          return "gives a Snacks picker a " .. name .. " that is not a function"
        end
      end
    end
  end
end

---@param file LintFile
---@param kind LaunchKind
---@param arguments TSNode[]
---@param position integer
---@return string? problem
local function check_launch(file, kind, arguments, position)
  local argument = arguments[position]
  if kind == "forbidden" then
    return "uses a launcher or evaluator that is not allowed outside the gateway"
  elseif kind == "command" then
    return check_command(file, argument)
  elseif kind == "job" then
    return check_job(file, argument)
  elseif kind == "snacks" then
    return check_snacks_pick(file, argument)
  elseif kind == "git" then
    local positional = inline_table(file, argument)
    return check_git_arguments("git", known_arguments(file, positional or {}))
  elseif kind == "opener" then
    return #arguments > 1 and "chooses the program that opens a page" or nil
  elseif kind == "autocmd" then
    local _, options = inline_table(file, argument)
    if not options then
      return "defines an autocommand whose options are not written inline"
    elseif options[unknown_key] then
      return "defines an autocommand with an option that cannot be resolved statically"
    elseif not options.command then
      return constant_string(file, options.callback) and "defines an autocommand that calls a function by name" or nil
    end
    argument = options.command
  end
  if kind == "keys" and position >= 2 and arguments[position + 1] then
    local _, options = inline_table(file, arguments[position + 1])
    if not options or options.expr or options[unknown_key] then
      return "maps keys to the result of an expression, or may do so"
    end
  end
  for _, value in ipairs(values(file, argument)) do
    local problem ---@type string?
    local is_known = value.kind == "string" and value.complete
    if kind == "shell" then
      problem = check_shell(value)
    elseif kind == "ex" or kind == "autocmd" then
      problem = check_ex_command(value)
    elseif kind == "keys" then
      if is_known then
        problem = check_keys(value.text)
      elseif value.kind ~= "function" then
        problem = "types keys that cannot be resolved statically"
      end
    elseif kind == "name" then
      if not is_known or value.text:find("`", 1, true) or value.text:lower():find("term:", 1, true) then
        problem = "uses a name that may be a terminal or a backtick command"
      end
    elseif kind == "option" then
      if not is_known or not reviewed_options[value.text] then
        problem = "sets an option that has not been reviewed in scripts/lint_gh_gateway.lua"
      end
    elseif kind == "fzf" and value.kind ~= "function" and value.kind ~= "table" then
      problem = "passes a picker a command, or something that may be one"
    end
    if problem then
      return problem
    end
  end
  if kind == "fzf" then
    return check_fzf_options(file, arguments[position + 1])
  end
end

--- Longest prefix first, so that `vim.fn.x` is looked up in `vim.fn` and not in `vim`.
local reviewed_tables = vim.tbl_keys(reviewed_members) ---@type string[]
reviewed_tables[#reviewed_tables + 1] = "vim.api"
table.sort(reviewed_tables, function(left, right)
  return #left > #right
end)

---@param path string
---@return string? option name, "" when a write replaces or indexes the table in an unknown way
local function option_name(path)
  local owner, rest = path:match "^(vim%.%a+[%a_]*)(.+)$"
  if option_tables[owner] then
    -- `vim.bo[bufnr].x` and `vim.bo[0].x` name a buffer first.
    rest = rest:gsub("^%[%?%]%f[.]", ""):gsub("^%.%d+%f[.]", "")
    return rest:match "^%.(%l+)$" or ""
  end
end

---@param path string
---@return string? problem
local function check_member(path)
  local method = path:match "^vim%.cmd%.([^.:%[]+)$"
  if path == "vim.cmd[?]" then
    return "runs an Ex command that cannot be resolved statically"
  elseif method then
    return -- its arguments decide, see check_ex_method
  end
  if path:match "^[%a_][%w_]*$" and not reviewed_globals[path] then
    return "uses the global `" .. path .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua"
  elseif path == "_G[?]" then
    return "looks up a global by a name that cannot be resolved statically"
  elseif launchers[path] and launchers[path].kind == "forbidden" then
    return "uses `" .. path .. "`, which can launch a program"
  end
  for _, owner in ipairs(reviewed_tables) do
    local member = vim.startswith(path, owner) and path:sub(#owner + 1) or ""
    if member == "[?]" and not option_tables[owner] then
      return "looks up a member of `" .. owner .. "` that cannot be resolved statically"
    end
    local name = member:match "^[.:]([^.:%[]+)$"
    if name then
      local reviewed = launchers[path] ~= nil
        or launcher_modules[path]
        or reviewed_members[path]
        or (reviewed_members[owner] or {})[name]
      for _, pattern in ipairs(owner == "vim.api" and reviewed_api_patterns or {}) do
        reviewed = reviewed or name:match(pattern) ~= nil
      end
      -- `package.loaded` holds the private gateway modules.
      if not reviewed or path == "package.loaded" then
        return "uses `" .. path .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua"
      end
      return
    end
  end
end

---@param file LintFile
---@param call TSNode
local function check_call(file, call)
  local callee = field(call, "name")
  local arguments = call_arguments(call)
  local callee_paths = paths(file, callee)
  if vim.tbl_contains(callee_paths, "pcall") or vim.tbl_contains(callee_paths, "xpcall") then
    local skipped = vim.tbl_contains(callee_paths, "xpcall") and 2 or 1
    callee = arguments[1]
    callee_paths = paths(file, callee)
    arguments = vim.list_slice(arguments, skipped + 1)
  end
  for _, path in ipairs(callee_paths) do
    local method = path:match "^vim%.cmd%.([^.:%[]+)$"
    local problem = method and check_ex_method(file, method, arguments)
      or not launchers[path] and reviewed_members[path] and "calls `" .. path .. "` itself"
      or path == "require:octo.gh.api" and "calls gh.api without a method, which runs as a mutation; use gh.api.get"
      or nil
    if problem then
      report(file, call, problem)
      return
    end
    local launcher = launchers[path]
    if launcher then
      problem = check_launch(file, launcher.kind, arguments, launcher.argument or 1)
      if problem then
        report(file, call, problem)
      end
      return
    end
  end
  local member = callee and (field(callee, "field") or field(callee, "method"))
  local kind = member and launcher_names[string_literal(member, file.source) or text(member, file.source)]
  if kind then
    local problem = check_launch(file, kind, arguments, 1)
    if problem then
      report(file, call, problem)
    end
  end
end

---@param file LintFile
---@param module string
---@return string? problem
local function check_module(file, module)
  -- Lua turns dots into slashes and ignores repeated ones, so several spellings name one file.
  -- Some file systems also ignore case.
  module = module:gsub("[./]+", "."):lower()
  local dependencies = allowed_requires[file.path]
  if vim.startswith(module, "octo.gh") and not public_gateway_modules[module] then
    if not (internal_modules[module] or {})[file.path] then
      return "reaches into the gateway: `" .. module .. "` is private"
    end
  elseif not launcher_files[file.path] and not module:match "^octo%f[.%z]" then
    if module == "plenary.job" and file.path == git_file then
      return
    elseif module == "plenary.job" or not reviewed_members[module_path(module)] then
      return "requires `" .. module .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua"
    end
  end
  if dependencies and not dependencies[module] then
    return "requires `" .. module .. "`, which would let this module reach beyond its role"
  end
end

---@param file LintFile
---@param call TSNode
local function check_require(file, call)
  local callee_paths = paths(file, field(call, "name"))
  local arguments = call_arguments(call)
  if vim.tbl_contains(callee_paths, "pcall") or vim.tbl_contains(callee_paths, "xpcall") then
    arguments = vim.list_slice(arguments, vim.tbl_contains(callee_paths, "xpcall") and 3 or 2)
    callee_paths = paths(file, call_arguments(call)[1])
  end
  if not vim.tbl_contains(callee_paths, "require") then
    return
  end
  for _, value in ipairs(values(file, arguments[1])) do
    local problem ---@type string?
    if value.kind == "string" and value.complete then
      problem = check_module(file, value.text)
    elseif
      value.kind ~= "string"
      or not value.text:match "^octo%.[%w_-]+%."
      or value.text:lower():match "^octo%.+gh"
    then
      problem = "requires a module that cannot be resolved statically"
    end
    if problem then
      report(file, call, problem)
      return
    end
  end
end

---@param file LintFile
---@param node TSNode an index expression
local function check_member_access(file, node)
  for _, path in ipairs(paths(file, node)) do
    local problem = check_member(path)
    if problem then
      report(file, node, problem)
      return
    end
  end
  local parent = node:parent()
  local is_write = parent ~= nil and parent:type() == "variable_list"
  for _, path in ipairs(paths(file, node)) do
    local option = option_name(path)
    if option and (is_write or path:match "^vim%.opt") and not reviewed_options[option] then
      report(file, node, "sets an option that has not been reviewed in scripts/lint_gh_gateway.lua")
      return
    end
  end
  local member = field(node, "field")
  local name = member and (constant_string(file, member) or text(member, file.source))
  if is_write and (command_fields[name] or ((name or ""):match "^%-%-" and not fzf_flags[name])) then
    report(file, node, "writes a field that may hold a command")
  elseif
    is_write
    and vim.iter(paths(file, node)):any(function(path)
      -- Variables such as `g:clipboard` name programs that Vim runs.
      return path:match "^vim%.env[.%[]" ~= nil or path:match "^vim%.g[.%[]" ~= nil
    end)
  then
    report(file, node, "sets a variable that launched programs or Vim's providers read")
  end
end

---@param file LintFile
---@param node TSNode an identifier
local function check_global(file, node)
  local parent = node:parent() --[[@as TSNode]]
  local parent_type = parent:type()
  if parent_type == "goto_statement" or parent_type == "label_statement" then
    return
  end
  local is_member_name = (parent_type == "dot_index_expression" and field(parent, "field") == node)
    or (parent_type == "method_index_expression" and field(parent, "method") == node)
    or (parent_type == "field" and field(parent, "name") == node and not text(parent, file.source):match "^%[")
  local name = text(node, file.source)
  if not is_member_name and not file.bindings[node:id()] and not launchers[name] and not reviewed_globals[name] then
    report(file, node, "uses the global `" .. name .. "`, which has not been reviewed in scripts/lint_gh_gateway.lua")
  end
end

---Report launchers and the tables holding them when they are used as plain values.
---@param file LintFile
---@param node TSNode
local function check_escape(file, node)
  local parent = node:parent()
  if not parent then
    return
  end
  local parent_type = parent:type()
  if parent_type:match "_index_expression$" and field(parent, "table") == node then
    return
  elseif parent_type:match "_index_expression$" and node:type() == "identifier" then
    return
  elseif parent_type == "function_call" and field(parent, "name") == node then
    return
  elseif parent_type == "unary_expression" then
    return
  elseif parent_type == "binary_expression" then
    local operator = binary_operator(file, parent)
    if operator == "==" or operator == "~=" or (operator == "and" and field(parent, "left") == node) then
      return -- tested, not passed on
    end
  elseif parent_type == "variable_list" or parent_type == "parameters" or parent_type == "field" then
    if parent_type ~= "field" or field(parent, "value") ~= node then
      return
    end
  elseif parent_type == "arguments" then
    local call = parent:parent()
    local callee = call and paths(file, field(call, "name")) or {}
    local is_first = named_children(parent)[1] == node
    if is_first and (vim.tbl_contains(callee, "pcall") or vim.tbl_contains(callee, "xpcall")) then
      return
    end
  end
  -- `local alias = vim.fn` stays tracked, also through `vim.uv or vim.loop`.
  local owner = parent
  while owner and (owner:type() == "binary_expression" or owner:type() == "expression_list") do
    owner = owner:parent()
  end
  if owner and owner:type() == "if_statement" then
    return
  elseif owner and owner:type() == "assignment_statement" then
    local targets = named_children(owner)[1]:field "name"
    local stays_local = vim.iter(targets):all(function(target)
      return file.bindings[target:id()] ~= nil
    end)
    if stays_local then
      return
    end
  end
  for _, path in ipairs(paths(file, node)) do
    local is_option_table = option_tables[path] or option_tables[path:gsub("%[%?%]$", ""):gsub("%.%d+$", "")]
    if
      launcher_modules[path]
      or launchers[path]
      or reviewed_members[path]
      or is_option_table
      or path:match "^vim%.cmd%."
    then
      report(file, node, "passes `" .. path .. "` around, so its use cannot be checked")
      return
    end
  end
end

---Check text wherever it appears, because it may be run later or by someone else.
---@param file LintFile
---@param node TSNode a string, or an expression that builds one
---@param value string
local function check_text(file, node, value)
  local normalized = value:gsub("[./]+", ".")
  for module, allowed_files in pairs(internal_modules) do
    if normalized:find(module, 1, true) and not allowed_files[file.path] then
      report(file, node, "reaches into the gateway: `" .. module .. "` is private")
      return
    end
  end
  if
    value == "mutation-preflight"
    and not preflight_files[file.path]
    and file.path ~= "lua/octo/gh/request_scope.lua"
  then
    report(file, node, "skips account selection for something that is not a reviewed mutation preflight")
    return
  end
  if vim.startswith(file.path, "lua/octo/gh/") then
    return
  end
  if value:lower():find("term://", 1, true) then
    report(file, node, "names a terminal, which runs a program when it is opened")
    return
  end
  if value:find "%f[%w]system%s*%(" or value:find "%f[%w]systemlist%s*%(" or value:find "%f[%w]jobstart%s*%(" then
    report(file, node, "holds code that launches a program")
    return
  end
  for segment in value:gmatch "[^|;&!\n]+" do
    local program, rest = segment:match "^%s*([%w_./~-]+)%s+([%l-]*)"
    program = program and vim.fs.basename(program)
    if program == "gh" and (rest == "" or gh_commands[rest]) then
      report(file, node, "builds a gh command line")
      return
    elseif program == "curl" then
      report(file, node, "builds a curl command line")
      return
    end
  end
end

---@param file LintFile
---@param node TSNode a string literal, concatenation or string.format call
local function check_built_text(file, node)
  for _, value in ipairs(values(file, node)) do
    if value.kind == "string" then
      check_text(file, node, value.text)
    end
  end
end

---@param file LintFile
---@param node TSNode
local function check_table(file, node)
  local positional, named = table_fields(file, node)
  for name in pairs(named) do
    if vim.startswith(name, "--") and not fzf_flags[name] then
      report(file, node, "gives fzf an option that may hold a command")
      return
    end
  end
  for _, program in pairs { first = positional[1], command = named.command, cmd = named.cmd } do
    local value = constant_string(file, program)
    if value == "gh" or value == "curl" then
      report(file, node, "builds a " .. value .. " command")
      return
    end
  end
end

--- Scope checks ask the gateway itself, so they cannot drift from what happens at runtime.
local gateway ---@type { classify: fun(args: string[]): octo.gh.Classification, scope_of: fun(classification: octo.gh.Classification): octo.gh.RequestScope?, queries: table<string, string>, templates: table<string, string> }?

local function load_gateway()
  if not gateway then
    vim.opt.runtimepath:prepend(root)
    if not next(require("octo.config").values or {}) then
      require("octo.config").setup {}
    end
    require("octo.gh.fragments").setup()
    require("octo.gh.queries").setup()
    gateway = {
      classify = require("octo.gh.classify").classify,
      scope_of = require("octo.gh.request_scope").of,
      queries = require "octo.gh.queries",
    }
  end
  return gateway
end

---@param query string
---@return string[]
local function query_args(query)
  query = query:gsub("%%s", "")
  return { "api", "graphql", "-f", "query=" .. query, "-f", "owner=x", "-f", "name=x", "-f", "prompt=x" }
end

---Representative gh arguments of a GraphQL call, for each query it may send.
---@param file LintFile
---@param query TSNode?
---@return string[][]
local function graphql_requests(file, query)
  local requests = {} ---@type string[][]
  for _, path in ipairs(paths(file, query)) do
    local name = path:match "^require:octo%.gh%.queries%.([%w_]+)$"
    local source = name and load_gateway().queries[name]
    if type(source) == "string" then
      requests[#requests + 1] = query_args(source)
    end
  end
  for _, value in ipairs(values(file, query)) do
    if value.kind == "string" and value.complete then
      requests[#requests + 1] = query_args(value.text)
    end
  end
  return requests
end

---@param file LintFile
---@param endpoint TSNode?
---@return string[][]? requests nil when the endpoint is not known
local function rest_requests(file, endpoint)
  local requests = {} ---@type string[][]
  for _, value in ipairs(values(file, endpoint)) do
    if value.kind ~= "string" then
      return
    end
    local known = value.text:gsub("{[%w_]+}", "x")
    if not value.complete then
      known = known .. "x/x"
    end
    -- A `{repo}` placeholder holds owner/name, so `repos/x/pulls` stands for `repos/x/x/pulls`.
    known = known:gsub("^(/?repos/x)", "%1/x")
    requests[#requests + 1] = { "api", "--method", "GET", known }
  end
  return requests
end

---@param file LintFile
---@param arguments TSNode?
---@return string[][]
local function raw_requests(file, arguments)
  local requests = {} ---@type string[][]
  for _, list in ipairs(values(file, arguments)) do
    if list.kind == "table" then
      local args = {} ---@type string[]
      for _, argument in ipairs((table_fields(file, list.node))) do
        local value = values(file, argument)[1]
        local known = value.kind == "string" and value.text or "x"
        args[#args + 1] = value.complete and known or known .. "x/x"
      end
      requests[#requests + 1] = args
    end
  end
  return requests
end

---Representative requests of one gateway call, as gh would receive them.
---@param file LintFile
---@param member string e.g. "run" or "api.get"
---@param positional TSNode[]
---@param named table<string, TSNode>
---@return string[][]? requests nil when a read's target is not known
local function gateway_requests(file, member, positional, named)
  if member == "run" then
    return raw_requests(file, named.args)
  elseif member == "api.graphql" then
    local query = named.query
    for _, raw_fields in ipairs(query and {} or values(file, named.f)) do
      if raw_fields.kind == "table" then
        query = select(2, table_fields(file, raw_fields.node)).query
      end
    end
    return graphql_requests(file, query)
  elseif member == "api.get" then
    return rest_requests(file, positional[1])
  end
  local command, subcommand = member:gsub("_", "-"):match "^([%w-]+)%.([%w-]+)$"
  if not command or command == "api" then
    return {}
  end
  local args = { command, subcommand }
  for _, flag in ipairs { "repo", "owner" } do
    if named[flag] then
      vim.list_extend(args, { "--" .. flag, flag == "repo" and "x/x" or "x" })
    end
  end
  return { args }
end

---@param file LintFile
---@param call TSNode
local function check_scope(file, call)
  for _, path in ipairs(paths(file, field(call, "name"))) do
    local member = path:match "^require:octo%.gh%.(.+)$"
    for _, value in ipairs(member and values(file, call_arguments(call)[1]) or {}) do
      local positional, named = {}, {}
      if value.kind == "table" then
        positional, named = table_fields(file, value.node)
      end
      local run_options = member == "run" and named or {}
      for _, nested in ipairs(member == "run" and {} or values(file, named.opts)) do
        if nested.kind == "table" then
          run_options = select(2, table_fields(file, nested.node))
        end
      end
      local declared_account = false
      for _, scope in ipairs(run_options.scope and values(file, run_options.scope) or {}) do
        declared_account = declared_account or (scope.kind == "string" and scope.text == "account")
      end
      local undeclared = not run_options.scope and not run_options.auth_context
      if declared_account or undeclared then
        local requests = gateway_requests(file, member, positional, named)
        -- A conditional scope is fine as long as some request it may belong to names no repository.
        local missing, contradicted = requests == nil, requests ~= nil and #requests > 0
        for _, args in ipairs(requests or {}) do
          local classification = load_gateway().classify(args)
          local scope = classification.kind == "read" and load_gateway().scope_of(classification)
          missing = missing or scope == nil
          contradicted = contradicted and scope and #scope.repos > 0
        end
        if undeclared and missing then
          report(
            file,
            call,
            'reads something without naming its repository; pass opts.scope = { repo = ... } or "account"'
          )
          return
        elseif declared_account and contradicted then
          report(file, call, 'declares opts.scope = "account" for a read that names a repository')
          return
        end
      end
    end
  end
end

---@param path string path relative to the repository
---@param source string
---@return { line: integer, message: string, source: string }[] violations
function M.check_source(path, source)
  local tree = vim.treesitter.get_string_parser(source, "lua"):parse()[1]
  local tree_root = tree:root()
  ---@type LintFile
  local file = { path = path, source = source, violations = {}, bindings = {} }
  if tree_root:has_error() then
    return { { line = 1, message = "cannot be parsed", source = "" } }
  end
  bind_identifiers(file, tree_root)

  local may_launch = launcher_files[path] == true
  local function visit(node)
    local node_type = node:type()
    local parent = node:parent()
    local is_part_of_text = parent ~= nil and parent:type() == "binary_expression"
    if node_type == "string" or (node_type == "binary_expression" and not is_part_of_text) then
      check_built_text(file, node)
    elseif node_type == "function_call" then
      check_require(file, node)
    end
    if not may_launch then
      if node_type == "function_call" then
        check_call(file, node)
        check_scope(file, node)
        if vim.tbl_contains(paths(file, field(node, "name")), "string.format") then
          check_built_text(file, node)
        end
      elseif node_type == "table_constructor" then
        check_table(file, node)
      end
      if node_type:match "_index_expression$" then
        check_member_access(file, node)
      elseif node_type == "identifier" then
        check_global(file, node)
      end
      if node_type == "identifier" or node_type == "function_call" or node_type:match "_index_expression$" then
        check_escape(file, node)
      end
    end
    for _, child in ipairs(named_children(node)) do
      visit(child)
    end
  end
  visit(tree_root)
  return file.violations
end

local vimscript_commands = set "call else elseif endif finish hi highlight if let runtime syn syntax unlet"
local vimscript_functions = set "exists matchadd"

---Vimscript in this plugin only defines syntax, so it may use little else.
---@param source string
---@return { line: integer, message: string, source: string }[] violations
function M.check_vimscript(source)
  local violations = {}
  local number = 0
  for line in (source .. "\n"):gmatch "([^\n]*)\n" do
    number = number + 1
    -- Strings and escaped bars hold patterns; what is left is code.
    local code = line:match '^%s*"' and "" or line:gsub("\\.", ""):gsub("'[^']*'", "''"):gsub('"[^"]*"', '""')
    local allowed = not code:find "[`&]"
    for segment in (code .. "|"):gmatch "([^|]*)|" do
      local command = segment:match "^[%s:]*(%S*)"
      command = command:gsub("!$", "")
      allowed = allowed and (command == "" or vimscript_commands[command] ~= nil)
      if not command:match "^syn" then
        for name in segment:gmatch "([%w_:.#]+)%s*%(" do
          allowed = allowed and vimscript_functions[name] ~= nil
        end
      end
    end
    if not allowed then
      violations[#violations + 1] = { line = number, message = "may launch a program from Vimscript", source = line }
    end
  end
  return violations
end

--- Directories that Neovim does not load plugin code from.
local ignored_directories = set "deps lua/tests scripts"

---Neovim loads code from many directories, so everything that is not known to be inert is checked.
---@param base string
---@param directory? string relative to base
---@param files? string[]
---@return string[] paths relative to base
local function plugin_files(base, directory, files)
  files = files or {}
  for name, kind in vim.fs.dir(directory and base .. "/" .. directory or base) do
    local relative = directory and directory .. "/" .. name or name
    if kind == "directory" and not ignored_directories[relative] and not vim.startswith(name, ".") then
      plugin_files(base, relative, files)
    elseif kind ~= "directory" and (name:match "%.lua$" or name:match "%.vim$") then
      files[#files + 1] = relative
    end
  end
  table.sort(files)
  return files
end

---@param base string repository root
---@return string[] problems
function M.check_repository(base)
  local problems = {} ---@type string[]
  local used = {} ---@type table<integer, true>
  local files = plugin_files(base)
  if #files == 0 then
    return { "no plugin files found in " .. base }
  end
  for _, path in ipairs(files) do
    local handle = assert(io.open(base .. "/" .. path, "rb"))
    local source = handle:read "*a"
    handle:close()
    local violations = path:match "%.vim$" and M.check_vimscript(source) or M.check_source(path, source)
    for _, violation in ipairs(violations) do
      local allowed = false
      for index, entry in ipairs(M.allowlist) do
        if entry.file == path and entry.source == violation.source then
          used[index] = true
          allowed = true
        end
      end
      if not allowed then
        local summary = violation.source:gsub("%s+", " ")
        problems[#problems + 1] =
          string.format("%s:%d: %s\n    %s", path, violation.line, violation.message, summary:sub(1, 120))
      end
    end
  end
  for index, entry in ipairs(M.allowlist) do
    if not used[index] then
      problems[#problems + 1] = string.format("%s: allowlist entry matches nothing: %s", entry.file, entry.source)
    end
  end
  return problems
end

if arg and arg[0] and vim.endswith(arg[0], "lint_gh_gateway.lua") then
  local base = arg[1] and vim.fs.normalize(vim.fn.fnamemodify(arg[1], ":p")):gsub("/$", "") or root
  local problems = M.check_repository(base)
  if #problems > 0 then
    io.stderr:write(table.concat(problems, "\n"), "\n\n")
    io.stderr:write "GitHub must be reached through require('octo.gh'); see lua/octo/gh/init.lua.\n"
    os.exit(1)
  end
  print "All GitHub access goes through the gateway"
end

return M
