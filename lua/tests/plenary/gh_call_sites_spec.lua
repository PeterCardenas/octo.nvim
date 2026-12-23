---@diagnostic disable
local fake_gh = require "tests.fake_gh"

describe("gh call sites:", function()
  local utils = require "octo.utils"
  local fake
  local restores

  ---@param target table
  ---@param name string
  ---@param value any
  local function replace(target, name, value)
    local original = target[name]
    target[name] = value
    restores[#restores + 1] = function()
      target[name] = original
    end
  end

  before_each(function()
    restores = {}
    require("octo.gh.fragments").setup()
    require("octo.gh.queries").setup()
    fake = fake_gh.install {
      { host = "github.com", login = "alice", active = true },
      { host = "github.com", login = "bob", active = false },
    }
    replace(utils, "get_remote_host", function()
      return "github.com"
    end)
    replace(utils, "get_remote_name", function()
      return "o/private"
    end)
    fake:set_probe("bob@github.com", "repos/o/private", "200")
  end)

  after_each(function()
    for index = #restores, 1, -1 do
      restores[index]()
    end
    fake:uninstall()
  end)

  local function wait_for_requests(count)
    assert.is_true(vim.wait(5000, function()
      return #fake:requests() >= count
    end, 5))
  end

  describe("opening a page in the browser", function()
    local navigation = require "octo.navigation"
    local opened

    before_each(function()
      opened = nil
      replace(navigation, "open_in_browser_raw", function(url)
        opened = url
      end)
    end)

    for name, case in pairs {
      ["pull request"] = { "https://github.com/o/r/pull/7", "pull_request", "o/r", 7 },
      issue = { "https://github.com/o/r/issues/7", "issue", "o/r", 7 },
      ["repository name"] = { "https://github.com/o/r", "repo", "o/r" },
      ["repository entry"] = { "https://ghe.example/o/r", "repo", { url = "https://ghe.example/o/r" } },
      gist = { "https://gist.github.com/abc", "gist", nil, "abc" },
      ["workflow run"] = { "https://github.com/o/private/actions/runs/5", "workflow_run", nil, 5 },
      release = { "https://github.com/o/r/releases/tag/v1%2f%24x", "release", "o/r", "v1/$x" },
    } do
      it("needs no gh for a " .. name, function()
        navigation.open_in_browser(case[2], case[3], case[4])
        assert.are.equal(case[1], opened)
        assert.are.same({}, fake:calls())
      end)
    end

    it("uses the host a buffer was loaded from", function()
      replace(utils, "get_current_buffer", function()
        return require("octo.model.octo-buffer").OctoBuffer:new {
          bufnr = vim.api.nvim_create_buf(false, true),
          number = 7,
          repo = "o/r",
          hostname = "ghe.example",
          kind = "issue",
          node = {},
        }
      end)
      navigation.open_in_browser()
      assert.are.equal("https://ghe.example/o/r/issues/7", opened)
    end)

    it("opens a workflow run on the host it was loaded from", function()
      navigation.open_in_browser("workflow_run", "o/r", 5, "ghe.example")
      assert.are.equal("https://ghe.example/o/r/actions/runs/5", opened)
    end)

    it("asks gh for a project's address as an account in its organization", function()
      fake:set_probe("bob@github.com", "user/memberships/orgs/acme", "200")
      navigation.open_in_browser("project", "acme", 3)
      wait_for_requests(1)
      assert.are.same({ "bob@github.com" }, fake:request_accounts())
      assert.is_truthy(fake:requests()[1].args:match "^project view 3 ")
    end)
  end)

  it("opens a changed file on the host its pull request was loaded from", function()
    local options
    -- CI does not install snacks.nvim.
    for _, name in ipairs { "snacks", "snacks.notify", "snacks.picker.util.async" } do
      replace(package.loaded, name, {
        picker = {
          pick = function(opts)
            options = opts
          end,
        },
      })
    end
    replace(package.loaded, "octo.pickers.snacks.provider", nil)
    local opened
    replace(require "octo.navigation", "open_in_browser_raw", function(url)
      opened = url
    end)
    replace(require("octo.gh").api, "get", function(request)
      request.opts.cb('[{"filename":"a.lua","sha":"abc"}]', "", 0)
    end)
    local buffer = {
      repo = "o/r",
      number = 7,
      isPullRequest = function()
        return true
      end,
    }
    replace(utils, "get_current_buffer", function()
      return buffer
    end)
    for hostname, url in pairs {
      ["ghe.example"] = "https://ghe.example/o/r/pull/7/files#diff-abc",
      ["github.com"] = "https://github.com/o/r/pull/7/files#diff-abc",
    } do
      buffer.hostname = hostname
      require("octo.pickers.snacks.provider").changed_files()
      options.actions.open_in_browser(nil, options.items[1])
      assert.are.equal(url, opened)
    end
  end)

  it("quotes URLs for the shell", function()
    local executed
    replace(os, "execute", function(command)
      executed = command
    end)
    replace(vim.uv, "os_uname", function()
      return { sysname = "Linux", version = "" }
    end)
    require("octo.navigation").open_in_browser_raw "https://x.example/a?b=1&c='$(d)'"
    assert.are.equal("xdg-open 'https://x.example/a?b=1&c=%27$(d)%27'", executed)
  end)

  it("reads workflow runs as the account that can see the current repository", function()
    fake:set_real("bob@github.com", "denied")
    replace(utils, "error", function() end)
    replace(utils, "print_err", function() end)
    replace(utils, "info", function() end)
    replace(require "octo.picker", "workflow_runs", function() end)
    require("octo.workflow_runs").list()
    assert.are.same({ "bob@github.com" }, fake:request_accounts())
  end)

  it("opens names from GitHub without running them", function()
    local reported
    replace(utils, "error", function(message)
      reported = message
    end)
    vim.g.octo_name_ran = nil
    local directory = vim.fn.tempname()
    for _, name in ipairs { "+let g:octo_name_ran=1", "a|let g:octo_name_ran=1", "`let g:octo_name_ran=1`", "a%b #c" } do
      vim.cmd "enew!"
      utils.open_name("edit", directory .. "/" .. name)
      assert.are.equal(directory .. "/" .. name, vim.api.nvim_buf_get_name(0))
      utils.open_name("split", name)
      assert.are.equal(name, vim.fs.basename(vim.api.nvim_buf_get_name(0)))
      vim.cmd "close!"
    end
    assert.is_nil(vim.g.octo_name_ran)
    assert.is_nil(reported)

    vim.cmd "enew!"
    local windows = #vim.api.nvim_tabpage_list_wins(0)
    local refused = {
      "term://true",
      "TERM://true",
      "src/a.lua\nte ;true;",
      "src/a.lua\nlet g:octo_name_ran=1",
      "src/a.lua\rsplit",
      "src/a.lua\0split",
    }
    for _, name in ipairs(refused) do
      for _, command in ipairs { "edit", "split" } do
        reported = nil
        utils.open_name(command, name)
        assert.are.equal("", vim.api.nvim_buf_get_name(0))
        assert.are.equal("", vim.bo.buftype)
        assert.is_truthy(reported:find("Refusing to open", 1, true))
        assert.is_nil(reported:find "%c")
      end
    end
    for _, command in ipairs { "terminal", "silent !true", "let g:octo_name_ran=1 |edit" } do
      assert.is_false(pcall(utils.open_name, command, "x"))
    end
    assert.is_nil(vim.g.octo_name_ran)
    assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(0))
  end)

  it("defines the thread signs with the configured icon", function()
    local config = require "octo.config"
    replace(config.values, "comment_icon", "▎ ")
    require("octo.ui.signs").setup()
    local sign = vim.fn.sign_getdefined("octo_thread_outdated_pending")[1]
    assert.are.equal("▎", vim.trim(sign.text))
    assert.are.equal("OctoYellow", sign.texthl)
  end)

  it("never runs a file extension as an Ex command", function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.g.octo_extension_ran = nil
    utils.set_filetype_from_extension(bufnr, ".x | let g:octo_extension_ran = 1")
    assert.is_nil(vim.g.octo_extension_ran)
    assert.are.equal("", vim.bo[bufnr].filetype)
    utils.set_filetype_from_extension(bufnr, vim.NIL)
    utils.set_filetype_from_extension(bufnr, ".lua")
    assert.are.equal("lua", vim.bo[bufnr].filetype)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("reads git remotes and commits through the git helper", function()
    assert.are.equal("table", type(utils.parse_git_remote()))
    local results = {}
    for _, commit in ipairs { "HEAD", "0000000000000000000000000000000000000000" } do
      utils.commit_exists(commit, function(exists)
        results[commit] = exists
      end)
    end
    assert.is_true(vim.wait(5000, function()
      return vim.tbl_count(results) == 2
    end, 5))
    assert.is_true(results.HEAD)
    assert.is_false(results["0000000000000000000000000000000000000000"])
  end)

  it("reports the gh version through the gateway", function()
    local gh = require "octo.gh"
    gh.run { args = { "--version" }, mode = "sync", scope = "account" }
    assert.are.same({}, fake:probes())
    assert.are.same({ "active@github.com" }, fake:request_accounts())
  end)

  it("does not remember a failed repository lookup", function()
    fake:set_probe("bob@github.com", "repos/o/fresh", "200")
    fake:set_real("bob@github.com", "limited")
    assert.are.equal("", utils.get_repo_id "o/fresh")
    fake:set_real("bob@github.com", "ok")
    assert.is_truthy(utils.get_repo_id("o/fresh"):find("bob@github.com", 1, true))
  end)

  it("keeps the host of a pull request diff buffer for its follow-up reads", function()
    replace(_G, "octo_buffers", {})
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, "octo://o/elsewhere/pull/7/diff")
    vim.api.nvim_set_current_buf(bufnr)
    local polling = require "octo.polling"
    replace(require("octo.config").values.poll, "enabled", false)
    require("octo").create_pull_diff_buffer(
      { id = "x", number = 7, title = "t", diff = "diff --git a/f b/f" },
      "o/elsewhere",
      false,
      "ghe.example"
    )
    assert.are.equal("ghe.example", _G.octo_buffers[bufnr].hostname)
    assert.are.equal("ghe.example", polling.status().buffers[bufnr].hostname)
    polling.untrack_buffer(bufnr)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)
