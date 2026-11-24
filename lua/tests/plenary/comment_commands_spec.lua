local config = require "octo.config"
local constants = require "octo.constants"
local utils = require "octo.utils"

local function make_comment(id, body)
  return {
    __typename = "IssueComment",
    id = id,
    author = { login = "author" },
    viewerDidAuthor = false,
    viewerCanUpdate = false,
    viewerCanDelete = false,
    createdAt = "2026-01-01T00:00:00Z",
    lastEditedAt = vim.NIL,
    body = body,
    reactionGroups = {},
    includesCreatedEdit = false,
  }
end

local function make_discussion_comment(id, body, reply_to)
  return {
    id = id,
    author = { login = "author" },
    viewerDidAuthor = false,
    viewerCanUpdate = true,
    viewerCanDelete = true,
    createdAt = "2026-01-01T00:00:00Z",
    lastEditedAt = vim.NIL,
    body = body,
    reactionGroups = {},
    replyTo = reply_to,
    includesCreatedEdit = false,
    replies = { totalCount = 0, nodes = {} },
  }
end

local function make_discussion(comments)
  return {
    id = "discussion-node",
    number = 8,
    title = "Discussion title",
    body = "Question body",
    url = "https://github.com/owner/repo/discussions/8",
    author = { login = "author" },
    viewerDidAuthor = false,
    category = { name = "Ideas" },
    createdAt = "2026-01-01T00:00:00Z",
    updatedAt = "2026-01-02T00:00:00Z",
    closed = false,
    isAnswered = true,
    labels = { nodes = {} },
    comments = { totalCount = #comments, nodes = comments },
    answer = {
      author = { login = "answerer" },
      viewerDidAuthor = false,
      createdAt = "2026-01-02T00:00:00Z",
      body = "accepted answer",
    },
    poll = vim.NIL,
    reactionGroups = {},
    viewerCanUpdate = false,
    lastEditedAt = vim.NIL,
    includesCreatedEdit = false,
  }
end

local function make_issue(comments)
  return {
    id = "issue-node",
    number = 17,
    url = "https://github.com/owner/repo/issues/17",
    title = "Issue title",
    body = "Issue body",
    state = "OPEN",
    stateReason = vim.NIL,
    author = { login = "author" },
    viewerDidAuthor = false,
    authorAssociation = "NONE",
    createdAt = "2026-01-01T00:00:00Z",
    updatedAt = "2026-01-02T00:00:00Z",
    closedAt = vim.NIL,
    lastEditedAt = vim.NIL,
    includesCreatedEdit = false,
    viewerCanUpdate = false,
    assignees = { nodes = {} },
    projectItems = { nodes = {} },
    parent = vim.NIL,
    milestone = vim.NIL,
    labels = { nodes = {} },
    issueType = vim.NIL,
    reactionGroups = {},
    timelineItems = { nodes = comments },
    participants = { nodes = {} },
  }
end

describe("adding a top-level comment", function()
  local bufnr
  local buffer
  local old_config
  local original_buffers
  local original_get_current_buffer
  local original_cmd
  local original_add
  local original_graphql
  local original_error
  local original_confirm
  local original_load_buffer
  local original_octo_load
  local original_get_auth_context
  local startinsert_called
  local redraw_count

  before_each(function()
    old_config = {
      timeline_order = config.values.timeline_order,
      use_signcolumn = config.values.ui.use_signcolumn,
      use_statuscolumn = config.values.ui.use_statuscolumn,
      cache_enabled = config.values.persistent_cache.enabled,
      native_completion = config.values.enable_native_completion,
    }
    config.values.timeline_order = "newest_first"
    config.values.ui.use_signcolumn = false
    config.values.ui.use_statuscolumn = true
    original_buffers = _G.octo_buffers
    _G.octo_buffers = {}
    original_get_current_buffer = utils.get_current_buffer
    original_cmd = vim.cmd
    startinsert_called = false
    vim.cmd = function(command)
      if command == "startinsert" then
        startinsert_called = true
      elseif command ~= "normal Gk" then
        original_cmd(command)
      end
    end
    package.loaded["octo.commands"] = nil
    package.loaded["octo.model.octo-buffer"] = nil
    buffer = nil
    bufnr = vim.api.nvim_create_buf(false, true)
    vim.bo[bufnr].buftype = "acwrite"
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = make_issue { make_comment("old-id", "oldest activity"), make_comment("new-id", "newest activity") },
    }
    buffer:render_issue()
    vim.api.nvim_set_current_buf(bufnr)
    utils.get_current_buffer = function()
      return buffer
    end
    original_add = require("octo.ui.statuscolumn").add
    redraw_count = 0
    require("octo.ui.statuscolumn").add = function()
      redraw_count = redraw_count + 1
    end
    local gh = require "octo.gh"
    original_graphql = gh.api.graphql
    original_error = utils.error
    original_confirm = vim.fn.confirm
    original_load_buffer = require("octo").load_buffer
    original_octo_load = require("octo").load
    original_get_auth_context = gh.get_auth_context
  end)

  after_each(function()
    config.values.timeline_order = old_config.timeline_order
    config.values.ui.use_signcolumn = old_config.use_signcolumn
    config.values.ui.use_statuscolumn = old_config.use_statuscolumn
    config.values.persistent_cache.enabled = old_config.cache_enabled
    config.values.enable_native_completion = old_config.native_completion
    utils.get_current_buffer = original_get_current_buffer
    vim.cmd = original_cmd
    require("octo.ui.statuscolumn").add = original_add
    require("octo.gh").api.graphql = original_graphql
    utils.error = original_error
    vim.fn.confirm = original_confirm
    require("octo").load_buffer = original_load_buffer
    require("octo").load = original_octo_load
    require("octo.gh").get_auth_context = original_get_auth_context
    _G.octo_buffers = original_buffers
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
    package.loaded["octo.commands"] = nil
    package.loaded["octo.model.octo-buffer"] = nil
  end)

  it("inserts a draft at the timeline start with its cursor in the body", function()
    local commands = require "octo.commands"
    commands.add_pr_issue_or_review_thread_comment()

    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local function line_of(text)
      for index, line in ipairs(lines) do
        if line:find(text, 1, true) then
          return index
        end
      end
    end
    local function row_of(metadata)
      local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, {})
      return mark[1]
    end
    local newest_metadata
    local oldest_metadata
    local draft_metadata
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "new-id" then
        newest_metadata = metadata
      elseif metadata.id == "old-id" then
        oldest_metadata = metadata
      elseif metadata.id == -1 then
        draft_metadata = metadata
      end
    end

    assert.is_true(line_of "Issue body" < row_of(draft_metadata) + 1)
    assert.is_true(row_of(draft_metadata) < row_of(newest_metadata))
    assert.is_true(row_of(newest_metadata) < row_of(oldest_metadata))
    assert.are.equal("IssueComment", draft_metadata.kind)
    local cursor = vim.api.nvim_win_get_cursor(0)
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft_metadata.extmark, { details = true })
    )
    assert.are.equal(body_start + 1, cursor[1])
    assert.is_true(vim.fn.foldlevel(cursor[1]) > 0)
    assert.are.equal(-1, vim.fn.foldclosed(cursor[1]))
    local cursor_comment = buffer:get_comment_at_line(cursor[1])
    assert.are.equal(-1, cursor_comment and cursor_comment.id)
    assert.is_true(startinsert_called)
    assert.is_true(redraw_count > 0)

    local mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft_metadata.extmark, { details = true })
    assert.is_true(mark[1] <= vim.api.nvim_win_get_cursor(0)[1] - 1)
  end)

  it("inserts discussion comments above the newest activity and leaves replies under their parent", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion {
        make_discussion_comment("parent-id", "parent comment"),
        make_discussion_comment("newest-id", "newest discussion activity"),
      },
    }
    buffer:render_discussion()

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local top_level_draft
    local newest_comment
    local parent_comment
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 and utils.is_blank(metadata.replyTo) then
        top_level_draft = metadata
      elseif metadata.id == "newest-id" then
        newest_comment = metadata
      elseif metadata.id == "parent-id" then
        parent_comment = metadata
      end
    end
    local function row_of(metadata)
      local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, {})
      return mark[1]
    end
    assert.is_not_nil(top_level_draft)
    assert.is_true(row_of(top_level_draft) < row_of(newest_comment))
    local answer_line
    for index, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line:find("accepted answer", 1, true) then
        answer_line = index
        break
      end
    end
    assert.is_true(answer_line < row_of(top_level_draft) + 1)

    local parent_body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_comment.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_body_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()

    local reply_draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 and metadata.replyTo == "parent-id" then
        reply_draft = metadata
      end
    end
    assert.is_not_nil(reply_draft)
    assert.is_true(row_of(newest_comment) < row_of(parent_comment))
    assert.is_true(row_of(parent_comment) < row_of(reply_draft))
  end)

  it("binds multiple discussion drafts to their own mutation responses", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion {},
    }
    buffer:render_discussion()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local commands = require "octo.commands"
    commands.add_pr_issue_or_review_thread_comment()
    commands.add_pr_issue_or_review_thread_comment()

    local drafts = {}
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        drafts[#drafts + 1] = metadata
      end
    end
    assert.are.equal(2, #drafts)
    for index, metadata in ipairs(drafts) do
      local body = index == 1 and "discussion one" or "discussion two"
      local start_row = utils.get_extmark_region(
        bufnr,
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
      )
      vim.api.nvim_buf_set_lines(bufnr, start_row, start_row + 1, false, { body })
    end

    buffer:save()
    assert.are.equal(2, #requests)
    local request_by_body = {}
    for _, request in ipairs(requests) do
      request_by_body[request.f.body] = request
    end
    request_by_body["discussion two"].opts.cb(
      vim.json.encode { id = "saved-discussion-two", body = "discussion two" },
      nil
    )
    request_by_body["discussion one"].opts.cb(
      vim.json.encode { id = "saved-discussion-one", body = "discussion one" },
      nil
    )

    local ids_by_body = {}
    for _, metadata in ipairs(drafts) do
      ids_by_body[metadata.body] = metadata.id
      assert.is_false(metadata.dirty)
    end
    assert.are.equal("saved-discussion-one", ids_by_body["discussion one"])
    assert.are.equal("saved-discussion-two", ids_by_body["discussion two"])
  end)

  for _, reverse_responses in ipairs { false, true } do
    local responses_reversed = reverse_responses
    it("binds each of two saved drafts to its own response (reverse=" .. tostring(responses_reversed) .. ")", function()
      local gh = require "octo.gh"
      local requests = {}
      gh.api.graphql = function(request)
        requests[#requests + 1] = request
      end
      local commands = require "octo.commands"
      commands.add_pr_issue_or_review_thread_comment()
      commands.add_pr_issue_or_review_thread_comment()

      local drafts = {}
      for _, metadata in ipairs(buffer.commentsMetadata) do
        if metadata.id == -1 then
          drafts[#drafts + 1] = metadata
        end
      end
      assert.are.equal(2, #drafts)
      for index, metadata in ipairs(drafts) do
        local body = index == 1 and "draft one" or "draft two"
        local start_row = utils.get_extmark_region(
          bufnr,
          vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
        )
        vim.api.nvim_buf_set_lines(bufnr, start_row, start_row + 1, false, { body })
      end

      buffer:save()
      assert.are.equal(2, #requests)
      local request_by_body = {}
      for _, request in ipairs(requests) do
        local query = request.f.query
        if query:find("draft one", 1, true) then
          request_by_body["draft one"] = request
        elseif query:find("draft two", 1, true) then
          request_by_body["draft two"] = request
        end
      end
      assert.is_not_nil(request_by_body["draft one"])
      assert.is_not_nil(request_by_body["draft two"])

      local function deliver(body, id)
        request_by_body[body].opts.cb(
          vim.json.encode {
            data = { addComment = { commentEdge = { node = { id = id, body = body } } } },
          },
          nil
        )
      end
      if responses_reversed then
        deliver("draft two", "saved-two")
        deliver("draft one", "saved-one")
      else
        deliver("draft one", "saved-one")
        deliver("draft two", "saved-two")
      end

      local ids_by_body = {}
      for _, metadata in ipairs(drafts) do
        ids_by_body[metadata.body] = metadata.id
        assert.is_false(metadata.dirty)
      end
      assert.are.equal("saved-one", ids_by_body["draft one"])
      assert.are.equal("saved-two", ids_by_body["draft two"])
    end)
  end

  it("adds and removes a reaction on a saved top comment without moving the timeline anchor", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    local start_row = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, start_row, start_row + 1, false, { "reactable draft" })
    buffer:save()
    requests[1].opts.cb(
      vim.json.encode {
        data = { addComment = { commentEdge = { node = { id = "saved-reactable", body = "reactable draft" } } } },
      },
      nil
    )
    local timeline_line = buffer:get_timeline_start_line()

    local added_groups = { { content = "THUMBS_UP", viewerHasReacted = true, users = { totalCount = 1 } } }
    require("octo.commands").reaction_action "THUMBS_UP"
    assert.is_true(requests[2].f.query:find("saved-reactable", 1, true) ~= nil)
    requests[2].opts.cb(
      vim.json.encode { data = { addReaction = { subject = { reactionGroups = added_groups } } } },
      nil
    )
    assert.are.equal(timeline_line, buffer:get_timeline_start_line())
    assert.is_not_nil(draft.reactionLine)

    local removed_groups = { { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } } }
    require("octo.commands").reaction_action "THUMBS_UP"
    assert.is_true(requests[3].f.query:find("saved-reactable", 1, true) ~= nil)
    requests[3].opts.cb(
      vim.json.encode { data = { removeReaction = { subject = { reactionGroups = removed_groups } } } },
      nil
    )
    assert.are.equal(timeline_line, buffer:get_timeline_start_line())
    assert.is_nil(draft.reactionLine)
    assert.is_true(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)[start_row + 1] == "reactable draft")
  end)

  it("deletes a newest-first draft without removing older timeline activity", function()
    local gh = require "octo.gh"
    local request_count = 0
    gh.api.graphql = function()
      request_count = request_count + 1
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    vim.fn.confirm = function()
      return 1
    end

    require("octo.commands").delete_comment()

    for _, metadata in ipairs(buffer.commentsMetadata) do
      assert.are_not.equal(-1, metadata.id)
    end
    assert.are.equal(0, request_count)
    local lines = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    assert.is_true(lines:find("newest activity", 1, true) ~= nil)
    assert.is_true(lines:find("oldest activity", 1, true) ~= nil)
    assert.is_nil(buffer:get_reaction_metadata(-1))
  end)

  it("saves edits to the correct newest and oldest comments without leaving dirty state", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end

    local edited = {}
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "old-id" or metadata.id == "new-id" then
        local body = metadata.id == "old-id" and "edited oldest" or "edited newest"
        local start_row = utils.get_extmark_region(
          bufnr,
          vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
        )
        vim.api.nvim_buf_set_lines(bufnr, start_row, start_row + 1, false, { body })
        edited[metadata.id] = { metadata = metadata, body = body }
      end
    end

    buffer:save()
    assert.are.equal(2, #requests)
    for _, request in ipairs(requests) do
      local query = request.f.query
      local body = query:find("edited oldest", 1, true) and "edited oldest" or "edited newest"
      local id = body == "edited oldest" and "old-id" or "new-id"
      request.opts.cb(
        vim.json.encode {
          data = { updateIssueComment = { issueComment = { id = id, body = body } } },
        },
        nil
      )
    end

    for id, edit in pairs(edited) do
      assert.are.equal(edit.body, edit.metadata.savedBody)
      assert.is_false(edit.metadata.dirty)
      assert.are.equal(id, edit.metadata.id)
    end
    assert.is_false(vim.bo[bufnr].modified)
  end)

  it("keeps a failed draft dirty and reports the transport error", function()
    local gh = require "octo.gh"
    local request
    local error_message
    gh.api.graphql = function(value)
      request = value
    end
    utils.error = function(message)
      error_message = message
    end

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    local start_row = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { start_row + 1, 0 })
    vim.cmd "normal! aunsaved draft"
    assert.is_true(vim.bo[bufnr].modified)

    buffer:save()
    assert.is_not_nil(request)
    request.opts.cb(nil, "fake transport failure")

    assert.are.equal(-1, draft.id)
    assert.are.equal("unsaved draft", draft.body)
    assert.is_true(draft.dirty)
    assert.is_true(vim.bo[bufnr].modified)
    assert.are.equal("fake transport failure", error_message)
  end)

  it("preserves a shell draft, saves against full data, and repaints the complete view", function()
    config.values.persistent_cache.enabled = false
    config.values.enable_native_completion = false
    vim.api.nvim_buf_set_name(bufnr, "octo://github.com/owner/repo/issue/17")
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(value)
      requests[#requests + 1] = value
    end
    gh.get_auth_context = function(hostname, callback)
      callback { hostname = hostname or "github.com", token = "fake", fingerprint = "test", env = {} }
    end
    local octo = require "octo"
    local phase_two_callback
    local load_count = 0
    local fresh = make_issue {
      make_comment("older-id", "older activity"),
      make_comment("old-id", "edited oldest activity"),
      make_comment("new-id", "newest activity"),
      make_comment("saved-shell", "shell draft"),
    }
    fresh.id = "complete-issue-id"
    fresh._loadState = "complete"
    local complete = make_issue {
      make_comment("older-id", "older activity"),
      make_comment("old-id", "oldest activity"),
      make_comment("new-id", "newest activity"),
    }
    complete.id = "complete-issue-id"
    complete._loadState = "complete"
    octo.load = function(_, _, _, _, callback)
      load_count = load_count + 1
      if load_count == 1 then
        phase_two_callback = callback
      else
        callback(fresh)
      end
    end

    buffer.node._loadState = "shell"
    buffer.node._timelineIncomplete = true
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer:render_issue()
    octo.load_buffer {
      bufnr = bufnr,
      auth_context_resolved = true,
      auth_context = { hostname = "github.com", token = "fake", fingerprint = "test", env = {} },
    }
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    local start_row = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, start_row, start_row + 1, false, { "shell draft" })
    local old_comment
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "old-id" then
        old_comment = metadata
      end
    end
    assert.is_not_nil(old_comment)
    local old_start_row = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, old_comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, old_start_row, old_start_row + 1, false, { "edited oldest activity" })

    buffer:save()
    assert.are.equal(0, #requests)
    assert.is_function(phase_two_callback)
    phase_two_callback(complete)

    assert.are.equal("complete", buffer.node._loadState)
    assert.are.equal(2, #requests)
    local add_request
    local update_request
    for _, request in ipairs(requests) do
      if request.f.query:find("updateIssueComment", 1, true) then
        update_request = request
      else
        add_request = request
      end
    end
    assert.is_not_nil(add_request)
    assert.is_not_nil(update_request)
    assert.is_true(add_request.f.query:find("complete-issue-id", 1, true) ~= nil)
    assert.is_true(update_request.f.query:find("old-id", 1, true) ~= nil)
    local loading_ns = vim.api.nvim_get_namespaces().octo_timeline_loading
    assert.are.equal(0, #vim.api.nvim_buf_get_extmarks(bufnr, loading_ns, 0, -1, {}))

    add_request.opts.cb(
      vim.json.encode {
        data = { addComment = { commentEdge = { node = { id = "saved-shell", body = "shell draft" } } } },
      },
      nil
    )
    update_request.opts.cb(
      vim.json.encode {
        data = { updateIssueComment = { issueComment = { id = "old-id", body = "edited oldest activity" } } },
      },
      nil
    )
    assert.is_true(vim.wait(1000, function()
      return load_count == 2 and octo_buffers[bufnr] ~= buffer
    end))

    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local saved_line
    local newest_line
    local edited_line
    local older_line
    local saved_count = 0
    for index, line in ipairs(lines) do
      if line:find("shell draft", 1, true) then
        saved_line = index
        saved_count = saved_count + 1
      elseif line:find("newest activity", 1, true) then
        newest_line = index
      elseif line:find("edited oldest activity", 1, true) then
        edited_line = index
      elseif line:find("older activity", 1, true) then
        older_line = index
      end
    end
    assert.are.equal(1, saved_count)
    assert.is_true(saved_line < newest_line)
    assert.is_true(newest_line < edited_line)
    assert.is_true(edited_line < older_line)
    assert.are.equal("saved-shell", octo_buffers[bufnr].commentsMetadata[1].id)
    assert.are.equal("edited oldest activity", octo_buffers[bufnr]:get_reaction_metadata("old-id").savedBody)
    assert.is_false(vim.bo[bufnr].modified)
    assert.is_nil(vim.b[bufnr].octo_cached)
    require("octo.polling").stop()
  end)

  it("navigates comments in newest-first visual order", function()
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local navigation = require "octo.navigation"
    local function current_comment_id()
      local line = vim.api.nvim_win_get_cursor(0)[1]
      local comment = buffer:get_comment_at_line(line)
      return comment and comment.id
    end

    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    navigation.next_comment()
    assert.are.equal(-1, current_comment_id())
    navigation.next_comment()
    assert.are.equal("new-id", current_comment_id())
    navigation.next_comment()
    assert.are.equal("old-id", current_comment_id())
    navigation.prev_comment()
    assert.are.equal("new-id", current_comment_id())
  end)

  it("keeps appending at the bottom with oldest_first", function()
    config.values.timeline_order = "oldest_first"
    -- Render again with the baseline order before invoking the command.
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer:render_issue()

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local function row_of(metadata)
      local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, {})
      return mark[1]
    end
    local newest_metadata
    local oldest_metadata
    local draft_metadata
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "new-id" then
        newest_metadata = metadata
      elseif metadata.id == "old-id" then
        oldest_metadata = metadata
      elseif metadata.id == -1 then
        draft_metadata = metadata
      end
    end

    assert.is_true(row_of(oldest_metadata) < row_of(newest_metadata))
    assert.is_true(row_of(newest_metadata) < row_of(draft_metadata))
  end)
end)
