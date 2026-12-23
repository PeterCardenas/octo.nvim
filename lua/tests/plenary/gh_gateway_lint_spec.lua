---@diagnostic disable
local root = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h:h"))
local lint = dofile(root .. "/scripts/lint_gh_gateway.lua")

describe("gh gateway lint:", function()
  local function all_messages(source, path)
    return vim.tbl_map(function(violation)
      return violation.message
    end, lint.check_source(path or "lua/octo/example.lua", source))
  end

  ---Most fixtures use undeclared names as placeholders. Those reports are dropped, so that a fixture
  ---is never rejected merely for its placeholders.
  local function messages(source, path)
    return vim.tbl_filter(function(message)
      return not vim.startswith(message, "uses the global")
    end, all_messages(source, path))
  end

  local violations = {
    ["vim.system"] = [[vim.system({ "gh", "api", "x" })]],
    ["curl"] = [[vim.system { "curl", "https://api.github.com" }]],
    ["protected call"] = [[pcall(vim.system, { "gh", "pr", "merge" }, {}, function() end)]],
    ["vim.fn.system with a string"] = [[vim.fn.system "gh pr list"]],
    ["vim.fn.system with a list"] = [[vim.fn.system { "/usr/bin/gh", "pr", "list" }]],
    ["systemlist"] = [[vim.fn.systemlist("git status; gh pr list")]],
    ["pipeline"] = [[vim.fn.system('git log | gh repo fork x')]],
    ["command substitution"] = [[vim.fn.system "git log $(gh pr view)"]],
    ["jobstart"] = [[vim.fn.jobstart { "gh", "run", "watch" }]],
    ["termopen"] = [[vim.fn.termopen("gh auth login")]],
    ["bracket access"] = [[vim["fn"]["jobstart"] { "gh" }]],
    ["computed function name"] = [[vim.fn[name] { "git" }]],
    ["io.popen"] = [[io.popen("gh api user", "r")]],
    ["os.execute"] = [[os.execute "gh pr merge 1"]],
    ["uv.spawn"] = [[vim.uv.spawn("gh", { args = { "api" } }, cb)]],
    ["aliased loop"] = [[local uv = vim.uv or vim.loop; uv.spawn("gh", {})]],
    ["plenary job"] = [[require("plenary.job"):new({ command = "gh", args = { "pr" } }):start()]],
    ["protected plenary require"] = [[local _, Job = pcall(require, "plenary.job"); Job:new { "gh", "pr" }]],
    ["function alias"] = [[local run = vim.fn.system; run "gh pr list"]],
    ["module alias"] = [[local f = vim.fn; local g = f; g.system "gh pr list"]],
    ["split resolver name"] = [[require("octo.gh." .. "identity")]],
    ["resolver name built from a local"] = [[local name = "transport"; require("octo.gh." .. name)]],
    ["split package name"] = [[local root = "octo.gh"; require(root .. ".read_executor")]],
    ["formatted resolver name"] = [[require(("octo.gh.%s"):format "identity")]],
    ["resolver path"] = [[require "octo/gh//identity"]],
    ["future private module"] = [[require "octo.gh.accounts"]],
    ["split loaded name"] = [[package.loaded["octo.gh." .. "transport"].run()]],
    ["any loaded module"] = [[package.loaded[name].run()]],
    ["inserted program"] = [[local cmd = { "git", "x" }; table.insert(cmd, 1, "gh"); vim.system(cmd)]],
    ["removed program"] = [[local cmd = { "git", "gh" }; table.remove(cmd, 1); vim.fn.jobstart(cmd)]],
    ["program changed through an alias"] = [[local cmd = { "git" }; local c = cmd; c[1] = "gh"; vim.system(cmd)]],
    ["program changed by a helper"] = [[local function f(t) t[1] = "gh" end
      local cmd = { "git", "x" }; f(cmd); vim.system(cmd)]],
    ["keyed program"] = [[vim.system { "git", "show", [1] = "gh" }]],
    ["job options changed later"] = [[local Job = require "plenary.job"
      local opts = { command = "git" }; opts.command = "gh"; Job:new(opts)]],
    ["job changed later"] = [[local job = require("plenary.job"):new { command = "git" }; job.command = "gh"; job:start()]],
    ["git alias"] = [[vim.system { "git", "-c", "alias.x=!gh api user", "x" }]],
    ["git option from a variable"] = [[vim.system { "git", option, "show" }]],
    ["git shell alias"] = [[vim.fn.system "git -c alias.x='!gh api user' x"]],
    ["git helper with an option"] = [[require("octo.git").run { "-c", "alias.x=!gh", "x" }]],
    ["git helper with a variable list"] = [[local args = { "show" }; require("octo.git").run(args)]],
    ["process substitution"] = [[vim.fn.system "git diff <(gh pr diff)"]],
    ["plenary curl"] = [[require("plenary.curl").get "https://api.github.com/user"]],
    ["lazily loaded plenary curl"] = [[require("plenary").curl.get "https://api.github.com/user"]],
    ["vim.net"] = [[vim.net.request("https://api.github.com/user", {}, cb)]],
    ["raw socket"] = [[vim.uv.new_tcp()]],
    ["foreign function interface"] = [[require("ffi").C.system "gh api user"]],
    ["unreviewed module"] = [[require("socket.http").request "https://api.github.com"]],
    ["eval"] = [[vim.fn.eval(code)]],
    ["nvim_eval"] = [[vim.api.nvim_eval(code)]],
    ["code in a string"] = [[vim.fn.map(list, 'system("gh api user")')]],
    ["unreviewed Vim function"] = [[vim.fn.rpcstart("gh", {})]],
    ["unreviewed API function"] = [[vim.api.nvim_call_dict_function(dict, name, {})]],
    ["typed command"] = [[vim.api.nvim_feedkeys(":!gh pr merge 1\r", "n", false)]],
    ["typed split command"] = [[vim.fn.feedkeys(":!g" .. "h pr merge 1\r")]],
    ["typed unknown keys"] = [[vim.api.nvim_input(keys)]],
    ["mapping"] = [[vim.keymap.set("n", "x", ":!gh pr merge 1<CR>")]],
    ["command mapping"] = [[vim.api.nvim_buf_set_keymap(0, "n", "x", "<cmd>!gh pr merge 1<CR>", {})]],
    ["Lua mapping"] = [[vim.keymap.set("n", "x", "<cmd>lua vim.system({ 'gh' })<CR>")]],
    ["user command"] = [[vim.api.nvim_create_user_command("X", "!gh pr merge 1", {})]],
    ["autocommand"] = [[vim.api.nvim_create_autocmd("User", { command = "!gh pr merge 1" })]],
    ["autocommand options from a variable"] = [[vim.api.nvim_create_autocmd("User", opts)]],
    ["read from a command"] = [[vim.cmd "read !gh api user"]],
    ["dynamic Ex command after a colon"] = [[vim.cmd(":" .. command)]],
    ["dynamic Ex command after a modifier"] = [[vim.cmd("silent " .. command)]],
    ["dynamic Ex command after a bar"] = [[vim.cmd("edit x | " .. command)]],
    ["Ex method"] = [[vim.cmd.global("/x/" .. command)]],
    ["program option"] = [[vim.bo.keywordprg = "gh"]],
    ["program option by name"] = [[vim.api.nvim_set_option_value("makeprg", "gh", {})]],
    ["opener program"] = [[vim.ui.open(url, { cmd = { "gh" } })]],
    ["language server"] = [[vim.lsp.start { cmd = { "gh", "api" } }]],
    ["global environment"] = [[getfenv().vim.system { "gh" }]],
    ["computed global"] = [[_G[name].system { "gh" }]],
    ["concealed picker launcher"] = [[require("telescope.utils").get_os_command_output { "g" .. "h", "api" }]],
    ["split command line"] = [[local cmd = "g" .. "h pr merge " .. number]],
    ["mutation preflight elsewhere"] = [[gh.api.get { "/repos/o/r", opts = { scope = "mutation-preflight" } }]],
    ["global table alias"] = [[local env = _G["vim"]; env.system { "gh" }]],
    ["metatable around vim"] = [[local m = setmetatable({}, { __index = vim }); m.system { "gh" }]],
    ["program changed by a closure"] = [[local p = "git"; local function f() p = "gh" end; f(); vim.system { p, "show" }]],
    ["module name joined at runtime"] = [[require(table.concat({ "octo", "gh", "identity" }, "."))]],
    ["wrapped require"] = [[local function load_module(name) return require(name) end]],
    ["dynamic command method"] = [[vim.cmd[name] "gh api user"]],
    ["program option in an Ex command"] = [[vim.cmd "setlocal keywordprg=gh"]],
    ["backticks in expand"] = 'vim.fn.expand "`gh api user`"',
    ["backticks in an Ex command"] = 'vim.cmd "edit `gh api user`"',
    ["snacks terminal"] = [[require("snacks").terminal.open "gh"]],
    ["snacks gh"] = [[require("snacks").gh.pr()]],
    ["abbreviated terminal"] = [[vim.cmd "te gh api user"]],
    ["abbreviated terminal after a modifier"] = [[vim.cmd "tab te gh api user"]],
    ["terminal mapping"] = [[vim.keymap.set("n", "x", ":te gh api user<CR>")]],
    ["terminal user command"] = [[vim.api.nvim_create_user_command("X", "te gh api user", {})]],
    ["terminal autocommand"] = [[vim.api.nvim_create_autocmd("User", { command = "te gh api user" })]],
    ["sourced script"] = [[vim.cmd "so x.vim"]],
    ["unreviewed Ex command"] = [[vim.cmd "compiler gh"]],
    ["terminal name in an Ex method"] = [[vim.cmd.edit "term://gh api user"]],
    ["terminal name in a buffer"] = [[vim.fn.bufload(vim.fn.bufadd "term://gh api user")]],
    ["split terminal name"] = [[vim.api.nvim_buf_set_name(0, "te" .. "rm://gh")]],
    ["unknown name in an Ex method"] = [[vim.cmd.edit(name)]],
    ["unknown name in an Ex command"] = [[vim.cmd("edit " .. name)]],
    ["unknown buffer name"] = [[vim.fn.bufadd(name)]],
    ["Ex method held in a local"] = [[local edit = vim.cmd.edit; edit(name)]],
    ["plus command"] = [[vim.cmd "edit +!gh x"]],
    ["backticks in an Ex method"] = 'vim.cmd.edit "`gh api user`"',
    ["decimal escape"] = [[vim.cmd "\33gh api user"]],
    ["hexadecimal escape"] = [[vim.cmd "\x21gh api user"]],
    ["Unicode escape"] = [[require "octo.\u{67}h.identity"]],
    ["escaped resolver name"] = [[require "octo.\103h.identity"]],
    ["keys that open the command line"] = [[vim.cmd "normal! :te gh\r"]],
    ["evaluated Ex text"] = [[vim.cmd "exe '!g' . 'h api user'"]],
    ["short program option"] = [[vim.o.mp = "gh"]],
    ["short program option in an Ex command"] = [[vim.cmd "set mp=gh"]],
    ["computed option"] = [[vim.bo[0][name] = "gh"]],
    ["options passed around"] = [[configure(vim.bo[bufnr])]],
    ["snacks gh picker"] = [[Snacks.picker.gh_pr()]],
    ["snacks gh picker by name"] = [[Snacks.picker "gh_issue"]],
    ["snacks gh picker as a source"] = [[require("snacks").picker.pick { source = "gh_pr" }]],
    ["snacks picker with unknown options"] = [[Snacks.picker.pick(opts)]],
    ["snacks gh picker held in a local"] = [[local pr = require("snacks").picker.gh_pr; pr()]],
    ["snacks spawn"] = [[Snacks.util.spawn.new { cmd = command }]],
    ["snacks passed around"] = [[helper(require "snacks")]],
    ["fzf-lua command picker"] = [[require("fzf-lua").files { cmd = command }]],
    ["fzf-lua system helper"] = [[require("fzf-lua.utils").io_systemlist(command)]],
    ["fzf-lua preview command"] = [[local function f() end; require("fzf-lua").fzf_exec(f, { preview = command })]],
    ["fzf binding"] = [[local function f() end
      require("fzf-lua").fzf_exec(f, { fzf_opts = { ["--bind"] = "enter:execute(gh)" } })]],
    ["fzf-lua key command"] = [[local function f() end
      require("fzf-lua").fzf_exec(f, { keymap = { fzf = { ["x"] = "execute(gh)" } } })]],
    ["fzf-lua previewer command"] = [[local function f() end
      require("fzf-lua").fzf_exec(f, { previewer = { cmd = "gh" } })]],
    ["fzf flag written later"] = [[options["--bind"] = "enter:execute(gh)"]],
    ["included script"] = [[vim.cmd "syntax include @x y.vim"]],
    ["autocommand function name"] = [[vim.api.nvim_create_autocmd("User", { callback = "GhMerge" })]],
    ["line after normal"] = [[vim.cmd "normal! zz\nte gh api user"]],
    ["line after typed keys in a mapping"] = [[vim.api.nvim_create_user_command("X", "normal! zz\nte gh", {})]],
    ["expression mapping"] = [[vim.keymap.set("n", "x", function() return "<cmd>te gh<cr>" end, { expr = true })]],
    ["mapping with unknown options"] = [[vim.keymap.set("n", "x", function() end, options)]],
    ["expression mapping with a computed key"] = [[local k = "expr"
      vim.keymap.set("n", "x", function() return "<cmd>te gh<cr>" end, { [k] = true })]],
    ["mapping with an unknown key"] = [[local function map(k)
      vim.keymap.set("n", "x", function() end, { [k] = true }) end]],
    ["autocommand with a computed key"] = [[local k = "command"
      vim.api.nvim_create_autocmd("User", { [k] = "te gh pr merge 1" })]],
    ["autocommand with an unknown key"] = [[local function define(k, command)
      vim.api.nvim_create_autocmd("User", { [k] = command }) end]],
    ["command table with a computed key"] = [[local k = "cmd"; local entry = { [k] = "gh" }]],
    ["fzf flag with a computed key"] = [[local k = "--bind"; local flags = { [k] = "enter:execute(gh)" }]],
    ["buffer expression mapping"] = [[vim.api.nvim_buf_set_keymap(0, "n", "x", "", { expr = true, callback = f })]],
    ["clipboard provider"] = [[vim.g.clipboard = { copy = { ["+"] = command } }]],
    ["computed Vim variable"] = [[vim.g[name] = command]],
    ["git option naming a program"] = [[vim.system { "git", "push", "--receive-pack=gh" }]],
    ["git option in a shell command"] = [[vim.fn.system "git push '--receive-pack=gh' origin"]],
    ["git helper option"] = [[require("octo.git").run { "show", "--ext-diff" }]],
    ["conditional git option"] = [[local flag = x and "main" or "--exec=gh"; vim.system { "git", "push", flag }]],
    ["computed git option"] = [[vim.system { "git", "push", "--receive-pack=" .. program }]],
    ["changed environment"] = [[vim.env.BROWSER = "gh"]],
    ["fzf-lua unknown options"] = [[local function f() end; require("fzf-lua").fzf_exec(f, opts)]],
    ["fzf-lua launcher held in a local"] = [[local exec = require("fzf-lua").fzf_exec; exec(cmd .. " pr list")]],
    ["telescope launcher held in a local"] = [[local job = require("telescope.finders").new_oneshot_job; job { cmd }]],
    ["telescope helper held in a local"] = [[local out = require("telescope.utils").get_os_command_output; out { cmd }]],
    ["incomplete resolver name"] = [[require("octo.g" .. name)]],
    ["resolver name in another case"] = [[require "octo.GH.identity"]],
    ["mapped require"] = [[vim.tbl_map(require, { "plenary.job" })[1]:new { command = cmd }]],
    ["stored require"] = [[local loaders = { r = require }; loaders.r "plenary.job"]],
    ["plenary job outside the git helper"] = [[require("plenary.job"):new { command = "git", args = { "show" } }]],
    ["git bisect"] = [[vim.system { "git", "bisect", "run", "gh" }]],
    ["git difftool"] = [[vim.system { "git", "difftool", "--extcmd=gh" }]],
    ["request without a method"] = [[local gh = require "octo.gh"; gh.api { "/repos/o/r/pulls" }]],
    ["later assignment"] = [[local cmd = { "git" }; cmd = { "gh" }; vim.system(cmd)]],
    ["replaced program"] = [[local cmd = { "git" }; cmd[1] = program; vim.system(cmd)]],
    ["conditional program"] = [[vim.system(x and { "git" } or { "gh" })]],
    ["wrapper program"] = [[vim.system { "env", "gh", "api" }]],
    ["shell program"] = [[vim.system { "sh", "-c", script }]],
    ["program from a variable"] = [[local function run(cmd) vim.system(cmd) end]],
    ["program from configuration"] = [[vim.system({ config.values.gh_cmd, "api" })]],
    ["concatenated command"] = [[vim.fn.system(config.values.gh_cmd .. " --version")]],
    ["dynamic end of a shell command"] = [[vim.fn.system("git log " .. ref)]],
    ["formatted command"] = [[vim.fn.system(string.format("%s pr list", program))]],
    ["extended list"] = [[vim.system(vim.list_extend({ "gh" }, args))]],
    ["launcher passed around"] = [[M.run = vim.system]],
    ["launcher as an argument"] = [[vim.schedule_wrap(vim.fn.system)]],
    ["launcher table passed around"] = [[helper(vim.fn)]],
    ["shell escape"] = [[vim.cmd("silent !gh pr view --web")]],
    ["protected shell escape"] = [[local cmd = make(); pcall(vim.cmd, "silent !" .. cmd)]],
    ["terminal command"] = [[vim.cmd "terminal gh pr checks"]],
    ["terminal method"] = [[vim.cmd.terminal "gh pr checks"]],
    ["dynamic Ex command"] = [[vim.cmd(cmd)]],
    ["evaluated code"] = [[loadstring(code)()]],
    ["indirect function call"] = [[vim.fn.call("system", { "gh" })]],
    ["telescope job"] = [[require("telescope.previewers.utils").job_maker({ "gh", "api" }, bufnr)]],
    ["fzf command"] = [[require("fzf-lua").fzf_exec("gh pr list")]],
    ["fzf unknown source"] = [[require("fzf-lua").fzf_exec(source)]],
    ["command kept for later"] = [[local entry = { cmd = "gh", args = {} }]],
    ["command string kept for later"] = [[local entry = "gh pr merge " .. number]],
    ["resolver"] = [[local identity = require "octo.gh.identity"]],
    ["protected resolver require"] = [[local ok, identity = pcall(require, "octo.gh.identity")]],
    ["loaded resolver"] = [[package.loaded["octo.gh.identity"].resolve()]],
    ["transport"] = [[require("octo.gh.transport").run()]],
    ["read executor"] = [[require("octo.gh.read_executor").execute(request)]],
    ["computed module"] = [[require("octo.gh." .. name)]],
    ["unknown module"] = [[require(name)]],
    ["upvalue access"] = [[debug.getupvalue(require("octo.gh").setup, 1)]],
    ["syntax error"] = [[local = 1]],
  }
  for name, source in pairs(violations) do
    it("rejects " .. name, function()
      assert.are_not.same({}, messages(source))
    end)
  end

  local reads = {
    ["node query"] = [[gh.api.graphql { query = queries.comment_url, f = { id = id }, opts = { cb = cb } }]],
    ["chosen query"] = [[local query; if x then query = queries.issue_labels else query = queries.gists end
      gh.api.graphql { query = query, opts = {} }]],
    ["inline query"] = [[gh.api.graphql { f = { query = "query { viewer { login } }" } }]],
    ["account endpoint"] = [[gh.api.get { "/notifications" }]],
    ["unknown endpoint"] = [[gh.api.get { url, opts = { cb = cb } }]],
    ["subcommand"] = [[gh.run.list { limit = 5, opts = { mode = "sync" } }]],
    ["raw command"] = [[gh.run { args = { "pr", "view", "--json", "id" }, cb = cb }]],
  }
  local preamble = 'local gh, queries = require "octo.gh", require "octo.gh.queries"\n'
  for name, source in pairs(reads) do
    it("rejects a read that does not say what it is about: " .. name, function()
      local found = messages(preamble .. source)
      assert.are.equal(1, #found)
      assert.is_truthy(found[1]:find("opts.scope", 1, true))
    end)
  end

  it("rejects globals that have not been reviewed", function()
    for _, source in ipairs {
      "local command = {}; FzfLua.files { cmd = command }",
      "local command = {}; FzfLua.utils.io_systemlist(command)",
      "local command = {}; _G.FzfLua.files { cmd = command }",
      'local command = {}; _G["FzfLua"].files { cmd = command }',
      "local command = {}; local g = _G; g.FzfLua.files { cmd = command }",
      "local command = {}; local run = FzfLua.files; run { cmd = command }",
      "local command = {}; MiniPick.builtin.cli { command = { command } }",
      "local options = { FzfLua }",
      "result = 1",
      "function helper() end",
    } do
      local found = all_messages(source)
      assert.are_not.same({}, found)
      assert.is_truthy(found[1]:find("uses the global", 1, true))
    end
    assert.are.same(
      {},
      all_messages [[
        local M = { FzfLua = 1 }
        function M:method(first, ...)
          for index, value in ipairs(self.FzfLua) do
            if index == first then
              goto continue
            end
            M.MiniPick = value.FzfLua
            ::continue::
          end
          return _G.octo_buffers, Snacks ~= nil, ...
        end
        return M
      ]]
    )
  end)

  it("rejects declaring a read of a repository as account-scoped", function()
    for _, source in ipairs {
      [[gh.api.get { "/repos/{repo}/pulls", format = { repo = repo }, opts = { scope = "account" } }]],
      [[gh.api.graphql { query = queries.issue, F = { owner = o, name = n }, opts = { scope = "account" } }]],
      [[gh.pr.list { repo = repo, opts = { scope = "account" } }]],
      [[local k = "scope"; gh.api.get { "/repos/o/r/pulls", opts = { [k] = "account" } }]],
      [[gh.api.get { "/repos/o/r/pulls", opts = { scope = all and "account" or nil } }]],
      [[gh.run { args = { "api", "--method", "GET", "repos/" .. repo }, scope = "account" }]],
    } do
      local found = messages(preamble .. source)
      assert.are.equal(1, #found)
      assert.is_truthy(found[1]:find('"account"', 1, true))
    end
    assert.are.same({}, messages([[local scope = "mutation-preflight"]], "lua/octo/attachments.lua"))
  end)

  it("accepts a conditional account scope when only one of the endpoints names a repository", function()
    assert.are.same(
      {},
      messages(preamble .. [[
        local endpoint = "/notifications"
        if repo then
          endpoint = string.format("/repos/%s/notifications", repo)
        end
        gh.api.get { endpoint, opts = { scope = not repo and "account" or nil } }
      ]])
    )
  end)

  it("lets the git helper run git and nothing else", function()
    local path = "lua/octo/git.lua"
    local job = 'local Job = require "plenary.job"\n'
    assert.are.same({}, messages(job .. [[local j = Job:new { command = "git", args = args }; j:sync()]], path))
    for _, source in ipairs {
      [[function M.gh(args) vim.system(vim.list_extend({ "gh" }, args)) end]],
      job .. [[Job:new { command = "gh" }]],
      job .. [[Job:new { command = command }]],
      job .. [[Job:new(options)]],
      job .. [[local j = Job:new { command = "git" }; j.command = "gh"; j:start()]],
      job .. [[Job:new { command = "git", writer = other }]],
      job .. [[M.Job = Job]],
    } do
      assert.are_not.same({}, messages(source, path))
    end
  end)

  it("rejects Vimscript that could launch a program", function()
    for _, line in ipairs {
      'call system("gh api user")',
      "silent !gh pr merge 1",
      "!gh pr merge 1",
      "nnoremap x :!gh pr merge 1<CR>",
      "lua vim.system({ 'gh' })",
      "execute command",
      "te gh pr merge 1",
      "so x.vim",
      "syn on | te gh",
      "let x = system('gh')",
      "let &shell = 'gh'",
      "autocmd User * call x()",
    } do
      assert.are_not.same({}, lint.check_vimscript(line))
    end
    assert.are.same({}, lint.check_vimscript 'unlet! b:x\nif !exists("b:x")\n" !gh in a comment\nendif')
  end)

  it("accepts harmless launches and well-declared reads", function()
    assert.are.same(
      {},
      messages(preamble .. [[
        local uv = vim.uv or vim.loop
        local handle = uv.fs_open("x", "r", 384)
        local cmd = "git rev-parse --show-toplevel"
        vim.fn.system(cmd)
        vim.system({ "git", "show", commit .. ":" .. path }, {}, function() end)
        require("octo.git").run { "remote", "-v" }
        vim.cmd [=[diffoff!]=]
        vim.cmd(string.format(":%d", line + 1))
        vim.fn.execute(":" .. line + 3)
        vim.keymap.set("n", "x", function() end)
        vim.keymap.set("n", "<C-o>", "<C-o>", {})
        vim.keymap.set("n", "x", function() end, { ["silent"] = true })
        vim.cmd "normal! zz\nstartinsert"
        vim.fn.system "git log -1 --pretty=%B"
        vim.api.nvim_create_autocmd("BufEnter", { callback = function() end })
        vim.api.nvim_set_option_value("filetype", filetype, { buf = bufnr })
        vim.ui.open(url)
        require("octo.pickers." .. name .. ".provider")
        vim.cmd(string.format("%d,%dfold", first, last))
        local function contents() end
        require("fzf-lua").fzf_exec(contents, {})
        require("fzf-lua").fzf_exec({}, vim.tbl_extend("force", { prompt = "> " }, { actions = actions }))
        Snacks.picker.pick { title = "x", items = items, preview = function() end, format = "text" }
        vim.cmd "silent! normal! zE"
        vim.cmd "belowright vsp"
        vim.cmd [=[setlocal nonumber foldmethod=manual]=]
        vim.bo[bufnr].filetype = "octo"
        local other_uv
        other_uv = vim.uv
        if x and vim.ui then
          other_uv.now()
        end
        local text = "Run: gh auth refresh -s read:project"
        gh.api.graphql { query = queries.issue, F = { owner = owner, name = name } }
        gh.api.graphql { query = queries.gists, opts = { scope = "account" } }
        gh.api.graphql { query = queries.comment_url, opts = { scope = { repo = buffer.repo } } }
        gh.api.graphql { f = { query = 'mutation { x }' } }
        gh.api.get { "/repos/{repo}/pulls/{number}", format = { repo = repo, number = number } }
        gh.api.get { string.format("repos/%s/pulls", repo) }
        gh.pr.checks { number, repo = repo }
        gh.pr.merge { number }
      ]])
    )
  end)

  it("keeps account selection out of the mutation executor and the transport", function()
    for _, path in ipairs { "lua/octo/gh/mutation_executor.lua", "lua/octo/gh/transport.lua" } do
      assert.are_not.same({}, messages([[require "octo.gh.identity"]], path))
      assert.are_not.same({}, messages([[require "octo.gh.read_executor"]], path))
      assert.are_not.same({}, messages([[require "octo.gh"]], path))
      assert.are_not.same({}, messages([[pcall(require, name)]], path))
    end
    assert.are.same({}, messages([[require "octo.gh.transport"]], "lua/octo/gh/mutation_executor.lua"))
  end)

  it("does not let other gateway files launch processes", function()
    assert.are_not.same({}, messages([[vim.system { "gh", "api" }]], "lua/octo/gh/queries.lua"))
    assert.are_not.same({}, messages([[vim.system { "gh", "api" }]], "lua/octo/gh/mutation_executor.lua"))
  end)

  describe("command", function()
    local dir

    local function run()
      return vim
        .system({
          vim.v.progpath,
          "--clean",
          "--headless",
          "-l",
          root .. "/scripts/lint_gh_gateway.lua",
          dir,
        }, { text = true })
        :wait()
    end

    before_each(function()
      dir = vim.fn.tempname()
      vim.fn.mkdir(dir .. "/lua/octo", "p")
    end)

    after_each(function()
      vim.fn.delete(dir, "rf")
    end)

    it("fails and names the place of a violation", function()
      vim.fn.writefile({ "local M = {}", 'vim.system { "gh", "pr", "merge" }', "return M" }, dir .. "/lua/octo/bad.lua")
      local result = run()
      assert.are.equal(1, result.code)
      assert.is_truthy(result.stderr:find("lua/octo/bad.lua:2: launches `gh`", 1, true))
    end)

    it("fails when a reviewed exception no longer matches", function()
      vim.fn.writefile({ "return {}" }, dir .. "/lua/octo/good.lua")
      local result = run()
      assert.are.equal(1, result.code)
      assert.is_truthy(result.stderr:find("allowlist entry matches nothing", 1, true))
      assert.is_nil(result.stderr:find("good.lua", 1, true))
    end)

    it("checks every directory Neovim may load code from", function()
      for _, directory in ipairs { "colors", "ftdetect", "indent", "lsp", "lua/other", "new/nested" } do
        vim.fn.mkdir(dir .. "/" .. directory, "p")
        vim.fn.writefile({ 'vim.system { "gh" }' }, dir .. "/" .. directory .. "/bad.lua")
      end
      vim.fn.writefile({ "te gh" }, dir .. "/ftdetect/bad.vim")
      for _, directory in ipairs { "deps", "scripts", "lua/tests" } do
        vim.fn.mkdir(dir .. "/" .. directory, "p")
        vim.fn.writefile({ 'vim.system { "gh" }' }, dir .. "/" .. directory .. "/ignored.lua")
      end
      local output = run().stderr
      for _, file in ipairs {
        "colors/bad.lua",
        "ftdetect/bad.lua",
        "ftdetect/bad.vim",
        "indent/bad.lua",
        "lsp/bad.lua",
        "lua/other/bad.lua",
        "new/nested/bad.lua",
      } do
        assert.is_truthy(output:find("\n" .. file .. ":1:", 1, true) or vim.startswith(output, file .. ":1:"))
      end
      assert.is_nil(output:find("ignored", 1, true))
    end)

    it("fails instead of passing when there is nothing to check", function()
      vim.fn.delete(dir .. "/lua", "rf")
      assert.are.equal(1, run().code)
    end)

    it("passes on this repository", function()
      assert.are.same({}, lint.check_repository(root))
    end)
  end)
end)
