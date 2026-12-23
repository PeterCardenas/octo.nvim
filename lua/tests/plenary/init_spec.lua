---@diagnostic disable

describe("Octo module:", function()
  local octo
  local gh
  local polling
  local config
  local persistent_cache
  local original_cache_enabled
  local original_gh_env
  local original_enable_native_completion
  local original_get
  local original_graphql
  local original_auth_context
  local original_get_remote_host
  local original_cache_key
  local original_cache_read
  local original_cache_write
  local original_system
  local original_system_fn
  local original_load_preview
  local original_load
  local original_load_pull_diff
  local original_create_buffer
  local original_nvim_redraw
  local original_track_buffer
  local original_poll
  local original_new_timer
  local original_schedule_wrap
  local original_octo_buffers
  local original_notify_info
  local notify
  local created_buffers

  before_each(function()
    package.loaded["octo"] = nil
    octo = require "octo"
    gh = require "octo.gh"
    polling = require "octo.polling"
    config = require "octo.config"
    persistent_cache = require "octo.cache"
    notify = require "octo.notify"
    original_notify_info = notify.info
    original_cache_key = persistent_cache.key
    original_cache_read = persistent_cache.read
    original_cache_write = persistent_cache.write
    original_system = vim.system
    original_system_fn = vim.fn.system
    original_cache_enabled = config.values.persistent_cache.enabled
    original_gh_env = config.values.gh_env
    original_enable_native_completion = config.values.enable_native_completion
    config.values.persistent_cache.enabled = false
    original_get = gh.api.get
    original_graphql = gh.api.graphql
    original_auth_context = gh.get_auth_context
    original_get_remote_host = require("octo.utils").get_remote_host
    gh.get_auth_context = function(hostname, callback)
      callback {
        hostname = hostname or "github.com",
        token = "octo-test-token",
        fingerprint = "octo-test-user",
        env = {},
      }
    end
    original_load_preview = octo.load_preview
    original_load = octo.load
    original_load_pull_diff = octo.load_pull_diff
    original_create_buffer = octo.create_buffer
    original_nvim_redraw = vim.api.nvim__redraw
    original_track_buffer = polling.track_buffer
    original_poll = vim.deepcopy(config.values.poll)
    original_new_timer = vim.uv.new_timer
    original_schedule_wrap = vim.schedule_wrap
    original_octo_buffers = _G.octo_buffers
    created_buffers = {}
  end)

  after_each(function()
    config.values.persistent_cache.enabled = original_cache_enabled
    config.values.gh_env = original_gh_env
    config.values.enable_native_completion = original_enable_native_completion
    persistent_cache.key = original_cache_key
    persistent_cache.read = original_cache_read
    persistent_cache.write = original_cache_write
    vim.system = original_system
    vim.fn.system = original_system_fn
    gh.api.get = original_get
    gh.api.graphql = original_graphql
    gh.get_auth_context = original_auth_context
    require("octo.utils").get_remote_host = original_get_remote_host
    octo.load_preview = original_load_preview
    octo.load = original_load
    octo.load_pull_diff = original_load_pull_diff
    octo.create_buffer = original_create_buffer
    vim.api.nvim__redraw = original_nvim_redraw
    polling.stop()
    for _, bufnr in ipairs(created_buffers) do
      polling.untrack_buffer(bufnr)
    end
    polling.track_buffer = original_track_buffer
    config.values.poll = original_poll
    vim.uv.new_timer = original_new_timer
    vim.schedule_wrap = original_schedule_wrap
    notify.info = original_notify_info
    _G.octo_buffers = original_octo_buffers
    for _, bufnr in ipairs(created_buffers) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
      end
    end
  end)

  local function create_named_buffer(name)
    local bufnr = vim.api.nvim_create_buf(false, true)
    table.insert(created_buffers, bufnr)
    vim.api.nvim_buf_set_name(bufnr, name)
    vim.api.nvim_set_current_buf(bufnr)
    return bufnr
  end

  local function install_async_load_stubs(render_issue)
    local requests = {}
    local rendered
    octo.load = function(_, _, _, _, callback, opts)
      requests[#requests + 1] = { callback = callback, opts = opts }
    end
    octo.create_buffer = function(_, obj)
      local bufnr = vim.api.nvim_get_current_buf()
      rendered = {
        bufnr = bufnr,
        node = obj,
        dirty = false,
        has_local_changes = function(self)
          return self.dirty
        end,
        update_node = function(self, node)
          self.node = node
        end,
        clear_timeline_loading_indicator = function(self)
          self.timeline_loading_cleared = true
        end,
        render_issue = function(self)
          if render_issue then
            render_issue(self)
          end
        end,
        render_discussion = function(self)
          self.discussion_rendered = (self.discussion_rendered or 0) + 1
        end,
        render_signs = function() end,
      }
      _G.octo_buffers[bufnr] = rendered
    end
    return requests, function()
      return rendered
    end
  end

  local function setup_issue_load_requests()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""

    local requests = {}
    local shell_callback
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end
    octo.load_preview = function(_, _, _, _, callback)
      shell_callback = callback
    end
    return requests, function(shell, cached)
      shell_callback(shell, cached)
    end, queries
  end

  local function setup_discussion_load_requests()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""

    local requests = {}
    local shell_callback
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end
    octo.load_preview = function(_, _, _, _, callback)
      shell_callback = callback
    end
    return requests, function(shell)
      shell_callback(shell)
    end, queries
  end

  local function seed_cached_issue(issue)
    issue.body = issue.body or ""
    issue.timelineItems = issue.timelineItems or { nodes = {} }
    issue.labels = issue.labels or { nodes = {} }
    issue._loadState = "complete"
    config.values.persistent_cache.enabled = true
    local key = persistent_cache.key("github.com", "owner/repo", "issue", 17, nil, "octo-test-user")
    local rendered_lines_key =
      persistent_cache.key("github.com", "owner/repo", "issue", 17, "rendered", "octo-test-user")
    local complete = 0
    persistent_cache.write(key, { object = issue }, function()
      complete = complete + 1
    end)
    persistent_cache.write(rendered_lines_key, { rendered_text = "cached issue snapshot" }, function()
      complete = complete + 1
    end)
    assert.is_true(vim.wait(5000, function()
      return complete == 2
    end))
  end

  local function setup_pull_load_requests()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""

    local requests = {}
    local shell_callback
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end
    octo.load_preview = function(_, _, _, _, callback)
      shell_callback = callback
    end
    return requests, function(shell)
      shell_callback(shell)
    end, queries
  end

  local function issue_response(count, nodes)
    return vim.json.encode {
      data = {
        repository = {
          issue = {
            id = "issue-id",
            number = 17,
            title = "Issue",
            timelineItems = { filteredCount = count, nodes = nodes },
          },
        },
      },
    }
  end

  local function pull_response(count, nodes)
    return vim.json.encode {
      data = {
        repository = {
          pullRequest = {
            id = "pull-id",
            number = 17,
            title = "Pull request",
            timelineItems = { filteredCount = count, nodes = nodes },
          },
        },
      },
    }
  end

  local function find_skip_request(requests, skip)
    for _, request in ipairs(requests) do
      if request.fields and request.fields.skip == skip then
        return request
      end
    end
    error("skip page not requested: " .. skip)
  end

  local function find_issue_details_request(requests)
    for _, request in ipairs(requests) do
      if
        request.fields
        and request.fields.number == 17
        and request.fields.skip == nil
        and not request.paginate
        and request.query:find("timelineItems(first: 100, after:", 1, true)
      then
        return request
      end
    end
    error "full issue details were not requested"
  end

  local function find_pull_details_request(requests)
    for _, request in ipairs(requests) do
      if
        request.fields
        and request.fields.skip == nil
        and request.query:find("timelineItems(first: 100, after:", 1, true)
      then
        return request
      end
    end
    error "full pull details were not requested"
  end

  local function find_request_by_query(requests, query)
    for _, request in ipairs(requests) do
      if request.query == query then
        return request
      end
    end
    error "query was not requested"
  end

  local function find_fallback_request(requests)
    for _, request in ipairs(requests) do
      if request.paginate then
        return request
      end
    end
    error "cursor pagination fallback was not requested"
  end

  local function discussion_response(count, nodes)
    return vim.json.encode {
      data = {
        repository = {
          discussion = {
            id = "discussion-id",
            number = 17,
            title = "Discussion",
            comments = {
              totalCount = count,
              nodes = nodes,
              pageInfo = { hasPreviousPage = false, startCursor = "start" },
            },
          },
        },
      },
    }
  end

  it("navigates to numeric URL anchors", function()
    local received
    local octo_buffer = {
      navigate_to_comment = function(_, opts)
        received = opts
      end,
    }

    assert.has_no.errors(function()
      octo.navigate_to_anchor(octo_buffer, 3185672857)
    end)
    assert.are.same({ databaseId = 3185672857 }, received)
  end)

  it("reports a clear setup error before issuing queries from a premature URI load", function()
    local queries = require "octo.gh.queries"
    local utils = require "octo.utils"
    local previous_setup_state = queries.is_setup
    local previous_error = utils.error
    local errors = {}
    queries.is_setup = false
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local load_started = false
    octo.load = function()
      load_started = true
    end

    octo.load_buffer { bufnr = bufnr }

    queries.is_setup = previous_setup_state
    utils.error = previous_error
    assert.is_false(load_started)
    assert.are.equal(1, #errors)
    assert.is_true(errors[1]:find("not initialized", 1, true) ~= nil)
  end)

  it("normalizes numeric resource IDs at the buffer loader boundary", function()
    local bufnr = create_named_buffer "octo://owner/repo/pull/17"
    local requested_id
    octo.load = function(_, _, id)
      requested_id = id
    end

    octo.load_buffer { bufnr = bufnr }

    assert.are.same(17, requested_id)
  end)

  it("normalizes numeric IDs before issuing GraphQL load requests", function()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""
    octo.load_preview = function() end

    for _, kind in ipairs { "issue", "pull", "discussion" } do
      local requests = {}
      gh.api.graphql = function(opts)
        requests[#requests + 1] = opts
      end
      octo.load("owner/repo", kind, "17", nil, function() end)

      assert.is_true(#requests > 0)
      for _, request in ipairs(requests) do
        assert.are.same(17, request.fields.number)
      end
    end
  end)

  it("rejects non-integer resource IDs before starting a load", function()
    local bufnr = create_named_buffer "octo://owner/repo/discussion/17.5"
    local load_started = false
    octo.load = function()
      load_started = true
    end

    octo.load_buffer { bufnr = bufnr }

    assert.is_false(load_started)
  end)

  it("leaves the host of a hostless buffer to the resolver and binds the load to its answer", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/29"
    local auth_callback
    local requested_host = "not requested"
    local requested_repo
    gh.get_auth_context = function(hostname, callback, repo)
      requested_host = hostname
      requested_repo = repo
      auth_callback = callback
    end
    octo.load = function(repo, kind, id, hostname, _, opts)
      assert.are.same("owner/repo", repo)
      assert.are.same("issue", kind)
      assert.are.same(29, id)
      requested_host = hostname
      assert.are.same("first-host.example", opts.auth_context.hostname)
    end

    octo.load_buffer { bufnr = bufnr }
    assert.is_nil(requested_host)
    assert.are.same("owner/repo", requested_repo)
    auth_callback {
      hostname = "first-host.example",
      token = "token",
      fingerprint = "fingerprint",
      env = {},
    }

    assert.are.same("first-host.example", requested_host)
  end)

  it("uses a fresh asynchronous token identity for each load without synchronous shell calls", function()
    local bufnr = create_named_buffer "octo://owner/repo/issues/29"
    config.values.persistent_cache.enabled = true
    gh.get_auth_context = original_auth_context
    local auth_callbacks = {}
    local cache_identities = {}
    persistent_cache.key = function(_, _, _, _, _, identity)
      cache_identities[#cache_identities + 1] = identity
      return "isolated-test-key"
    end
    persistent_cache.read = function() end
    persistent_cache.write = function() end
    gh.api.graphql = function() end
    vim.fn.system = function()
      error "synchronous vim.fn.system called on a buffer load"
    end
    -- A configuration of its own keeps accounts discovered by other tests out of this one.
    config.values.gh_env = { GH_CONFIG_DIR = vim.fn.tempname() }
    vim.system = function(argv, _, callback)
      assert.are.same("auth", argv[2])
      if argv[3] == "status" then
        callback { code = 0, stdout = '{"hosts":{}}', stderr = "" }
        return { kill = function() end }
      end
      assert.are.same("token", argv[3])
      auth_callbacks[#auth_callbacks + 1] = callback
      return {
        kill = function() end,
        wait = function()
          error "vim.system():wait called on a buffer load"
        end,
      }
    end

    octo.load_buffer { bufnr = bufnr }
    assert.is_true(vim.wait(100, function()
      return #auth_callbacks == 1
    end))
    auth_callbacks[1] { code = 0, stdout = "account-a-secret" }
    assert.is_true(vim.wait(100, function()
      return #cache_identities >= 2
    end))

    octo.load_buffer { bufnr = bufnr }
    assert.are.same(2, #auth_callbacks)
    auth_callbacks[2] { code = 0, stdout = "account-b-secret" }
    assert.is_true(vim.wait(100, function()
      return #cache_identities >= 4
    end))

    local seen = {}
    for _, identity in ipairs(cache_identities) do
      seen[identity] = true
    end
    assert.is_true(seen[vim.fn.sha256 "account-a-secret"])
    assert.is_true(seen[vim.fn.sha256 "account-b-secret"])
    assert.is_nil(seen["account-a-secret"])
    assert.is_nil(seen["account-b-secret"])
  end)

  it("loads pull request diff buffers from octo URIs", function()
    local graphql_opts
    local get_opts
    local tracked_bufnr
    local bufnr = create_named_buffer "octo://owner/repo/pull/7/diff"

    gh.api.graphql = function(opts)
      graphql_opts = opts
      opts.opts.cb(
        vim.json.encode {
          data = {
            repository = {
              pullRequest = {
                title = "Add descriptive pull diff titles",
                updatedAt = "2026-07-02T00:00:00Z",
                baseRefOid = "base",
                headRefOid = "head",
              },
            },
          },
        },
        nil
      )
    end
    gh.api.get = function(opts)
      get_opts = opts
      opts.opts.cb("diff --git a/file.lua b/file.lua\n@@ -1 +1 @@\n-old\n+new", nil)
    end
    polling.track_buffer = function(value)
      tracked_bufnr = value
    end

    octo.load_buffer { bufnr = bufnr }

    assert.are.same({ owner = "owner", name = "repo", number = 7 }, graphql_opts.F)
    assert.are.same("/repos/{repo}/pulls/{number}", get_opts[1])
    assert.are.same({ repo = "owner/repo", number = 7 }, get_opts.format)
    assert.are.same("base...head", _G.octo_buffers[bufnr]:get_diff_fingerprint())
    assert.are.same("diff", vim.bo[bufnr].filetype)
    assert.are.same(false, vim.bo[bufnr].modifiable)
    assert.are.same(true, vim.bo[bufnr].readonly)
    assert.are.same(false, vim.bo[bufnr].modified)
    assert.are.same("pull_diff", _G.octo_buffers[bufnr].kind)
    assert.are.same("owner/repo", _G.octo_buffers[bufnr].repo)
    assert.are.same(7, _G.octo_buffers[bufnr].number)
    assert.are.same("Add descriptive pull diff titles", _G.octo_buffers[bufnr].titleMetadata.body)
    assert.are.same(tracked_bufnr, bufnr)
    assert.are.same({
      "diff --git a/file.lua b/file.lua",
      "@@ -1 +1 @@",
      "-old",
      "+new",
    }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  end)

  it("deduplicates preview fetches and reuses the short-lived shell cache", function()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""

    local requests = {}
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end

    local completed = 0
    local obj = {
      id = "issue-id",
      number = 9,
      title = "Preview",
      body = "",
      labels = { nodes = {} },
      timelineItems = { filteredCount = 0, nodes = {} },
      _loadState = "shell",
    }
    octo.load_preview("owner/repo", "issue", 9, nil, function(result)
      assert.are.same(obj, result)
      completed = completed + 1
    end)
    octo.load_preview("owner/repo", "issue", 9, nil, function(result)
      assert.are.same(obj, result)
      completed = completed + 1
    end)

    assert.are.same(1, #requests)
    requests[1].opts.cb(vim.json.encode { data = { repository = { issue = obj } } }, nil)
    assert.are.same(2, completed)

    octo.load_preview("owner/repo", "issue", 9, nil, function(result)
      assert.are.same(obj, result)
      completed = completed + 1
    end)
    assert.is_true(vim.wait(100, function()
      return completed == 3
    end))
    assert.are.same(2, #requests)
  end)

  it("loads timeline pages at exact boundaries and preserves groups across page edges", function()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""

    local function selects_boundary_id(fragment)
      local nodes_start = assert(fragment:find("nodes {", 1, true))
      local id_start = fragment:find("id", nodes_start, true)
      local typename_start = fragment:find("__typename", nodes_start, true)
      return id_start ~= nil and typename_start ~= nil and id_start < typename_start
    end

    assert.is_true(selects_boundary_id(fragments.issue_timeline_items_connection))
    assert.is_true(selects_boundary_id(fragments.pull_request_timeline_items_connection))

    local function make_node(index, count)
      if count == 101 and index == 100 then
        return { id = "node-100", __typename = "LabeledEvent", label = { name = "first" } }
      elseif count == 101 and index == 101 then
        return { id = "node-101", __typename = "UnlabeledEvent", label = { name = "second" } }
      end
      return { id = "node-" .. index, __typename = "UnusedEvent" }
    end

    for _, count in ipairs { 0, 20, 21, 100, 101, 200, 201 } do
      local expected_nodes = {}
      for index = 1, count do
        expected_nodes[index] = make_node(index, count)
      end
      local latest_nodes = {}
      for index = math.max(1, count - 19), count do
        latest_nodes[#latest_nodes + 1] = expected_nodes[index]
      end
      octo.load_preview = function(_, _, _, _, callback)
        callback { timelineItems = { filteredCount = count, nodes = latest_nodes } }
      end

      local requested_skips = {}
      local loaded
      gh.api.graphql = function(opts)
        if opts.query == queries.issue_timeline_page then
          local skip = opts.fields.skip
          requested_skips[#requested_skips + 1] = skip
          local nodes = {}
          for index = skip + 1, math.min(count, skip + 100) do
            nodes[#nodes + 1] = expected_nodes[index]
          end
          opts.opts.cb(
            vim.json.encode {
              data = {
                repository = {
                  issue = { timelineItems = { filteredCount = count, nodes = nodes } },
                },
              },
            },
            nil
          )
        else
          local nodes = {}
          for index = 1, math.min(count, 100) do
            nodes[#nodes + 1] = expected_nodes[index]
          end
          opts.opts.cb(
            vim.json.encode {
              data = {
                repository = {
                  issue = { timelineItems = { filteredCount = count, nodes = nodes } },
                },
              },
            },
            nil
          )
        end
      end

      octo.load("owner/repo", "issue", 17, nil, function(obj)
        loaded = obj
      end)

      assert.is_table(loaded, "load should complete for " .. count .. " timeline nodes")
      assert.are.same(count, #loaded.timelineItems.nodes)
      local expected_skips = {}
      if count > 100 then
        expected_skips[1] = 99
      end
      if count >= 200 then
        expected_skips[#expected_skips + 1] = 198
      end
      table.sort(requested_skips)
      assert.are.same(expected_skips, requested_skips)
      if count == 101 then
        local groups = require("octo.ui.writers").order_timeline_groups(loaded.timelineItems.nodes, "oldest_first")
        assert.are.same("labels", groups[#groups].key)
        assert.are.same({ "node-100", "node-101" }, {
          groups[#groups].items[1].id,
          groups[#groups].items[2].id,
        })
      end
    end
  end)

  it("falls back to cursor pagination when phase data changes during the parallel fetch", function()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""
    octo.load_preview = function(_, _, _, _, callback)
      callback { timelineItems = { filteredCount = 2, nodes = {} } }
    end

    local requests, deliver_shell = setup_issue_load_requests()
    local fallback_used = false
    local loaded
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
      if opts.paginate then
        fallback_used = true
        opts.opts.cb(
          vim.json.encode {
            data = {
              repository = {
                issue = {
                  timelineItems = {
                    nodes = {
                      { id = "node-1" },
                      { id = "node-2" },
                      { id = "node-3" },
                    },
                  },
                },
              },
            },
          },
          nil
        )
      end
    end

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end)
    deliver_shell { timelineItems = { filteredCount = 2, nodes = {} } }
    find_issue_details_request(requests).opts.cb(
      vim.json.encode {
        data = {
          repository = {
            issue = {
              timelineItems = {
                filteredCount = 3,
                nodes = { { id = "node-1" }, { id = "node-2" }, { id = "node-3" } },
              },
            },
          },
        },
      },
      nil
    )

    assert.is_true(fallback_used)
    assert.are.same(3, #loaded.timelineItems.nodes)
  end)

  it("starts the fast shell request before speculative page and detail requests", function()
    local fragments = require "octo.gh.fragments"
    local queries = require "octo.gh.queries"
    fragments.setup()
    queries.setup()
    _G.octo_pv2_fragment = ""
    local requests = {}
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end
    octo.load("owner/repo", "issue", 17, nil, function() end)

    assert.are.same(require "octo.gh.graphql"("issue_fast_query", _G.octo_pv2_fragment), requests[1].query)
  end)

  it("paints a loading skeleton before speculative timeline requests start", function()
    local requests = {}
    local preview_callback
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end
    octo.load_preview = function(_, _, _, _, callback)
      preview_callback = callback
    end

    local events = {}
    octo.load("owner/repo", "issue", 17, nil, function() end, {
      on_skeleton = function()
        events[#events + 1] = "skeleton"
      end,
    })

    assert.are.same("skeleton", events[1])
    assert.are.same(3, #requests)
    assert.is_function(preview_callback)
  end)

  it("starts full issue details concurrently and ignores a late shell after details win", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local loaded
    local shells = 0

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function()
        shells = shells + 1
      end,
    })

    local details_request = find_issue_details_request(requests)
    assert.are.same(3, #requests)
    assert.is_nil(details_request.paginate)
    details_request.opts.cb(issue_response(1, { { id = "detail-node" } }), nil)
    deliver_shell { timelineItems = { filteredCount = 1, nodes = { { id = "shell-node" } } } }

    assert.are.same(0, shells)
    assert.are.same("detail-node", loaded.timelineItems.nodes[1].id)
  end)

  it("renders the shell when it arrives before full issue details", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local loaded
    local shell_state

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function(obj)
        shell_state = obj._loadState
      end,
    })
    deliver_shell { timelineItems = { filteredCount = 1, nodes = { { id = "shell-node" } } } }

    assert.are.same("shell", shell_state)
    find_issue_details_request(requests).opts.cb(issue_response(1, { { id = "detail-node" } }), nil)

    assert.are.same("detail-node", loaded.timelineItems.nodes[1].id)
    assert.are.same("complete", loaded._loadState)
  end)

  it("fans out timeline pages before a late shell arrives", function()
    local requests, deliver_shell, queries = setup_issue_load_requests()
    local nodes = {}
    for index = 1, 100 do
      nodes[index] = { id = "node-" .. index }
    end
    local loaded
    local shells = 0

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function()
        shells = shells + 1
      end,
    })
    find_issue_details_request(requests).opts.cb(issue_response(101, nodes), nil)

    assert.are.same(3, #requests)
    local page_request = find_skip_request(requests, 99)
    assert.are.same(queries.issue_timeline_page, page_request.query)
    page_request.opts.cb(issue_response(101, { { id = "node-100" }, { id = "node-101" } }), nil)
    deliver_shell { timelineItems = { filteredCount = 101, nodes = { { id = "shell-node" } } } }

    assert.are.same(0, shells)
    assert.are.same(101, #loaded.timelineItems.nodes)
  end)

  it("falls back when overlapping page boundaries shift despite a matching count", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local fallback_used = false
    local loaded
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
      if opts.paginate then
        fallback_used = true
        opts.opts.cb(issue_response(101, { { id = "node-1" }, { id = "node-2" } }), nil)
      end
    end

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end)
    deliver_shell { timelineItems = { filteredCount = 101, nodes = {} } }
    local first_page = {}
    for index = 1, 100 do
      first_page[index] = { id = "node-" .. index }
    end
    find_issue_details_request(requests).opts.cb(issue_response(101, first_page), nil)
    find_skip_request(requests, 99).opts.cb(
      issue_response(101, { { id = "shifted-boundary" }, { id = "node-101" } }),
      nil
    )

    assert.is_true(fallback_used)
    assert.is_table(loaded)
  end)

  it("ignores failed speculative pages after the known count excludes them", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local fallback_used = false
    local loaded
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
      if opts.paginate then
        fallback_used = true
      end
    end

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end)
    find_skip_request(requests, 198).opts.cb("", "network failure")
    assert.is_false(fallback_used, "an unresolved speculative failure must wait for the fresh count")
    deliver_shell { timelineItems = { filteredCount = 10, nodes = {} } }
    assert.is_false(fallback_used, "a failed page beyond the known count must be ignored")
    local nodes = {}
    for index = 1, 10 do
      nodes[index] = { id = "item-" .. index }
    end
    find_issue_details_request(requests).opts.cb(issue_response(10, nodes), nil)

    assert.is_false(fallback_used)
    assert.are.same(10, #loaded.timelineItems.nodes)
  end)

  it("defers invalid successful speculative page responses until the page count is known", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local fallback_used = false
    local loaded
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
      if opts.paginate then
        fallback_used = true
      end
    end

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end)
    find_skip_request(requests, 198).opts.cb('{"data":{"repository":null}}', nil, 0)
    assert.is_false(fallback_used, "invalid speculative pages are not known to be required yet")
    deliver_shell { timelineItems = { filteredCount = 10, nodes = {} } }
    local nodes = {}
    for index = 1, 10 do
      nodes[index] = { id = "item-" .. index }
    end
    find_issue_details_request(requests).opts.cb(issue_response(10, nodes), nil, 0)

    assert.is_false(fallback_used)
    assert.is_table(loaded)
    assert.are.same(10, #loaded.timelineItems.nodes)
  end)

  it("does not treat a cached shell count as authoritative during revalidation", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local fallback_used = false
    local loaded
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
      if opts.paginate then
        fallback_used = true
      end
    end

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end)
    deliver_shell({ timelineItems = { filteredCount = 101, nodes = {} } }, true)
    find_issue_details_request(requests).opts.cb(issue_response(1, { { id = "only-item" } }), nil)

    assert.is_false(fallback_used)
    assert.is_table(loaded)
    assert.are.same(
      { "only-item" },
      vim.tbl_map(function(item)
        return item.id
      end, loaded.timelineItems.nodes)
    )
  end)

  it("reports one terminal error when both parallel and fallback requests fail", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local errors = 0
    local loaded
    gh.api.graphql = function(opts)
      requests[#requests + 1] = opts
    end

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end, {
      on_error = function()
        errors = errors + 1
      end,
    })
    find_issue_details_request(requests).opts.cb("", "details failure")
    find_fallback_request(requests).opts.cb("", "fallback failure")
    deliver_shell { timelineItems = { filteredCount = 1, nodes = {} } }

    assert.are.same(1, errors)
    assert.is_nil(loaded)
  end)

  it("falls back to cursor pagination when a concurrent detail request fails", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local loaded
    local shells = 0

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function()
        shells = shells + 1
      end,
    })
    find_issue_details_request(requests).opts.cb("", "network failure")

    local fallback_request = find_fallback_request(requests)
    assert.is_true(fallback_request.paginate)
    fallback_request.opts.cb(issue_response(1, { { id = "fallback-node" } }), nil)
    deliver_shell { timelineItems = { filteredCount = 1, nodes = { { id = "late-shell" } } } }

    assert.are.same(0, shells)
    assert.are.same("fallback-node", loaded.timelineItems.nodes[1].id)
  end)

  it("falls back to cursor pagination when a skip page fails", function()
    local requests, deliver_shell = setup_issue_load_requests()
    local nodes = {}
    for index = 1, 100 do
      nodes[index] = { id = "node-" .. index }
    end
    local loaded

    octo.load("owner/repo", "issue", 17, nil, function(obj)
      loaded = obj
    end)
    deliver_shell { timelineItems = { filteredCount = 101, nodes = { { id = "shell-node" } } } }
    find_skip_request(requests, 99).opts.cb("", "network failure")

    local fallback_request = find_fallback_request(requests)
    assert.is_true(fallback_request.paginate)
    fallback_request.opts.cb(issue_response(101, nodes), nil)
    assert.are.same(100, #loaded.timelineItems.nodes)
  end)

  it("fetches pull details, review threads, and rulesets concurrently and merges them", function()
    local requests, deliver_shell, queries = setup_pull_load_requests()
    local loaded
    local shells = 0

    octo.load("owner/repo", "pull", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function()
        shells = shells + 1
      end,
    })

    assert.are.same(6, #requests)
    local details_request = find_pull_details_request(requests)
    assert.matches("timelineItems", details_request.query)
    assert.is_nil(details_request.query:find("reviewThreads(last:100)", 1, true))
    assert.is_nil(details_request.query:find("rulesets(first: 10", 1, true))
    assert.is_nil(details_request.query:find("latestOpinionatedReviews", 1, true))
    assert.are.same(
      queries.pull_request_review_threads,
      find_request_by_query(requests, queries.pull_request_review_threads).query
    )
    assert.are.same(queries.pull_request_rulesets, find_request_by_query(requests, queries.pull_request_rulesets).query)
    assert.are.same(queries.pull_request_checks, find_request_by_query(requests, queries.pull_request_checks).query)
    details_request.opts.cb(pull_response(1, { { id = "timeline-node" } }), nil)
    deliver_shell { timelineItems = { filteredCount = 1, nodes = { { id = "shell-node" } } } }
    find_request_by_query(requests, queries.pull_request_review_threads).opts.cb(
      vim.json.encode {
        data = { repository = { pullRequest = { reviewThreads = { nodes = { { id = "thread-id" } } } } } },
      },
      nil
    )
    find_request_by_query(requests, queries.pull_request_rulesets).opts.cb(
      vim.json.encode {
        data = {
          repository = {
            rulesets = { nodes = { { name = "required reviews" } } },
            pullRequest = { latestOpinionatedReviews = { nodes = { { state = "APPROVED" } } } },
          },
        },
      },
      nil
    )
    find_request_by_query(requests, queries.pull_request_checks).opts.cb(
      vim.json.encode {
        data = {
          repository = {
            pullRequest = {
              statusCheckRollup = { state = "SUCCESS", contexts = { nodes = {} } },
            },
          },
        },
      },
      nil
    )

    assert.are.same(0, shells)
    assert.are.same("thread-id", loaded.reviewThreads.nodes[1].id)
    assert.are.same("required reviews", loaded._rulesets.nodes[1].name)
    assert.are.same("APPROVED", loaded.latestOpinionatedReviews.nodes[1].state)
    assert.are.same("SUCCESS", loaded.statusCheckRollup.state)
  end)

  it("falls back when a parallel pull review-thread query fails", function()
    local requests, _, queries = setup_pull_load_requests()
    local loaded

    octo.load("owner/repo", "pull", 17, nil, function(obj)
      loaded = obj
    end)
    local threads_request = find_request_by_query(requests, queries.pull_request_review_threads)
    threads_request.opts.cb("", "network failure")

    local fallback_request = find_fallback_request(requests)
    assert.is_true(fallback_request.paginate)
    fallback_request.opts.cb(
      vim.json.encode {
        data = {
          repository = {
            rulesets = { nodes = {} },
            pullRequest = {
              id = "pull-id",
              number = 17,
              timelineItems = { nodes = { { id = "fallback-node" } } },
            },
          },
        },
      },
      nil
    )

    assert.are.same("fallback-node", loaded.timelineItems.nodes[1].id)
  end)

  it("starts full discussion details concurrently and ignores a late shell after details win", function()
    local requests, deliver_shell, queries = setup_discussion_load_requests()
    local loaded
    local shells = 0

    octo.load("owner/repo", "discussion", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function()
        shells = shells + 1
      end,
    })

    assert.are.same(1, #requests)
    assert.are.same(queries.discussion_full_recent, requests[1].query)
    requests[1].opts.cb(discussion_response(1, { { id = "detail-comment" } }), nil)
    deliver_shell { comments = { totalCount = 1, nodes = { { id = "shell-comment" } } } }

    assert.are.same(0, shells)
    assert.are.same("detail-comment", loaded.comments.nodes[1].id)
  end)

  it("renders a discussion shell when it arrives before full details", function()
    local requests, deliver_shell = setup_discussion_load_requests()
    local loaded
    local shells = 0

    octo.load("owner/repo", "discussion", 17, nil, function(obj)
      loaded = obj
    end, {
      on_shell = function()
        shells = shells + 1
      end,
    })
    deliver_shell { comments = { totalCount = 1, nodes = { { id = "shell-comment" } } } }

    assert.are.same(1, shells)
    requests[1].opts.cb(discussion_response(1, { { id = "detail-comment" } }), nil)

    assert.are.same("detail-comment", loaded.comments.nodes[1].id)
  end)

  it("accepts a successful REST diff when gh writes informational stderr", function()
    gh.api.get = function(opts)
      opts.opts.cb("diff --git a/file b/file\n", "non-error gh hint", 0)
    end
    gh.api.graphql = function(opts)
      opts.opts.cb(
        vim.json.encode {
          data = {
            repository = {
              pullRequest = {
                title = "Pull diff title",
                updatedAt = "2026-01-01T00:00:00Z",
                baseRefOid = "base",
                headRefOid = "head",
              },
            },
          },
        },
        nil
      )
    end

    local loaded
    octo.load_pull_diff("owner/repo", 7, nil, function(obj)
      loaded = obj
    end)

    assert.is_table(loaded)
    assert.are.same("diff --git a/file b/file\n", loaded.diff)
    assert.are.same("base...head", loaded.diffFingerprint)
  end)

  it("re-fetches the PR diff when the base moves during the request", function()
    local diff_requests = {}
    local fingerprint_requests = {}
    local errors = 0
    local painted = {}
    local settled
    gh.api.get = function(opts)
      diff_requests[#diff_requests + 1] = opts
    end
    gh.api.graphql = function(opts)
      fingerprint_requests[#fingerprint_requests + 1] = opts
    end

    local function fingerprint(base, head)
      return vim.json.encode { data = { repository = { pullRequest = { baseRefOid = base, headRefOid = head } } } }
    end
    octo.load_pull_diff(
      "owner/repo",
      17,
      nil,
      function(obj)
        painted[#painted + 1] = obj
      end,
      function()
        errors = errors + 1
      end,
      nil,
      function(obj, verified)
        settled = { obj = obj, verified = verified }
      end
    )
    assert.are.same(1, #fingerprint_requests)
    fingerprint_requests[1].opts.cb(fingerprint("base-a", "head-a"), nil, 0)
    assert.are.same(1, #fingerprint_requests, "the confirmation read must wait for REST diff completion")
    assert.are.same(1, #diff_requests)
    diff_requests[1].opts.cb("diff for head-a", nil, 0)
    assert.are.same(1, #painted)
    assert.are.same("diff for head-a", painted[1].diff)
    assert.is_nil(painted[1].diffFingerprint)

    assert.are.same(2, #fingerprint_requests, "confirm after painting the REST diff")
    fingerprint_requests[2].opts.cb(fingerprint("base-b", "head-a"), nil, 0)

    assert.are.same(2, #diff_requests)
    diff_requests[2].opts.cb("PR diff after base move", nil, 0)
    assert.are.same(2, #painted)
    assert.are.same("PR diff after base move", painted[2].diff)
    assert.is_nil(painted[2].diffFingerprint)
    assert.are.same(3, #fingerprint_requests)
    fingerprint_requests[3].opts.cb(fingerprint("base-b", "head-a"), nil, 0)
    assert.are.same(0, errors)
    assert.is_true(settled.verified)
    assert.are.same(painted[2], settled.obj)
    assert.are.same("base-b...head-a", settled.obj.diffFingerprint)
  end)

  it("keeps the latest diff visible without caching after one re-fetch is also unconfirmed", function()
    local diff_requests = {}
    local fingerprint_requests = {}
    local painted = {}
    local warnings = {}
    local errors = 0
    local settled
    notify.info = function(message)
      warnings[#warnings + 1] = message
    end
    gh.api.get = function(opts)
      diff_requests[#diff_requests + 1] = opts
    end
    gh.api.graphql = function(opts)
      fingerprint_requests[#fingerprint_requests + 1] = opts
    end
    local function fingerprint(head)
      return vim.json.encode {
        data = { repository = { pullRequest = { baseRefOid = "base", headRefOid = head } } },
      }
    end

    octo.load_pull_diff(
      "owner/repo",
      17,
      nil,
      function(obj)
        painted[#painted + 1] = obj
      end,
      function()
        errors = errors + 1
      end,
      nil,
      function(obj, verified)
        settled = { obj = obj, verified = verified }
      end
    )
    fingerprint_requests[1].opts.cb(fingerprint "head-a", nil, 0)
    for attempt = 1, 2 do
      diff_requests[attempt].opts.cb("latest diff " .. attempt, nil, 0)
      fingerprint_requests[attempt + 1].opts.cb(fingerprint("head-" .. string.char(97 + attempt)), nil, 0)
    end

    assert.are.same(2, #painted)
    assert.are.same("latest diff 2", settled.obj.diff)
    assert.is_nil(settled.obj.diffFingerprint)
    assert.is_false(settled.verified)
    assert.are.same(0, errors)
    assert.are.same(1, #warnings)
  end)

  it("fetches the PR diff endpoint after the fingerprint preflight", function()
    local diff_request
    local fingerprint_requests = {}
    local painted = {}
    local settled
    gh.api.get = function(opts)
      diff_request = opts
    end
    gh.api.graphql = function(opts)
      fingerprint_requests[#fingerprint_requests + 1] = opts
    end

    octo.load_pull_diff(
      "owner/repo",
      7,
      nil,
      function(obj)
        painted[#painted + 1] = obj
      end,
      nil,
      nil,
      function(obj, verified)
        settled = { obj = obj, verified = verified }
      end
    )

    assert.are.same(1, #fingerprint_requests)
    assert.is_nil(diff_request, "REST must not start before the revision is known")
    fingerprint_requests[1].opts.cb(
      vim.json.encode {
        data = {
          repository = {
            pullRequest = {
              title = "Pull diff title",
              updatedAt = "2026-07-02T00:00:00Z",
              baseRefOid = "base-b",
              headRefOid = "head-b",
            },
          },
        },
      },
      nil,
      0
    )

    assert.is_table(diff_request)
    assert.are.same("/repos/{repo}/pulls/{number}", diff_request[1])
    assert.are.same({ repo = "owner/repo", number = 7 }, diff_request.format)
    diff_request.opts.cb("diff captured by the PR diff endpoint", nil, 0)
    assert.are.same(1, #painted)
    assert.are.same("Pull diff title", painted[1].title)
    assert.are.same(2, #fingerprint_requests)
    fingerprint_requests[2].opts.cb(
      vim.json.encode {
        data = { repository = { pullRequest = { baseRefOid = "base-b", headRefOid = "head-b" } } },
      },
      nil,
      0
    )

    assert.are.same("diff captured by the PR diff endpoint", settled.obj.diff)
    assert.are.same("base-b...head-b", settled.obj.diffFingerprint)
    assert.is_true(settled.verified)
  end)

  it("paints the diff without caching when its initial fingerprint lookup fails", function()
    local fingerprint_request
    local diff_request
    local warnings = {}
    local painted
    local errors = 0
    local settled
    notify.info = function(message)
      warnings[#warnings + 1] = message
    end
    gh.api.graphql = function(opts)
      fingerprint_request = opts
    end
    gh.api.get = function(opts)
      diff_request = opts
    end

    octo.load_pull_diff(
      "owner/repo",
      17,
      nil,
      function(obj)
        painted = obj
      end,
      function()
        errors = errors + 1
      end,
      nil,
      function(obj, verified)
        settled = { obj = obj, verified = verified }
      end
    )
    assert.is_nil(diff_request)
    fingerprint_request.opts.cb("", "fingerprint unavailable", 1)
    assert.is_not_nil(diff_request)
    diff_request.opts.cb("diff data", nil, 0)

    assert.are.same("diff data", painted.diff)
    assert.is_nil(painted.diffFingerprint)
    assert.are.same(painted, settled.obj)
    assert.is_false(settled.verified)
    assert.are.same(0, errors)
    assert.are.same(1, #warnings)
  end)

  it("keeps a painted pull diff visible when revision confirmation fails", function()
    config.values.persistent_cache.enabled = true
    local bufnr = create_named_buffer "octo://github.com/owner/repo/pull/17/diff"
    local writes = {}
    local warnings = {}
    local fingerprint_requests = {}
    local diff_request
    local errors = 0
    persistent_cache.read = function(_, callback)
      callback(nil)
    end
    persistent_cache.write = function(_, data)
      writes[#writes + 1] = data
    end
    notify.info = function(message)
      warnings[#warnings + 1] = message
    end
    gh.api.graphql = function(opts)
      fingerprint_requests[#fingerprint_requests + 1] = opts
    end
    gh.api.get = function(opts)
      diff_request = opts
    end

    octo.load_buffer {
      bufnr = bufnr,
      on_error = function()
        errors = errors + 1
      end,
    }
    fingerprint_requests[1].opts.cb(
      vim.json.encode {
        data = { repository = { pullRequest = { baseRefOid = "base", headRefOid = "head" } } },
      },
      nil,
      0
    )
    diff_request.opts.cb("diff --git a/file b/file\n@@ -1 +1 @@\n-old\n+new\n", nil, 0)
    assert.are.same(2, #fingerprint_requests)
    fingerprint_requests[2].opts.cb("", "confirmation unavailable")

    assert.are.same({
      "diff --git a/file b/file",
      "@@ -1 +1 @@",
      "-old",
      "+new",
      "",
    }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    assert.is_nil(vim.b[bufnr].octo_loading_skeleton)
    assert.is_nil(_G.octo_buffers[bufnr].node.diffFingerprint)
    assert.is_false(vim.b[bufnr].octo_cached or false)
    assert.are.same(0, #writes)
    assert.are.same(1, #warnings)
    assert.are.same(0, errors)
    polling.untrack_buffer(bufnr)
  end)

  it("uses verified diff fingerprints for polling and reloads changed revisions", function()
    config.values.poll.enabled = true
    config.values.poll.interval = 10000
    local timer_callback
    vim.schedule_wrap = function(callback)
      return callback
    end
    vim.uv.new_timer = function()
      return {
        start = function(_, _, _, callback)
          timer_callback = callback
        end,
        stop = function() end,
        close = function() end,
        is_closing = function()
          return false
        end,
      }
    end
    local bufnr = create_named_buffer "octo://github.com/owner/repo/pull/17/diff"
    local graphql_requests = {}
    local diff_requests = {}
    gh.api.graphql = function(opts)
      graphql_requests[#graphql_requests + 1] = opts
    end
    gh.api.get = function(opts)
      diff_requests[#diff_requests + 1] = opts
    end

    local function fingerprint(head)
      return vim.json.encode {
        data = {
          repository = {
            pullRequest = {
              baseRefOid = "base",
              headRefOid = head,
              updatedAt = "2026-01-01T00:00:00Z",
            },
          },
        },
      }
    end

    octo.load_buffer { bufnr = bufnr }
    graphql_requests[1].opts.cb(fingerprint "head-a", nil, 0)
    diff_requests[1].opts.cb("diff for head-a", nil, 0)
    graphql_requests[2].opts.cb(fingerprint "head-a", nil, 0)

    local tracking = polling.status().buffers[bufnr]
    assert.are.same("base...head-a", tracking.last_diff_fingerprint)
    assert.is_true(polling.status().running)
    assert.is_false(tracking.loading)
    assert.is_function(timer_callback)

    local function poll_once(expected_requests)
      tracking.last_polled_at = nil
      timer_callback()
      assert.are.same(expected_requests, #graphql_requests)
    end

    poll_once(3)
    graphql_requests[3].opts.cb(fingerprint "head-a", nil)
    assert.are.same(1, #diff_requests, "an unchanged poll must not reload the REST diff")
    assert.are.same(3, #graphql_requests, "an unchanged poll must not start another load")

    poll_once(4)
    graphql_requests[4].opts.cb(fingerprint "head-b", nil)
    assert.are.same(5, #graphql_requests)
    graphql_requests[5].opts.cb(fingerprint "head-b", nil, 0)
    assert.are.same(2, #diff_requests)
    diff_requests[2].opts.cb("diff for head-b", nil, 0)
    graphql_requests[6].opts.cb(fingerprint "head-b", nil, 0)

    assert.are.same(2, #diff_requests)
    assert.are.same("base...head-b", polling.status().buffers[bufnr].last_diff_fingerprint)
    assert.is_truthy(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("diff for head-b", 1, true)
    )
  end)

  it("does not cache a pull diff until its revision confirmation matches", function()
    config.values.persistent_cache.enabled = true
    polling.track_buffer = function() end
    local bufnr = create_named_buffer "octo://github.com/owner/repo/pull/17/diff"
    local writes = {}
    local fingerprint_requests = {}
    local diff_request
    persistent_cache.read = function(_, callback)
      callback(nil)
    end
    persistent_cache.write = function(_, data)
      writes[#writes + 1] = data
    end
    gh.api.graphql = function(opts)
      fingerprint_requests[#fingerprint_requests + 1] = opts
    end
    gh.api.get = function(opts)
      diff_request = opts
    end
    local function fingerprint()
      return vim.json.encode {
        data = { repository = { pullRequest = { baseRefOid = "base", headRefOid = "head" } } },
      }
    end

    octo.load_buffer { bufnr = bufnr }
    fingerprint_requests[1].opts.cb(fingerprint(), nil, 0)
    diff_request.opts.cb("diff data", nil, 0)

    assert.are.same(0, #writes)
    assert.is_nil(_G.octo_buffers[bufnr].node.diffFingerprint)
    fingerprint_requests[2].opts.cb(fingerprint(), nil, 0)

    assert.are.same(1, #writes)
    assert.are.same("base...head", writes[1].object.diffFingerprint)
  end)

  it("does not cache an exhausted one-time pull diff retry and keeps the latest paint", function()
    config.values.persistent_cache.enabled = true
    polling.track_buffer = function() end
    local bufnr = create_named_buffer "octo://github.com/owner/repo/pull/17/diff"
    local writes = {}
    local warnings = {}
    local fingerprint_requests = {}
    local diff_requests = {}
    persistent_cache.read = function(_, callback)
      callback(nil)
    end
    persistent_cache.write = function(_, data)
      writes[#writes + 1] = data
    end
    notify.info = function(message)
      warnings[#warnings + 1] = message
    end
    gh.api.graphql = function(opts)
      fingerprint_requests[#fingerprint_requests + 1] = opts
    end
    gh.api.get = function(opts)
      diff_requests[#diff_requests + 1] = opts
    end
    local function fingerprint(head)
      return vim.json.encode {
        data = { repository = { pullRequest = { baseRefOid = "base", headRefOid = head } } },
      }
    end

    octo.load_buffer { bufnr = bufnr }
    fingerprint_requests[1].opts.cb(fingerprint "head-a", nil, 0)
    for attempt = 1, 2 do
      diff_requests[attempt].opts.cb("latest diff " .. attempt, nil, 0)
      fingerprint_requests[attempt + 1].opts.cb(fingerprint("head-" .. string.char(97 + attempt)), nil, 0)
    end

    assert.are.same(0, #writes)
    assert.are.same("latest diff 2", _G.octo_buffers[bufnr].node.diff)
    assert.is_nil(_G.octo_buffers[bufnr].node.diffFingerprint)
    assert.are.same(1, #warnings)
  end)

  it("keeps a cached marker and surfaces an error when revalidation fails", function()
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    seed_cached_issue { id = "cached", number = 17, title = "Cached issue" }
    local requests, get_buffer = install_async_load_stubs()
    local errors = 0

    octo.load_buffer {
      bufnr = bufnr,
      on_error = function()
        errors = errors + 1
      end,
    }
    assert.is_true(vim.wait(1000, function()
      return get_buffer() ~= nil and vim.b[bufnr].octo_cached
    end))

    requests[1].opts.on_error()

    assert.are.same(1, errors)
    assert.is_true(vim.b[bufnr].octo_cached)
    assert.are.same("cached", get_buffer().node.id)
  end)

  it("renders stale cached data before fresh data and marks it until revalidation", function()
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    seed_cached_issue { id = "cached", number = 17, title = "Cached issue" }
    local requests, get_buffer = install_async_load_stubs()

    octo.load_buffer { bufnr = bufnr }
    assert.is_true(vim.wait(1000, function()
      return get_buffer() ~= nil
    end))
    assert.are.same("cached", get_buffer().node.id)
    assert.is_true(vim.b[bufnr].octo_cached)

    requests[1].callback { id = "fresh" }

    assert.are.same("fresh", get_buffer().node.id)
    assert.is_nil(vim.b[bufnr].octo_cached)
    assert.are.same(
      {},
      vim.api.nvim_buf_get_extmarks(bufnr, vim.api.nvim_create_namespace "octo_persistent_cache", 0, -1, {})
    )
  end)

  it("prefers the complete cached object over a cached shell that arrives first", function()
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    seed_cached_issue { id = "cached", number = 17, title = "Cached issue" }
    local requests, get_buffer = install_async_load_stubs()

    octo.load_buffer { bufnr = bufnr }
    -- The in-memory preview cache answers before the full-object file read.
    requests[1].opts.on_shell({ id = "cached-shell", _loadState = "shell", _timelineIncomplete = true }, true)
    assert.is_nil(get_buffer())

    assert.is_true(vim.wait(1000, function()
      return get_buffer() ~= nil
    end))
    vim.wait(50)
    assert.are.same("cached", get_buffer().node.id)
  end)

  it("paints a deferred cached shell when the full-object cache misses", function()
    config.values.persistent_cache.enabled = true
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    local full_cache_callback
    persistent_cache.read = function(_, callback)
      full_cache_callback = callback
    end
    local requests, get_buffer = install_async_load_stubs()

    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell({ id = "cached-shell", _loadState = "shell" }, true)
    assert.is_nil(get_buffer())

    full_cache_callback(nil)
    assert.is_true(vim.wait(1000, function()
      return get_buffer() ~= nil
    end))
    assert.are.same("cached-shell", get_buffer().node.id)
    assert.is_true(vim.b[bufnr].octo_cached)
  end)

  it("redraws a revalidated warm pull diff after clearing its cached marker", function()
    config.values.persistent_cache.enabled = true
    local bufnr = create_named_buffer "octo://github.com/owner/repo/pull/17/diff"
    local cache_key = persistent_cache.key("github.com", "owner/repo", "pull_diff", 17, nil, "octo-test-user")
    local cached_diff = {
      id = "owner/repo#17:diff",
      number = 17,
      title = "Cached PR diff",
      diff = "diff --git a/file.lua b/file.lua\n-old\n+new",
    }
    local write_complete = false
    persistent_cache.write(cache_key, { object = cached_diff }, function()
      write_complete = true
    end)
    assert.is_true(vim.wait(5000, function()
      return write_complete
    end))

    local receive_fresh_diff
    octo.load_pull_diff = function(_, _, _, callback, _, _, on_settled)
      receive_fresh_diff = function(obj)
        callback(obj)
        on_settled(obj, true)
      end
    end
    local redraws = 0
    vim.api.nvim__redraw = function(opts)
      redraws = redraws + 1
      assert.are.same(bufnr, opts.buf)
    end

    octo.load_buffer { bufnr = bufnr }
    assert.is_true(vim.wait(1000, function()
      return vim.b[bufnr].octo_cached == true
    end))
    receive_fresh_diff(vim.deepcopy(cached_diff))

    assert.is_nil(vim.b[bufnr].octo_cached)
    assert.are.same(1, redraws)
  end)

  it("does not paint text-only cache snapshots instead of the cached object", function()
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    seed_cached_issue { id = "cached", number = 17, title = "Cached issue" }
    local _, get_buffer = install_async_load_stubs()

    octo.load_buffer { bufnr = bufnr }
    assert.is_true(vim.wait(1000, function()
      return get_buffer() ~= nil and vim.b[bufnr].octo_cached
    end))

    assert.are_not.same({ "cached issue snapshot" }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  end)

  it("rejects cache payloads missing fields required by issue rendering", function()
    config.values.persistent_cache.enabled = true
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    local incomplete = {
      id = "cached-incomplete",
      number = 17,
      title = "Cached issue",
      body = "",
      timelineItems = { nodes = {} },
      _loadState = "complete",
    }
    persistent_cache.read = function(_, callback)
      callback { object = incomplete }
    end
    local requests, get_buffer = install_async_load_stubs()

    octo.load_buffer { bufnr = bufnr }
    assert.is_true(vim.wait(100, function()
      return requests[1] ~= nil
    end))
    vim.wait(100, function()
      return false
    end, 10)

    assert.is_nil(get_buffer())
    assert.is_nil(vim.b[bufnr].octo_cached)
  end)

  it("rolls back a partial real cache render so live completion can paint", function()
    config.values.persistent_cache.enabled = true
    config.values.enable_native_completion = false
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    local cached = {
      id = "cached",
      number = 17,
      title = "Cached issue",
      body = "",
      url = "https://github.com/owner/repo/issues/17",
      author = { login = "author" },
      state = "OPEN",
      createdAt = "2026-01-01T00:00:00Z",
      updatedAt = "2026-01-01T00:00:00Z",
      assignees = {},
      labels = { nodes = {} },
      reactionGroups = {},
      timelineItems = { nodes = {} },
      _loadState = "complete",
    }
    persistent_cache.read = function(_, callback)
      callback { object = cached }
    end
    local requests = install_async_load_stubs()
    local render_attempts = 0
    octo.create_buffer = function(...)
      render_attempts = render_attempts + 1
      return original_create_buffer(...)
    end

    octo.load_buffer { bufnr = bufnr }
    assert.is_true(vim.wait(1000, function()
      return render_attempts == 1
    end))
    assert.is_nil(_G.octo_buffers[bufnr])
    assert.is_nil(vim.b[bufnr].octo_cached)
    assert.is_true(vim.b[bufnr].octo_loading_skeleton)
    assert.is_false(vim.bo[bufnr].modified)
    assert.is_false(vim.bo[bufnr].modifiable)
    assert.are.same({ "Loading issue #17 from owner/repo…" }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    for _, namespace in pairs(vim.api.nvim_get_namespaces()) do
      assert.are.same({}, vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, {}))
    end

    requests[1].callback {
      id = "fresh",
      number = 17,
      title = "Fresh issue",
      body = "",
      url = "https://github.com/owner/repo/issues/17",
      author = { login = "author" },
      state = "OPEN",
      createdAt = "2026-01-01T00:00:00Z",
      updatedAt = "2026-01-01T00:00:00Z",
      assignees = { nodes = {} },
      labels = { nodes = {} },
      reactionGroups = {},
      timelineItems = { nodes = {} },
    }

    assert.are.same("fresh", _G.octo_buffers[bufnr].node.id)
    assert.is_nil(vim.b[bufnr].octo_cached)
  end)

  it("rejects incomplete full-object cache payloads before rendering", function()
    config.values.persistent_cache.enabled = true
    local cache_key = persistent_cache.key("github.com", "owner/repo", "issue", 73, nil, "octo-test-user")
    local written = false
    persistent_cache.write(cache_key, { object = { id = "incomplete" } }, function()
      written = true
    end)
    assert.is_true(vim.wait(5000, function()
      return written
    end))

    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/73"
    local requests, get_buffer = install_async_load_stubs()
    octo.load_buffer { bufnr = bufnr }
    vim.wait(100, function()
      return get_buffer() ~= nil
    end)

    assert.is_nil(get_buffer())
  end)

  it("keeps stale-cache edits while retaining the complete live model", function()
    local bufnr = create_named_buffer "octo://github.com/owner/repo/issue/17"
    seed_cached_issue { id = "cached", number = 17, title = "Cached issue" }
    local requests, get_buffer = install_async_load_stubs()
    local local_changes = 0

    octo.load_buffer {
      bufnr = bufnr,
      on_local_changes = function()
        local_changes = local_changes + 1
      end,
    }
    assert.is_true(vim.wait(1000, function()
      return get_buffer() ~= nil
    end))
    get_buffer().dirty = true

    requests[1].callback { id = "fresh" }

    assert.are.same("fresh", get_buffer().node.id)
    assert.is_true(get_buffer().dirty)
    assert.is_true(get_buffer().reload_after_save)
    assert.are.same(1, local_changes)
    assert.is_nil(vim.b[bufnr].octo_cached)
  end)

  it("keeps the complete render visible while a background refresh receives its shell", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests, get_buffer = install_async_load_stubs()
    vim.api.nvim_buf_call(bufnr, function()
      octo.create_buffer("issue", { id = "complete", _loadState = "complete" })
    end)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "complete saved view" })
    local complete_model = get_buffer()

    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell({ id = "cached shell", _loadState = "shell" }, true)
    requests[1].opts.on_shell { id = "shell", _loadState = "shell" }

    assert.are.same("complete", complete_model.node.id)
    assert.are.same({ "complete saved view" }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))

    requests[1].callback { id = "full", _loadState = "complete" }
    -- The live model is repainted in place rather than recreated.
    assert.are.equal(complete_model, _G.octo_buffers[bufnr])
    assert.are.same("full", complete_model.node.id)
  end)

  it("keeps shell edits while retaining the complete model for save", function()
    local bufnr = create_named_buffer "octo://owner/repo/pull/17"
    local requests, get_buffer = install_async_load_stubs()
    local local_changes = 0
    octo.load_buffer {
      bufnr = bufnr,
      on_local_changes = function()
        local_changes = local_changes + 1
      end,
    }

    requests[1].opts.on_shell { id = "shell" }
    local buffer = get_buffer()
    buffer.dirty = true
    requests[1].callback { id = "complete" }

    assert.are.same("complete", buffer.node.id)
    assert.is_true(buffer.dirty)
    assert.is_true(buffer.reload_after_save)
    assert.is_true(buffer.timeline_loading_cleared)
    assert.are.same(1, local_changes)
  end)

  it("ignores callbacks from an older reload while the latest load wins", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests, get_buffer = install_async_load_stubs()
    octo.load_buffer { bufnr = bufnr }
    octo.load_buffer { bufnr = bufnr }

    requests[1].opts.on_shell { id = "stale-shell" }
    assert.is_nil(get_buffer())
    requests[2].opts.on_shell { id = "current-shell" }
    requests[1].callback { id = "stale-complete" }
    requests[2].callback { id = "current-complete" }

    assert.are.same("current-complete", get_buffer().node.id)
  end)

  it("does not render after the target buffer closes mid-load", function()
    local bufnr = create_named_buffer "octo://owner/repo/discussion/17"
    local requests, get_buffer = install_async_load_stubs()
    local errors = 0
    octo.load_buffer {
      bufnr = bufnr,
      on_error = function()
        errors = errors + 1
      end,
    }
    vim.api.nvim_buf_delete(bufnr, { force = true })

    requests[1].opts.on_shell { id = "shell" }
    requests[1].callback { id = "complete" }

    assert.is_nil(get_buffer())
    assert.are.same(0, errors)
  end)

  it("preserves closed comment folds across the phase-two rerender", function()
    local constants = require "octo.constants"
    local bufnr = create_named_buffer "octo://owner/repo/pull/17"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "header", "body one", "body two", "body three", "tail" })
    local old_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, 1, 0, { end_row = 4 })
    vim.cmd [[setlocal foldmethod=manual]]
    vim.cmd [[1,5fold]]
    vim.cmd [[1foldopen]]

    local requests, get_buffer = install_async_load_stubs(function(buffer)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "header", "body one", "body two", "body three", "tail" })
      local new_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, 1, 0, { end_row = 4 })
      buffer.commentsMetadata = { { id = "comment-1", extmark = new_mark } }
      vim.cmd [[1,5fold]]
      vim.cmd [[1foldopen]]
    end)
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell" }
    get_buffer().commentsMetadata = { { id = "comment-1", extmark = old_mark } }
    vim.cmd [[1foldclose]]

    requests[1].callback { id = "complete" }

    assert.are.same(1, vim.fn.foldclosed(3))
  end)

  it("preserves separate fold states in every window displaying the buffer", function()
    local constants = require "octo.constants"
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "header", "body one", "body two", "body three", "tail" })
    local old_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, 0, 0, { end_row = 4 })
    vim.cmd [[setlocal foldmethod=manual]]
    vim.cmd [[1,5fold]]
    local first_win = vim.api.nvim_get_current_win()
    vim.cmd "vsplit"
    local second_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_call(first_win, function()
      vim.cmd [[1foldclose]]
    end)
    vim.api.nvim_win_call(second_win, function()
      vim.api.nvim_win_set_cursor(second_win, { 1, 0 })
      vim.cmd "normal! zo"
    end)
    assert.are.same(
      1,
      vim.api.nvim_win_call(first_win, function()
        return vim.fn.foldclosed(3)
      end)
    )
    assert.are.same(
      -1,
      vim.api.nvim_win_call(second_win, function()
        return vim.fn.foldclosed(3)
      end)
    )

    local requests, get_buffer = install_async_load_stubs(function(buffer)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "header", "body one", "body two", "body three", "tail" })
      local new_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, 0, 0, { end_row = 4 })
      buffer.commentsMetadata = { { id = "comment-1", extmark = new_mark } }
      for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
        vim.api.nvim_win_call(win, function()
          vim.cmd "normal! zE"
          vim.cmd [[setlocal foldmethod=manual]]
          vim.cmd [[1,5fold]]
        end)
      end
    end)
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell" }
    get_buffer().commentsMetadata = { { id = "comment-1", extmark = old_mark } }

    requests[1].callback { id = "complete" }

    assert.are.same(
      1,
      vim.api.nvim_win_call(first_win, function()
        return vim.fn.foldclosed(3)
      end)
    )
    assert.are.same(
      -1,
      vim.api.nvim_win_call(second_win, function()
        return vim.fn.foldclosed(3)
      end)
    )
    vim.cmd "only!"
  end)

  it("preserves nested folds hidden under a closed comment parent", function()
    local constants = require "octo.constants"
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local lines = { "comment start", "outer body", "<details>", "nested body", "</details>", "comment end", "tail" }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    local old_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, 0, 0, { end_row = 6 })
    vim.cmd [[setlocal foldmethod=manual]]
    vim.cmd [[setlocal foldnestmax=20]]
    vim.cmd [[1,6fold]]
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd "normal! zo"
    vim.cmd [[3,5fold]]
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd "normal! zc"

    local requests, get_buffer = install_async_load_stubs(function(buffer)
      vim.cmd [[silent! normal! zE]]
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      local new_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, 0, 0, { end_row = 6 })
      buffer.commentsMetadata = { { id = "comment-1", extmark = new_mark } }
      vim.cmd [[setlocal foldmethod=manual]]
      vim.cmd [[setlocal foldnestmax=20]]
      vim.cmd [[1,6fold]]
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      vim.cmd "normal! zo"
      vim.cmd [[3,5fold]]
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      vim.cmd "normal! zo"
    end)
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell" }
    get_buffer().commentsMetadata = { { id = "comment-1", extmark = old_mark } }

    requests[1].callback { id = "complete" }
    assert.are.same(1, vim.fn.foldclosed(4))
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd "normal! zo"
    assert.are.same(3, vim.fn.foldclosed(4))
  end)

  it("preserves open comment and closed nested details fold states by comment ID", function()
    local constants = require "octo.constants"
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local render_count = 0
    local requests, get_buffer = install_async_load_stubs(function(buffer)
      render_count = render_count + 1
      vim.cmd "silent! normal! zE"
      local lines = {}
      if render_count > 1 then
        vim.list_extend(lines, { "new event", "another event" })
      end
      vim.list_extend(
        lines,
        { "title", "comment start", "outer body", "<details>", "nested body", "</details>", "comment end" }
      )
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      local comment_start = render_count > 1 and 3 or 1
      local mark =
        vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, comment_start, 0, { end_row = #lines })
      buffer.commentsMetadata = { { id = "comment-1", extmark = mark } }
      vim.cmd [[setlocal foldmethod=manual]]
      vim.cmd [[setlocal foldnestmax=20]]
      if render_count == 1 then
        vim.cmd [[2,7fold]]
        vim.cmd [[2foldopen]]
        vim.cmd [[4,6fold]]
        vim.cmd [[4foldopen]]
      else
        vim.cmd [[4,9fold]]
        vim.cmd [[4foldopen]]
        vim.cmd [[6,8fold]]
        vim.cmd [[6foldopen]]
      end
    end)
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell" }
    local current_buffer = get_buffer()
    current_buffer:render_issue()
    vim.cmd [[4foldclose]]

    requests[1].callback { id = "complete" }

    assert.are.same(-1, vim.fn.foldclosed(4))
    assert.are.same(6, vim.fn.foldclosed(7))
  end)

  it("fails real shell waiters when a load terminates before complete data arrives", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests = install_async_load_stubs()
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell", _loadState = "shell" }

    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = { _loadState = "shell" },
    }
    local completed, failed = 0, 0
    local failure_message
    buffer:when_complete(function()
      completed = completed + 1
    end, function(message)
      failed = failed + 1
      failure_message = message
    end)

    requests[1].opts.on_error()

    assert.are.same(0, completed)
    assert.are.same(1, failed)
    assert.is_string(failure_message)
  end)

  it("completes shell waiters with full data even when local edits defer painting", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests = install_async_load_stubs()
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell", _loadState = "shell" }

    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = { _loadState = "shell" },
    }
    local completed = 0
    local failures = 0
    buffer:when_complete(function()
      completed = completed + 1
    end, function(message)
      failures = failures + 1
      assert.is_truthy(message)
    end)
    buffer.titleMetadata.dirty = true

    requests[1].callback { id = "complete", _loadState = "complete" }

    assert.are.same(1, completed)
    assert.are.same(0, failures)
    assert.are.same("complete", buffer.node.id)
    assert.is_true(buffer.reload_after_save)
  end)

  it("clears the loading skeleton and notifies its caller once on terminal failure", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests = install_async_load_stubs()
    local errors = 0
    octo.load_buffer {
      bufnr = bufnr,
      on_error = function()
        errors = errors + 1
      end,
    }
    requests[1].opts.on_skeleton()

    assert.is_function(requests[1].opts.on_error)
    requests[1].opts.on_error()
    requests[1].opts.on_error()

    assert.are.same(1, errors)
    assert.is_nil(vim.b[bufnr].octo_loading_skeleton)
    assert.are.same({ "" }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  end)

  it("ignores an in-flight callback after its load generation is invalidated", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests, get_buffer = install_async_load_stubs()
    octo.load_buffer { bufnr = bufnr }

    octo.invalidate_load(bufnr)
    requests[1].opts.on_shell { id = "stale-after-unload" }

    assert.is_nil(get_buffer())
  end)

  it("shows a non-editable loading skeleton for an empty issue buffer", function()
    local bufnr = create_named_buffer "octo://owner/repo/issue/17"
    local requests = install_async_load_stubs()
    vim.bo[bufnr].modifiable = false

    octo.load_buffer {
      bufnr = bufnr,
      auth_context_resolved = true,
      auth_context = { hostname = "github.com", token = "fake", fingerprint = "test", env = {} },
    }
    requests[1].opts.on_skeleton()

    assert.are.same({ "Loading issue #17 from owner/repo…" }, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    assert.is_false(vim.bo[bufnr].modifiable)
  end)

  it("preserves the cursor moved during phase two and rerenders discussion buffers as discussions", function()
    local bufnr = create_named_buffer "octo://owner/repo/discussion/17"
    local requests, get_buffer = install_async_load_stubs(function(buffer)
      vim.api.nvim_buf_set_lines(buffer.bufnr, 0, -1, false, { "one", "two", "three", "four", "five" })
    end)
    octo.load_buffer { bufnr = bufnr }
    requests[1].opts.on_shell { id = "shell" }

    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "one", "two", "three", "four", "five" })
    vim.api.nvim_win_set_cursor(0, { 4, 2 })
    requests[1].callback { id = "complete" }

    assert.are.same({ 4, 2 }, vim.api.nvim_win_get_cursor(0))
    assert.are.same(1, get_buffer().discussion_rendered)
  end)

  it("passes hostname when loading pull request diff buffers", function()
    local graphql_opts
    local get_opts
    local bufnr = create_named_buffer "octo://github.enterprise.com/owner/repo/pull/7/diff"

    gh.api.graphql = function(opts)
      graphql_opts = opts
      opts.opts.cb(
        vim.json.encode {
          data = {
            repository = {
              pullRequest = {
                baseRefOid = "base",
                headRefOid = "head",
              },
            },
          },
        },
        nil
      )
    end
    gh.api.get = function(opts)
      get_opts = opts
      opts.opts.cb("", nil)
    end
    polling.track_buffer = function() end

    octo.load_buffer { bufnr = bufnr }

    assert.are.same("github.enterprise.com", graphql_opts.opts.hostname)
    assert.are.same("github.enterprise.com", get_opts.opts.hostname)
  end)
end)
