describe("GitHub HTTP transport", function()
  local gh
  local config
  local original_system
  local original_gh_cmd
  local original_gh_env
  local original_timeout
  local completions
  local calls
  local temporary_command
  local temporary_token_output

  -- These tests cover the transport, so gh always reports that no other account is logged in.
  local function answer_account_discovery(argv, callback)
    if argv[2] == "auth" and argv[3] == "status" then
      callback { code = 0, stdout = '{"hosts":{}}', stderr = "" }
      return { kill = function() end }
    end
  end

  local function install_system_stub()
    calls = {}
    completions = {}
    vim.system = function(argv, opts, callback)
      local discovery = answer_account_discovery(argv, callback)
      if discovery then
        return discovery
      end
      calls[#calls + 1] = { argv = argv, opts = opts }
      completions[#completions + 1] = callback
      return { kill = function() end }
    end
  end

  local function wait_for_call(index)
    assert.is_true(vim.wait(1000, function()
      return calls[index] ~= nil
    end))
    return calls[index]
  end

  local function complete_system(index, result)
    wait_for_call(index)
    completions[index](result)
  end

  local function make_fallback_command()
    temporary_command = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      'if [ "$1" = "auth" ] && [ "$2" = "status" ]; then echo "Logged in to github.com as octo-test"; exit 0; fi',
      'printf \'{"data":{"fallback":true}}\\n\'',
    }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command
  end

  before_each(function()
    gh = require "octo.gh"
    config = require "octo.config"
    original_system = vim.system
    original_gh_cmd = config.values.gh_cmd
    original_gh_env = config.values.gh_env
    original_timeout = config.values.timeout
    -- A configuration of its own keeps each test from seeing accounts discovered earlier.
    config.values.gh_env = { GH_CONFIG_DIR = vim.fn.tempname() }
    temporary_command = nil
    temporary_token_output = nil
    install_system_stub()
  end)

  after_each(function()
    vim.system = original_system
    config.values.gh_cmd = original_gh_cmd
    config.values.gh_env = original_gh_env
    config.values.timeout = original_timeout
    if temporary_command and vim.fn.filereadable(temporary_command) == 1 then
      vim.fn.delete(temporary_command)
    end
    if temporary_token_output and vim.fn.filereadable(temporary_token_output) == 1 then
      vim.fn.delete(temporary_token_output)
    end
  end)

  it("resolves a fresh authenticated context when the active account changes", function()
    local hostname = "octo-account-switch.example"
    local contexts = {}
    gh.get_auth_context(hostname, function(context)
      contexts[#contexts + 1] = context
    end)
    complete_system(1, { code = 0, stdout = "account-a-token\n", stderr = "" })
    assert.is_true(vim.wait(100, function()
      return #contexts == 1
    end))

    gh.get_auth_context(hostname, function(context)
      contexts[#contexts + 1] = context
    end)
    assert.are.same({ original_gh_cmd, "auth", "token", "--hostname", hostname }, calls[2].argv)
    complete_system(2, { code = 0, stdout = "account-b-token\n", stderr = "" })
    assert.is_true(vim.wait(100, function()
      return #contexts == 2
    end))

    assert.are.same("account-a-token", contexts[1].token)
    assert.are.same("account-b-token", contexts[2].token)
    assert.are_not.same(contexts[1].fingerprint, contexts[2].fingerprint)
  end)

  it("uses the gh token once per host and sends GraphQL over compressed HTTP/2", function()
    if vim.fn.executable "curl" ~= 1 then
      pending "curl is unavailable"
      return
    end

    local hostname = "octo-http-test.example"
    local received = {}
    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = hostname,
        cb = function(output, stderr, status)
          received[#received + 1] = { output = output, stderr = stderr, status = status }
        end,
      },
    }

    assert.are.same({ original_gh_cmd, "auth", "token", "--hostname", hostname }, wait_for_call(1).argv)
    complete_system(1, { code = 0, stdout = "secret-test-token\n", stderr = "" })
    assert.is_true(vim.wait(100, function()
      return #calls == 2
    end))

    local curl_call = calls[2]
    assert.are.same("curl", curl_call.argv[1])
    assert.is_true(curl_call.opts.stdin:find("http2", 1, true) ~= nil)
    assert.is_true(curl_call.opts.stdin:find("compressed", 1, true) ~= nil)
    assert.are.same("-q", curl_call.argv[2])
    assert.is_true(curl_call.opts.stdin:find("secret-test-token", 1, true) ~= nil)
    assert.is_true(curl_call.opts.stdin:find("data-binary", 1, true) ~= nil)
    assert.is_nil(table.concat(curl_call.argv, " "):find("secret-test-token", 1, true))
    assert.is_nil(table.concat(curl_call.argv, " "):find("octo", 1, true))
    assert.is_true(curl_call.opts.stdin:find("https://octo-http-test.example/api/graphql", 1, true) ~= nil)
    assert.is_true(curl_call.opts.stdin:find("data%-binary = ", 1) ~= nil)
    assert.is_true(curl_call.opts.stdin:find("octo", 1, true) ~= nil)
    assert.is_true(curl_call.opts.stdin:find("number", 1, true) ~= nil)

    complete_system(2, {
      code = 0,
      stdout = vim.json.encode { data = { issue = { number = 7 } } },
      stderr = "",
    })
    assert.is_true(vim.wait(100, function()
      return #received == 1
    end))
    assert.are.same(0, received[1].status)
    assert.are.same({ data = { issue = { number = 7 } } }, vim.json.decode(received[1].output))

    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = hostname,
        cb = function(output, stderr, status)
          received[#received + 1] = { output = output, stderr = stderr, status = status }
        end,
      },
    }
    assert.are.same(3, #calls)
    complete_system(3, { code = 0, stdout = vim.json.encode { data = { viewer = { login = "octo-test" } } } })
    assert.is_true(vim.wait(100, function()
      return #received == 2
    end))
  end)

  it("uses curl for the full fast pull-request details query", function()
    if vim.fn.executable "curl" ~= 1 then
      pending "curl is unavailable"
      return
    end

    make_fallback_command()
    local completed = false
    gh.api.graphql {
      query = string.format(require("octo.gh.queries").pull_request_fast_full, ""),
      fields = { owner = "octo", name = "repo", number = 7, timelineCount = 10 },
      jq = ".",
      opts = {
        hostname = "github.com",
        auth_context = {
          hostname = "github.com",
          token = "fixed-token",
          fingerprint = "fixed-fingerprint",
          env = {},
        },
        cb = function()
          completed = true
        end,
      },
    }

    assert.is_true(vim.wait(1000, function()
      return #calls > 0 or completed
    end))
    assert.are.same("curl", calls[1] and calls[1].argv[1])
    assert.is_true(calls[1].opts.stdin:find("fixed-token", 1, true) ~= nil)
    complete_system(1, { code = 0, stdout = '{"data":{}}', stderr = "" })
    assert.is_true(vim.wait(100, function()
      return completed
    end))
  end)

  it("uses GitHub, GitHub Enterprise Cloud, and GHES API endpoint shapes", function()
    if vim.fn.executable "curl" ~= 1 then
      pending "curl is unavailable"
      return
    end

    local received = 0
    gh.api.get {
      "/repos/octo/repo/pulls/7",
      opts = {
        hostname = "github.com",
        cb = function(output, stderr, status)
          received = received + 1
          assert.are.same(0, status)
          assert.are.same({ ok = true }, vim.json.decode(output))
        end,
      },
    }
    complete_system(1, { code = 0, stdout = "github-token\n" })
    assert.is_true(vim.wait(100, function()
      return #calls == 2
    end))
    assert.is_true(calls[2].opts.stdin:find("https://api.github.com/repos/octo/repo/pulls/7", 1, true) ~= nil)
    complete_system(2, { code = 0, stdout = '{"ok":true}' })
    assert.is_true(vim.wait(100, function()
      return received == 1
    end))

    gh.api.get {
      "/repos/octo/repo/pulls/7",
      opts = {
        hostname = "octo-ghes.example",
        cb = function(output, stderr, status)
          received = received + 1
          assert.are.same(0, status)
        end,
      },
    }
    complete_system(3, { code = 0, stdout = "ghes-token\n" })
    assert.is_true(vim.wait(100, function()
      return #calls == 4
    end))
    assert.is_true(calls[4].opts.stdin:find("https://octo-ghes.example/api/v3/repos/octo/repo/pulls/7", 1, true) ~= nil)
    complete_system(4, { code = 0, stdout = '{"ok":true}' })
    assert.is_true(vim.wait(100, function()
      return received == 2
    end))

    gh.api.get {
      "/repos/octo/repo/pulls/7",
      opts = {
        hostname = "tenant.ghe.com",
        cb = function(output, stderr, status)
          received = received + 1
          assert.are.same(0, status)
          assert.are.same({ ok = true }, vim.json.decode(output))
        end,
      },
    }
    complete_system(5, { code = 0, stdout = "ghec-token\n" })
    assert.is_true(vim.wait(100, function()
      return #calls == 6
    end))
    assert.is_true(calls[6].opts.stdin:find("https://api.tenant.ghe.com/repos/octo/repo/pulls/7", 1, true) ~= nil)
    complete_system(6, { code = 0, stdout = '{"ok":true}' })
    assert.is_true(vim.wait(100, function()
      return received == 3
    end))

    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = "tenant.ghe.com",
        cb = function(output, stderr, status)
          received = received + 1
          assert.are.same(0, status)
          assert.are.same({ data = { ok = true } }, vim.json.decode(output))
        end,
      },
    }
    assert.is_true(vim.wait(100, function()
      return #calls == 7
    end))
    assert.is_true(calls[7].opts.stdin:find("https://api.tenant.ghe.com/graphql", 1, true) ~= nil)
    complete_system(7, { code = 0, stdout = '{"data":{"ok":true}}' })
    assert.is_true(vim.wait(100, function()
      return received == 4
    end))
  end)

  it("matches gh final-newline handling for raw diff responses", function()
    for index, suffix in ipairs { "\n", "\n\n" } do
      local diff = "diff --git a/file b/file\n@@ -1 +1 @@\n-old\n+new" .. suffix
      local expected_diff = diff:sub(1, -2)
      local received
      gh.api.get {
        "/repos/octo/repo/pulls/7",
        opts = {
          hostname = "github.com",
          headers = { "Accept: application/vnd.github.v3.diff" },
          auth_context = { hostname = "github.com", token = "", env = {} },
          cb = function(output, stderr, status)
            assert.are.same(0, status)
            received = output
          end,
        },
      }

      assert.are.same("curl", calls[index].argv[1])
      assert.is_true(calls[index].opts.stdin:find('header = "Accept: application/vnd.github.v3.diff"', 1, true) ~= nil)
      assert.is_nil(calls[index].opts.stdin:find("application/vnd.github.v3+json", 1, true))
      complete_system(index, { code = 0, stdout = diff, stderr = "" })
      assert.is_true(vim.wait(100, function()
        return received ~= nil
      end))

      assert.are.same(expected_diff, received)
    end
  end)

  it("keeps mutations and unlisted GraphQL reads out of the curl transport", function()
    make_fallback_command()
    local completed = 0
    for _, query in ipairs {
      "mutation { addComment(input: {}) { clientMutationId } }",
      "query { viewer { login } }",
    } do
      gh.api.graphql {
        query = query,
        fields = {},
        jq = ".",
        opts = {
          hostname = "octo-unlisted-query.example",
          scope = "account",
          cb = function()
            completed = completed + 1
          end,
        },
      }
    end

    assert.is_true(vim.wait(2000, function()
      return completed == 2
    end))
    assert.are.same(0, #calls)
  end)

  it("refreshes a rejected token once before falling back to gh", function()
    make_fallback_command()
    local loaded
    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = "octo-expired-token.example",
        cb = function(output)
          loaded = output
        end,
      },
    }
    complete_system(1, { code = 0, stdout = "expired-token" })
    assert.is_true(vim.wait(100, function()
      return #calls == 2
    end))
    complete_system(2, { code = 22, stdout = '{"message":"Bad credentials"}', stderr = "HTTP 401" })
    assert.is_true(vim.wait(100, function()
      return #calls == 3
    end))
    complete_system(3, { code = 0, stdout = "refreshed-token" })
    assert.is_true(vim.wait(100, function()
      return #calls == 4
    end))
    assert.is_true(calls[4].opts.stdin:find("refreshed-token", 1, true) ~= nil)
    complete_system(4, { code = 22, stdout = '{"message":"Bad credentials"}', stderr = "HTTP 401" })

    assert.is_true(vim.wait(2000, function()
      return loaded ~= nil
    end))
    assert.are.same('{"data":{"fallback":true}}', vim.trim(loaded))
    assert.are.same(4, #calls)
  end)

  it("uses gh_env for curl and refreshes cached tokens when gh_env changes", function()
    local hostname = "octo-proxy-env.example"
    local received = 0
    config.values.gh_env = { https_proxy = "http://proxy-one", OCTO_AUTH_CONTEXT = "one" }
    local function request()
      gh.api.graphql {
        query = require("octo.gh.queries").discussion_fast,
        fields = { owner = "octo", name = "repo", number = 7 },
        jq = ".",
        opts = {
          hostname = hostname,
          cb = function()
            received = received + 1
          end,
        },
      }
    end

    request()
    complete_system(1, { code = 0, stdout = "token-one" })
    assert.is_true(vim.wait(100, function()
      return #calls == 2
    end))
    assert.are.same("http://proxy-one", calls[2].opts.env.https_proxy)
    complete_system(2, { code = 0, stdout = '{"data":{}}' })

    config.values.gh_env = { https_proxy = "http://proxy-two", OCTO_AUTH_CONTEXT = "two" }
    request()
    assert.is_true(vim.wait(100, function()
      return #calls == 3
    end))
    assert.are.same("auth", calls[3].argv[2])
    complete_system(3, { code = 0, stdout = "token-two" })
    assert.is_true(vim.wait(100, function()
      return #calls == 4
    end))
    assert.are.same("http://proxy-two", calls[4].opts.env.https_proxy)
    assert.is_true(calls[4].opts.stdin:find("token-two", 1, true) ~= nil)
    complete_system(4, { code = 0, stdout = '{"data":{}}' })
    assert.is_true(vim.wait(100, function()
      return received == 2
    end))
  end)

  it("pins the github.com token in the GitHub CLI token slot", function()
    temporary_command = vim.fn.tempname()
    temporary_token_output = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      string.format("printf '%%s\\n' \"$*\" > %q", temporary_token_output),
      string.format('printf \'%%s|%%s\' "$GH_TOKEN" "$GH_ENTERPRISE_TOKEN" >> %q', temporary_token_output),
      "printf '%s\\n' '{\\\"data\\\":{}}'",
    }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command

    gh.api.graphql {
      query = "query { viewer { login } }",
      fields = {},
      jq = ".",
      opts = {
        hostname = "github.com",
        auth_context = {
          hostname = "github.com",
          token = "fixed-token",
          fingerprint = "fixed-fingerprint",
          env = {},
        },
        cb = function() end,
      },
    }

    -- Wait for the complete record: the fake gh writes argv and token slots in two steps.
    assert.is_true(vim.wait(1000, function()
      return vim.fn.filereadable(temporary_token_output) == 1
        and table.concat(vim.fn.readfile(temporary_token_output), "\\n"):find("|", 1, true) ~= nil
    end))
    local output = table.concat(vim.fn.readfile(temporary_token_output), "\\n")
    assert.is_true(output:find("--hostname github.com", 1, true) ~= nil)
    assert.is_true(output:find("fixed-token|", 1, true) ~= nil)
    assert.is_true(output:sub(-1) == "|")
  end)

  it("pins the GitHub Enterprise Cloud tenant token in real gh argv", function()
    temporary_command = vim.fn.tempname()
    temporary_token_output = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      string.format("printf '%%s\\n' \"$*\" > %q", temporary_token_output),
      string.format('printf \'%%s|%%s\' "$GH_TOKEN" "$GH_ENTERPRISE_TOKEN" >> %q', temporary_token_output),
      "printf '%s\\n' '{\\\"data\\\":{}}'",
    }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command

    gh.api.graphql {
      query = "query { viewer { login } }",
      fields = {},
      jq = ".",
      opts = {
        hostname = "tenant.ghe.com",
        auth_context = {
          hostname = "tenant.ghe.com",
          token = "fixed-token",
          fingerprint = "fixed-fingerprint",
          env = {},
        },
        cb = function() end,
      },
    }

    -- Wait for the complete record: the fake gh writes argv and token slots in two steps.
    assert.is_true(vim.wait(1000, function()
      return vim.fn.filereadable(temporary_token_output) == 1
        and table.concat(vim.fn.readfile(temporary_token_output), "\\n"):find("|", 1, true) ~= nil
    end))
    local output = table.concat(vim.fn.readfile(temporary_token_output), "\\n")
    assert.is_true(output:find("--hostname tenant.ghe.com", 1, true) ~= nil)
    assert.is_true(output:find("fixed-token|", 1, true) ~= nil)
    assert.is_true(output:sub(-1) == "|")
  end)

  it("pins GitHub Enterprise Server tokens in the enterprise token slot", function()
    temporary_command = vim.fn.tempname()
    temporary_token_output = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      string.format("printf '%%s\\n' \"$*\" > %q", temporary_token_output),
      string.format('printf \'%%s|%%s\' "$GH_TOKEN" "$GH_ENTERPRISE_TOKEN" >> %q', temporary_token_output),
      "printf '%s\\n' '{\\\"data\\\":{}}'",
    }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command

    gh.api.graphql {
      query = "query { viewer { login } }",
      fields = {},
      jq = ".",
      opts = {
        hostname = "octo-ghes.example",
        auth_context = {
          hostname = "octo-ghes.example",
          token = "fixed-token",
          fingerprint = "fixed-fingerprint",
          env = {},
        },
        cb = function() end,
      },
    }

    -- Wait for the complete record: the fake gh writes argv and token slots in two steps.
    assert.is_true(vim.wait(1000, function()
      return vim.fn.filereadable(temporary_token_output) == 1
        and table.concat(vim.fn.readfile(temporary_token_output), "\\n"):find("|", 1, true) ~= nil
    end))
    local output = table.concat(vim.fn.readfile(temporary_token_output), "\\n")
    assert.is_true(output:find("--hostname octo-ghes.example", 1, true) ~= nil)
    assert.is_true(output:find("|fixed-token", 1, true) ~= nil)
  end)

  it("rejects a request host that conflicts with its auth context", function()
    local completed = false
    gh.api.graphql {
      query = "query { viewer { login } }",
      fields = {},
      jq = ".",
      opts = {
        hostname = "other.example",
        auth_context = { hostname = "github.com", token = "fixed-token", env = {} },
        cb = function(_, _, status)
          completed = status ~= 0
        end,
      },
    }
    assert.is_true(completed)
    assert.are.same(0, #calls)
  end)

  it("falls back to gh when token retrieval fails", function()
    make_fallback_command()
    local loaded
    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = "octo-auth-failure.example",
        cb = function(output, stderr, status)
          loaded = { output = output, stderr = stderr, status = status }
        end,
      },
    }
    complete_system(1, { code = 1, stdout = "", stderr = "token unavailable" })

    assert.is_true(vim.wait(2000, function()
      return loaded ~= nil
    end))
    assert.are.same('{"data":{"fallback":true}}', vim.trim(loaded.output))
  end)

  it("times out the legacy auth-token lookup and falls back to gh", function()
    config.values.timeout = 10
    make_fallback_command()
    local killed = false
    local loaded
    vim.system = function(argv, _, callback)
      local discovery = answer_account_discovery(argv, callback)
      if discovery then
        return discovery
      end
      assert.are.same("auth", argv[2])
      -- The short deadline is for this lookup only, not for the gh process it falls back to.
      vim.schedule(function()
        config.values.timeout = original_timeout
      end)
      return {
        kill = function()
          killed = true
        end,
      }
    end
    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = "octo-legacy-auth-timeout.example",
        cb = function(output)
          loaded = output
        end,
      },
    }

    assert.is_true(vim.wait(1000, function()
      return loaded ~= nil
    end))
    -- gh may be rotating the stored credential; killing it can lose the login.
    assert.is_false(killed)
    assert.are.same({ data = { fallback = true } }, vim.json.decode(loaded))
  end)

  it("lets a paginated gh job finish when stdout continues to make progress", function()
    config.values.timeout = 5000
    temporary_command = vim.fn.tempname()
    temporary_token_output = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      string.format("printf '%%s' \"$*\" > %q", temporary_token_output),
      'for page in 1 2 3 4 5 6; do printf \'{\\"page\\":%s}\\n\' "$page"; sleep 1; done',
    }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command

    local received
    gh.api.get {
      "/repos/{repo}/pulls/{number}/files",
      format = { repo = "octo/repo", number = 7 },
      paginate = true,
      opts = {
        hostname = "octo-gh-timeout.example",
        cb = function(output, stderr, status)
          received = { output = output, stderr = stderr, status = status }
        end,
      },
    }

    assert.is_true(vim.wait(8000, function()
      return received ~= nil
    end))
    assert.are.same(0, received.status)
    assert.are.same(6, #vim.split(vim.trim(received.output), "\n"))
    assert.is_true(vim.fn.readfile(temporary_token_output)[1]:find("--paginate", 1, true) ~= nil)
  end)

  it("times out asynchronous gh fallback jobs", function()
    config.values.timeout = 10
    temporary_command = vim.fn.tempname()
    vim.fn.writefile({ "#!/bin/sh", "exec sleep 5" }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command
    local received
    gh.api.graphql {
      query = "mutation { addComment(input: {}) { clientMutationId } }",
      fields = {},
      jq = ".",
      opts = {
        hostname = "octo-gh-timeout.example",
        cb = function(output, stderr, status)
          received = { output = output, stderr = stderr, status = status }
        end,
      },
    }

    assert.is_true(vim.wait(1000, function()
      return received ~= nil
    end))
    assert.are.same(124, received.status)
    assert.is_truthy(received.stderr:find("timed out", 1, true))
  end)

  it("times out auth lookup without killing gh, which may be rotating the credential", function()
    config.values.timeout = 10
    local killed = false
    vim.system = function(argv)
      assert.are.same({ original_gh_cmd, "auth", "token", "--hostname", "octo-auth-timeout.example" }, argv)
      return {
        kill = function()
          killed = true
        end,
      }
    end
    local context
    gh.get_auth_context("octo-auth-timeout.example", function(result)
      context = result
    end)

    assert.is_true(vim.wait(500, function()
      return context ~= nil
    end))
    assert.is_false(killed)
    assert.is_nil(context.token)
    assert.is_nil(context.fingerprint)
  end)

  it("falls back after a curl deadline with the same auth context in gh_env", function()
    config.values.timeout = 10
    temporary_command = vim.fn.tempname()
    temporary_token_output = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      string.format('printf \'%%s|%%s\' "$GH_TOKEN" "$GH_ENTERPRISE_TOKEN" > %q', temporary_token_output),
      "printf '%s\\n' '{\"data\":{\"fallback\":true}}'",
    }, temporary_command)
    vim.fn.setfperm(temporary_command, "rwx------")
    config.values.gh_cmd = temporary_command

    local killed = 0
    local loaded
    vim.system = function(argv)
      assert.are.same("curl", argv[1])
      return {
        kill = function()
          killed = killed + 1
        end,
      }
    end
    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = "octo-curl-timeout.example",
        auth_context = {
          hostname = "octo-curl-timeout.example",
          token = "fixed-load-token",
          fingerprint = vim.fn.sha256 "fixed-load-token",
          env = {},
        },
        cb = function(output)
          loaded = output
        end,
      },
    }

    assert.is_true(vim.wait(1000, function()
      return loaded ~= nil
    end))
    assert.are.same(1, killed)
    assert.are.same("|fixed-load-token", vim.fn.readfile(temporary_token_output)[1])
    assert.are.same({ data = { fallback = true } }, vim.json.decode(loaded))
  end)

  it("falls back to gh when curl encounters a transport error", function()
    make_fallback_command()
    local loaded
    gh.api.graphql {
      query = require("octo.gh.queries").discussion_fast,
      fields = { owner = "octo", name = "repo", number = 7 },
      jq = ".",
      opts = {
        hostname = "octo-transport-failure.example",
        cb = function(output, stderr, status)
          loaded = { output = output, stderr = stderr, status = status }
        end,
      },
    }
    complete_system(1, { code = 0, stdout = "test-token" })
    assert.is_true(vim.wait(100, function()
      return #calls == 2
    end))
    complete_system(2, { code = 7, stdout = "", stderr = "connection failed" })

    assert.is_true(vim.wait(2000, function()
      return loaded ~= nil
    end))
    assert.are.same('{"data":{"fallback":true}}', vim.trim(loaded.output))
  end)
end)
