---@diagnostic disable
local fake_gh = require "tests.fake_gh"

describe("gh account selection:", function()
  local gh = require "octo.gh"
  local queries = require "octo.gh.queries"
  local notify = require "octo.notify"
  local fake
  local original_error
  local errors

  local one_host = {
    { host = "github.com", login = "alice", active = true },
    { host = "github.com", login = "bob", active = false },
  }
  local two_hosts = {
    { host = "github.com", login = "alice", active = true },
    { host = "github.com", login = "bob", active = false },
    { host = "ghe.example", login = "carol", active = true },
    { host = "ghe.example", login = "dave", active = false },
  }
  local repo_query = "query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { id } }"
  local mutation = 'mutation { addComment(input: { subjectId: "x", body: "query { viewer }" }) { clientMutationId } }'

  local function install(accounts)
    fake = fake_gh.install(accounts)
  end

  local function wait_until(condition)
    assert.is_true(vim.wait(5000, condition, 5))
  end

  ---Start an asynchronous read and record every callback it makes.
  local function start_read(repo, opts, query)
    local owner, name = repo:match "(.+)/(.+)"
    local results = {}
    gh.api.graphql {
      query = query or repo_query,
      fields = { owner = owner, name = name },
      opts = vim.tbl_extend("force", {
        cb = function(stdout, stderr, status)
          results[#results + 1] = { stdout = stdout, stderr = stderr, status = status }
        end,
      }, opts or {}),
    }
    return results
  end

  local function read(repo, opts, query)
    local results = start_read(repo, opts, query)
    wait_until(function()
      return #results > 0
    end)
    vim.wait(30)
    assert.are.equal(1, #results)
    return results[1]
  end

  local function advance_clock(milliseconds)
    local original = vim.uv.hrtime
    vim.uv.hrtime = function()
      return original() + milliseconds * 1e6
    end
    return function()
      vim.uv.hrtime = original
    end
  end

  before_each(function()
    require("octo.gh.fragments").setup()
    queries.setup()
    errors = {}
    original_error = notify.error
    notify.error = function(message)
      errors[#errors + 1] = message
    end
  end)

  after_each(function()
    notify.error = original_error
    fake:uninstall()
  end)

  describe("preference order", function()
    it("keeps the active account when it can see the repository", function()
      install(one_host)
      fake:set_probe("active@github.com", "repos/o/public", "200")
      fake:set_probe("bob@github.com", "repos/o/public", "200")

      assert.are.equal(0, read("o/public").status)
      assert.are.same({ "active@github.com repos/o/public" }, fake:probes())
      assert.are.same({ "active@github.com" }, fake:request_accounts())
    end)

    it("runs the read once, as the account that can see the repository", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")

      local result = read "o/private"
      assert.are.equal("bob@github.com", vim.json.decode(result.stdout).data.account)
      assert.are.same({ "active@github.com repos/o/private", "bob@github.com repos/o/private" }, fake:probes())
      assert.are.same({ "bob@github.com" }, fake:request_accounts())
    end)

    it("tries accounts on the same host before other hosts", function()
      install(two_hosts)
      fake:set_probe("active@ghe.example", "repos/o/elsewhere", "200")

      assert.are.equal("active@ghe.example", vim.json.decode(read("o/elsewhere").stdout).data.account)
      assert.are.same({
        "active@github.com repos/o/elsewhere",
        "bob@github.com repos/o/elsewhere",
        "active@ghe.example repos/o/elsewhere",
      }, fake:probes())
    end)

    it("puts an enterprise account's token where gh reads it", function()
      install(two_hosts)
      fake:set_probe("dave@ghe.example", "repos/o/deep", "200")
      assert.are.equal("dave@ghe.example", vim.json.decode(read("o/deep").stdout).data.account)
    end)

    it("restricts an explicit host to its own accounts", function()
      install(two_hosts)
      fake:set_probe("active@ghe.example", "repos/o/elsewhere", "200")

      read("o/elsewhere", { hostname = "github.com" })
      assert.are.same({ "active@github.com repos/o/elsewhere", "bob@github.com repos/o/elsewhere" }, fake:probes())
      assert.are.same({ "active@github.com" }, fake:request_accounts())
    end)

    it("does not probe when there is only one account to use", function()
      install { one_host[1] }
      read "o/any"
      assert.are.same({}, fake:probes())
      assert.are.same({ "active@github.com" }, fake:request_accounts())
    end)

    it("uses the logged-in host when the default host is unknown to gh", function()
      install(one_host)
      require("octo.config").values.github_hostname = "ssh-alias"
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      assert.are.equal("bob@github.com", vim.json.decode(read("o/private").stdout).data.account)
    end)
  end)

  describe("cache", function()
    it("answers follow-up reads without probing, whatever the case or explicit host", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      read "o/private"
      fake:clear_calls()

      read "O/Private"
      read("o/private", { hostname = "github.com" })
      local output = gh.api.get { "/repos/o/private/issues", opts = { mode = "sync" } }
      assert.are.equal("bob@github.com", vim.json.decode(output).data.account)
      assert.are.equal(3, #fake:calls())
      assert.are.same({ "bob@github.com", "bob@github.com", "bob@github.com" }, fake:request_accounts())
    end)

    it("shares account discovery and probes between concurrent reads", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      local reads = { start_read "o/private", start_read "O/private", start_read "o/private" }
      wait_until(function()
        return #reads[1] == 1 and #reads[2] == 1 and #reads[3] == 1
      end)
      assert.are.same({ "bob@github.com", "bob@github.com", "bob@github.com" }, fake:request_accounts())
      -- One account list, one token and one probe per account, then the three reads.
      assert.are.equal(2, #fake:probes())
      assert.are.equal(7, #fake:calls())
    end)

    it("lets a synchronous read join a probe that is already running", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      local first, second = start_read "o/private", start_read "o/private"
      local output = gh.api.get { "repos/o/private", opts = { mode = "sync" } }
      assert.are.equal("bob@github.com", vim.json.decode(output).data.account)
      wait_until(function()
        return #first == 1 and #second == 1
      end)
      assert.are.same({ "active@github.com repos/o/private", "bob@github.com repos/o/private" }, fake:probes())
      assert.are.same({ "bob@github.com", "bob@github.com", "bob@github.com" }, fake:request_accounts())
    end)

    it("forgets everything when gh's hosts file changes", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      read "o/private"
      fake:clear_calls()
      fake:set_accounts {
        { host = "github.com", login = "alice", active = false },
        { host = "github.com", login = "bob", active = true },
      }
      fake:set_probe("active@github.com", "repos/o/private", "200")
      fake:rewrite_hosts_file "switched to bob"

      read "o/private"
      assert.are.same({ "active@github.com repos/o/private" }, fake:probes())
      assert.are.same({ "active@github.com" }, fake:request_accounts())
    end)

    it("forgets everything when gh_env changes", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      read "o/private"
      fake:clear_calls()
      fake:set_env { https_proxy = "http://proxy.invalid" }
      read "o/private"
      assert.are.equal(2, #fake:probes())
    end)

    it("notices an account switch even when gh's hosts file cannot be watched", function()
      install(one_host)
      vim.fn.delete(fake.dir .. "/hosts.yml")
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      read "o/private"
      fake:clear_calls()
      read "o/private"
      assert.are.equal(1, #fake:calls())

      fake:set_accounts {
        { host = "github.com", login = "alice", active = false },
        { host = "github.com", login = "bob", active = true },
      }
      fake:set_probe("active@github.com", "repos/o/private", "200")
      fake:clear_calls()
      local restore_clock = advance_clock(61 * 1000)
      local ok, late = pcall(read, "o/private")
      restore_clock()
      assert.is_true(ok)
      assert.are.equal("active@github.com", vim.json.decode(late.stdout).data.account)
    end)

    for _, answer in ipairs { "limited", "offline", "500" } do
      it("does not mistake an inconclusive probe for missing access: " .. answer, function()
        install(one_host)
        fake:set_probe("active@github.com", "repos/o/repo", answer)
        fake:set_probe("bob@github.com", "repos/o/repo", "200")
        read "o/repo"
        assert.are.same({ "active@github.com" }, fake:request_accounts())

        fake:set_probe("active@github.com", "repos/o/repo", "200")
        read "o/repo"
        assert.are.same({ "active@github.com repos/o/repo", "active@github.com repos/o/repo" }, fake:probes())
      end)
    end

    it("does not mistake a timeout for missing access", function()
      install(one_host)
      local config = require "octo.config"
      config.values.timeout = 400
      fake:set_probe("active@github.com", "repos/o/repo", "hang")
      fake:set_probe("bob@github.com", "repos/o/repo", "200")
      read "o/repo"
      read "o/repo"
      assert.are.same({ "active@github.com", "active@github.com" }, fake:request_accounts())
      assert.are.same({ "active@github.com repos/o/repo", "active@github.com repos/o/repo" }, fake:probes())
    end)

    it("does not hold up the caller of an asynchronous read", function()
      install(one_host)
      require("octo.config").values.timeout = 400
      fake:set_probe("active@github.com", "repos/o/repo", "hang")
      local started = vim.uv.hrtime()
      local results = start_read "o/repo"
      assert.is_true(vim.uv.hrtime() - started < 200 * 1e6)
      assert.are.same({}, results)
      wait_until(function()
        return #results == 1
      end)
    end)

    for _, answer in ipairs { "401", "403", "404" } do
      it("accepts a definite denial: " .. answer, function()
        install(one_host)
        fake:set_probe("active@github.com", "repos/o/repo", answer)
        fake:set_probe("bob@github.com", "repos/o/repo", "200")
        read "o/repo"
        assert.are.same({ "bob@github.com" }, fake:request_accounts())
      end)
    end

    it("runs as the active account when nobody has access, and asks again soon", function()
      install(one_host)
      fake:set_real("active@github.com", "denied")
      local result = read "o/hidden"
      assert.are.equal(1, result.status)
      assert.is_truthy(result.stderr:find("Could not resolve to a Repository", 1, true))
      read "o/hidden"
      assert.are.equal(2, #fake:probes())
      assert.are.same({ "active@github.com", "active@github.com" }, fake:request_accounts())

      fake:set_probe("bob@github.com", "repos/o/hidden", "200")
      local restore_clock = advance_clock(61 * 1000)
      local ok, late = pcall(read, "o/hidden")
      restore_clock()
      assert.is_true(ok)
      assert.are.equal("bob@github.com", vim.json.decode(late.stdout).data.account)
    end)
  end)

  describe("a stale association", function()
    before_each(function()
      install(one_host)
      fake:set_probe("active@github.com", "repos/o/repo", "200")
      read "o/repo"
      fake:clear_calls()
      fake:set_real("active@github.com", "denied")
    end)

    it("is replaced and the read replayed once as the other account", function()
      fake:set_probe("active@github.com", "repos/o/repo", "404")
      fake:set_probe("bob@github.com", "repos/o/repo", "200")
      assert.are.equal("bob@github.com", vim.json.decode(read("o/repo").stdout).data.account)
      assert.are.same({ "active@github.com", "bob@github.com" }, fake:request_accounts())
    end)

    it("is not replayed twice", function()
      fake:set_probe("active@github.com", "repos/o/repo", "404")
      fake:set_probe("bob@github.com", "repos/o/repo", "200")
      fake:set_real("bob@github.com", "denied")
      assert.are.equal(1, read("o/repo").status)
      assert.are.same({ "active@github.com", "bob@github.com" }, fake:request_accounts())
    end)

    it("is not replayed as the same account", function()
      assert.are.equal(1, read("o/repo").status)
      assert.are.same({ "active@github.com repos/o/repo" }, fake:probes())
      assert.are.same({ "active@github.com" }, fake:request_accounts())
    end)

    it("is dropped but not replayed once output was streamed", function()
      fake:set_probe("active@github.com", "repos/o/repo", "404")
      fake:set_probe("bob@github.com", "repos/o/repo", "200")
      assert.are.equal(1, read("o/repo", { stream_cb = function() end }).status)
      assert.are.same({ "active@github.com" }, fake:request_accounts())
      read "o/repo"
      assert.are.same({ "active@github.com", "bob@github.com" }, fake:request_accounts())
    end)

    it("is replayed for synchronous reads too", function()
      fake:set_probe("active@github.com", "repos/o/repo", "404")
      fake:set_probe("bob@github.com", "repos/o/repo", "200")
      local output, _, status = gh.api.get { "repos/o/repo/labels", opts = { mode = "sync" } }
      assert.are.equal(0, status)
      assert.are.equal("bob@github.com", vim.json.decode(output).data.account)
    end)

    for _, failure in ipairs { "limited", "no-issue" } do
      it("is kept after a failure that is not about access: " .. failure, function()
        fake:set_real("active@github.com", failure)
        assert.are.equal(1, read("o/repo").status)
        assert.are.same({}, fake:probes())
        assert.are.same({ "active@github.com" }, fake:request_accounts())
      end)
    end
  end)

  describe("reads without a repository", function()
    before_each(function()
      install(one_host)
    end)

    it("use the active account when declared account-scoped", function()
      gh.api.get { "/notifications", opts = { mode = "sync", scope = "account" } }
      assert.are.same({}, fake:probes())
      assert.are.same({ "active@github.com" }, fake:request_accounts())
      assert.are.same({}, errors)
    end)

    it("are reported when nobody declared a scope", function()
      gh.api.graphql { query = "query { node(id: 1) { id } }", opts = { mode = "sync" } }
      assert.are.same({ "active@github.com" }, fake:request_accounts())
      assert.is_truthy(errors[1]:find("opts.scope", 1, true))
    end)

    it("are not account-scoped when they name a repository", function()
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      gh.api.get { "/repos/o/private/pulls", opts = { mode = "sync", scope = "account" } }
      assert.are.same({ "bob@github.com" }, fake:request_accounts())
      assert.is_truthy(errors[1]:find("o/private", 1, true))
    end)

    it("stay on the active account when they prepare a mutation", function()
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      gh.api.get { "/repos/o/private", opts = { mode = "sync", scope = "mutation-preflight" } }
      assert.are.same({ "active@github.com" }, fake:request_accounts())
      assert.are.same({}, fake:probes())
      assert.are.same({}, errors)
    end)

    it("follow a declared repository", function()
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      gh.api.graphql {
        query = queries.comment_url,
        f = { id = "x" },
        opts = { mode = "sync", scope = { repo = "o/private" } },
      }
      assert.are.same({ "bob@github.com" }, fake:request_accounts())
    end)

    it("follow search qualifiers and need an account that sees all of them", function()
      local function search(prompt)
        fake:clear_calls()
        gh.api.graphql { query = queries.search_count, fields = { prompt = prompt }, opts = { mode = "sync" } }
        return fake:request_accounts()[1]
      end
      fake:set_probe("bob@github.com", "repos/o/one", "200")
      fake:set_probe("bob@github.com", "repos/o/two", "200")
      fake:set_probe("active@github.com", "repos/o/three", "200")
      fake:set_probe("bob@github.com", "user/memberships/orgs/acme", "200")
      assert.are.equal("bob@github.com", search "is:pr repo:o/one repo:o/two")
      assert.are.equal("active@github.com", search "repo:o/one repo:o/three")
      assert.are.equal("bob@github.com", search "org:acme is:issue")
      assert.are.equal("active@github.com", search "org:public-org is:issue")
      assert.are.equal("active@github.com", search "flaky test")
      assert.are.same({}, fake:probes())
      assert.are.same({}, errors)
    end)
  end)

  describe("mutations", function()
    before_each(function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      read "o/private"
      fake:clear_calls()
    end)

    it("run once as the active account after a read used another one", function()
      gh.api.graphql { query = mutation, opts = { mode = "sync" } }
      gh.api.post { "/repos/o/private/issues", f = { title = "t" }, opts = { mode = "sync" } }
      gh.api { "/repos/o/private/issues", f = { title = "t" }, opts = { mode = "sync" } }
      gh.issue.edit { 1, repo = "o/private", opts = { mode = "sync" } }
      gh.run { args = { "pr", "merge", 1, "--repo", "o/private" }, mode = "sync" }
      assert.are.equal(5, #fake:calls())
      for _, call in ipairs(fake:calls()) do
        assert.are.equal("active@github.com", call.account)
      end
    end)

    it("are never retried", function()
      fake:set_real("active@github.com", "denied")
      local callbacks = 0
      gh.api.graphql {
        query = mutation,
        opts = {
          cb = function(_, _, status)
            callbacks = callbacks + 1
            assert.are.equal(1, status)
          end,
        },
      }
      wait_until(function()
        return callbacks > 0
      end)
      vim.wait(100)
      assert.are.equal(1, callbacks)
      assert.are.equal(1, #fake:calls())
    end)

    it("that used to bypass the gateway run once as the active account", function()
      local utils = require "octo.utils"
      local original_info, original_get_buffer = utils.info, utils.get_current_buffer
      utils.info = function() end
      utils.get_current_buffer = function()
        return {
          repo = "o/private",
          isRepo = function()
            return true
          end,
        }
      end
      utils.merge_pr(7)
      utils.fork_repo()
      utils.info, utils.get_current_buffer = original_info, original_get_buffer
      wait_until(function()
        return #fake:requests() == 2
      end)
      assert.are.same({ "active@github.com", "active@github.com" }, fake:request_accounts())
      assert.are.same({}, fake:probes())
      local commands = vim.tbl_map(function(call)
        return call.args
      end, fake:requests())
      table.sort(commands)
      assert.is_truthy(commands[1]:match "^pr merge 7 ")
      assert.are.equal("repo fork o/private --clone=false", commands[2])
    end)

    it("take nothing but the host from an authentication context", function()
      local context
      gh.get_auth_context(nil, function(result)
        context = result
      end, "o/private")
      wait_until(function()
        return context ~= nil
      end)
      assert.are.equal("token-bob@github.com", context.token)
      fake:clear_calls()
      gh.api.graphql { query = mutation, opts = { mode = "sync", auth_context = context } }
      assert.are.same({ "active@github.com" }, fake:request_accounts())
      assert.are.equal(1, #fake:calls())

      fake:clear_calls()
      context = { hostname = "ghe.example", token = "token-dave@ghe.example", env = {} }
      gh.api.graphql { query = mutation, opts = { mode = "sync", auth_context = context } }
      assert.are.same({ "active@ghe.example" }, fake:request_accounts())
    end)
  end)

  describe("transports", function()
    before_each(function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
    end)

    it("run the request that was classified, even if the caller reuses its tables", function()
      local args = { "api", "--method", "GET", "repos/o/private" }
      local headers = { "Accept: application/json" }
      local finished = false
      gh.run {
        args = args,
        headers = headers,
        cb = function()
          finished = true
        end,
      }
      args[3] = "DELETE"
      headers[1] = "X-HTTP-Method-Override: DELETE"
      wait_until(function()
        return finished
      end)
      assert.are.equal(1, #fake:requests())
      assert.is_nil(fake:requests()[1].args:find("DELETE", 1, true))
    end)

    it("stream and paginate as the resolved account", function()
      local streamed, callbacks = {}, 0
      gh.api.graphql {
        query = repo_query,
        fields = { owner = "o", name = "private" },
        paginate = true,
        opts = {
          stream_cb = function(data)
            streamed[#streamed + 1] = data
          end,
          cb = function()
            callbacks = callbacks + 1
          end,
        },
      }
      wait_until(function()
        return callbacks > 0 and #streamed > 0
      end)
      assert.are.equal("bob@github.com", vim.json.decode(streamed[1]).data.account)
      assert.are.equal(1, callbacks)
    end)

    it("slurp as the resolved account", function()
      local output = gh.api.get { "/repos/o/private/pulls", paginate = true, slurp = true, opts = { mode = "sync" } }
      assert.are.same({ { data = { account = "bob@github.com" } } }, vim.json.decode(output))
      assert.is_nil(fake:requests()[1].args:find("--slurp", 1, true))
    end)

    it("send raw gh.run reads and subcommands to the resolved account", function()
      gh.run { args = { "api", "--method", "GET", "repos/o/private/pulls" }, mode = "sync" }
      gh.pr.list { repo = "o/private", opts = { mode = "sync" } }
      gh.run { args = { "api", "-X", "GET", "repos/o/private/zip" }, mode = "sync", raw_output = true }
      assert.are.same({ "bob@github.com", "bob@github.com", "bob@github.com" }, fake:request_accounts())
    end)

    it("keep raw output byte-exact", function()
      fake:set_real("bob@github.com", "binary")
      local expected = "PK\0\r\n\n\255\n"
      local output, _, status = gh.api.get {
        "/repos/o/private/actions/runs/1/logs",
        opts = { mode = "sync", raw_output = true },
      }
      assert.are.equal(0, status)
      assert.are.equal(expected, output)
      local received
      gh.api.get {
        "/repos/o/private/actions/runs/1/logs",
        paginate = true,
        opts = {
          raw_output = true,
          cb = function(stdout)
            received = stdout
          end,
        },
      }
      wait_until(function()
        return received ~= nil
      end)
      assert.are.equal(expected, received)
    end)

    it("use curl with the resolved account's token, kept out of every argument list", function()
      if vim.fn.executable "curl" ~= 1 then
        pending "curl is unavailable"
        return
      end
      local result = read("o/private", {}, queries.pull_request_rulesets)
      assert.are.equal("curl:bob@github.com", vim.json.decode(result.stdout).data.account)
      fake:break_curl()
      result = read("o/private", {}, queries.pull_request_rulesets)
      assert.are.equal("bob@github.com", vim.json.decode(result.stdout).data.account)
      for _, call in ipairs(fake:calls()) do
        assert.is_nil(call.args:find("token-", 1, true))
      end
    end)
  end)

  describe("credentials", function()
    for _, variable in ipairs { "GH_TOKEN", "GITHUB_TOKEN" } do
      it("do not let " .. variable .. " stand in for every account", function()
        install {
          { host = "github.com", login = "alice", active = true },
          { host = "github.com", login = "alice", active = false },
          { host = "github.com", login = "bob", active = false },
        }
        fake:set_env { [variable] = "token-environment@github.com" }
        fake:set_probe("bob@github.com", "repos/o/private", "200")
        read "o/private"
        assert.are.same({
          "environment@github.com repos/o/private",
          "alice@github.com repos/o/private",
          "bob@github.com repos/o/private",
        }, fake:probes())
        fake:clear_calls()
        gh.api.graphql { query = mutation, opts = { mode = "sync" } }
        assert.are.same({ "environment@github.com" }, fake:request_accounts())
      end)
    end

    it("ignore a token exported to Neovim, which gh commands do not receive either", function()
      install(one_host)
      local original = vim.env.GH_TOKEN
      vim.env.GH_TOKEN = "token-stray@github.com"
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      local ok, result = pcall(read, "o/private")
      vim.env.GH_TOKEN = original
      assert.is_true(ok)
      assert.are.equal("bob@github.com", vim.json.decode(result.stdout).data.account)
      for _, call in ipairs(fake:calls()) do
        assert.are_not.equal("stray@github.com", call.account)
      end
    end)

    it("are discovered without refreshing them where gh allows it", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      read "o/private"
      for _, call in ipairs(fake:calls()) do
        local command = call.args:match "^auth (%a+)"
        if command then
          assert.is_true(command == "status" or command == "token")
          assert.is_truthy(call.args:find("--no-refresh", 1, true))
        end
      end
    end)

    for _, missing in ipairs { { "no-refresh" }, { "no-refresh", "json" } } do
      it("are found with an older gh lacking --" .. table.concat(missing, " and --"), function()
        install(one_host)
        for _, feature in ipairs(missing) do
          fake:remove_feature(feature)
        end
        fake:set_probe("bob@github.com", "repos/o/private", "200")
        assert.are.equal("bob@github.com", vim.json.decode(read("o/private").stdout).data.account)
      end)
    end
  end)

  describe("load identity", function()
    local function get_context(hostname, repo)
      local context
      gh.get_auth_context(hostname, function(result)
        assert.is_nil(context)
        context = result
      end, repo)
      wait_until(function()
        return context ~= nil
      end)
      return context
    end

    it("fingerprints the account and records the host that can see the repository", function()
      install(two_hosts)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      fake:set_probe("active@ghe.example", "repos/o/elsewhere", "200")

      local private = get_context(nil, "o/private")
      assert.are.equal("github.com", private.hostname)
      assert.are.equal(vim.fn.sha256 "token-bob@github.com", private.fingerprint)
      local elsewhere = get_context(nil, "o/elsewhere")
      assert.are.equal("ghe.example", elsewhere.hostname)
      assert.are.equal(vim.fn.sha256 "token-active@ghe.example", elsewhere.fingerprint)
      assert.are.equal(vim.fn.sha256 "token-active@github.com", get_context(nil).fingerprint)
    end)

    it("pins every read of a load and never replays one of them alone", function()
      install(one_host)
      fake:set_probe("bob@github.com", "repos/o/private", "200")
      local context = get_context(nil, "o/private")
      fake:clear_calls()
      assert.are.equal(0, read("o/private", { auth_context = context }).status)
      assert.are.same({ "bob@github.com" }, fake:request_accounts())
      assert.are.equal(1, #fake:calls())

      fake:set_real("bob@github.com", "denied")
      fake:set_probe("bob@github.com", "repos/o/private", "404")
      fake:set_probe("active@github.com", "repos/o/private", "200")
      fake:clear_calls()
      assert.are.equal(1, read("o/private", { auth_context = context }).status)
      assert.are.equal(1, #fake:calls())

      local restore_clock = advance_clock(61 * 1000)
      local ok, renewed = pcall(get_context, nil, "o/private")
      restore_clock()
      assert.is_true(ok)
      assert.are.equal(vim.fn.sha256 "token-active@github.com", renewed.fingerprint)
    end)

    it("points a pinned subcommand at the host of its load", function()
      install(two_hosts)
      local context = { hostname = "ghe.example", token = "token-dave@ghe.example", env = {} }
      gh.pr.list { repo = "o/elsewhere", opts = { mode = "sync", auth_context = context } }
      assert.are.same({ "dave@ghe.example" }, fake:request_accounts())
    end)

    it("loads a hostless buffer from the host that has the repository", function()
      install(two_hosts)
      fake:set_probe("active@ghe.example", "repos/o/elsewhere", "200")
      local octo = require "octo"
      local original_load = octo.load
      local loaded
      octo.load = function(repo, _, _, hostname, _, opts)
        loaded = { repo = repo, hostname = hostname, context = opts.auth_context }
      end
      local bufnr = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(bufnr, "octo://o/elsewhere/issue/7")
      octo.load_buffer { bufnr = bufnr }
      local found = vim.wait(5000, function()
        return loaded ~= nil
      end)
      octo.load = original_load
      vim.api.nvim_buf_delete(bufnr, { force = true })
      assert.is_true(found)
      assert.are.equal("ghe.example", loaded.hostname)
      assert.are.equal(vim.fn.sha256 "token-active@ghe.example", loaded.context.fingerprint)
    end)
  end)
end)
