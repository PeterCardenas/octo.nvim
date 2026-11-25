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

  it("keeps text typed after confirming a saved-comment deletion when marker columns are disabled", function()
    config.values.ui.use_signcolumn = false
    config.values.ui.use_statuscolumn = false
    local comment = buffer.commentsMetadata[2]
    local original_body = comment.body
    local comment_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { comment_start + 1, 0 })

    require("octo.commands").delete_comment()
    assert.is_not_nil(request)
    vim.api.nvim_buf_set_lines(bufnr, comment_start, comment_start + 1, false, { "typed after confirmation" })
    request.opts.cb(vim.json.encode { data = { deleteIssueComment = {} } }, nil)

    buffer:update_metadata()
    assert.is_true(vim.tbl_contains(buffer.commentsMetadata, comment))
    assert.are.equal(-1, comment.id)
    assert.are.equal("typed after confirmation", comment.body)
    assert.are.equal("", comment.savedBody)
    assert.is_true(comment.dirty)
    assert.is_true(vim.bo[bufnr].modified)

    local create_request
    require("octo.gh").api.graphql = function(value)
      create_request = value
    end
    buffer:save()
    assert.is_not_nil(create_request)
    assert.is_truthy(create_request.f.query:find("addComment", 1, true))
    assert.is_nil(create_request.f.query:find("updateIssueComment", 1, true))
  end)

  it("rebuilds a retained submitted PR reply with its REST parent route", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local writers = require "octo.ui.writers"
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "pull",
      node = { id = "pull-id", title = "Pull title", body = "Pull body" },
    }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local root_comment = {
      id = "parent-node",
      databaseId = 98,
      author = { login = "author" },
      createdAt = "2026-01-01T00:00:00Z",
      lastEditedAt = vim.NIL,
      body = "root comment",
      viewerCanUpdate = true,
      viewerCanDelete = true,
      viewerDidAuthor = true,
      reactionGroups = {},
      state = "SUBMITTED",
      pullRequestReview = { id = "submitted-review" },
      originalCommit = { abbreviatedOid = "abcdef" },
      diffHunk = "@@ -1,1 +1,1 @@\n-old\n+new",
      path = "file.lua",
      diffSide = "RIGHT",
    }
    local reply = vim.deepcopy(root_comment)
    reply.id = "comment-id"
    reply.databaseId = 99
    reply.body = "old reply"
    reply.replyTo = { id = "parent-node", url = "https://github.com/owner/repo/pull/17#discussion_r42" }
    local thread = {
      id = "submitted-thread",
      path = "file.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 1,
      originalStartLine = 1,
      line = 1,
      startLine = 1,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = { nodes = { root_comment, reply } },
    }
    writers.write_threads(bufnr, { thread })
    local comment = buffer.commentsMetadata[2]
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    local comment_start = utils.get_extmark_region(bufnr, mark)
    local delete_request
    local rest_request
    require("octo.gh").api.graphql = function(request)
      delete_request = request
    end
    require("octo.gh").run = function(request)
      rest_request = request
    end
    require("octo.reviews").get_current_review = function()
      return nil
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { comment_start + 1, 0 })

    require("octo.commands").delete_comment()
    vim.api.nvim_buf_set_lines(bufnr, comment_start, comment_start + 1, false, { "replacement reply" })
    local remaining_thread = vim.deepcopy(thread)
    remaining_thread.comments.nodes = { root_comment }
    delete_request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = {
            pullRequestReview = { pullRequest = { reviewThreads = { nodes = { remaining_thread } } } },
          },
        },
      },
      nil
    )

    assert.are.equal(-1, comment.id)
    assert.are.equal("parent-node", comment.replyTo)
    assert.are.equal("42", comment.replyToRest)
    buffer:save()

    assert.is_not_nil(rest_request)
    assert.is_truthy(vim.tbl_contains(rest_request.args, "/repos/owner/repo/pulls/17/comments/42/replies"))
  end)

  it("rebuilds a retained discussion reply with a scalar parent ID", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local parent = make_discussion_comment("parent-id", "parent comment")
    local reply = make_discussion_comment("reply-id", "old reply", { id = "parent-id" })
    parent.replies = { totalCount = 1, nodes = { reply } }
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { parent },
    }
    buffer:render_discussion()
    local comment
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == "reply-id" then
        comment = metadata
        break
      end
    end
    assert.is_not_nil(comment)
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    local comment_start = utils.get_extmark_region(bufnr, mark)
    local delete_request
    local create_request
    require("octo.gh").api.graphql = function(request)
      if
        type(request.f) == "table"
        and type(request.f.query) == "string"
        and request.f.query:find("deleteDiscussionComment", 1, true)
      then
        delete_request = request
      else
        create_request = request
      end
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { comment_start + 1, 0 })

    require("octo.commands").delete_comment()
    vim.api.nvim_buf_set_lines(bufnr, comment_start, comment_start + 1, false, { "replacement reply" })
    delete_request.opts.cb(vim.json.encode { data = { deleteDiscussionComment = {} } }, nil)
    buffer:save()

    assert.are.equal(-1, comment.id)
    assert.are.equal("parent-id", comment.replyTo)
    assert.is_not_nil(create_request)
    assert.are.equal("parent-id", create_request.f.reply_to_id)
  end)

  it("rebuilds a retained pending review reply with the replacement review ID", function()
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local writers = require "octo.ui.writers"
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "reviewthread",
    }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local root_comment = {
      id = "root-id",
      databaseId = 98,
      body = "submitted root",
      diffHunk = "@@ -1 +1 @@\n-old\n+new",
      createdAt = "2026-01-01T00:00:00Z",
      lastEditedAt = vim.NIL,
      author = { login = "author" },
      viewerDidAuthor = true,
      viewerCanUpdate = true,
      viewerCanDelete = true,
      state = "SUBMITTED",
      reactionGroups = {},
      originalCommit = { abbreviatedOid = "abcdef" },
      pullRequestReview = { id = "submitted-review" },
      path = "file.lua",
      diffSide = "RIGHT",
    }
    local pending_reply = vim.deepcopy(root_comment)
    pending_reply.id = "pending-reply-id"
    pending_reply.body = "old pending reply"
    pending_reply.state = "PENDING"
    pending_reply.replyTo = { id = "root-id", url = "https://github.com/owner/repo/pull/17#discussion_r42" }
    pending_reply.pullRequestReview = { id = "deleted-review" }
    local thread = {
      id = "thread-id",
      path = "file.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 1,
      originalStartLine = 1,
      line = 1,
      startLine = 1,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = { nodes = { root_comment, pending_reply } },
    }
    writers.write_threads(bufnr, { thread })
    local comment = buffer.commentsMetadata[2]
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    local comment_start = utils.get_extmark_region(bufnr, mark)
    local replacement_thread = vim.deepcopy(thread)
    replacement_thread.comments.nodes = { vim.deepcopy(root_comment) }
    local review = {
      id = "deleted-review",
      begin_thread_mutation = function()
        return function() end
      end,
      resolve_pending_review = function(self, callback)
        self.id = "current-review"
        self.pending_id_needs_validation = false
        callback(self.id)
      end,
      update_threads = function() end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    local delete_request
    local create_request
    require("octo.gh").api.graphql = function(request)
      if request.f and request.f.query:find("deletePullRequestReviewComment", 1, true) then
        delete_request = request
      else
        create_request = request
      end
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { comment_start + 1, 0 })

    require("octo.commands").delete_comment()
    vim.api.nvim_buf_set_lines(bufnr, comment_start, comment_start + 1, false, { "replacement pending reply" })
    delete_request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = {
            pullRequestReview = { pullRequest = { reviewThreads = { nodes = { replacement_thread } } } },
          },
        },
      },
      nil
    )
    assert.are.equal("deleted-review", review.id)
    assert.is_true(review.pending_id_needs_validation)
    assert.is_true(comment.reviewIdNeedsValidation)
    assert.is_nil(create_request)

    buffer:save()

    assert.are.equal("current-review", review.id)
    assert.are.equal("current-review", comment.reviewId)
    assert.is_not_nil(create_request)
    assert.is_truthy(create_request.f.query:find('pullRequestReviewId: "current-review"', 1, true))
    assert.is_nil(create_request.f.query:find('pullRequestReviewId: "deleted-review"', 1, true))
  end)

  it("starts a replacement review at save time after deleting its last pending root", function()
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local thread = {
      id = "deleted-pending-thread",
      path = "pending.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 4,
      originalStartLine = 4,
      line = 4,
      startLine = 4,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = {
        nodes = {
          {
            id = "last-pending-root",
            body = "old pending root",
            diffHunk = "@@ -4 +4 @@\n-old\n+new",
            createdAt = "2026-01-01T00:00:00Z",
            lastEditedAt = vim.NIL,
            author = { login = "author" },
            viewerDidAuthor = true,
            viewerCanUpdate = true,
            viewerCanDelete = true,
            state = "PENDING",
            reactionGroups = {},
            originalCommit = { oid = "head", abbreviatedOid = "head" },
            pullRequestReview = { id = "deleted-review" },
            path = "pending.lua",
            diffSide = "RIGHT",
          },
        },
      },
    }
    writers.write_threads(bufnr, { thread })
    local comment = buffer.commentsMetadata[1]
    local comment_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    local comment_start = utils.get_extmark_region(bufnr, comment_mark)
    local review = Review:new {
      id = "pull-request-id",
      repo = "owner/repo",
      owner = "owner",
      name = "repo",
      number = 17,
      base_oid = "base",
      head_oid = "head",
    }
    review.id = "deleted-review"
    review.layout = {
      right = { commit = "head" },
      get_current_file = function()
        return { path = "pending.lua", status = "A" }
      end,
      failed = false,
      is_live = function(self)
        return not self.closed
      end,
    }
    review.threads[thread.id] = thread
    review.get_level = function()
      return "PR"
    end
    review.begin_thread_mutation = function()
      return function() end
    end
    review.update_threads = function() end
    review.populate_threads = function(_, callback)
      callback {
        data = {
          repository = {
            pullRequest = {
              baseRefOid = "base",
              headRefOid = "head",
              reviewThreads = { nodes = {} },
            },
          },
        },
      }
    end
    require("octo.reviews").get_current_review = function()
      return review
    end
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { comment_start + 1, 0 })

    require("octo.commands").delete_comment()
    vim.api.nvim_buf_set_lines(bufnr, comment_start, comment_start + 1, false, { "replacement root" })
    requests[1].opts.cb(vim.json.encode { data = { deletePullRequestReviewComment = {} } }, nil)
    assert.are.equal(1, #requests, "delete settlement must not start a review")
    assert.are.equal(-1, comment.id)
    assert.is_true(comment.reviewIdNeedsValidation)

    buffer:save()
    assert.are.equal(2, #requests)
    requests[2].opts.cb(vim.json.encode { data = { node = vim.NIL } }, nil, 0)
    assert.are.equal(3, #requests)
    requests[3].opts.cb(
      vim.json.encode {
        data = {
          repository = {
            pullRequest = {
              baseRefOid = "base",
              headRefOid = "head",
              reviews = { nodes = {} },
              reviewThreads = { nodes = {} },
            },
          },
        },
      },
      nil,
      0
    )
    assert.are.equal(4, #requests)
    requests[4].opts.cb(
      vim.json.encode {
        data = { addPullRequestReview = { pullRequestReview = { id = "new-pending-review" } } },
      },
      nil,
      0
    )
    assert.are.equal(5, #requests)
    assert.is_truthy(requests[5].F.input.pullRequestReviewId == "new-pending-review")
    requests[5].opts.cb(
      vim.json.encode {
        data = {
          addPullRequestReviewThread = {
            thread = {
              id = "replacement-thread",
              comments = { nodes = { { id = "replacement-root", body = "replacement root" } } },
              pullRequest = { reviewThreads = { nodes = {} } },
            },
          },
        },
      },
      nil,
      0
    )

    assert.are.equal("new-pending-review", review.id)
    assert.are.equal("replacement-root", comment.id)
  end)

  it("refreshes and retries once when a saved pending comment references a missing review ID", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local review = {
      id = "stale-review",
      layout = {
        right = { commit = "head" },
        get_current_file = function()
          return { path = "retry.lua", status = "M" }
        end,
      },
      get_level = function()
        return "PR"
      end,
      update_threads = function() end,
      resolve_pending_review = function(self, callback)
        self.resolve_calls = (self.resolve_calls or 0) + 1
        self.id = "replacement-review"
        self.pending_id_needs_validation = false
        callback(self.id)
      end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    writers.write_threads(bufnr, {
      {
        id = -1,
        path = "retry.lua",
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = 2,
        originalStartLine = 2,
        line = 2,
        startLine = 2,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = -1,
              body = "retry this root",
              diffHunk = "@@ -2 +2 @@\n-old\n+new",
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "PENDING",
              reactionGroups = {},
              originalCommit = { oid = "head", abbreviatedOid = "head" },
              pullRequestReview = { id = "stale-review" },
              path = "retry.lua",
              diffSide = "RIGHT",
            },
          },
        },
      },
    })
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end

    buffer:save()
    assert.are.equal(1, #requests)
    assert.is_truthy(requests[1].F.input.pullRequestReviewId == "stale-review")
    requests[1].opts.cb(
      vim.json.encode {
        errors = { { message = "Could not resolve to a node with the global id of 'stale-review'" } },
      },
      nil,
      0
    )

    assert.are.equal(2, #requests)
    assert.are.equal(1, review.resolve_calls)
    assert.is_truthy(requests[2].F.input.pullRequestReviewId == "replacement-review")
    requests[2].opts.cb(
      vim.json.encode {
        data = {
          addPullRequestReviewThread = {
            thread = {
              id = "retry-thread",
              comments = { nodes = { { id = "retry-root", body = "retry this root" } } },
              pullRequest = { reviewThreads = { nodes = {} } },
            },
          },
        },
      },
      nil,
      0
    )

    assert.are.equal(2, #requests)
    assert.are.equal("retry-root", buffer.commentsMetadata[1].id)
    assert.are.equal(1, review.resolve_calls)
  end)

  for _, review_level in ipairs { "PR", "COMMIT" } do
    it("recreates an edited pending root at " .. review_level .. " level and binds later replies", function()
      local writers = require "octo.ui.writers"
      buffer:clear()
      buffer.commentsMetadata = {}
      buffer.threadsMetadata = {}
      buffer.ready = true
      buffer.kind = "reviewthread"
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

      local root = {
        id = "pending-root",
        databaseId = 98,
        body = "saved root body",
        diffHunk = "@@ -10 +10 @@\n-old\n+new",
        createdAt = "2026-01-01T00:00:00Z",
        lastEditedAt = vim.NIL,
        author = { login = "author" },
        viewerDidAuthor = true,
        viewerCanUpdate = true,
        viewerCanDelete = true,
        state = "PENDING",
        reactionGroups = {},
        originalCommit = { oid = "original-commit-oid", abbreviatedOid = "original" },
        pullRequestReview = { id = "deleted-review" },
        path = "original/path.lua",
        diffSide = "RIGHT",
      }
      local thread = {
        id = "deleted-thread",
        path = root.path,
        diffSide = root.diffSide,
        subjectType = "LINE",
        originalLine = 10,
        originalStartLine = 10,
        line = 10,
        startLine = 10,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = { nodes = { root } },
      }
      writers.write_threads(bufnr, { thread })
      local comment = buffer.commentsMetadata[1]
      local mark =
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
      local body_start = utils.get_extmark_region(bufnr, mark)
      local review = {
        id = "deleted-review",
        threads = { [thread.id] = thread },
        layout = {
          right = { commit = "original-commit-oid" },
          get_current_file = function()
            return { status = "A", path = "original/path.lua" }
          end,
        },
        begin_thread_mutation = function()
          return function() end
        end,
        get_level = function()
          return review_level
        end,
        resolve_pending_review = function(self, callback)
          self.id = "replacement-review"
          self.pending_id_needs_validation = false
          callback(self.id)
        end,
        update_threads = function() end,
      }
      require("octo.reviews").get_current_review = function()
        return review
      end
      local requests = {}
      require("octo.gh").api.graphql = function(request)
        requests[#requests + 1] = request
      end
      vim.fn.confirm = function()
        return 1
      end
      vim.api.nvim_win_set_cursor(0, { body_start + 1, 0 })

      require("octo.commands").delete_comment()
      vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "edited retained root" })
      requests[1].opts.cb(
        vim.json.encode {
          data = {
            deletePullRequestReviewComment = {
              pullRequestReview = { pullRequest = { reviewThreads = { nodes = {} } } },
            },
          },
        },
        nil
      )
      assert.are.equal(-1, comment.id)
      assert.are.equal("deleted-review", comment.reviewId)
      assert.is_true(comment.reviewIdNeedsValidation)
      assert.is_nil(requests[2])

      local thread_metadata
      for _, metadata in pairs(buffer.threadsMetadata) do
        thread_metadata = metadata
      end
      assert.are.equal(-1, thread_metadata.threadId)
      assert.are.equal("original/path.lua", thread_metadata.path)
      assert.are.equal(10, thread_metadata.line)
      assert.are.equal("RIGHT", thread_metadata.diffSide)
      assert.are.equal("original-commit-oid", thread_metadata.commitOid)

      buffer:save()
      assert.are.equal("replacement-review", comment.reviewId)
      local create_request = requests[#requests]
      if review_level == "PR" then
        assert.are.equal("original/path.lua", create_request.F.input.path)
        assert.are.equal("RIGHT", create_request.F.input.side)
        assert.are.equal(10, create_request.F.input.line)
        create_request.opts.cb(
          vim.json.encode {
            data = {
              addPullRequestReviewThread = {
                thread = {
                  id = "replacement-thread",
                  comments = { nodes = { { id = "replacement-root", body = "edited retained root" } } },
                  pullRequest = { reviewThreads = { nodes = {} } },
                },
              },
            },
          },
          nil
        )
      else
        assert.is_truthy(create_request.f.query:find 'commitOID: "original%-commit%-oid"')
        assert.is_truthy(create_request.f.query:find('path: "original/path.lua"', 1, true))
        create_request.opts.cb(
          vim.json.encode {
            data = {
              addPullRequestReviewComment = {
                comment = {
                  id = "replacement-root",
                  body = "edited retained root",
                  pullRequest = {
                    reviewThreads = {
                      nodes = {
                        {
                          id = "replacement-thread",
                          comments = { nodes = { { id = "replacement-root" } } },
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

      assert.are.equal("replacement-thread", thread_metadata.threadId)
      assert.are.equal("replacement-root", thread_metadata.replyTo)
      local live_mark =
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
      local live_body_start = utils.get_extmark_region(bufnr, live_mark)
      vim.api.nvim_win_set_cursor(0, { live_body_start + 1, 0 })
      require("octo.commands").add_pr_issue_or_review_thread_comment()
      assert.are.equal("replacement-root", buffer.commentsMetadata[#buffer.commentsMetadata].replyTo)
    end)
  end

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

  it("places a reply below live reaction rows after the reacted parent moves", function()
    local parent = make_discussion_comment("parent-id", "reacted parent")
    parent.reactionGroups = {
      { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } },
    }
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { parent },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local parent_metadata = buffer.commentsMetadata[1]
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    require("octo.commands").reaction_action "THUMBS_UP"
    requests[1].opts.cb(
      vim.json.encode {
        data = {
          addReaction = {
            subject = {
              reactionGroups = { { content = "THUMBS_UP", viewerHasReacted = true, users = { totalCount = 1 } } },
            },
          },
        },
      },
      nil
    )
    local reaction_marks = vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_REACTIONS_VT_NS, 0, -1, {})
    assert.are.equal(1, #reaction_marks)
    local cached_reaction_row = reaction_marks[1][2] + 1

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
    require("octo.commands").add_pr_issue_or_review_thread_comment "top-level draft"

    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local reply = buffer.commentsMetadata[#buffer.commentsMetadata]
    local reply_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, reply_start, reply_start + 1, false, { "surviving moved-parent reply" })

    local live_parent_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    local live_reaction_marks = vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_REACTIONS_VT_NS, 0, -1, {})
    assert.are.equal(1, #live_reaction_marks)
    local live_reaction_row = live_reaction_marks[1][2] + 1
    assert.is_true(live_reaction_row > cached_reaction_row)
    local reply_header_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_VT_NS, reply.vtExtmark, { details = true })
    assert.is_true(reply_header_mark[1] + 1 > live_reaction_row + 1)
    local live_reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    assert.is_true(live_reply_mark[1] + 1 > live_reaction_row + 1)

    local current_parent_start = utils.get_extmark_region(bufnr, live_parent_mark)
    vim.api.nvim_win_set_cursor(0, { current_parent_start + 1, 0 })
    require("octo.commands").reaction_action "THUMBS_UP"
    requests[#requests].opts.cb(
      vim.json.encode {
        data = {
          removeReaction = {
            subject = {
              reactionGroups = { { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } } },
            },
          },
        },
      },
      nil
    )
    buffer:update_metadata()
    reply_header_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_VT_NS, reply.vtExtmark, { details = true })
    assert.is_true(reply_header_mark[1] ~= nil)
    assert.are.equal("surviving moved-parent reply", reply.body)
    assert.is_truthy(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("surviving moved-parent reply", 1, true)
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

  it("queues an explicit write made while a new comment create is in flight", function()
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
    assert.are.equal(2, #requests)
    assert.is_true(requests[2].f.query:find("created-once", 1, true) ~= nil)
    assert.is_true(requests[2].f.query:find("edited while creating", 1, true) ~= nil)
    requests[2].opts.cb(
      vim.json.encode {
        data = { updateIssueComment = { issueComment = { id = "created-once", body = "edited while creating" } } },
      },
      nil
    )
    buffer:update_metadata()
    assert.are.equal("edited while creating", draft.savedBody)
    assert.is_false(draft.dirty)
    assert.is_false(vim.bo[bufnr].modified)
  end)

  it("drains a queued second write after a commit-thread create", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local file = { path = "file.lua", status = "A" }
    local review = {
      id = "commit-review",
      layout = {
        right = { commit = "commit-oid" },
        get_current_file = function()
          return file
        end,
      },
      get_level = function()
        return "COMMIT"
      end,
      update_threads = function() end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    buffer.threadsMetadata = {
      ["draft-thread"] = { threadId = -1, line = 1, replyTo = -1, path = "file.lua", diffSide = "RIGHT" },
    }
    writers.insert_comment(bufnr, {
      id = -1,
      author = { login = "author" },
      createdAt = "2026-01-01T00:00:00Z",
      body = "A",
      viewerCanUpdate = true,
      viewerCanDelete = true,
      viewerDidAuthor = true,
      reactionGroups = {},
      state = "PENDING",
      pullRequestReview = { id = "commit-review" },
      path = "file.lua",
      diffSide = "RIGHT",
      start_line = 1,
      end_line = 1,
      subjectType = "LINE",
    }, "PullRequestReviewComment", 1)
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    assert.is_not_nil(draft)
    buffer:update_metadata()
    assert.are.equal("A", draft.body)
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end

    buffer:save()
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "B" })
    buffer:save()
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "A" })
    buffer:update_metadata()
    assert.are.equal(1, #requests)
    requests[1].opts.cb(
      vim.json.encode {
        data = {
          addPullRequestReviewComment = {
            comment = {
              id = "created-commit-comment",
              body = "A",
              pullRequest = {
                reviewThreads = {
                  nodes = {
                    {
                      id = "created-commit-thread",
                      comments = { nodes = { { id = "created-commit-comment" } } },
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

    assert.are.equal("created-commit-comment", draft.id)
    assert.are.equal("created-commit-thread", buffer.threadsMetadata["draft-thread"].threadId)
    assert.are.equal("created-commit-comment", buffer.threadsMetadata["draft-thread"].replyTo)
    assert.are.equal(2, #requests)
    assert.is_true(vim.bo[bufnr].modified)
    assert.is_true(requests[2].f.query:find("updatePullRequestReviewComment", 1, true) ~= nil)
    assert.is_true(requests[2].f.query:find("B", 1, true) ~= nil)

    local thread_metadata = buffer.threadsMetadata["draft-thread"]
    buffer:do_add_thread_comment {
      id = -1,
      body = "reply from original commit pane",
      kind = "PullRequestReviewComment",
      replyTo = thread_metadata.replyTo,
      reviewId = "commit-review",
    }
    assert.are.equal(3, #requests)
    assert.is_truthy(requests[3].f.query:find('inReplyTo: "created-commit-comment"', 1, true))
    assert.is_nil(requests[3].f.query:find('inReplyTo: "-1"', 1, true))
  end)

  it("keeps a fresh commit root on its captured review and diff during async validation", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

    local file_a = {
      path = "original/path.lua",
      status = "M",
      diffhunks = { "@@ -10,2 +10,1 @@\n context\n-deleted line\n+replacement line" },
      left_comment_ranges = { { 10, 11 } },
      right_comment_ranges = { { 10, 10 } },
    }
    local file_b = {
      path = "other/path.lua",
      status = "M",
      diffhunks = { "@@ -10,2 +10,1 @@\n context\n-deleted line\n+changed" },
      left_comment_ranges = { { 10, 11 } },
      right_comment_ranges = { { 10, 10 } },
    }
    local layout_a = {
      files = { file_a },
      right = { commit = "commit-a" },
      get_current_file = function()
        return file_a
      end,
      is_live = function()
        return true
      end,
    }
    local layout_b = {
      files = { file_b },
      right = { commit = "commit-b" },
      get_current_file = function()
        return file_b
      end,
      is_live = function()
        return true
      end,
    }
    local review_a_callback
    local review_a = {
      id = "review-a",
      pending_id_needs_validation = true,
      pull_request = {
        id = "pr-a",
        hostname = "github.com",
        repo = "owner/repo",
        number = 17,
        base_oid = "base-a",
        head_oid = "head-a",
      },
      layout = layout_a,
      get_level = function()
        return "COMMIT"
      end,
      resolve_pending_review = function(_, callback)
        review_a_callback = callback
      end,
      update_threads = function() end,
    }
    local review_b = {
      id = "review-b",
      pull_request = {
        id = "pr-b",
        hostname = "github.com",
        repo = "owner/repo",
        number = 18,
        base_oid = "base-b",
        head_oid = "head-b",
      },
      layout = layout_b,
      get_level = function()
        return "COMMIT"
      end,
      update_threads = function() end,
    }
    local active_review = review_a
    require("octo.reviews").get_current_review = function()
      return active_review
    end

    writers.write_threads(bufnr, {
      {
        id = -1,
        path = file_a.path,
        diffSide = "LEFT",
        subjectType = "LINE",
        originalLine = 11,
        originalStartLine = 11,
        line = 11,
        startLine = 11,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = -1,
              body = "captured root draft",
              diffHunk = file_a.diffhunks[1],
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "PENDING",
              reactionGroups = {},
              originalCommit = { oid = "commit-a", abbreviatedOid = "commit-a" },
              pullRequestReview = { id = "review-a" },
              path = file_a.path,
              diffSide = "LEFT",
            },
          },
        },
      },
    })
    local draft = buffer.commentsMetadata[1]
    draft.reviewIdNeedsValidation = true
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end

    buffer:save()
    assert.is_function(review_a_callback)
    active_review = review_b
    review_a.id = "replacement-review-a"
    review_a.pending_id_needs_validation = false
    review_a_callback "replacement-review-a"

    assert.are.equal(1, #requests)
    assert.is_truthy(requests[1].f.query:find 'commitOID: "commit%-a"')
    assert.is_truthy(requests[1].f.query:find('path: "original/path.lua"', 1, true))
    assert.is_truthy(requests[1].f.query:find("position: 2", 1, true))
    assert.is_truthy(requests[1].f.query:find('pullRequestReviewId: "replacement-review-a"', 1, true))
    assert.is_nil(requests[1].f.query:find 'commitOID: "commit%-b"')
    assert.is_nil(requests[1].f.query:find('path: "other/path.lua"', 1, true))
  end)

  it("keeps an invalid captured root target dirty after async review validation", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

    local file = { path = "captured.lua", status = "A" }
    local layout_live = true
    local layout = {
      files = { file },
      right = { commit = "captured-commit" },
      get_current_file = function()
        return file
      end,
      is_live = function()
        return layout_live
      end,
    }
    local validation_callback
    local review = {
      id = "old-review",
      pending_id_needs_validation = true,
      layout = layout,
      pull_request = { id = "pr", repo = "owner/repo", number = 17, base_oid = "base", head_oid = "head" },
      get_level = function()
        return "COMMIT"
      end,
      resolve_pending_review = function(_, callback)
        validation_callback = callback
      end,
      update_threads = function() end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    writers.write_threads(bufnr, {
      {
        id = -1,
        path = file.path,
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = 3,
        originalStartLine = 3,
        line = 3,
        startLine = 3,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = -1,
              body = "dirty draft",
              diffHunk = "@@ -3 +3 @@\n-old\n+new",
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "PENDING",
              reactionGroups = {},
              originalCommit = { oid = "captured-commit", abbreviatedOid = "captured" },
              pullRequestReview = { id = "old-review" },
              path = file.path,
              diffSide = "RIGHT",
            },
          },
        },
      },
    })
    local draft = buffer.commentsMetadata[1]
    draft.reviewIdNeedsValidation = true
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end

    buffer:save()
    layout_live = false
    review.id = "replacement-review"
    review.pending_id_needs_validation = false
    validation_callback "replacement-review"

    assert.are.equal(0, #requests)
    assert.are.equal(-1, draft.id)
    assert.is_nil(draft.creating)
    assert.is_true(draft.dirty)
    assert.is_true(vim.bo[bufnr].modified)
    assert.matches("captured review comment target is no longer valid", errors[1])
  end)

  it("uses the selected commit diff for a left-side deletion comment", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local file = {
      path = "change.lua",
      status = "M",
      diffhunks = { "@@ -10,2 +10,1 @@\n context\n-deleted line\n+replacement line" },
      left_comment_ranges = { { 10, 11 } },
      right_comment_ranges = { { 10, 10 } },
    }
    local review = {
      id = "commit-review",
      layout = {
        right = { commit = "commit-C" },
        get_current_file = function()
          return file
        end,
      },
      get_level = function()
        return "COMMIT"
      end,
      update_threads = function() end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    writers.write_threads(bufnr, {
      {
        id = -1,
        path = file.path,
        diffSide = "LEFT",
        subjectType = "LINE",
        originalLine = 11,
        originalStartLine = 11,
        line = 11,
        startLine = 11,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = -1,
              body = "left deletion draft",
              diffHunk = file.diffhunks[1],
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "PENDING",
              reactionGroups = {},
              originalCommit = { oid = "parent-P", abbreviatedOid = "parent" },
              pullRequestReview = { id = "commit-review" },
              path = file.path,
              diffSide = "LEFT",
            },
          },
        },
      },
    })
    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end

    buffer:save()

    assert.is_not_nil(request)
    assert.is_truthy(request.f.query:find('commitOID: "commit-C"', 1, true))
    assert.is_truthy(request.f.query:find('path: "change.lua"', 1, true))
    assert.is_truthy(request.f.query:find("position: 2", 1, true))
    assert.is_nil(request.f.query:find('commitOID: "parent-P"', 1, true))
  end)

  it("rejects a retained commit root when its stored location differs from the selected diff", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local file = {
      path = "selected/path.lua",
      status = "M",
      diffhunks = { "@@ -10 +10 @@\n-old\n+new" },
      left_comment_ranges = { { 10, 10 } },
      right_comment_ranges = { { 10, 10 } },
    }
    local review = {
      id = "commit-review",
      layout = {
        right = { commit = "selected-commit" },
        get_current_file = function()
          return file
        end,
      },
      get_level = function()
        return "COMMIT"
      end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    writers.write_threads(bufnr, {
      {
        id = -1,
        path = "stored/path.lua",
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = 10,
        originalStartLine = 10,
        line = 10,
        startLine = 10,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = -1,
              body = "retained root",
              diffHunk = "@@ -10 +10 @@\n-old\n+new",
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "PENDING",
              reactionGroups = {},
              originalCommit = { oid = "stored-commit", abbreviatedOid = "stored" },
              pullRequestReview = { id = "commit-review" },
              path = "stored/path.lua",
              diffSide = "RIGHT",
            },
          },
        },
      },
    })
    local mark_id = next(buffer.threadsMetadata)
    local thread_metadata = buffer.threadsMetadata[mark_id]
    thread_metadata.replyTo = nil
    local request_count = 0
    require("octo.gh").api.graphql = function()
      request_count = request_count + 1
    end
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end

    buffer:save()

    assert.are.equal(0, request_count)
    assert.are.equal(1, #errors)
    assert.is_truthy(errors[1]:find("does not match the selected commit diff", 1, true))
  end)

  it("rejects a partial commit-thread create response before changing draft metadata", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local review = {
      id = "commit-review",
      layout = {
        right = { commit = "commit-oid" },
        get_current_file = function()
          return { path = "file.lua", status = "A" }
        end,
      },
      get_level = function()
        return "COMMIT"
      end,
      update_threads = function() end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    buffer.threadsMetadata = {
      ["draft-thread"] = { threadId = -1, line = 1, replyTo = -1, path = "file.lua", diffSide = "RIGHT" },
    }
    writers.insert_comment(bufnr, {
      id = -1,
      author = { login = "author" },
      createdAt = "2026-01-01T00:00:00Z",
      body = "A",
      viewerCanUpdate = true,
      viewerCanDelete = true,
      viewerDidAuthor = true,
      reactionGroups = {},
      state = "PENDING",
      pullRequestReview = { id = "commit-review" },
      path = "file.lua",
      diffSide = "RIGHT",
      start_line = 1,
      end_line = 1,
      subjectType = "LINE",
    }, "PullRequestReviewComment", 1)
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local original_saved_body = draft.savedBody
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    local requests = {}
    require("octo.gh").api.graphql = function(value)
      requests[#requests + 1] = value
    end

    buffer:save()
    requests[1].opts.cb(vim.json.encode { data = { addPullRequestReviewComment = { comment = { body = "A" } } } }, nil)

    assert.are.equal(-1, draft.id)
    assert.are.equal(original_saved_body, draft.savedBody)
    assert.is_nil(draft.creating)
    assert.is_true(#errors > 0)
    buffer:save()
    assert.are.equal(2, #requests)
    assert.is_true(requests[2].f.query:find("commitOID", 1, true) ~= nil)
    assert.is_nil(requests[2].f.query:find("updatePullRequestReviewComment", 1, true))
  end)

  it("keeps a blank untouched draft out of an unrelated comment save", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local blank_draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local saved_comment = buffer:get_reaction_metadata "new-id"
    local saved_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, saved_comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, saved_start, saved_start + 1, false, { "edited saved comment" })

    buffer:save()

    assert.are.equal(1, #requests)
    assert.is_nil(blank_draft.creating)
    assert.is_true(requests[1].f.query:find("updateIssueComment", 1, true) ~= nil)
    assert.is_nil(requests[1].f.query:find("addComment", 1, true))
  end)

  it("rejects a create response without an ID and body without losing draft identity", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "retryable draft" })
    local original_saved_body = draft.savedBody
    buffer:save()
    requests[1].opts.cb(vim.json.encode { data = { addComment = { commentEdge = { node = {} } } } }, nil)

    assert.are.equal(-1, draft.id)
    assert.are.equal(original_saved_body, draft.savedBody)
    assert.is_nil(draft.creating)
    assert.is_true(draft.dirty)
    assert.is_true(vim.bo[bufnr].modified)
    assert.are.equal(1, #errors)
    buffer:save()
    assert.are.equal(2, #requests)
    assert.is_true(requests[2].f.query:find("addComment", 1, true) ~= nil)
  end)

  it("binds delayed pending reply creates to the originating review", function()
    local gh = require "octo.gh"
    local comment = buffer.commentsMetadata[2]
    comment.id = -1
    comment.kind = "PullRequestReviewComment"
    comment.state = "PENDING"
    comment.reviewId = "review-a"
    comment.replyTo = "root-id"
    local review_a = { id = "review-a", updates = 0, threads = {} }
    function review_a:update_threads(threads)
      self.updates = self.updates + 1
      self.threads = {}
      for _, thread in ipairs(threads) do
        self.threads[thread.id] = thread
      end
    end
    local review_b = {
      id = "review-b",
      updates = 0,
      threads = { ["pr-b-thread"] = { id = "pr-b-thread" } },
    }
    function review_b:update_threads(threads)
      self.updates = self.updates + 1
      self.threads = {}
      for _, thread in ipairs(threads) do
        self.threads[thread.id] = thread
      end
    end
    local active_review = review_a
    require("octo.reviews").get_current_review = function()
      return active_review
    end
    local request
    gh.api.graphql = function(value)
      request = value
    end

    buffer:do_add_thread_comment(comment)
    active_review = review_b
    request.opts.cb(
      vim.json.encode {
        data = {
          addPullRequestReviewComment = {
            comment = {
              id = "created-reply",
              body = "reply body",
              pullRequest = { reviewThreads = { nodes = { { id = "thread-a", comments = { nodes = {} } } } } },
            },
          },
        },
      },
      nil
    )

    assert.are.equal(1, review_a.updates)
    assert.is_not_nil(review_a.threads["thread-a"])
    assert.are.equal(0, review_b.updates)
    assert.is_not_nil(review_b.threads["pr-b-thread"])
  end)

  it("keeps review-comment update reconciliation on its originating review through queued writes", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local comment = buffer.commentsMetadata[2]
    comment.kind = "PullRequestReviewComment"
    comment.state = "PENDING"
    comment.reviewId = "review-a"
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "A" })
    buffer:update_metadata()

    local review_a = { id = "review-a", updates = 0 }
    function review_a:update_threads()
      self.updates = self.updates + 1
    end
    local review_b = { id = "review-b", updates = 0 }
    function review_b:update_threads()
      self.updates = self.updates + 1
    end
    local active_review = review_a
    require("octo.reviews").get_current_review = function()
      return active_review
    end

    buffer:do_update_comment(comment)
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "B" })
    buffer:update_metadata()
    buffer:do_update_comment(comment)
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "A" })
    active_review = review_b

    local function update_response(body)
      return vim.json.encode {
        data = {
          updatePullRequestReviewComment = {
            pullRequestReviewComment = {
              id = "new-id",
              body = body,
              pullRequest = { reviewThreads = { nodes = { { id = "thread-a", comments = { nodes = {} } } } } },
            },
          },
        },
      }
    end
    requests[1].opts.cb(update_response "A", nil)

    assert.are.equal(2, #requests)
    assert.is_true(vim.bo[bufnr].modified)
    assert.are.equal(1, review_a.updates)
    assert.are.equal(0, review_b.updates)
    requests[2].opts.cb(update_response "B", nil)
    assert.are.equal(2, review_a.updates)
    assert.are.equal(0, review_b.updates)
  end)

  it("does not bind a submitted-reply create handoff to a review opened after dispatch", function()
    local comment = buffer.commentsMetadata[2]
    comment.id = -1
    comment.savedBody = ""
    comment.body = "A"
    comment.kind = "PullRequestReviewComment"
    comment.state = "SUBMITTED"
    comment.replyTo = "root-id"
    comment.replyToRest = "42"
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "A" })
    buffer:update_metadata()
    local review_b = {
      id = "review-b",
      update_calls = 0,
      threads = { ["pr-b-thread"] = { id = "pr-b-thread" } },
    }
    function review_b:update_threads(threads)
      self.update_calls = self.update_calls + 1
      self.threads = {}
      for _, thread in ipairs(threads) do
        self.threads[thread.id] = thread
      end
    end
    local active_review
    require("octo.reviews").get_current_review = function()
      return active_review
    end
    local rest_request
    require("octo.gh").run = function(request)
      rest_request = request
    end
    local update_request
    require("octo.gh").api.graphql = function(request)
      update_request = request
    end

    buffer:save()
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "B" })
    buffer:save()
    active_review = review_b
    rest_request.cb(vim.json.encode { id = 100, node_id = "created-reply", body = "A" }, nil, 0)
    assert.is_not_nil(update_request)
    update_request.opts.cb(
      vim.json.encode {
        data = {
          updatePullRequestReviewComment = {
            pullRequestReviewComment = {
              id = "created-reply",
              body = "B",
              pullRequest = { reviewThreads = { nodes = { { id = "thread-a", comments = { nodes = {} } } } } },
            },
          },
        },
      },
      nil
    )

    assert.are.equal(0, review_b.update_calls)
    assert.is_not_nil(review_b.threads["pr-b-thread"])
  end)

  it("keeps the buffer modified during create or update after a TextChanged sign pass", function()
    local comment = buffer.commentsMetadata[2]
    comment.savedBody = comment.body
    require("octo.autocmds").update_signs(bufnr)

    for _, state in ipairs { "creating", "updating" } do
      comment.creating = state == "creating" or nil
      comment.updating = state == "updating" or nil
      comment.queuedBody = nil
      vim.bo[bufnr].modified = true
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
      assert.is_false(comment.dirty)
      assert.is_true(vim.bo[bufnr].modified, state .. " must keep the buffer modified")
    end
  end)

  it("keeps an unsaved body modified after queued updates settle", function()
    local gh = require "octo.gh"
    local requests = {}
    gh.api.graphql = function(request)
      requests[#requests + 1] = request
    end
    local comment = buffer:get_reaction_metadata "new-id"
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )

    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "A" })
    buffer:save()
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "B" })
    buffer:save()
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "A" })

    requests[1].opts.cb(
      vim.json.encode { data = { updateIssueComment = { issueComment = { id = "new-id", body = "A" } } } },
      nil
    )
    assert.are.equal(2, #requests)
    assert.is_true(vim.bo[bufnr].modified)
    requests[2].opts.cb(
      vim.json.encode { data = { updateIssueComment = { issueComment = { id = "new-id", body = "B" } } } },
      nil
    )

    buffer:update_metadata()
    assert.are.equal("A", comment.body)
    assert.are.equal("B", comment.savedBody)
    assert.is_true(comment.dirty)
    assert.is_true(vim.bo[bufnr].modified)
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

    local quote_eight_line
    assert.is_true(vim.wait(1000, function()
      for index, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
        if line == "> quote eight" then
          quote_eight_line = index
          break
        end
      end
      return quote_eight_line ~= nil and vim.api.nvim_win_get_cursor(0)[1] == quote_eight_line + 1
    end))
    assert.is_true(startinsert_called)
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
      local originating_review = {
        id = "review-id",
        update_threads = function() end,
      }
      require("octo.reviews").get_current_review = function()
        return originating_review
      end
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

  it("inserts a multiline quoted discussion reply without overwriting a dirty neighboring reply", function()
    local parent_body = table.concat({ "one", "two", "three", "four", "five", "six", "seven", "eight" }, "\n")
    local parent = make_discussion_comment("parent-id", parent_body)
    local neighbor = make_discussion_comment("neighbor-id", "saved neighbor", { id = "parent-id" })
    parent.replies = { totalCount = 1, nodes = { neighbor } }
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { parent },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local neighbor_metadata = buffer.commentsMetadata[2]
    local neighbor_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(
        bufnr,
        constants.OCTO_COMMENT_NS,
        neighbor_metadata.extmark,
        { details = true }
      )
    )
    vim.api.nvim_buf_set_lines(bufnr, neighbor_start, neighbor_start + 1, false, { "dirty neighboring reply" })
    local parent_metadata = buffer.commentsMetadata[1]
    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end

    require("octo.commands").add_pr_issue_or_review_thread_comment_reply()
    assert.is_true(vim.wait(1000, function()
      return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("> eight", 1, true) ~= nil
    end))
    buffer:update_metadata()

    assert.are.equal("dirty neighboring reply", neighbor_metadata.body)
    assert.is_true(neighbor_metadata.dirty)
    assert.is_truthy(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("dirty neighboring reply", 1, true)
    )
  end)

  it("saves a revert made while an update is in flight", function()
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
    local original_body = comment.savedBody
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "in flight body" })
    buffer:save()
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { original_body })
    buffer:save()

    assert.are.equal(1, #requests)
    assert.are.equal(original_body, comment.queuedBody)
    assert.is_true(vim.bo[bufnr].modified)
    requests[1].opts.cb(
      vim.json.encode { data = { updateIssueComment = { issueComment = { body = "in flight body" } } } },
      nil
    )
    assert.are.equal(2, #requests)
    assert.is_true(requests[2].f.query:find("newest activity", 1, true) ~= nil)
    requests[2].opts.cb(
      vim.json.encode { data = { updateIssueComment = { issueComment = { body = "newest activity" } } } },
      nil
    )
    buffer:update_metadata()
    assert.is_false(comment.dirty)
  end)

  it("ignores update callbacks from a model replaced by a forced reload", function()
    local gh = require "octo.gh"
    local request
    gh.api.graphql = function(value)
      request = value
    end
    local comment = buffer.commentsMetadata[2]
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "update before reload" })
    buffer:save()

    local old_buffer = buffer
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = make_issue { make_comment("new-server-id", "replacement model") },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_issue()
    assert.is_not.equal(old_buffer, buffer)

    assert.has_no.errors(function()
      request.opts.cb(
        vim.json.encode { data = { updateIssueComment = { issueComment = { body = "update before reload" } } } },
        nil
      )
    end)
    assert.are.equal("update before reload", comment.savedBody)
    assert.is_truthy(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("replacement model", 1, true)
    )

    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
    local draft_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "create before reload" })
    buffer:save()
    local create_request = request
    local old_create_buffer = buffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 17,
      repo = "owner/repo",
      kind = "issue",
      node = make_issue { make_comment("latest-server-id", "latest replacement model") },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_issue()

    assert.has_no.errors(function()
      create_request.opts.cb(
        vim.json.encode {
          data = {
            addComment = { commentEdge = { node = { id = "created-before-reload", body = "create before reload" } } },
          },
        },
        nil
      )
    end)
    assert.are.equal("created-before-reload", draft.id)
    assert.are_not.equal(old_create_buffer, _G.octo_buffers[bufnr])
  end)

  it("keeps a discussion reply below the reaction rows and preserves it when removing the last reaction", function()
    local parent = make_discussion_comment("parent-id", "reacted parent")
    parent.reactionGroups = {
      { content = "THUMBS_UP", viewerHasReacted = true, users = { totalCount = 1 } },
    }
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { parent },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local parent_metadata = buffer.commentsMetadata[1]
    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    local reply = buffer.commentsMetadata[#buffer.commentsMetadata]
    local reply_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, reply_start, reply_start + 1, false, { "surviving reply" })
    buffer:update_metadata()
    local reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    assert.is_true(reply_mark[1] >= parent_metadata.reactionLine + 1)
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })

    require("octo.commands").reaction_action "THUMBS_UP"
    requests[#requests].opts.cb(
      vim.json.encode {
        data = {
          removeReaction = {
            subject = {
              reactionGroups = { { content = "THUMBS_UP", viewerHasReacted = false, users = { totalCount = 0 } } },
            },
          },
        },
      },
      nil
    )
    assert.is_not_nil(vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, {})[1])
    buffer:update_metadata()
    assert.are.equal("surviving reply", reply.body)
    assert.is_truthy(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("surviving reply", 1, true)
    )
  end)

  it("removes an edited unsaved top-level review draft before deciding to close its pane", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    writers.insert_comment(bufnr, {
      id = -1,
      author = { login = "author" },
      createdAt = "2026-01-01T00:00:00Z",
      body = "initial draft",
      viewerCanUpdate = true,
      viewerCanDelete = true,
      viewerDidAuthor = true,
      reactionGroups = {},
      state = "PENDING",
      pullRequestReview = { id = "active-review" },
      path = "file.lua",
      diffSide = "RIGHT",
      start_line = 1,
      end_line = 1,
      subjectType = "LINE",
    }, "PullRequestReviewComment", 1)
    local draft = buffer.commentsMetadata[1]
    local draft_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
    local draft_start = utils.get_extmark_region(bufnr, draft_mark)
    vim.api.nvim_buf_set_lines(bufnr, draft_start, draft_start + 1, false, { "edited unsaved review draft" })
    buffer:update_metadata()
    assert.is_true(draft.dirty)
    local thread_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, draft_mark[1], 0, {
      end_row = draft_mark[3].end_row,
      end_col = 0,
    })
    buffer.threadsMetadata = { [tostring(thread_mark)] = { threadId = "draft-thread" } }

    local original_buf = vim.api.nvim_create_buf(false, true)
    local winid = vim.api.nvim_get_current_win()
    local file = {
      left_winid = winid,
      left_bufid = original_buf,
      place_signs = function() end,
      show_diff = function() end,
    }
    local review = { id = "active-review", layout = { files = { file } } }
    require("octo.reviews").get_current_review = function()
      return review
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { draft_start + 1, 0 })

    require("octo.commands").delete_comment()

    assert.is_false(vim.tbl_contains(buffer.commentsMetadata, draft))
    assert.is_false(vim.api.nvim_buf_is_valid(bufnr))
    assert.are.equal(original_buf, vim.api.nvim_win_get_buf(winid))
    pcall(vim.api.nvim_buf_delete, original_buf, { force = true })
  end)

  it("binds retained root creates to their own sections when responses arrive in reverse order", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

    local function make_thread(id, path, line)
      return {
        id = id,
        path = path,
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = line,
        originalStartLine = line,
        line = line,
        startLine = line,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = id .. "-root",
              body = id .. " saved body",
              diffHunk = "@@ -" .. line .. " +" .. line .. " @@\n-old\n+new",
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "PENDING",
              reactionGroups = {},
              originalCommit = { oid = "commit", abbreviatedOid = "commit" },
              pullRequestReview = { id = "deleted-review" },
              path = path,
              diffSide = "RIGHT",
            },
          },
        },
      }
    end

    local threads = { make_thread("thread-a", "a.lua", 3), make_thread("thread-b", "b.lua", 7) }
    writers.write_threads(bufnr, threads)
    local review = {
      id = "deleted-review",
      threads = { [threads[1].id] = threads[1], [threads[2].id] = threads[2] },
      layout = {
        right = { commit = "commit" },
        get_current_file = function()
          return { status = "A" }
        end,
      },
      begin_thread_mutation = function()
        return function() end
      end,
      get_level = function()
        return "PR"
      end,
      update_threads = function() end,
      resolve_pending_review = function(self, callback)
        self.id = "replacement-review"
        self.pending_id_needs_validation = false
        callback(self.id)
      end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    local delete_requests, create_requests = {}, {}
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    require("octo.gh").api.graphql = function(request)
      local query = request.f and request.f.query or request.query
      if query and query:find("deletePullRequestReviewComment", 1, true) then
        delete_requests[#delete_requests + 1] = request
      else
        create_requests[#create_requests + 1] = request
      end
    end
    vim.fn.confirm = function()
      return 1
    end

    local roots = { buffer.commentsMetadata[1], buffer.commentsMetadata[2] }
    for index, root in ipairs(roots) do
      local mark =
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, root.extmark, { details = true })
      local body_start = utils.get_extmark_region(bufnr, mark)
      vim.api.nvim_win_set_cursor(0, { body_start + 1, 0 })
      require("octo.commands").delete_comment()
      vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "edited root " .. index })
    end
    assert.are.equal(2, #delete_requests)

    for _, request in ipairs(delete_requests) do
      request.opts.cb(vim.json.encode { data = { deletePullRequestReviewComment = {} } }, nil)
    end
    assert.is_true(review.pending_id_needs_validation)
    assert.are.equal(-1, roots[1].id)
    assert.are.equal(-1, roots[2].id)
    buffer:save()
    assert.are.equal(2, #create_requests, table.concat(errors, "\n"))

    local function deliver_create(request, thread_id, comment_id, body)
      request.opts.cb(
        vim.json.encode {
          data = {
            addPullRequestReviewThread = {
              thread = {
                id = thread_id,
                comments = { nodes = { { id = comment_id, body = body } } },
                pullRequest = { reviewThreads = { nodes = {} } },
              },
            },
          },
        },
        nil
      )
    end
    deliver_create(create_requests[2], "new-thread-b", "new-root-b", "edited root 2")
    deliver_create(create_requests[1], "new-thread-a", "new-root-a", "edited root 1")

    for index, root in ipairs(roots) do
      local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, root.extmark, {})
      local section = buffer:get_thread_at_line(mark[1] + 1)
      assert.are.equal("new-thread-" .. (index == 1 and "a" or "b"), section.threadId)
      assert.are.equal("new-root-" .. (index == 1 and "a" or "b"), section.replyTo)
    end
  end)

  it("removes an empty section after overlapping deletes and an authoritative refresh", function()
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    buffer.repo = "owner/repo"
    buffer.number = 17
    buffer.hostname = "github.com"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local function make_comment(id, body, reply_to)
      return {
        id = id,
        body = body,
        diffHunk = "@@ -1 +1 @@\n-old\n+new",
        createdAt = "2026-01-01T00:00:00Z",
        lastEditedAt = vim.NIL,
        author = { login = "author" },
        viewerDidAuthor = true,
        viewerCanUpdate = true,
        viewerCanDelete = true,
        state = "SUBMITTED",
        reactionGroups = {},
        originalCommit = { oid = "commit", abbreviatedOid = "commit" },
        pullRequestReview = { id = "submitted-review" },
        path = "overlap.lua",
        diffSide = "RIGHT",
        replyTo = reply_to,
      }
    end
    local thread = {
      id = "overlapping-thread",
      path = "overlap.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 1,
      originalStartLine = 1,
      line = 1,
      startLine = 1,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = {
        nodes = {
          make_comment("overlap-root", "root"),
          make_comment("overlap-reply", "reply", { id = "overlap-root" }),
        },
      },
    }
    writers.write_threads(bufnr, { thread })
    local review = Review:new {
      id = "pr",
      hostname = "github.com",
      repo = "owner/repo",
      owner = "owner",
      name = "repo",
      number = 17,
      base_oid = "base",
      head_oid = "head",
    }
    review.id = "submitted-review"
    review.threads[thread.id] = thread
    review.populate_threads = function(self, callback)
      self.refresh_callback = callback
    end
    require("octo.reviews").get_current_review = function()
      return review
    end
    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end
    vim.fn.confirm = function()
      return 1
    end

    local reply = buffer.commentsMetadata[2]
    local reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    vim.api.nvim_win_set_cursor(0, { utils.get_extmark_region(bufnr, reply_mark) + 1, 0 })
    require("octo.commands").delete_comment()
    local root = buffer.commentsMetadata[1]
    local root_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, root.extmark, { details = true })
    vim.api.nvim_win_set_cursor(0, { utils.get_extmark_region(bufnr, root_mark) + 1, 0 })
    require("octo.commands").delete_comment()
    assert.are.equal(2, #requests)

    requests[2].opts.cb(vim.json.encode { data = { deletePullRequestReviewComment = {} } }, nil)
    requests[1].opts.cb(vim.json.encode { data = { deletePullRequestReviewComment = {} } }, nil)
    assert.is_true(review.pending_thread_deletions[thread.id])
    assert.are.equal("owner/repo", buffer.repo)
    assert.are.equal(17, buffer.number)
    assert.are.equal("reviewthread", buffer.kind)
    assert.are.equal("github.com", buffer.hostname)
    assert.are.equal(buffer.repo, review.pull_request.repo)
    assert.are.equal(buffer.number, review.pull_request.number)
    assert.are.same({}, buffer.commentsMetadata)
    assert.is_function(review.refresh_callback)
    review.refresh_callback {
      data = {
        repository = {
          pullRequest = { reviewThreads = { nodes = {} } },
        },
      },
    }

    assert.are.same({}, review.pending_thread_deletions)
    assert.are.same({}, review.threads)
    assert.are.same({}, buffer.threadsMetadata)
    assert.are.same({}, buffer.commentsMetadata)
    assert.are.equal(0, #vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_HEADER_VT_NS, 0, -1, {}))
    assert.is_nil(buffer:get_thread_at_line(1))
  end)

  it("preserves a live draft when an authoritative refresh omits its thread", function()
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    buffer.repo = "owner/repo"
    buffer.number = 17
    buffer.hostname = "github.com"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local comment = {
      id = -1,
      body = "local draft",
      diffHunk = "@@ -2 +2 @@\n-old\n+new",
      createdAt = "2026-01-01T00:00:00Z",
      lastEditedAt = vim.NIL,
      author = { login = "author" },
      viewerDidAuthor = true,
      viewerCanUpdate = true,
      viewerCanDelete = true,
      state = "PENDING",
      reactionGroups = {},
      originalCommit = { oid = "commit", abbreviatedOid = "commit" },
      pullRequestReview = { id = "pending-review" },
      path = "local-draft.lua",
      diffSide = "RIGHT",
    }
    writers.write_threads(bufnr, {
      {
        id = -1,
        path = comment.path,
        diffSide = comment.diffSide,
        subjectType = "LINE",
        originalLine = 2,
        originalStartLine = 2,
        line = 2,
        startLine = 2,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        comments = { nodes = { comment } },
      },
    })
    local review = Review:new {
      id = "pr",
      repo = "owner/repo",
      owner = "owner",
      name = "repo",
      number = 17,
      base_oid = "base",
      head_oid = "head",
    }
    local thread_mark_id = next(buffer.threadsMetadata)
    local local_thread_metadata = buffer.threadsMetadata[thread_mark_id]
    assert.are.equal(-1, local_thread_metadata.threadId)
    assert.are.equal(buffer, _G.octo_buffers[bufnr])
    local section_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_THREAD_NS, tonumber(thread_mark_id), { details = true })
    local comment_mark = vim.api.nvim_buf_get_extmark_by_id(
      bufnr,
      constants.OCTO_COMMENT_NS,
      buffer.commentsMetadata[1].extmark,
      { details = true }
    )
    assert.are.equal(-1, buffer.commentsMetadata[1].id)
    assert.is_true(comment_mark[1] >= section_mark[1])
    assert.is_true(comment_mark[1] < section_mark[3].end_row)
    local _, _, live_body = utils.get_extmark_region(bufnr, comment_mark)
    assert.are.equal("local draft", live_body)

    review:update_threads({}, false, true)

    assert.is_not_nil(next(buffer.threadsMetadata))
    assert.are.equal(1, #buffer.commentsMetadata)
    assert.are.equal(-1, buffer.commentsMetadata[1].id)
    assert.is_truthy(table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("local draft", 1, true))
  end)

  it("keeps a surviving live edit when a bounded delete payload omits its thread", function()
    local writers = require "octo.ui.writers"
    config.values.ui.use_signcolumn = false
    config.values.ui.use_statuscolumn = false
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

    local function make_review_comment(id, body, reply_to)
      return {
        id = id,
        databaseId = 99,
        body = body,
        diffHunk = "@@ -1 +1 @@\n-old\n+new",
        createdAt = "2026-01-01T00:00:00Z",
        lastEditedAt = vim.NIL,
        author = { login = "author" },
        viewerDidAuthor = true,
        viewerCanUpdate = true,
        viewerCanDelete = true,
        state = "SUBMITTED",
        reactionGroups = {},
        originalCommit = { oid = "original-commit", abbreviatedOid = "original" },
        pullRequestReview = { id = "submitted-review" },
        path = "file.lua",
        diffSide = "RIGHT",
        replyTo = reply_to,
      }
    end
    local root = make_review_comment("root-id", "saved root")
    local reply = make_review_comment("reply-id", "saved reply", { id = "root-id" })
    local thread = {
      id = "omitted-thread",
      path = "file.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 1,
      originalStartLine = 1,
      line = 1,
      startLine = 1,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = { nodes = { root, reply } },
    }
    writers.write_threads(bufnr, { thread })
    local root_metadata = buffer.commentsMetadata[1]
    local reply_metadata = buffer.commentsMetadata[2]
    local root_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, root_metadata.extmark, { details = true })
    local reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply_metadata.extmark, { details = true })
    local root_start = utils.get_extmark_region(bufnr, root_mark)
    local reply_start = utils.get_extmark_region(bufnr, reply_mark)
    local cached_threads = {}
    local bounded_threads = {}
    for index = 1, 101 do
      local newest_thread = {
        id = "newest-thread-" .. index,
        comments = { nodes = { { id = "newest-comment-" .. index } } },
      }
      cached_threads[newest_thread.id] = newest_thread
      if index <= 100 then
        bounded_threads[#bounded_threads + 1] = newest_thread
      end
    end
    cached_threads[thread.id] = thread
    local review = {
      id = "active-review",
      threads = cached_threads,
      update_calls = 0,
      begin_thread_mutation = function()
        return function() end
      end,
      update_threads = function(self)
        self.update_calls = self.update_calls + 1
      end,
    }
    require("octo.reviews").get_current_review = function()
      return review
    end
    local delete_request
    require("octo.gh").api.graphql = function(request)
      delete_request = request
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { reply_mark[1] + 2, 0 })

    require("octo.commands").delete_comment()
    vim.api.nvim_buf_set_lines(bufnr, root_start, root_start + 1, false, { "edited surviving root" })
    delete_request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = {
            pullRequestReview = {
              pullRequest = { reviewThreads = { nodes = bounded_threads } },
            },
          },
        },
      },
      nil
    )

    buffer:update_metadata()
    assert.are.equal("edited surviving root", root_metadata.body)
    assert.is_true(root_metadata.dirty)
    assert.is_not_nil(
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, root_metadata.extmark, {})[1]
    )
    assert.are.equal(0, review.update_calls)
    assert.are.equal(thread.id, buffer:get_thread_at_line(root_mark[1] + 2).threadId)
  end)

  it("closes a locally empty submitted thread without applying the bounded mutation snapshot", function()
    local comment = buffer.commentsMetadata[2]
    buffer.commentsMetadata = { comment }
    comment.kind = "PullRequestReviewComment"
    comment.state = "SUBMITTED"
    comment.databaseId = 99
    comment.replyTo = "root-id"
    comment.reviewId = "submitted-review"
    local comment_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    local thread_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, comment_mark[1], 0, {
      end_row = comment_mark[3].end_row,
      end_col = 0,
    })
    buffer.kind = "reviewthread"
    buffer.threadsMetadata = { [tostring(thread_mark)] = { threadId = "deleted-thread", replyTo = "root-id" } }
    local original_buf = vim.api.nvim_create_buf(false, true)
    local winid = vim.api.nvim_get_current_win()
    local file = {
      left_winid = winid,
      left_bufid = original_buf,
      place_signs = function() end,
      show_diff = function() end,
    }
    local review = {
      id = "active-review",
      threads = {
        ["deleted-thread"] = { id = "deleted-thread", comments = { nodes = { { id = comment.id } } } },
      },
      update_calls = 0,
      layout = { files = { file } },
    }
    function review:update_threads(threads)
      self.update_calls = self.update_calls + 1
      self.threads = {}
      for _, thread in ipairs(threads) do
        self.threads[thread.id] = thread
      end
    end
    require("octo.reviews").get_current_review = function()
      return review
    end

    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { comment_mark[1] + 2, 0 })
    require("octo.commands").delete_comment()
    assert.is_not_nil(request)
    request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = {
            pullRequestReview = {
              pullRequest = {
                reviewThreads = {
                  nodes = {
                    {
                      id = "other-thread",
                      comments = { nodes = { { id = "pending-comment", state = "PENDING" } } },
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

    assert.are.equal(0, review.update_calls)
    assert.is_not_nil(review.threads["deleted-thread"])
    assert.is_nil(review.threads["other-thread"])
    assert.are.equal(original_buf, vim.api.nvim_win_get_buf(winid))
    pcall(vim.api.nvim_buf_delete, original_buf, { force = true })
  end)

  it("does not error on TextChanged after refreshing a shared review-thread pane twice", function()
    local thread = {
      id = "shared-thread",
      path = "file.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 1,
      originalStartLine = 1,
      line = 1,
      startLine = 1,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = {
        nodes = {
          {
            id = "shared-comment",
            body = "shared pane comment",
            diffHunk = "@@ -1 +1 @@\n-old\n+new",
            createdAt = "2026-01-01T00:00:00Z",
            lastEditedAt = vim.NIL,
            author = { login = "author" },
            viewerDidAuthor = true,
            viewerCanUpdate = true,
            viewerCanDelete = true,
            state = "SUBMITTED",
            reactionGroups = {},
            originalCommit = { oid = "commit-oid", abbreviatedOid = "commit" },
            pullRequestReview = { id = "submitted-review" },
            path = "file.lua",
            diffSide = "RIGHT",
          },
        },
      },
    }
    local second_thread = vim.deepcopy(thread)
    second_thread.id = "shared-thread-two"
    second_thread.comments.nodes[1].id = "shared-comment-two"
    second_thread.comments.nodes[1].body = "second shared pane comment"
    buffer.kind = "reviewthread"
    buffer.ready = true

    buffer:render_threads { thread, second_thread }
    buffer:render_threads { thread, second_thread }
    require("octo.autocmds").update_signs(bufnr)
    local ok, error_message = pcall(vim.api.nvim_buf_call, bufnr, function()
      vim.cmd "doautocmd TextChanged"
    end)

    assert.is_true(ok, tostring(error_message))
    assert.are.equal(2, #buffer.commentsMetadata)
  end)

  for _, operation in ipairs { { "resolve_thread", true }, { "unresolve_thread", false } } do
    local command_name = operation[1]
    local resolved = operation[2]

    it("updates the live header row when " .. command_name .. " targets the second overlapping thread", function()
      local writers = require "octo.ui.writers"
      buffer:clear()
      buffer.commentsMetadata = {}
      buffer.threadsMetadata = {}
      buffer.ready = true
      buffer.kind = "reviewthread"
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

      local function make_review_thread(thread_id, path, comment_id)
        return {
          id = thread_id,
          path = path,
          diffSide = "RIGHT",
          subjectType = "LINE",
          originalLine = 12,
          originalStartLine = 12,
          line = 12,
          startLine = 12,
          isOutdated = false,
          isResolved = false,
          resolvedBy = vim.NIL,
          isCollapsed = false,
          comments = {
            nodes = {
              {
                id = comment_id,
                body = "comment " .. thread_id,
                diffHunk = "@@ -12,1 +12,1 @@\n-old line\n+new line",
                createdAt = "2026-01-01T00:00:00Z",
                lastEditedAt = vim.NIL,
                author = { login = "author" },
                viewerDidAuthor = true,
                viewerCanUpdate = true,
                viewerCanDelete = true,
                state = "SUBMITTED",
                reactionGroups = {},
                originalCommit = { abbreviatedOid = "abcdef" },
                pullRequestReview = { id = "submitted-review" },
                path = path,
                diffSide = "RIGHT",
              },
            },
          },
        }
      end

      local first_thread = make_review_thread("thread-a", "first.lua", "comment-a")
      local target_thread = make_review_thread("thread-b", "second.lua", "comment-b")
      writers.write_threads(bufnr, { first_thread, target_thread })

      local function thread_header_rows()
        local rows = {}
        for _, mark in
          ipairs(vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_HEADER_VT_NS, 0, -1, { details = true }))
        do
          local chunks = {}
          for _, chunk in ipairs(mark[4].virt_text or {}) do
            chunks[#chunks + 1] = chunk[1]
          end
          rows[#rows + 1] = { header = table.concat(chunks), row = mark[2] }
        end
        return rows
      end

      local original_rows = thread_header_rows()
      local target_row
      for _, mark in ipairs(original_rows) do
        if mark.header:find("second.lua", 1, true) then
          target_row = mark.row
        end
      end
      assert.is_not_nil(target_row)
      assert.are.equal(2, #original_rows)

      local review = { update_threads = function() end }
      require("octo.reviews").get_current_review = function()
        return review
      end
      local request
      require("octo.gh").api.graphql = function(value)
        request = value
      end

      for mark_id, metadata in pairs(buffer.threadsMetadata) do
        if metadata.threadId == "thread-b" then
          local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_THREAD_NS, tonumber(mark_id), {})
          vim.api.nvim_win_set_cursor(0, { mark[1] + 1, 0 })
        end
      end
      require("octo.commands")[command_name]()
      assert.is_not_nil(request)
      assert.is_truthy(request.f.query:find("thread-b", 1, true))
      vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "inserted before the response" })
      target_row = target_row + 1

      local response_thread = vim.deepcopy(target_thread)
      response_thread.isResolved = resolved
      request.opts.cb(
        vim.json.encode {
          data = {
            [resolved and "resolveReviewThread" or "unresolveReviewThread"] = {
              thread = {
                path = response_thread.path,
                originalLine = response_thread.originalLine,
                originalStartLine = response_thread.originalStartLine,
                isOutdated = false,
                isResolved = resolved,
                subjectType = response_thread.subjectType,
                pullRequest = { reviewThreads = { nodes = { response_thread } } },
              },
            },
          },
        },
        nil
      )

      local updated_rows = thread_header_rows()
      assert.are.equal(2, #updated_rows)
      local updated_target_row
      for _, mark in ipairs(updated_rows) do
        if mark.header:find("second.lua", 1, true) then
          updated_target_row = mark.row
        end
      end
      assert.are.equal(target_row, updated_target_row)
    end)
  end

  it("serializes opposite resolutions and repaints a real PR timeline header", function()
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review

    local function make_thread()
      return {
        id = "thread-resolution-order",
        path = "resolution.lua",
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = 12,
        originalStartLine = 12,
        line = 12,
        startLine = 12,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        isCollapsed = false,
        comments = {
          nodes = {
            {
              id = "resolution-comment",
              body = "thread comment",
              diffHunk = "@@ -12,1 +12,1 @@\n-old\n+new",
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "SUBMITTED",
              reactionGroups = {},
              originalCommit = { oid = "commit-oid", abbreviatedOid = "abcdef" },
              pullRequestReview = { id = "submitted-review" },
              path = "resolution.lua",
              diffSide = "RIGHT",
            },
          },
        },
      }
    end

    for _, first_resolved in ipairs { true, false } do
      buffer:clear()
      buffer.commentsMetadata = {}
      buffer.threadsMetadata = {}
      buffer.ready = true
      buffer.kind = "pull"
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
      local thread = make_thread()
      local root = vim.deepcopy(thread.comments.nodes[1])
      local review_event = {
        __typename = "PullRequestReview",
        id = "review-event",
        body = "",
        state = "COMMENTED",
        author = { login = "author" },
        viewerDidAuthor = true,
        viewerCanUpdate = false,
        createdAt = "2026-01-01T00:00:00Z",
        lastEditedAt = vim.NIL,
        reactionGroups = {},
        comments = { nodes = { root } },
      }
      writers.write_timeline_items(bufnr, {
        timelineItems = { nodes = { review_event } },
        reviewThreads = { nodes = { thread } },
      })
      local review = Review:new {
        id = "pr",
        repo = "owner/repo",
        owner = "owner",
        name = "repo",
        number = 17,
        base_oid = "base",
        head_oid = "head",
      }
      review.id = "pending-review"
      review.threads[thread.id] = thread
      local refresh_callbacks = {}
      review.populate_threads = function(_, callback)
        refresh_callbacks[#refresh_callbacks + 1] = callback
      end
      require("octo.reviews").get_current_review = function()
        return review
      end
      local requests = {}
      require("octo.gh").api.graphql = function(request)
        requests[#requests + 1] = request
      end

      local thread_mark = vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_NS, 0, -1, {})[1]
      vim.api.nvim_win_set_cursor(0, { thread_mark[2] + 1, 0 })
      local commands = require "octo.commands"
      if first_resolved then
        commands.resolve_thread()
        commands.unresolve_thread()
      else
        commands.unresolve_thread()
        commands.resolve_thread()
      end
      assert.are.equal(1, #requests, "the second operation must wait for the first callback")

      local function deliver(request, resolved, response_key)
        local response_thread = vim.deepcopy(thread)
        response_thread.isResolved = resolved
        response_thread.resolvedBy = resolved and { login = "reviewer" } or vim.NIL
        request.opts.cb(
          vim.json.encode {
            data = {
              [response_key] = {
                thread = {
                  path = response_thread.path,
                  originalLine = response_thread.originalLine,
                  originalStartLine = response_thread.originalStartLine,
                  isOutdated = false,
                  isResolved = resolved,
                  subjectType = response_thread.subjectType,
                  pullRequest = { reviewThreads = { nodes = { response_thread } } },
                },
              },
            },
          },
          nil
        )
      end

      local first_key = first_resolved and "resolveReviewThread" or "unresolveReviewThread"
      local second_key = first_resolved and "unresolveReviewThread" or "resolveReviewThread"
      deliver(requests[1], first_resolved, first_key)
      assert.are.equal(2, #requests)
      deliver(requests[2], not first_resolved, second_key)
      assert.are.equal(1, #refresh_callbacks)

      local authoritative_thread = vim.deepcopy(thread)
      authoritative_thread.isResolved = not first_resolved
      local authoritative_response = {
        data = {
          repository = {
            pullRequest = { reviewThreads = { nodes = { authoritative_thread } } },
          },
        },
      }
      refresh_callbacks[1](authoritative_response)
      assert.are.equal(2, #refresh_callbacks, "the refresh overlapping the second mutation must retry")
      refresh_callbacks[2](authoritative_response)

      local headers =
        vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_HEADER_VT_NS, 0, -1, { details = true })
      local rendered_header = table.concat(
        vim.tbl_map(function(chunk)
          return chunk[1]
        end, headers[1][4].virt_text),
        ""
      )
      assert.are.equal(not first_resolved, review.threads[thread.id].isResolved)
      assert.are.equal(not first_resolved, rendered_header:find(config.values.resolved_icon, 1, true) ~= nil)
    end
  end)

  it("scopes authoritative thread reconciliation to the snapshot host, repo, and PR", function()
    local writers = require "octo.ui.writers"
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    local Review = require("octo.reviews").Review

    local function make_thread(thread_id, resolved)
      return {
        id = thread_id,
        path = "scope.lua",
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = 1,
        originalStartLine = 1,
        line = 1,
        startLine = 1,
        isOutdated = false,
        isResolved = resolved,
        resolvedBy = vim.NIL,
        comments = {
          nodes = {
            {
              id = thread_id .. "-root",
              body = "thread body",
              diffHunk = "@@ -1 +1 @@\n-old\n+new",
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = false,
              viewerCanUpdate = false,
              viewerCanDelete = false,
              state = "SUBMITTED",
              reactionGroups = {},
              originalCommit = { abbreviatedOid = "abcdef" },
              pullRequestReview = { id = "submitted-review" },
              path = "scope.lua",
              diffSide = "RIGHT",
            },
          },
        },
      }
    end

    local function render_target(number, repo, hostname, threads)
      local target_bufnr = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(target_bufnr, 0, -1, false, { "" })
      local target_buffer = OctoBuffer:new {
        bufnr = target_bufnr,
        number = number,
        repo = repo,
        hostname = hostname,
        kind = "pull",
        node = {},
      }
      _G.octo_buffers[target_bufnr] = target_buffer
      writers.write_threads(target_bufnr, threads)
      return target_bufnr, target_buffer
    end

    local function read_first_thread_header(bufnr)
      local headers =
        vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_HEADER_VT_NS, 0, -1, { details = true })
      return vim.deepcopy(headers[1][4].virt_text)
    end

    local matching_thread = make_thread("thread-a", false)
    local matching_bufnr = render_target(17, "owner/repo", "github.com", { matching_thread })
    local matching_header = read_first_thread_header(matching_bufnr)
    local outside_targets = {
      { number = 18, repo = "owner/repo", hostname = "github.com" },
      { number = 17, repo = "owner/other", hostname = "github.com" },
      { number = 17, repo = "owner/repo", hostname = "github.enterprise.internal" },
    }
    local target_buffers = {}
    for index, target in ipairs(outside_targets) do
      local threads = {
        make_thread("thread-a", false),
        make_thread("other-view-" .. index, false),
      }
      local target_bufnr, target_buffer = render_target(target.number, target.repo, target.hostname, threads)
      target_buffers[#target_buffers + 1] = {
        bufnr = target_bufnr,
        buffer = target_buffer,
        thread_ids = { "thread-a", "other-view-" .. index },
        header = read_first_thread_header(target_bufnr),
      }
    end

    local review = Review:new {
      id = "pr-a",
      hostname = "github.com",
      repo = "owner/repo",
      owner = "owner",
      name = "repo",
      number = 17,
    }
    review:update_threads({ make_thread("thread-a", true) }, false, true)

    assert.are_not.same(matching_header, read_first_thread_header(matching_bufnr))
    for _, target in ipairs(target_buffers) do
      assert.are.same(target.header, read_first_thread_header(target.bufnr))
      assert.are.equal(2, #vim.api.nvim_buf_get_extmarks(target.bufnr, constants.OCTO_THREAD_NS, 0, -1, {}))
      local rendered_ids = {}
      for _, metadata in pairs(target.buffer.threadsMetadata) do
        rendered_ids[#rendered_ids + 1] = metadata.threadId
      end
      table.sort(rendered_ids)
      table.sort(target.thread_ids)
      assert.are.same(target.thread_ids, rendered_ids)
    end
  end)

  it("keeps outdated server threads in rendered sections while filtering diff navigation", function()
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "pull"
    buffer.repo = "owner/repo"
    buffer.number = 17
    buffer.hostname = "github.com"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local thread = {
      id = "outdated-server-thread",
      path = "outdated.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 4,
      originalStartLine = 4,
      line = 4,
      startLine = 4,
      isOutdated = true,
      isResolved = false,
      resolvedBy = vim.NIL,
      comments = {
        nodes = {
          {
            id = "outdated-root",
            body = "still present on server",
            diffHunk = "@@ -4 +4 @@\n-old\n+new",
            createdAt = "2026-01-01T00:00:00Z",
            lastEditedAt = vim.NIL,
            author = { login = "author" },
            viewerDidAuthor = false,
            viewerCanUpdate = false,
            viewerCanDelete = false,
            state = "SUBMITTED",
            reactionGroups = {},
            originalCommit = { abbreviatedOid = "abcdef" },
            pullRequestReview = { id = "submitted-review" },
            path = "outdated.lua",
            diffSide = "RIGHT",
          },
        },
      },
    }
    writers.write_threads(bufnr, { thread })
    local before_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local review = Review:new {
      hostname = "github.com",
      repo = "owner/repo",
      owner = "owner",
      name = "repo",
      number = 17,
    }

    review:update_threads({ vim.deepcopy(thread) }, false, true)

    assert.is_nil(review.threads[thread.id], "outdated threads remain excluded from diff navigation")
    assert.are.same(before_lines, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    assert.are.equal(1, #vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_NS, 0, -1, {}))
    assert.are.equal("outdated-server-thread", buffer:get_thread_at_line(1).threadId)
  end)

  it("refreshes existing thread headers without changing lines or modified state", function()
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    buffer.repo = "owner/repo"
    buffer.number = 17
    buffer.hostname = "github.com"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    local thread = {
      id = "thread-header-refresh",
      path = "refresh.lua",
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 4,
      originalStartLine = 4,
      line = 4,
      startLine = 4,
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      isCollapsed = false,
      comments = {
        nodes = {
          {
            id = "refresh-comment",
            body = "thread comment",
            diffHunk = "@@ -4,1 +4,1 @@\n-old\n+new",
            createdAt = "2026-01-01T00:00:00Z",
            lastEditedAt = vim.NIL,
            author = { login = "author" },
            viewerDidAuthor = true,
            viewerCanUpdate = true,
            viewerCanDelete = true,
            state = "SUBMITTED",
            reactionGroups = {},
            originalCommit = { abbreviatedOid = "abcdef" },
            pullRequestReview = { id = "submitted-review" },
            path = "refresh.lua",
            diffSide = "RIGHT",
          },
        },
      },
    }
    writers.write_threads(bufnr, { thread })
    local original_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    vim.bo[bufnr].modified = true
    local review = Review:new { id = "pr", repo = "owner/repo", owner = "owner", name = "repo", number = 17 }

    review:update_threads { vim.deepcopy(thread) }
    assert.are.same(original_lines, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    assert.is_true(vim.bo[bufnr].modified)
    review:update_threads { vim.deepcopy(thread) }

    assert.are.same(original_lines, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    assert.is_true(vim.bo[bufnr].modified)
    assert.are.equal(1, #vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_HEADER_VT_NS, 0, -1, {}))
  end)

  it("keeps other overlapping threads and unsaved edits in a shared pane after deleting one thread", function()
    local writers = require "octo.ui.writers"
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })

    local function make_review_thread(thread_id, path, comment_id, body)
      return {
        id = thread_id,
        path = path,
        diffSide = "RIGHT",
        subjectType = "LINE",
        originalLine = 12,
        originalStartLine = 12,
        line = 12,
        startLine = 12,
        isOutdated = false,
        isResolved = false,
        resolvedBy = vim.NIL,
        isCollapsed = false,
        comments = {
          nodes = {
            {
              id = comment_id,
              databaseId = 99,
              body = body,
              diffHunk = "@@ -12,1 +12,1 @@\n-old line " .. path .. "\n+new line " .. path,
              createdAt = "2026-01-01T00:00:00Z",
              lastEditedAt = vim.NIL,
              author = { login = "author" },
              viewerDidAuthor = true,
              viewerCanUpdate = true,
              viewerCanDelete = true,
              state = "SUBMITTED",
              reactionGroups = {},
              originalCommit = { abbreviatedOid = "abcdef" },
              pullRequestReview = { id = "submitted-review" },
              path = path,
              diffSide = "RIGHT",
            },
          },
        },
      }
    end

    local deleted_thread = make_review_thread("deleted-thread", "deleted.lua", "deleted-comment", "oldest activity")
    local surviving_thread =
      make_review_thread("surviving-thread", "surviving.lua", "surviving-comment", "newest activity")
    writers.write_threads(bufnr, { deleted_thread, surviving_thread })
    local function diff_snippet_text()
      local snippets = {}
      for _, mark in
        ipairs(vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_DIFFHUNK_VT_NS, 0, -1, { details = true }))
      do
        local chunks = {}
        for _, chunk in ipairs(mark[4].virt_text or {}) do
          chunks[#chunks + 1] = chunk[1]
        end
        snippets[#snippets + 1] = table.concat(chunks)
      end
      return table.concat(snippets, "\n")
    end
    local rendered_snippets = diff_snippet_text()
    assert.is_truthy(rendered_snippets:find("deleted.lua", 1, true))
    assert.is_truthy(rendered_snippets:find("surviving.lua", 1, true))
    local function thread_headers()
      local headers = {}
      for _, mark in
        ipairs(vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_HEADER_VT_NS, 0, -1, { details = true }))
      do
        local chunks = {}
        for _, chunk in ipairs(mark[4].virt_text or {}) do
          chunks[#chunks + 1] = chunk[1]
        end
        headers[#headers + 1] = table.concat(chunks)
      end
      return headers
    end
    local rendered_headers = thread_headers()
    assert.are.equal(2, #rendered_headers)
    assert.is_truthy(table.concat(rendered_headers, "\n"):find("deleted.lua", 1, true))
    assert.is_truthy(table.concat(rendered_headers, "\n"):find("surviving.lua", 1, true))
    buffer:update_metadata()
    local deleted_comment = buffer.commentsMetadata[1]
    local surviving_comment = buffer.commentsMetadata[2]

    local surviving_mark = vim.api.nvim_buf_get_extmark_by_id(
      bufnr,
      constants.OCTO_COMMENT_NS,
      surviving_comment.extmark,
      { details = true }
    )
    local surviving_body_start = utils.get_extmark_region(bufnr, surviving_mark)
    vim.api.nvim_buf_set_lines(
      bufnr,
      surviving_body_start,
      surviving_body_start + 1,
      false,
      { "unsaved reply from thread B" }
    )
    buffer:update_metadata()
    assert.is_true(vim.bo[bufnr].modified)

    local deleted_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, deleted_comment.extmark, { details = true })

    local original_buf = vim.api.nvim_create_buf(false, true)
    local winid = vim.api.nvim_get_current_win()
    local file = {
      left_winid = winid,
      left_bufid = original_buf,
      place_signs = function() end,
      show_diff = function() end,
    }
    local review = {
      id = "active-review",
      threads = {
        ["deleted-thread"] = {
          id = "deleted-thread",
          startLine = 8,
          line = 12,
          comments = { nodes = { { id = "deleted-comment" } } },
        },
        ["surviving-thread"] = {
          id = "surviving-thread",
          startLine = 10,
          line = 12,
          comments = { nodes = { { id = "surviving-comment" } } },
        },
      },
      layout = { files = { file } },
    }
    function review:update_threads(threads)
      self.threads = {}
      for _, thread in ipairs(threads) do
        self.threads[thread.id] = thread
      end
    end
    require("octo.reviews").get_current_review = function()
      return review
    end

    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { deleted_mark[1] + 2, 0 })
    require("octo.commands").delete_comment()
    request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = {
            pullRequestReview = {
              pullRequest = {
                reviewThreads = {
                  nodes = {
                    {
                      id = "surviving-thread",
                      comments = { nodes = { { id = surviving_comment.id, state = "SUBMITTED" } } },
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

    assert.is_true(vim.api.nvim_buf_is_valid(bufnr))
    assert.are.equal(bufnr, vim.api.nvim_win_get_buf(winid))
    assert.is_truthy(
      table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"):find("unsaved reply from thread B", 1, true)
    )
    local remaining_lines = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    assert.is_nil(remaining_lines:find("oldest activity", 1, true))
    local remaining_snippets = diff_snippet_text()
    assert.is_nil(remaining_snippets:find("deleted.lua", 1, true))
    assert.is_truthy(remaining_snippets:find("surviving.lua", 1, true))
    local remaining_headers = thread_headers()
    assert.are.equal(1, #remaining_headers)
    assert.is_truthy(remaining_headers[1]:find("surviving.lua", 1, true))
    assert.is_nil(remaining_headers[1]:find("deleted.lua", 1, true))
    assert.is_true(vim.bo[bufnr].modified)
    local remaining_thread_ids = {}
    for _, metadata in pairs(buffer.threadsMetadata) do
      remaining_thread_ids[tostring(metadata.threadId)] = true
    end
    assert.is_nil(remaining_thread_ids["deleted-thread"])
    assert.is_true(remaining_thread_ids["surviving-thread"])
    assert.is_not_nil(review.threads["deleted-thread"], "the bounded mutation snapshot must not replace the map")
    assert.is_not_nil(review.threads["surviving-thread"])
    pcall(vim.api.nvim_buf_delete, original_buf, { force = true })
  end)

  local function make_review_thread(thread_id, path, comments)
    return {
      id = thread_id,
      path = path,
      diffSide = "RIGHT",
      subjectType = "LINE",
      originalLine = 12,
      originalStartLine = 12,
      line = 12,
      startLine = 12,
      startDiffSide = "RIGHT",
      isOutdated = false,
      isResolved = false,
      resolvedBy = vim.NIL,
      isCollapsed = false,
      comments = { nodes = comments },
    }
  end

  local function make_review_thread_comment(comment_id, body, review_id, reply_to)
    return {
      id = comment_id,
      databaseId = 99,
      body = body,
      diffHunk = "@@ -12,1 +12,1 @@\n-old line\n+new line",
      createdAt = "2026-01-01T00:00:00Z",
      lastEditedAt = vim.NIL,
      author = { login = "author" },
      viewerDidAuthor = true,
      viewerCanUpdate = true,
      viewerCanDelete = true,
      state = "SUBMITTED",
      reactionGroups = {},
      originalCommit = { abbreviatedOid = "abcdef" },
      pullRequestReview = { id = review_id },
      replyTo = reply_to,
      path = "review.lua",
      diffSide = "RIGHT",
    }
  end

  local function render_review_threads(threads)
    local writers = require "octo.ui.writers"
    local Review = require("octo.reviews").Review
    buffer:clear()
    buffer.commentsMetadata = {}
    buffer.threadsMetadata = {}
    buffer.ready = true
    buffer.kind = "reviewthread"
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "" })
    writers.write_threads(bufnr, threads)

    local review = Review:new {
      owner = "owner",
      name = "repo",
      number = 17,
      hostname = "github.com",
      base_oid = "base",
      head_oid = "head",
    }
    review.id = "active-review"
    review:update_threads(threads)
    require("octo.reviews").get_current_review = function()
      return review
    end
    return review
  end

  local function get_comment_by_id(comment_id)
    for _, comment in ipairs(buffer.commentsMetadata) do
      if comment.id == comment_id then
        return comment
      end
    end
  end

  it("serializes delete-then-update thread snapshots in either callback order", function()
    local function assert_callback_order(update_first)
      local review_id = "active-review"
      local thread_a = make_review_thread("thread-a", "a.lua", {
        make_review_thread_comment("comment-a", "root A", review_id),
      })
      local thread_b = make_review_thread("thread-b", "b.lua", {
        make_review_thread_comment("comment-b", "root B", review_id),
      })
      local review = render_review_threads { thread_a, thread_b }
      local comment_a = get_comment_by_id "comment-a"
      local comment_b = get_comment_by_id "comment-b"
      comment_a.kind = "PullRequestReviewComment"
      comment_a.state = "SUBMITTED"
      comment_a.reviewId = review.id
      comment_b.kind = "PullRequestReviewComment"
      comment_b.state = "SUBMITTED"
      comment_b.reviewId = review.id

      local requests = {}
      require("octo.gh").api.graphql = function(request)
        requests[#requests + 1] = request
      end
      vim.fn.confirm = function()
        return 1
      end
      local comment_b_mark =
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment_b.extmark, { details = true })
      vim.api.nvim_win_set_cursor(0, { comment_b_mark[1] + 2, 0 })
      require("octo.commands").delete_comment()
      local delete_request = requests[1]

      buffer:do_update_comment(comment_a, "updated root A")
      local update_request = requests[2]
      assert.is_not_nil(delete_request)
      assert.is_not_nil(update_request)

      local delete_response = vim.json.encode {
        data = {
          deletePullRequestReviewComment = {
            pullRequestReview = {
              pullRequest = { reviewThreads = { nodes = { vim.deepcopy(thread_a) } } },
            },
          },
        },
      }
      local update_response = vim.json.encode {
        data = {
          updatePullRequestReviewComment = {
            pullRequestReviewComment = {
              id = comment_a.id,
              body = "updated root A",
              pullRequest = { reviewThreads = { nodes = { vim.deepcopy(thread_a), vim.deepcopy(thread_b) } } },
            },
          },
        },
      }
      local function deliver_delete()
        delete_request.opts.cb(delete_response, nil)
      end
      local function deliver_update()
        update_request.opts.cb(update_response, nil)
      end
      if update_first then
        deliver_update()
        assert.are.equal(2, #requests)
        deliver_delete()
      else
        deliver_delete()
        assert.are.equal(2, #requests)
        deliver_update()
      end

      assert.are.equal(3, #requests)
      assert.is_not_nil(review.threads["thread-b"])
      local authoritative_thread = vim.deepcopy(thread_a)
      authoritative_thread.comments.nodes[1].body = "updated root A"
      requests[3].opts.cb(
        vim.json.encode {
          data = {
            repository = {
              pullRequest = {
                baseRefOid = "base",
                headRefOid = "head",
                reviewThreads = { nodes = { authoritative_thread } },
              },
            },
          },
        },
        nil
      )

      assert.is_nil(review.threads["thread-b"])
      assert.are.equal("updated root A", review.threads["thread-a"].comments.nodes[1].body)
    end

    assert_callback_order(true)
    assert_callback_order(false)
  end)

  it("serializes reply-then-root-update snapshots in either callback order", function()
    local function assert_callback_order(update_first)
      local thread = make_review_thread("thread-a", "review.lua", {
        make_review_thread_comment("root-comment", "root body", "active-review"),
      })
      local review = render_review_threads { thread }
      local root_comment = get_comment_by_id "root-comment"
      root_comment.kind = "PullRequestReviewComment"
      root_comment.state = "SUBMITTED"
      root_comment.reviewId = review.id

      local writers = require "octo.ui.writers"
      writers.write_comment(bufnr, {
        id = -1,
        body = "new reply",
        createdAt = "2026-01-02T00:00:00Z",
        lastEditedAt = vim.NIL,
        author = { login = "author" },
        viewerDidAuthor = true,
        viewerCanUpdate = true,
        viewerCanDelete = true,
        state = "PENDING",
        reactionGroups = {},
        replyTo = "root-comment",
        path = "review.lua",
        diffSide = "RIGHT",
        start_line = 12,
        end_line = 12,
        pullRequestReview = { id = review.id },
      }, "PullRequestReviewComment")
      local reply_comment = buffer.commentsMetadata[#buffer.commentsMetadata]

      local requests = {}
      require("octo.gh").api.graphql = function(request)
        requests[#requests + 1] = request
      end
      buffer:do_add_thread_comment(reply_comment)
      local reply_request = requests[1]
      buffer:do_update_comment(root_comment, "updated root")
      local update_request = requests[2]
      assert.is_not_nil(reply_request)
      assert.is_not_nil(update_request)

      local reply_thread = vim.deepcopy(thread)
      reply_thread.comments.nodes[1].body = "updated root"
      reply_thread.comments.nodes[2] =
        make_review_thread_comment("reply-comment", "new reply", review.id, "root-comment")
      local reply_response = vim.json.encode {
        data = {
          addPullRequestReviewComment = {
            comment = {
              id = "reply-comment",
              body = "new reply",
              pullRequest = { reviewThreads = { nodes = { reply_thread } } },
            },
          },
        },
      }
      local update_response = vim.json.encode {
        data = {
          updatePullRequestReviewComment = {
            pullRequestReviewComment = {
              id = root_comment.id,
              body = "updated root",
              pullRequest = { reviewThreads = { nodes = { vim.deepcopy(thread) } } },
            },
          },
        },
      }
      local function deliver_reply()
        reply_request.opts.cb(reply_response, nil)
      end
      local function deliver_update()
        update_request.opts.cb(update_response, nil)
      end
      if update_first then
        deliver_update()
        assert.are.equal(2, #requests)
        deliver_reply()
      else
        deliver_reply()
        assert.are.equal(2, #requests)
        deliver_update()
      end

      assert.are.equal(3, #requests)
      local authoritative_thread = vim.deepcopy(reply_thread)
      requests[3].opts.cb(
        vim.json.encode {
          data = {
            repository = {
              pullRequest = {
                baseRefOid = "base",
                headRefOid = "head",
                reviewThreads = { nodes = { authoritative_thread } },
              },
            },
          },
        },
        nil
      )

      local comments = review.threads["thread-a"].comments.nodes
      assert.are.equal("updated root", comments[1].body)
      assert.are.equal("reply-comment", comments[2].id)
    end

    assert_callback_order(true)
    assert_callback_order(false)
  end)

  it("waits for mutations started during an authoritative thread refresh", function()
    local Review = require("octo.reviews").Review
    local review = Review:new {
      owner = "owner",
      name = "repo",
      number = 17,
      hostname = "github.com",
      base_oid = "base",
      head_oid = "head",
    }
    local initial_thread = make_review_thread("thread-a", "review.lua", {
      make_review_thread_comment("root-comment", "initial", "active-review"),
    })
    initial_thread.revision = 0
    review:update_threads { initial_thread }

    local requests = {}
    require("octo.gh").api.graphql = function(request)
      requests[#requests + 1] = request
    end

    local settle_first_mutation = review:begin_thread_mutation()
    settle_first_mutation()
    assert.are.equal(1, #requests)

    local settle_second_mutation = review:begin_thread_mutation()
    local stale_thread = vim.deepcopy(initial_thread)
    stale_thread.revision = 1
    requests[1].opts.cb(
      vim.json.encode {
        data = {
          repository = {
            pullRequest = {
              baseRefOid = "base",
              headRefOid = "head",
              reviewThreads = { nodes = { stale_thread } },
            },
          },
        },
      },
      nil
    )
    assert.are.equal(1, #requests)
    assert.are.equal(0, review.threads["thread-a"].revision)

    settle_second_mutation()
    assert.are.equal(2, #requests)
    local authoritative_thread = vim.deepcopy(initial_thread)
    authoritative_thread.revision = 2
    requests[2].opts.cb(
      vim.json.encode {
        data = {
          repository = {
            pullRequest = {
              baseRefOid = "base",
              headRefOid = "head",
              reviewThreads = { nodes = { authoritative_thread } },
            },
          },
        },
      },
      nil
    )
    assert.are.equal(2, review.threads["thread-a"].revision)
  end)

  it("does not apply a delayed PR reply delete to the newly selected review", function()
    local reply = buffer.commentsMetadata[2]
    reply.kind = "PullRequestReviewComment"
    reply.state = "SUBMITTED"
    reply.databaseId = 99
    reply.replyTo = "root-id"
    reply.reviewId = "review-a"
    local reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    local thread_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, reply_mark[1], 0, {
      end_row = reply_mark[3].end_row,
      end_col = 0,
    })
    buffer.threadsMetadata = { [tostring(thread_mark)] = { threadId = "thread-a", replyTo = "root-id" } }

    local review_a = { id = "review-a", create_calls = 0, update_calls = 0 }
    function review_a:create()
      self.create_calls = self.create_calls + 1
    end
    function review_a:update_threads()
      self.update_calls = self.update_calls + 1
    end
    local review_b = { id = "review-b", create_calls = 0, update_calls = 0 }
    function review_b:create()
      self.create_calls = self.create_calls + 1
    end
    function review_b:update_threads()
      self.update_calls = self.update_calls + 1
    end
    local active_review = review_a
    require("octo.reviews").get_current_review = function()
      return active_review
    end

    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { reply_mark[1] + 2, 0 })
    require("octo.commands").delete_comment()
    assert.is_not_nil(request)

    active_review = review_b
    request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = { pullRequestReview = { pullRequest = { reviewThreads = { nodes = {} } } } },
        },
      },
      nil
    )

    assert.are.equal(0, review_a.create_calls)
    assert.are.equal(0, review_a.update_calls)
    assert.are.equal(0, review_b.create_calls)
    assert.are.equal(0, review_b.update_calls)
    assert.is_nil(buffer:get_reaction_metadata(reply.id))
  end)

  it("reports successful submitted reply deletion without requiring an active review", function()
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    local reply = buffer.commentsMetadata[2]
    reply.kind = "PullRequestReviewComment"
    reply.state = "SUBMITTED"
    reply.databaseId = 99
    reply.replyTo = "root-id"
    local reply_mark =
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    local thread_mark = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, reply_mark[1], 0, {
      end_row = reply_mark[3].end_row,
      end_col = 0,
    })
    buffer.threadsMetadata = { [tostring(thread_mark)] = { threadId = "thread-id", replyTo = "root-id" } }
    require("octo.reviews").get_current_review = function()
      return nil
    end
    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end
    vim.fn.confirm = function()
      return 1
    end
    vim.api.nvim_win_set_cursor(0, { reply_mark[1] + 2, 0 })
    require("octo.commands").delete_comment()
    assert.is_not_nil(request)
    request.opts.cb(
      vim.json.encode {
        data = {
          deletePullRequestReviewComment = { pullRequestReview = { pullRequest = { reviewThreads = { nodes = {} } } } },
        },
      },
      nil
    )

    assert.are.same({}, errors)
    assert.is_nil(buffer:get_reaction_metadata(reply.id))
  end)

  it("inserts typed text exactly once in a quoted discussion reply", function()
    local parent = make_discussion_comment("parent-id", "quoted source")
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { parent },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local parent_metadata = buffer.commentsMetadata[1]
    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end
    local gh = require "octo.gh"
    local request
    gh.api.graphql = function(value)
      request = value
    end
    require("octo.commands").add_pr_issue_or_review_thread_comment_reply()
    local quoted_line
    for index, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      if line == "> quoted source" then
        quoted_line = index
      end
    end
    assert.is_not_nil(quoted_line)
    assert.is_true(vim.wait(1000, function()
      return vim.api.nvim_win_get_cursor(0)[1] == quoted_line + 1
    end))
    vim.api.nvim_feedkeys(
      "ityped reply exactly once" .. vim.api.nvim_replace_termcodes("<Esc>", true, false, true),
      "xt",
      false
    )
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    buffer:update_metadata()
    assert.are.equal(1, select(2, draft.body:gsub("typed reply exactly once", "")))
    buffer:save()
    assert.is_not_nil(request)
    assert.are.equal(1, select(2, request.f.body:gsub("typed reply exactly once", "")))
  end)

  it("keeps a failed prefilled quote draft modified until it is created", function()
    local parent = make_discussion_comment("parent-id", "quoted source")
    local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
    buffer = OctoBuffer:new {
      bufnr = bufnr,
      number = 8,
      repo = "owner/repo",
      kind = "discussion",
      node = make_discussion { parent },
    }
    _G.octo_buffers[bufnr] = buffer
    buffer:render_discussion()
    local parent_metadata = buffer.commentsMetadata[1]
    local parent_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, parent_metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { parent_start + 1, 0 })
    vim.fn.confirm = function()
      return 1
    end
    local request
    require("octo.gh").api.graphql = function(value)
      request = value
    end
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end

    require("octo.commands").add_pr_issue_or_review_thread_comment_reply()
    local draft
    for _, metadata in ipairs(buffer.commentsMetadata) do
      if metadata.id == -1 then
        draft = metadata
      end
    end
    assert.is_not_nil(draft)
    buffer:save()
    assert.is_not_nil(request)
    request.opts.cb("", "transport failed", 1)

    buffer:update_metadata()
    assert.is_true(draft.dirty)
    assert.is_true(vim.bo[bufnr].modified)
    assert.are.equal(1, #errors)
  end)

  it("keeps a failed comment draft retryable for each transport and response failure", function()
    local failure_shapes = { "sync throw", "non-zero exit", "empty stdout", "invalid JSON", "GraphQL errors" }
    local original_error_handler = utils.error
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    for index, failure_shape in ipairs(failure_shapes) do
      local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
      buffer:clear()
      buffer = OctoBuffer:new {
        bufnr = bufnr,
        number = 17,
        repo = "owner/repo",
        kind = "issue",
        node = make_issue {},
      }
      _G.octo_buffers[bufnr] = buffer
      buffer:render_issue()
      require("octo.commands").add_pr_issue_or_review_thread_comment()
      local draft = buffer.commentsMetadata[#buffer.commentsMetadata]
      local body_start = utils.get_extmark_region(
        bufnr,
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, draft.extmark, { details = true })
      )
      local body = "failure retry " .. failure_shape
      vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { body })
      local request
      local transport_calls = 0
      require("octo.gh").api.graphql = function(value)
        transport_calls = transport_calls + 1
        if failure_shape == "sync throw" then
          error "Executable not found"
        end
        request = value
      end
      assert.has_no.errors(function()
        buffer:save()
      end)
      if failure_shape ~= "sync throw" then
        local output, stderr, status = "", "", 0
        if failure_shape == "non-zero exit" then
          stderr, status = "transport failed", 1
        elseif failure_shape == "invalid JSON" then
          output = "not JSON"
        elseif failure_shape == "GraphQL errors" then
          output = vim.json.encode { errors = { { message = "rejected by GitHub" } } }
        end
        request.opts.cb(output, stderr, status)
      end
      assert.are.equal(1, transport_calls)
      assert.is_nil(draft.creating)
      buffer:update_metadata()
      assert.is_true(draft.dirty)
      assert.are.equal(index, #errors)
      assert.is_truthy(errors[index])
      assert.is_nil(errors[index]:find("\n", 1, true))

      local retry
      require("octo.gh").api.graphql = function(value)
        transport_calls = transport_calls + 1
        retry = value
      end
      buffer:save()
      assert.are.equal(2, transport_calls)
      assert.is_not_nil(retry)
      assert.are.equal(1, select(2, retry.f.query:gsub("addComment", "")))
      retry.opts.cb(
        vim.json.encode { data = { addComment = { commentEdge = { node = { id = "retry-" .. index, body = body } } } } },
        "",
        0
      )
      assert.are.equal("retry-" .. index, draft.id)
      assert.is_false(draft.dirty)
    end
    utils.error = original_error_handler
  end)

  it("keeps failed comment updates dirty and retryable for every transport and response failure", function()
    local failure_shapes = { "sync throw", "non-zero exit", "empty stdout", "invalid JSON", "GraphQL errors" }
    local original_error_handler = utils.error
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    for index, failure_shape in ipairs(failure_shapes) do
      local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
      buffer:clear()
      buffer = OctoBuffer:new {
        bufnr = bufnr,
        number = 17,
        repo = "owner/repo",
        kind = "issue",
        node = make_issue { make_comment("update-id", "original body") },
      }
      _G.octo_buffers[bufnr] = buffer
      buffer:render_issue()
      local comment = buffer.commentsMetadata[1]
      local body_start = utils.get_extmark_region(
        bufnr,
        vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
      )
      local body = "update retry " .. failure_shape
      vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { body })
      local request
      local transport_calls = 0
      require("octo.gh").api.graphql = function(value)
        transport_calls = transport_calls + 1
        if failure_shape == "sync throw" then
          error "Executable not found"
        end
        request = value
      end
      assert.has_no.errors(function()
        buffer:save()
      end)
      if failure_shape ~= "sync throw" then
        local output, stderr, status = "", "", 0
        if failure_shape == "non-zero exit" then
          stderr, status = "transport failed", 1
        elseif failure_shape == "invalid JSON" then
          output = "not JSON"
        elseif failure_shape == "GraphQL errors" then
          output = vim.json.encode { errors = { { message = "update rejected by GitHub" } } }
        end
        request.opts.cb(output, stderr, status)
      end
      assert.are.equal(1, transport_calls)
      assert.is_nil(comment.updating)
      buffer:update_metadata()
      assert.is_true(comment.dirty)
      assert.is_true(vim.bo[bufnr].modified)
      assert.are.equal(index, #errors)
      assert.is_truthy(errors[index])
      assert.is_nil(errors[index]:find("\n", 1, true))

      local retry
      require("octo.gh").api.graphql = function(value)
        transport_calls = transport_calls + 1
        retry = value
      end
      buffer:save()
      assert.are.equal(2, transport_calls)
      assert.is_not_nil(retry)
      retry.opts.cb(
        vim.json.encode { data = { updateIssueComment = { issueComment = { id = "update-id", body = body } } } },
        "",
        0
      )
      assert.are.equal(body, comment.savedBody)
      assert.is_false(comment.dirty)
    end
    utils.error = original_error_handler
  end)

  it("explains the pending-review restriction for a failed submitted reply", function()
    local original_error_handler = utils.error
    local errors = {}
    utils.error = function(message)
      errors[#errors + 1] = message
    end
    local reply = buffer.commentsMetadata[2]
    reply.id = -1
    reply.kind = "PullRequestReviewComment"
    reply.state = "SUBMITTED"
    reply.replyTo = "root-id"
    reply.replyToRest = "42"
    require("octo.reviews").get_current_review = function()
      return nil
    end
    local request
    require("octo.gh").run = function(value)
      request = value
    end
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, reply.extmark, { details = true })
    )
    vim.api.nvim_buf_set_lines(bufnr, body_start, body_start + 1, false, { "reply blocked by review" })
    buffer:save()
    assert.is_not_nil(request)
    request.cb("", "HTTP 422 user_id can only have one pending review per pull request", 1)

    assert.is_true(#errors > 0)
    assert.is_truthy(errors[#errors]:find("pending review", 1, true))
    buffer:update_metadata()
    assert.is_true(reply.dirty)
    assert.is_nil(reply.creating)
    utils.error = original_error_handler
  end)

  it("does not make a comment editable when viewerCanUpdate is false", function()
    local metadata = buffer.commentsMetadata[1]
    metadata.viewerCanUpdate = false
    local body_start = utils.get_extmark_region(
      bufnr,
      vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
    )
    vim.api.nvim_win_set_cursor(0, { body_start + 1, 0 })
    local attachments = require "octo.attachments"
    local target = attachments.capture_target(buffer, metadata)
    assert.is_nil(target)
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
