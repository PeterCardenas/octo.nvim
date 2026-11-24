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
  local original_gh_run
  local original_get_current_review
  local startinsert_called
  local startinsert_reverse_line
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
    startinsert_reverse_line = nil
    vim.cmd = function(command)
      if command == "startinsert" then
        startinsert_called = true
      elseif command == "startinsert!" then
        startinsert_called = true
        startinsert_reverse_line = vim.api.nvim_win_get_cursor(0)[1]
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
    _G.octo_buffers[bufnr] = buffer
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
    original_gh_run = gh.run
    original_get_current_review = require("octo.reviews").get_current_review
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
    require("octo.gh").run = original_gh_run
    require("octo.reviews").get_current_review = original_get_current_review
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
    buffer:update_metadata()
    assert.are.equal("shell draft", draft.body)
    assert.are.equal("edited oldest activity", old_comment.body)

    buffer:save()
    assert.is_true(buffer.save_waiting_for_complete)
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

  it("deletes the newer of two drafts by its extmark identity", function()
    vim.fn.confirm = function()
      return 1
    end
    local commands = require "octo.commands"
    local function set_body(metadata, body)
      local start_line = utils.get_extmark_region(
        bufnr,
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
      )
      vim.api.nvim_buf_set_lines(bufnr, start_line, start_line + 1, false, { body })
    end

    commands.add_pr_issue_or_review_thread_comment()
    local first_draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    set_body(first_draft, "keep me")
    commands.add_pr_issue_or_review_thread_comment()
    local second_draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    set_body(second_draft, "delete me")

    local second_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, second_draft.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { second_start + 1, 0 })
    commands.delete_comment()

    buffer:update_metadata()
    assert.is_true(vim.api.nvim_buf_get_lines(bufnr, second_start, second_start + 1, false)[1] ~= "delete me")
    assert.are.equal("keep me", first_draft.body)
    assert.is_true(first_draft.dirty)
    assert.is_false(vim.tbl_contains(buffer.commentsMetadata, second_draft))
  end)

  it("rejects deleting a draft while its create request is in flight", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    vim.fn.confirm = function()
      return 1
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "create in flight" })
    buffer:save()
    assert.is_true(draft.creating)

    vim.api.nvim_win_set_cursor(0, { draft_start + 1, 0 })
    require("octo.commands").delete_comment()

    assert.are.equal(1, #requests)
    assert.is_true(vim.tbl_contains(buffer.commentsMetadata, draft))
    assert.is_true(vim.api.nvim_buf_get_lines(bufnr, draft_start, draft_start + 1, false)[1] == "create in flight")
    assert.is_true(table.concat(errors, "\\n"):find("being created", 1, true) ~= nil)
  end)

  it("preserves edits typed into a replacement shell after :e! starts", function()
    vim.api.nvim_buf_set_name(bufnr, "octo://github.com/owner/repo/issue/17")
    local gh = require "octo.gh"
    gh.get_auth_context = function(hostname, callback)
      callback { hostname = hostname or "github.com", token = "fake", fingerprint = "test", env = {} }
    end
    local octo = require "octo"
    local reload_callback
    octo.load = function(_, _, _, _, callback)
      reload_callback = callback
    end

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local old_draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local old_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, old_draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, old_start, old_start + 1, false, { "discard this pre-reload draft" })

    local original_model = buffer
    local reload_options = {
      bufnr = bufnr,
      auth_context_resolved = true,
      auth_context = { hostname = "github.com", token = "fake", fingerprint = "test", env = {} },
      discard_local_changes = true,
    }
    octo.load_buffer(reload_options)
    assert.is_function(reload_callback)
    assert.are.equal(original_model, reload_options.discard_snapshot.buffer)

    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local shell_node = make_issue {}
    shell_node._loadState = "shell"
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = shell_node,
    }
    buffer:render_issue()
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local replacement_draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local replacement_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(
        bufnr,
        constants.OCTO_COMMENT_NS,
        replacement_draft.extmark,
        { details = true }
      )
    )
    vim.api.nvim_buf_set_lines(bufnr, replacement_start, replacement_start + 1, false, { "keep replacement edit" })
    buffer:update_metadata()
    assert.are.equal("keep replacement edit", replacement_draft.body)
    assert.is_true(vim.bo[bufnr].modified)
    assert.are_not.equal(reload_options.discard_snapshot.buffer, buffer)

    local server_issue = make_issue { make_comment("server-id", "server view") }
    server_issue._loadState = "complete"
    reload_callback(server_issue)

    assert.are.equal("keep replacement edit", replacement_draft.body)
    assert.is_true(replacement_draft.dirty)
    local lines = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\\n")
    assert.is_true(lines:find("keep replacement edit", 1, true) ~= nil)
    assert.is_nil(lines:find("discard this pre-reload draft", 1, true))
  end)

  it("deletes the saved comment at its live extmark after a newer draft is inserted", function()
    local gh = require "octo.gh"
    local delete_request
    gh.api.graphql = function(request)
      delete_request = request
    end
    vim.fn.confirm = function()
      return 1
    end

    local saved_comment
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "new-id" then
        saved_comment = metadata
      end
    end
    assert.is_not_nil(saved_comment)
    local saved_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, saved_comment.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { saved_start + 1, 0 })
    require("octo.commands").delete_comment()
    assert.is_not_nil(delete_request)

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "live draft" })

    delete_request.opts.cb(vim.json.encode {}, nil)

    buffer:update_metadata()
    assert.are.equal("live draft", draft.body)
    assert.is_true(draft.dirty)
    assert.are.equal(-1, draft.id)
    assert.is_true(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\\n"):find("live draft", 1, true) ~= nil
    )
    assert.is_nil(buffer:get_reaction_metadata "new-id")
  end)

  it("keeps the timeline anchor after body reactions are added and removed", function()
    local groups = {
      { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } },
    }
    buffer.node.reactionGroups = groups
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer:render_issue()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(
        bufnr,
        constants.OCTO_COMMENT_NS,
        buffer.bodyMetadata.extmark,
        { details = true }
      )
    )
    vim.api.nvim_win_set_cursor(0, { body_start + 1, 0 })
    local before_reaction_line = buffer:get_timeline_start_line()
    require("octo.commands").reaction_action "THUMBS_UP"
    local added_groups = {
      { content = "THUMBS_UP", viewerHasReacted = true, users = { totalCount = 1 } },
    }
    requests[1].opts.cb(
      vim.json.encode { data = { addReaction = { subject = { reactionGroups = added_groups } } } },
      nil
    )
    assert.are.equal(before_reaction_line + 2, buffer:get_timeline_start_line())

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "surviving draft" })

    body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(
        bufnr,
        constants.OCTO_COMMENT_NS,
        buffer.bodyMetadata.extmark,
        { details = true }
      )
    )
    vim.api.nvim_win_set_cursor(0, { body_start + 1, 0 })
    require("octo.commands").reaction_action "THUMBS_UP"
    local removed_groups = {
      { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } },
    }
    requests[2].opts.cb(
      vim.json.encode { data = { removeReaction = { subject = { reactionGroups = removed_groups } } } },
      nil
    )
    buffer:update_metadata()
    assert.is_nil(buffer.bodyMetadata.reactionLine)
    assert.are.equal("surviving draft", draft.body)
    assert.is_true(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\\n"):find("surviving draft", 1, true) ~= nil
    )
  end)

  it("keeps a Q&A discussion timeline anchor after its first body reaction", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { make_discussion_comment("answer-comment", "answer comment") },
    }
    buffer.node.reactionGroups = {
      { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(
        bufnr,
        constants.OCTO_COMMENT_NS,
        buffer.bodyMetadata.extmark,
        { details = true }
      )
    )
    vim.api.nvim_win_set_cursor(0, { body_start + 1, 0 })
    local anchor_before = buffer:get_timeline_start_line()
    require("octo.commands").reaction_action "THUMBS_UP"
    requests[1].opts.cb(
      vim.json.encode {
        data = {
          addReaction = {
            subject = {
              reactionGroups = {
                { content = "THUMBS_UP", viewerHasReacted = true, users = { totalCount = 1 } },
              },
            },
          },
        },
      },
      nil
    )
    assert.are.equal(anchor_before + 2, buffer:get_timeline_start_line())

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local draft_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    assert.are.equal(anchor_before + 2, buffer:get_timeline_start_line())
  end)

  it("coalesces writes while one new comment create is in flight", function()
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
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "first body" })

    buffer:save()
    buffer:save()
    assert.are.equal(1, #requests)

    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "edited while creating" })
    buffer:save()
    assert.are.equal(1, #requests)
    requests[1].opts.cb(
      vim.json.encode {
        data = { addComment = { commentEdge = { node = { id = "created-once", body = "first body" } } } },
      },
      nil
    )

    assert.are.equal("created-once", draft.id)
    assert.are.equal("first body", draft.savedBody)
    assert.are.equal("edited while creating", draft.body)
    assert.is_true(draft.dirty)
    buffer:save()
    assert.are.equal(2, #requests)
    assert.is_true(requests[2].f.query:find("created-once", 1, true) ~= nil)
    assert.is_true(requests[2].f.query:find("edited while creating", 1, true) ~= nil)
  end)

  it("serializes updates to an existing comment and sends the latest body", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local comment
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "new-id" then
        comment = metadata
      end
    end
    assert.is_not_nil(comment)
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "first update" })
    buffer:save()
    assert.are.equal(1, #requests)

    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "latest update" })
    buffer:save()
    assert.are.equal(1, #requests)

    requests[1].opts.cb(
      vim.json.encode { data = { updateIssueComment = { issueComment = { body = "first update" } } } },
      nil
    )
    assert.are.equal(2, #requests)
    assert.is_true(requests[2].f.query:find("latest update", 1, true) ~= nil)
    requests[2].opts.cb(
      vim.json.encode { data = { updateIssueComment = { issueComment = { body = "latest update" } } } },
      nil
    )

    buffer:update_metadata()
    assert.are.equal("latest update", comment.savedBody)
    assert.is_false(comment.dirty)
  end)

  it("coalesces deferred writes made while phase two is pending", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    buffer.node._loadState = "shell"
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "deferred draft" })

    buffer:save()
    buffer:save()
    local complete = make_issue {
      make_comment("old-id", "oldest activity"),
      make_comment("new-id", "newest activity"),
    }
    complete.id = "complete-issue-id"
    complete._loadState = "complete"
    buffer:update_node(complete)

    assert.are.equal(1, #requests)
    assert.is_true(requests[1].f.query:find("complete-issue-id", 1, true) ~= nil)
  end)

  it("reports a later save after phase two terminates instead of leaving it queued", function()
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    buffer.node._loadState = "shell"
    buffer:save()
    buffer:fail_completion_waiters "phase two failed"
    buffer:save()

    assert.are.equal(2, #errors)
    assert.is_true(errors[1]:find("phase two failed", 1, true) ~= nil)
    assert.is_true(errors[2]:find("phase two failed", 1, true) ~= nil)
  end)

  it("clears modified after a successful save when both marker columns are disabled", function()
    config.values.ui.use_statuscolumn = false
    config.values.ui.use_signcolumn = false
    local gh = require "octo.gh"
    local request
    gh.api.graphql = function(value)
      request = value
    end
    local comment
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "new-id" then
        comment = metadata
      end
    end
    local comment_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, comment_start, comment_start + 1, false, { "edited with no markers" })
    buffer:save()
    request.opts.cb(
      vim.json.encode {
        data = {
          updateIssueComment = { issueComment = { id = "new-id", body = "edited with no markers" } },
        },
      },
      nil
    )
    assert.is_false(vim.bo[bufnr].modified)
  end)

  it("places a quoted reply after every line of a long source comment", function()
    local quoted_body = table.concat({
      "quote one",
      "quote two",
      "quote three",
      "quote four",
      "quote five",
      "quote six",
      "quote seven",
      "quote eight",
    }, "\n")
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = make_issue { make_comment("long-id", quoted_body) },
    }
    buffer:render_issue()
    local source_comment = buffer.commentsMetadata[1]
    local source_body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, source_comment.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { source_body_start + 1, 0 })

    require("octo.commands").add_pr_issue_or_review_thread_comment_reply()

    assert.is_true(vim.wait(1000, function()
      return startinsert_reverse_line ~= nil
    end))
    local quote_eight_line
    for index, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line == "> quote eight" then
        quote_eight_line = index
      end
    end
    assert.are.equal(quote_eight_line, startinsert_reverse_line)
  end)

  it("replies to the top-level parent after a discussion reply is saved", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { make_discussion_comment("parent-id", "discussion parent") },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local parent = buffer.commentsMetadata[1]
    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()

    local child
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 and metadata.replyTo == "parent-id" then
        child = metadata
      end
    end
    assert.is_not_nil(child)
    local child_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, child.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, child_start, child_start + 1, false, { "saved child" })

    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    buffer:save()
    assert.are.equal(1, #requests)
    requests[1].opts.cb(vim.json.encode { id = "saved-child-id", body = "saved child" }, nil)
    assert.are.same({ id = "parent-id" }, child.replyTo)

    local saved_child_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, child.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { saved_child_start + 1, 0 })
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local second_reply
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 and metadata ~= child then
        second_reply = metadata
      end
    end
    assert.is_not_nil(second_reply)
    assert.are.equal("parent-id", second_reply.replyTo)
  end)

  it("discards an unsaved draft and reloads the server view with :e!", function()
    vim.api.nvim_buf_set_name(bufnr, "octo://github.com/owner/repo/issue/17")
    local gh = require "octo.gh"
    gh.get_auth_context = function(hostname, callback)
      callback { hostname = hostname or "github.com", token = "fake", fingerprint = "test", env = {} }
    end
    local octo = require "octo"
    local reload_callback
    octo.load = function(_, _, _, _, callback)
      reload_callback = callback
    end

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "discard me" })

    vim.cmd "edit!"
    assert.is_function(reload_callback)
    local server_issue = make_issue { make_comment("server-id", "server view") }
    server_issue._loadState = "complete"
    reload_callback(server_issue)

    local loaded_buffer = _G.octo_buffers[bufnr]
    assert.is_not_nil(loaded_buffer)
    assert.are.equal("complete", loaded_buffer.node._loadState)
    for _, metadata in ipairs(loaded_buffer.commentsMetadata) do
      assert.are_not.equal(-1, metadata.id)
    end
    local lines = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\\n")
    assert.is_true(lines:find("server view", 1, true) ~= nil)
    assert.is_nil(lines:find("discard me", 1, true))
  end)

  it("repaints a shell after deleting its last never-submitted draft", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    buffer.node._loadState = "shell"
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer:render_issue()
    buffer.reload_after_save = true
    local fresh = make_issue { make_comment("remote-id", "remote shell activity") }
    fresh._loadState = "complete"
    local loaded_options
    require("octo").load_buffer = function(opts)
      loaded_options = opts
      buffer:update_node(fresh)
      buffer:render_issue()
    end

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    vim.fn.confirm = function()
      return 1
    end
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { draft_start + 1, 0 })
    require("octo.commands").delete_comment()
    assert.is_true(vim.wait(1000, function()
      return loaded_options ~= nil and buffer.node._loadState == "complete"
    end))

    assert.are.equal(0, #requests)
    assert.is_true(loaded_options.retain_complete_render)
    assert.is_nil(buffer:get_reaction_metadata(-1))
    assert.is_true(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\\n"):find("remote shell activity", 1, true) ~= nil
    )
  end)

  it("reloads after phase two when the final local draft is discarded", function()
    local gh = require "octo.gh"
    gh.get_auth_context = function(hostname, callback)
      callback { hostname = hostname or "github.com", token = "fake", fingerprint = "test", env = {} }
    end
    local octo = require "octo"
    local load_count = 0
    local phase_two_callback
    local fresh = make_issue { make_comment("remote-id", "remote activity") }
    fresh._loadState = "complete"
    octo.load = function(_, _, _, _, callback)
      load_count = load_count + 1
      if load_count == 1 then
        phase_two_callback = callback
      else
        callback(fresh)
      end
    end
    buffer.node._loadState = "shell"
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer:render_issue()
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "discarded phase-two draft" })

    vim.api.nvim_buf_set_name(bufnr, "octo://github.com/owner/repo/issue/17")
    octo.load_buffer {
      bufnr = bufnr,
      auth_context_resolved = true,
      auth_context = { hostname = "github.com", token = "fake", fingerprint = "test", env = {} },
    }
    phase_two_callback(make_issue { make_comment("remote-id", "remote activity") })
    assert.is_true(buffer.reload_after_save)
    vim.fn.confirm = function()
      return 1
    end
    local live_draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { live_draft_start + 1, 0 })
    require("octo.commands").delete_comment()

    assert.is_true(vim.wait(1000, function()
      return load_count == 2 and _G.octo_buffers[bufnr] ~= buffer
    end))
    local lines = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\\n")
    assert.is_true(lines:find("remote activity", 1, true) ~= nil)
    assert.is_nil(lines:find("discarded phase-two draft", 1, true))
  end)

  it("extends a submitted REST reply thread so the reply can be deleted before reload", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local CommentMetadata = require("octo.model.comment-metadata").CommentMetadata
    local ThreadMetadata = require("octo.model.thread-metadata").ThreadMetadata
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = make_issue {},
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_issue()
    local thread_start = vim.api.nvim_buf_line_count(bufnr)
    vim.api.nvim_buf_set_lines(
      bufnr,
      thread_start,
      thread_start,
      false,
      { "thread heading", "root comment", "", "thread tail" }
    )
    local root_extmark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, thread_start + 1, 0, {
      end_row = thread_start + 2,
      end_col = 0,
    })
    local root = CommentMetadata:new {
      author = "author",
      id = "root-id",
      databaseId = 42,
      savedBody = "root comment",
      body = "root comment",
      extmark = root_extmark,
      viewerCanUpdate = true,
      viewerCanDelete = true,
      viewerDidAuthor = true,
      kind = "PullRequestReviewComment",
      reactionGroups = {},
      replyTo = "",
      replyToRest = "42",
    }
    local thread_mark_id = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, thread_start, 0, {
      end_row = thread_start + 3,
      end_col = 0,
    })
    buffer.commentsMetadata = { root }
    buffer.threadsMetadata = {
      [tostring(thread_mark_id)] = ThreadMetadata:new {
        threadId = "thread-id",
        replyTo = "root-id",
        replyToRest = "42",
        reviewId = "review-id",
        path = "file.lua",
        line = 1,
      },
    }
    buffer.ready = true
    require("octo.reviews").get_current_review = function()
      return nil
    end
    local rest_request
    require("octo.gh").run = function(request)
      rest_request = request
    end
    local commands = require "octo.commands"
    vim.api.nvim_win_set_cursor(0, { thread_start + 2, 0 })
    commands.add_pr_issue_or_review_thread_comment()
    local reply = buffer.commentsMetadata[#buffer.commentsMetadata]
    local reply_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, reply_start, reply_start + 1, false, { "REST reply" })
    buffer:save()
    assert.is_not_nil(rest_request)
    rest_request.cb(vim.json.encode { id = 99, node_id = "reply-node-id", body = "REST reply" }, "")

    local reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    local reply_body_start = utils.get_extmark_region(bufnr, reply_mark)
    local thread = buffer:get_thread_at_line(reply_body_start + 1)
    assert.is_not_nil(thread)
    assert.are.equal("thread-id", thread.threadId)
    vim.api.nvim_win_set_cursor(0, { reply_body_start + 1, 0 })
    local delete_request
    require("octo.gh").api.graphql = function(request)
      delete_request = request
    end
    vim.fn.confirm = function()
      return 1
    end
    commands.delete_comment()
    assert.is_not_nil(delete_request)
    assert.is_true(delete_request.f.query:find("reply-node-id", 1, true) ~= nil)
  end)

  it("keeps the visually last pending reply in the thread for either callback order", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local CommentMetadata = require("octo.model.comment-metadata").CommentMetadata
    local ThreadMetadata = require("octo.model.thread-metadata").ThreadMetadata
    local gh = require "octo.gh"

    local function run_callbacks(first_reply)
      if buffer then
        buffer:clear()
      end
      buffer = OctoBuffer:new {
        bufnr = bufnr,
        repo = "owner/repo",
        kind = "reviewthread",
        node = {},
      }
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
        "thread header",
        "root body",
        "",
        "lower reply",
        "",
        "upper reply",
        "",
        "thread tail",
      })
      local function comment_metadata(id, body, row)
        local extmark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_COMMENT_NS, row - 1, 0, {
          end_row = row + 2,
          end_col = 0,
        })
        return CommentMetadata:new {
          author = "author",
          id = id,
          databaseId = 0,
          savedBody = id == -1 and "" or body,
          body = body,
          dirty = id == -1,
          extmark = extmark,
          viewerCanUpdate = true,
          viewerCanDelete = true,
          viewerDidAuthor = true,
          kind = "PullRequestReviewComment",
          reactionGroups = {},
          replyTo = id == "root-id" and "" or "root-id",
          reviewId = "review-id",
        }
      end
      local root = comment_metadata("root-id", "root body", 1)
      local lower = comment_metadata(-1, "lower reply", 3)
      local upper = comment_metadata(-1, "upper reply", 5)
      buffer.commentsMetadata = { root, lower, upper }
      local thread_mark_id = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, 0, 0, {
        end_row = 7,
        end_col = 0,
      })
      buffer.threadsMetadata = {
        [tostring(thread_mark_id)] = ThreadMetadata:new {
          threadId = "thread-id",
          replyTo = "root-id",
          reviewId = "review-id",
          path = "file.lua",
          line = 1,
        },
      }
      buffer.ready = true
      _G.octo_buffers[bufnr] = buffer
      local requests = {}
      gh.api.graphql = function(request)
        requests[#requests + 1] = request
      end
      buffer:update_metadata()
      buffer:do_add_thread_comment(lower)
      buffer:do_add_thread_comment(upper)
      assert.are.equal(2, #requests)

      local function deliver(request, id, body)
        request.opts.cb(
          vim.json.encode {
            data = {
              addPullRequestReviewComment = {
                comment = {
                  id = id,
                  body = body,
                  pullRequest = {
                    reviewThreads = {
                      nodes = {
                        {
                          id = "thread-id",
                          comments = { nodes = { { id = id, body = body } } },
                        },
                      },
                    },
                  },
                },
              },
            },
          },
          nil
        )
      end
      local requests_by_body = {}
      for _, request in ipairs(requests) do
        requests_by_body[request.f.query:find("upper reply", 1, true) and "upper" or "lower"] = request
      end
      local second_reply = first_reply == "upper" and "lower" or "upper"
      for _, reply in ipairs { first_reply, second_reply } do
        deliver(requests_by_body[reply], reply .. "-id", reply .. " reply")
      end

      local upper_line = utils.get_extmark_region(
        bufnr,
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, upper.extmark, { details = true })
      ) + 1
      local thread = buffer:get_thread_at_line(upper_line)
      assert.is_not_nil(thread)
      assert.are.equal("thread-id", thread.threadId)
      assert.is_false(lower.dirty)
      assert.is_false(upper.dirty)
    end

    run_callbacks "upper"
    run_callbacks "lower"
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
