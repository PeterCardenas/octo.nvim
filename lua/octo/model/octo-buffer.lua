local BodyMetadata = require("octo.model.body-metadata").BodyMetadata
local TitleMetadata = require("octo.model.title-metadata").TitleMetadata
local autocmds = require "octo.autocmds"
local config = require "octo.config"
local constants = require "octo.constants"
local folds = require "octo.folds"
local gh = require "octo.gh"
local headers = require "octo.gh.headers"
local graphql = require "octo.gh.graphql"
local mutations = require "octo.gh.mutations"
local signs = require "octo.ui.signs"
local writers = require "octo.ui.writers"
local utils = require "octo.utils"
local vim = vim

local M = {}
local loading_timeline_ns = vim.api.nvim_create_namespace "octo_timeline_loading"
local timeline_start_ns = vim.api.nvim_create_namespace "octo_timeline_start"

---@alias octo.NodeKind "issue" | "pull" | "pull_diff" | "discussion" | "repo" | "release"

---@class octo.BufferCompletionWaiter
---@field complete fun(): nil
---@field failure fun(message: string): nil

---@class OctoBuffer
---@field bufnr integer
---@field number integer
---@field repo string
---@field hostname string?
---@field kind octo.NodeKind|"reviewthread"
---@field titleMetadata TitleMetadata
---@field bodyMetadata BodyMetadata
---@field commentsMetadata CommentMetadata[]
---@field threadsMetadata ThreadMetadata[]
---@field private node octo.PullRequest|octo.Issue|octo.Release|octo.Discussion|octo.Repository|table
---@field private complete_waiters? octo.BufferCompletionWaiter[]
---@field private save_waiting_for_complete? boolean
---@field private completion_failure? string
---@field reload_after_save? boolean
---@field taggable_users? string[] list of taggable users for the buffer. Trigger with @
---@field owner? string
---@field name? string
local OctoBuffer = {}
OctoBuffer.__index = OctoBuffer

---@param self OctoBuffer
---@param target CommentMetadata
---@return boolean
local function has_comment_metadata(self, target)
  for _, comment in ipairs(self.commentsMetadata) do
    if comment == target then
      return true
    end
  end
  return false
end

---@param self OctoBuffer
---@param metadata CommentMetadata
---@return boolean
local function is_live_comment_metadata(self, metadata)
  if
    not vim.api.nvim_buf_is_valid(self.bufnr)
    or not _G.octo_buffers
    or _G.octo_buffers[self.bufnr] ~= self
    or not has_comment_metadata(self, metadata)
  then
    return false
  end
  local mark = vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, {
    details = true,
  })
  return #mark == 3
end

---@param id unknown
---@param body unknown
local function validate_created_comment(id, body)
  if type(id) ~= "string" or id == "" or type(body) ~= "string" then
    error "GitHub returned no created comment ID or body"
  end
end

---@param review Review?
---@return fun()?
local function begin_review_thread_mutation(review)
  if review and type(review.begin_thread_mutation) == "function" then
    return review:begin_thread_mutation()
  end
end

---@param self OctoBuffer
---@param metadata CommentMetadata
---@param originating_review? Review
---@param review_was_captured? boolean
local function apply_queued_create_body(self, metadata, originating_review, review_was_captured)
  local queued_body = metadata.queuedBody
  metadata.queuedBody = nil
  if queued_body and queued_body ~= metadata.savedBody then
    self:do_update_comment(metadata, queued_body, originating_review, review_was_captured)
    if is_live_comment_metadata(self, metadata) then
      self:refresh_signs_after_save()
    end
  end
end

---@param message string
---@return string
local function comment_mutation_error(message)
  local normalized = message:lower()
  if
    normalized:find("one pending review per pull request", 1, true)
    or normalized:find("can only have one pending review", 1, true)
  then
    return "You have a pending review on this PR; add the reply from the review (:Octo review resume) or submit/discard it first"
  end
  return message
end

---@param message string
---@param review_id string
---@return boolean
local function is_missing_review_id_error(message, review_id)
  local normalized = message:lower()
  local reported_id = message:match "global id of ['\"]([^'\"]+)['\"]"
  return normalized:find("could not resolve to a node", 1, true) ~= nil and reported_id == review_id
end

---@param self OctoBuffer
---@param metadata CommentMetadata
---@param message string
local function report_pending_comment_error(self, metadata, message)
  metadata.creating = nil
  metadata.queuedBody = nil
  if is_live_comment_metadata(self, metadata) then
    pcall(function()
      self:update_metadata()
      self:refresh_signs_after_save()
    end)
  end
  utils.error(comment_mutation_error(message))
end

---@param review Review
---@param metadata CommentMetadata
---@param callback fun(review_id: string): nil
---@param on_error fun(message: string): nil
local function with_pending_review_id(review, metadata, callback, on_error)
  if not (metadata.reviewIdNeedsValidation or review.pending_id_needs_validation or review.id == -1) then
    callback(review.id --[[@as string]])
    return
  end
  if type(review.resolve_pending_review) ~= "function" then
    on_error "Cannot resolve the pending review for this comment"
    return
  end
  review:resolve_pending_review(callback, on_error)
end

---@param self OctoBuffer
---@param metadata CommentMetadata
---@param submit fun(callback: fun(output: string?, stderr: string?, status: integer?))
---@param on_success fun(output: string)
---@param on_settle? fun()
local function run_comment_mutation(self, metadata, submit, on_success, on_settle, on_error)
  local settled = false
  local function finish()
    if settled then
      return
    end
    settled = true
    if on_settle then
      on_settle()
    end
  end

  local function fail(message)
    if settled then
      return
    end
    if on_error and on_error(message) then
      finish()
      return
    end
    metadata.creating = nil
    metadata.updating = nil
    metadata.queuedBody = nil
    if is_live_comment_metadata(self, metadata) then
      pcall(function()
        self:update_metadata()
        self:refresh_signs_after_save()
      end)
    end
    finish()
    utils.error(comment_mutation_error(message))
  end

  local function callback(output, stderr, status)
    if status and status ~= 0 then
      fail(not utils.is_blank(stderr) and stderr or "GitHub request failed with exit status " .. status)
      return
    end
    if not utils.is_blank(stderr) then
      fail(stderr)
      return
    end
    if utils.is_blank(output) then
      fail "GitHub returned an empty response"
      return
    end

    local decoded_ok, decoded = pcall(vim.json.decode, output)
    if not decoded_ok then
      fail("GitHub returned invalid JSON: " .. tostring(decoded))
      return
    end
    if type(decoded) == "table" and type(decoded.errors) == "table" and #decoded.errors > 0 then
      local first_error = decoded.errors[1]
      local message = type(first_error) == "table" and first_error.message or nil
      fail(type(message) == "string" and message or "GitHub rejected the comment mutation")
      return
    end

    local success, err = pcall(on_success, output)
    if not success then
      fail("GitHub returned an invalid comment response: " .. tostring(err))
      return
    end
    finish()
  end

  local ok, err = pcall(submit, callback)
  if not ok then
    local message = tostring(err):match "^[^\r\n]+" or "GitHub request failed"
    fail(message)
  end
end

---@param self OctoBuffer
---@param mark_id string
---@param comment_end integer
local function extend_thread_end(self, mark_id, comment_end)
  local numeric_mark_id = tonumber(mark_id)
  if not numeric_mark_id then
    return
  end
  local mark =
    vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_THREAD_NS, numeric_mark_id, { details = true })
  if not mark[1] or not mark[3] then
    return
  end

  local previous_end = mark[3].end_row
  if not previous_end then
    return
  end
  local next_end = math.max(previous_end, comment_end + 2)
  if next_end == previous_end then
    return
  end

  local thread_metadata = self.threadsMetadata[mark_id]
  vim.api.nvim_buf_del_extmark(self.bufnr, constants.OCTO_THREAD_NS, numeric_mark_id)
  local new_mark_id = vim.api.nvim_buf_set_extmark(self.bufnr, constants.OCTO_THREAD_NS, mark[1], 0, {
    end_line = next_end,
    end_col = 0,
  })
  self.threadsMetadata[tostring(new_mark_id)] = thread_metadata
  self.threadsMetadata[mark_id] = nil
end

---@param self OctoBuffer
---@param comment_metadata CommentMetadata
---@return string?
local function find_thread_mark_for_reply(self, comment_metadata)
  local reply_to = type(comment_metadata.replyTo) == "table" and comment_metadata.replyTo.id or comment_metadata.replyTo
  for mark_id, thread in pairs(self.threadsMetadata) do
    if
      (
        comment_metadata.replyToRest
        and thread.replyToRest
        and tostring(comment_metadata.replyToRest) == tostring(thread.replyToRest)
      ) or (reply_to and thread.replyTo and tostring(reply_to) == tostring(thread.replyTo))
    then
      return mark_id
    end
  end
end

---@param self OctoBuffer
---@param comment_metadata CommentMetadata
---@return ThreadMetadata?, string?
local function find_thread_for_comment(self, comment_metadata)
  local comment_mark = vim.api.nvim_buf_get_extmark_by_id(
    self.bufnr,
    constants.OCTO_COMMENT_NS,
    comment_metadata.extmark,
    { details = true }
  )
  if not comment_mark[1] or not comment_mark[3] then
    return
  end

  local only_pending ---@type ThreadMetadata?
  local pending_count = 0
  for mark_id, thread_metadata in pairs(self.threadsMetadata) do
    local numeric_mark_id = tonumber(mark_id)
    local thread_mark = numeric_mark_id
        and vim.api.nvim_buf_get_extmark_by_id(
          self.bufnr,
          constants.OCTO_THREAD_NS,
          numeric_mark_id,
          { details = true }
        )
      or {}
    if
      thread_mark[1]
      and thread_mark[3]
      and type(thread_mark[3].end_row) == "number"
      and comment_mark[1] >= thread_mark[1]
      and comment_mark[1] < thread_mark[3].end_row
    then
      return thread_metadata, mark_id
    end
    if tonumber(thread_metadata.threadId) == -1 then
      pending_count = pending_count + 1
      only_pending = thread_metadata
    end
  end

  if pending_count == 1 then
    for mark_id, thread_metadata in pairs(self.threadsMetadata) do
      if thread_metadata == only_pending then
        return thread_metadata, mark_id
      end
    end
  end
end

---OctoBuffer constructor.
---@param opts {
---  bufnr: integer,
---  number: integer,
---  repo: string,
---  hostname?: string,
---  node: octo.PullRequest|octo.Issue|octo.Release|octo.Repository|octo.Discussion|table,
---  kind: string,
---  commentsMetadata: CommentMetadata[],
---  threadsMetadata: ThreadMetadata[],
---}
---@return OctoBuffer
function OctoBuffer:new(opts)
  ---@type OctoBuffer
  local this = {
    bufnr = opts.bufnr or vim.api.nvim_get_current_buf(),
    number = opts.number,
    repo = opts.repo,
    hostname = opts.hostname,
    node = opts.node,
    titleMetadata = TitleMetadata:new(),
    bodyMetadata = BodyMetadata:new(),
    commentsMetadata = opts.commentsMetadata or {},
    threadsMetadata = opts.threadsMetadata or {},
    kind = opts.kind,
  }
  if this.repo then
    this.owner, this.name = utils.split_repo(this.repo)
  end

  if opts.kind == "pull_diff" then
    this.kind = "pull_diff"
    if this.node and type(this.node.title) == "string" then
      this.titleMetadata = TitleMetadata:new {
        savedBody = this.node.title,
        body = this.node.title,
        dirty = false,
      }
    end
  elseif this.node and this.node.commits then
    this.kind = "pull"
    this.taggable_users = { this.node.author.login, "copilot" }
  elseif this.node and this.number then
    this.kind = opts.kind or "issue"
    if not utils.is_blank(this.node.author) then
      this.taggable_users = { this.node.author.login, "copilot" }
    end
  elseif this.node and not this.number then
    this.kind = opts.kind or "repo"
  else
    this.kind = "reviewthread"
  end

  setmetatable(this, self)
  local previous_buffer = octo_buffers[this.bufnr]
  if
    previous_buffer
    and type(previous_buffer.node) == "table"
    and previous_buffer.node._loadState == "shell"
    and type(previous_buffer.fail_completion_waiters) == "function"
  then
    previous_buffer:fail_completion_waiters "Octo buffer shell was replaced by a reload"
  end
  octo_buffers[this.bufnr] = this
  return this
end

M.OctoBuffer = OctoBuffer

---@param node octo.PullRequest|octo.Issue|octo.Discussion|octo.Release|octo.Repository
function OctoBuffer:clear_timeline_loading_indicator()
  self.node._timelineIncomplete = nil
  vim.api.nvim_buf_clear_namespace(self.bufnr, loading_timeline_ns, 0, -1)
end

---Get the live 1-based line where the timeline begins.
---@return integer?
function OctoBuffer:get_timeline_start_line()
  local mark = vim.api.nvim_buf_get_extmarks(self.bufnr, timeline_start_ns, 0, -1, {})[1]
  if not mark then
    return nil
  end
  return mark[2] + 1
end

---Move the timeline boundary when body reactions add rows at its exact location.
---@param line_delta integer
function OctoBuffer:shift_timeline_start(line_delta)
  local mark = vim.api.nvim_buf_get_extmarks(self.bufnr, timeline_start_ns, 0, -1, {})[1]
  if not mark then
    return
  end
  vim.api.nvim_buf_set_extmark(self.bufnr, timeline_start_ns, math.max(0, mark[2] + line_delta), 0, {
    id = mark[1],
    right_gravity = false,
  })
end

local function drain_completion_waiters(self, failure_message)
  local waiters = self.complete_waiters
  self.complete_waiters = nil
  for _, waiter in ipairs(waiters or {}) do
    if failure_message then
      if waiter.failure then
        waiter.failure(failure_message)
      end
    else
      waiter.complete()
    end
  end
end

function OctoBuffer:update_node(node)
  local shell_was_replaced = self.node._loadState == "shell" and node._loadState ~= "shell"
  self.node = node
  if shell_was_replaced then
    self.completion_failure = nil
    drain_completion_waiters(self)
  end
end

---Run a callback once this buffer has complete object data.
---@param callback fun(): nil
---@param on_failure? fun(message: string): nil
function OctoBuffer:when_complete(callback, on_failure)
  if self.node._loadState ~= "shell" then
    callback()
    return
  end
  self.complete_waiters = self.complete_waiters or {}
  table.insert(self.complete_waiters, { complete = callback, failure = on_failure or function() end })
end

---@param message string
function OctoBuffer:fail_completion_waiters(message)
  if message ~= "Octo buffer load was cancelled" then
    self.completion_failure = message
  end
  drain_completion_waiters(self, message)
end

---Apply the buffer mappings
function OctoBuffer:apply_mappings()
  ---@type string
  local kind = self.kind
  if self.kind == "pull" then
    kind = "pull_request"
  elseif self.kind == "reviewthread" then
    kind = "review_thread"
  end
  utils.apply_mappings(kind, self.bufnr)
end

---Clears the buffer
function OctoBuffer:clear()
  -- discard any queued fold operations from a previous render —
  -- line numbers are stale after the buffer content is replaced.
  folds.clear_pending(self.bufnr)

  -- clear details fold extmarks before wiping lines so that the
  -- CursorMoved / on_key arrow-updater callbacks don't operate on
  -- stale extmark positions during the reload window.
  local details_ns = vim.api.nvim_create_namespace "octo_details_folds"
  vim.api.nvim_buf_clear_namespace(self.bufnr, details_ns, 0, -1)

  -- clear buffer
  vim.api.nvim_buf_set_lines(self.bufnr, 0, -1, false, {})

  -- delete extmarks
  local extmarks = vim.api.nvim_buf_get_extmarks(self.bufnr, constants.OCTO_COMMENT_NS, 0, -1, {})
  for _, m in ipairs(extmarks) do
    vim.api.nvim_buf_del_extmark(self.bufnr, constants.OCTO_COMMENT_NS, m[1])
  end

  -- sweep shared virtual-text namespaces that are otherwise never cleared
  -- per-comment (see OCTO_COMMENT_VT_NS / OCTO_THREAD_NS usage in writers.lua)
  vim.api.nvim_buf_clear_namespace(self.bufnr, constants.OCTO_COMMENT_VT_NS, 0, -1)
  vim.api.nvim_buf_clear_namespace(self.bufnr, constants.OCTO_THREAD_NS, 0, -1)

  -- write_title and write_event never clear their own namespace before
  -- (re-)writing, so every reload (e.g. poll refresh) accumulates orphaned
  -- extmarks there too. clear() runs first in every render function, which
  -- then fully repopulates, so sweeping here is safe.
  vim.api.nvim_buf_clear_namespace(self.bufnr, constants.OCTO_TITLE_NS, 0, -1)
  vim.api.nvim_buf_clear_namespace(self.bufnr, constants.OCTO_EVENT_VT_NS, 0, -1)
  vim.api.nvim_buf_clear_namespace(self.bufnr, loading_timeline_ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(self.bufnr, timeline_start_ns, 0, -1)
end

---Writes a repo to the buffer
function OctoBuffer:render_repo()
  self:clear()
  writers.write_repo(self.bufnr, self:repository())

  -- reset modified option
  vim.bo[self.bufnr].modified = false

  self.ready = true
end

function OctoBuffer:render_release()
  self:clear()
  writers.write_release(self.bufnr, self:release())
  vim.bo[self.bufnr].modified = false
  self.ready = true
end

function OctoBuffer:render_discussion()
  self:clear()

  local obj = self:discussion()
  local state = obj.closed and "CLOSED" or "OPEN"
  writers.write_title(self.bufnr, tostring(obj.title), 1)
  writers.write_state(self.bufnr, state, self.number)
  writers.write_discussion_details(self.bufnr, obj)
  writers.write_body(self.bufnr, obj, 13)

  -- write poll if it exists
  if obj.poll ~= vim.NIL and obj.poll then
    local line = vim.api.nvim_buf_line_count(self.bufnr) + 1
    writers.write_discussion_poll(self.bufnr, obj.poll, line)
  end

  -- write body reactions
  local reaction_line ---@type integer?
  if utils.count_reactions(obj.reactionGroups) > 0 then
    local line = vim.api.nvim_buf_line_count(self.bufnr) + 1
    writers.write_block(self.bufnr, { "", "" }, line)
    reaction_line = writers.write_reactions(self.bufnr, obj.reactionGroups, line)
  end
  self.bodyMetadata.reactionGroups = obj.reactionGroups
  self.bodyMetadata.reactionLine = reaction_line

  if obj.answer and obj.answer ~= vim.NIL then
    local line = vim.api.nvim_buf_line_count(self.bufnr) + 1
    writers.write_discussion_answer(self.bufnr, obj, line)
    writers.write_block(self.bufnr, { "" })
  end

  vim.api.nvim_buf_set_extmark(
    self.bufnr,
    timeline_start_ns,
    vim.api.nvim_buf_line_count(self.bufnr),
    0,
    { right_gravity = false }
  )

  local comments = {} ---@type octo.DiscussionComment[]
  for _, comment in ipairs(obj.comments.nodes or {}) do
    if type(comment) == "table" and comment ~= vim.NIL then
      comments[#comments + 1] = comment
    end
  end
  if config.values.timeline_order == "newest_first" then
    local left, right = 1, #comments
    while left < right do
      comments[left], comments[right] = comments[right], comments[left]
      left = left + 1
      right = right - 1
    end
  end

  for _, comment in ipairs(comments) do
    writers.write_comment(self.bufnr, comment, "DiscussionComment")
    local replies = comment.replies
    if type(replies) == "table" and type(replies.nodes) == "table" then
      for _, reply in ipairs(replies.nodes) do
        if type(reply) == "table" and reply ~= vim.NIL then
          writers.write_comment(self.bufnr, reply, "DiscussionComment")
        end
      end
    end
  end

  if obj._timelineIncomplete then
    local row = math.max(0, vim.api.nvim_buf_line_count(self.bufnr) - 1)
    vim.api.nvim_buf_set_extmark(self.bufnr, loading_timeline_ns, row, 0, {
      virt_text = { { " Loading older activity…", "Comment" } },
      virt_text_pos = "eol",
    })
  end

  vim.bo[self.bufnr].filetype = "octo"

  self.ready = true
end

---Writes an issue or pull request to the buffer.
function OctoBuffer:render_issue()
  self:clear()
  local obj = self:isPullRequest() and self:pullRequest() or self:issue()

  -- write title
  writers.write_title(self.bufnr, obj.title, 1)

  -- write details in buffer
  writers.write_details(self.bufnr, obj)

  -- write issue/pr status
  local state = utils.get_displayed_state(self.kind == "issue", obj.state, obj.stateReason)
  writers.write_state(self.bufnr, state:upper(), self.number)

  -- write body
  writers.write_body(self.bufnr, obj)

  -- write body reactions
  local reaction_line ---@type integer?
  if utils.count_reactions(obj.reactionGroups) > 0 then
    local line = vim.api.nvim_buf_line_count(self.bufnr) + 1
    writers.write_block(self.bufnr, { "", "" }, line)
    reaction_line = writers.write_reactions(self.bufnr, obj.reactionGroups, line)
  end
  self.bodyMetadata.reactionGroups = obj.reactionGroups
  self.bodyMetadata.reactionLine = reaction_line

  vim.api.nvim_buf_set_extmark(
    self.bufnr,
    timeline_start_ns,
    vim.api.nvim_buf_line_count(self.bufnr),
    0,
    { right_gravity = false }
  )

  -- write timeline items
  writers.write_timeline_items(self.bufnr, obj)
  if obj._timelineIncomplete then
    local row = math.max(0, vim.api.nvim_buf_line_count(self.bufnr) - 1)
    vim.api.nvim_buf_set_extmark(self.bufnr, loading_timeline_ns, row, 0, {
      virt_text = { { " Loading older activity…", "Comment" } },
      virt_text_pos = "eol",
    })
  end

  -- reset modified option
  vim.bo[self.bufnr].modified = false

  self.ready = true
end

---Draws review threads
---@param threads octo.ReviewThread[]
function OctoBuffer:render_threads(threads)
  self:clear()
  self.commentsMetadata = {}
  self.threadsMetadata = {}
  writers.write_threads(self.bufnr, threads)
  vim.bo[self.bufnr].modified = false
  self.ready = true
end

function OctoBuffer:render_pull_diff()
  vim.bo[self.bufnr].readonly = false
  vim.bo[self.bufnr].modifiable = true
  self:clear()

  local diff = self.node and self.node.diff or ""
  local lines = vim.split(diff, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(self.bufnr, 0, -1, false, lines)

  vim.bo[self.bufnr].filetype = "diff"
  vim.bo[self.bufnr].modified = false
  vim.bo[self.bufnr].modifiable = false
  vim.bo[self.bufnr].readonly = true
  self.ready = true
end

---Configures the buffer
function OctoBuffer:configure()
  if self.kind == "pull_diff" then
    vim.api.nvim_buf_call(self.bufnr, function()
      vim.cmd [[setlocal filetype=diff]]
      vim.cmd [[setlocal buftype=nofile]]
      vim.cmd [[setlocal bufhidden=hide]]
      vim.cmd [[setlocal noswapfile]]
      vim.cmd [[setlocal readonly]]
      vim.cmd [[setlocal nomodifiable]]
    end)
    return
  end

  -- buffer-local options (work correctly with nvim_buf_call)
  vim.api.nvim_buf_call(self.bufnr, function()
    vim.cmd [[setlocal filetype=octo]]
    vim.cmd [[setlocal buftype=acwrite]]
    if config.values.enable_native_completion then
      vim.cmd [[setlocal omnifunc=v:lua.octo_omnifunc]]
    end
  end)

  -- window-local options must target a window that displays the buffer,
  -- otherwise they apply to the wrong window during polling refresh.
  local win ---@type integer|nil
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(w) == self.bufnr then
      win = w
      break
    end
  end

  local function set_win_opts()
    vim.cmd [[setlocal conceallevel=2]]
    vim.cmd [[setlocal nonumber norelativenumber nocursorline wrap]]
    vim.cmd [[setlocal foldmethod=manual]]

    if config.values.ui.use_signcolumn then
      vim.cmd [[setlocal signcolumn=yes]]
      autocmds.update_signs(self.bufnr)
    end
    if config.values.ui.use_statuscolumn then
      vim.opt_local.statuscolumn = [[%!v:lua.require'octo.ui.statuscolumn'.statuscolumn()]]
      autocmds.update_signs(self.bufnr)
    end
    if config.values.ui.use_foldtext then
      vim.opt_local.foldtext = [[v:lua.require'octo.folds'.foldtext()]]
    end
  end

  if win then
    vim.api.nvim_win_call(win, set_win_opts)
  else
    vim.api.nvim_buf_call(self.bufnr, set_win_opts)
  end

  self:apply_mappings()
end

---Accumulates all the taggable users into a single list that
---gets set as a buffer variable `taggable_users`. If this list of users
---is needed synchronously, this function will need to be refactored.
---The list of taggable users should contain:
--  - The author of the issue/PR/discussion
--  - The authors of all the existing comments
--  - The contributors of the repo
function OctoBuffer:async_fetch_taggable_users()
  if not config.values.enable_native_completion then
    return
  end
  local users = self.taggable_users or {}

  -- add participants
  for _, p in ipairs(self.node.participants.nodes) do
    table.insert(users, p.login)
  end

  -- add comment authors
  for _, c in pairs(self.commentsMetadata) do
    table.insert(users, c.author)
  end

  -- add repo contributors
  gh.api.get {
    "repos/{repo}/contributors",
    format = { repo = self.repo },
    jq = "map(.login)",
    opts = {
      hostname = self.hostname,
      cb = gh.create_callback {
        success = function(data)
          if utils.is_blank(data) then
            self.taggable_users = users
            return
          end

          ---@type string[]
          local contributors = vim.json.decode(data)
          for _, contributor in ipairs(contributors) do
            table.insert(users, contributor)
          end
          self.taggable_users = users
        end,
        failure = function() end,
      },
    },
  }
end

---Fetches the issues in the repo so they can be used for completion.
function OctoBuffer:async_fetch_issues()
  if not config.values.enable_native_completion then
    return
  end
  gh.api.get {
    "repos/{repo}/issues",
    format = { repo = self.repo },
    jq = "map({title, number})",
    opts = {
      hostname = self.hostname,
      cb = gh.create_callback {
        success = function(data)
          ---@type { number: integer, title: string }[]
          local issues_metadata = vim.json.decode(data)
          octo_repo_issues[utils.repo_identity(self.repo)] = issues_metadata
        end,
        failure = function() end,
      },
    },
  }
end

---Syncs all the comments/title/body with GitHub
function OctoBuffer:save()
  if self.kind == "pull_diff" then
    utils.info "Pull request diff buffers are read-only"
    return
  end

  if self.node and self.node._loadState == "shell" then
    if self.completion_failure then
      utils.error("Cannot save until issue details reload successfully: " .. self.completion_failure)
      return
    end
    if self.save_waiting_for_complete then
      return
    end
    self.save_waiting_for_complete = true
    self:when_complete(function()
      self.save_waiting_for_complete = false
      if vim.api.nvim_buf_is_valid(self.bufnr) and octo_buffers[self.bufnr] == self then
        self:save()
      end
    end, function(message)
      self.save_waiting_for_complete = false
      if message ~= "Octo buffer load was cancelled" then
        self.completion_failure = message
      end
      utils.error(message)
    end)
    return
  end

  local bufnr = self.bufnr

  -- collect comment metadata
  self:update_metadata()

  -- title & body
  if self.kind == "issue" or self.kind == "pull" or self.kind == "discussion" then
    self:do_save_title_and_body()
  end

  -- comments
  for _, comment_metadata in ipairs(self.commentsMetadata) do
    if comment_metadata.id == -1 then
      if comment_metadata.creating then
        comment_metadata.queuedBody = comment_metadata.body
      elseif not utils.is_blank(comment_metadata.body) then
        -- Keep one create in flight for each draft until its response binds the remote ID.
        comment_metadata.creating = true
        if comment_metadata.kind == "IssueComment" then
          self:do_add_issue_comment(comment_metadata)
        elseif comment_metadata.kind == "DiscussionComment" then
          self:do_add_discussion_comment(comment_metadata)
        elseif comment_metadata.kind == "PullRequestReviewComment" then
          if not utils.is_blank(comment_metadata.replyTo) then
            if comment_metadata.state == "SUBMITTED" then
              -- submitted replies use the REST review-comment endpoint, but the
              -- resulting object is still a review-thread comment.
              self:do_add_pull_request_comment(comment_metadata)
            else
              -- comment is a reply to a thread comment in a pending review
              self:do_add_thread_comment(comment_metadata)
            end
          else
            -- comment starts a new thread of comments
            self:do_add_new_thread(comment_metadata)
          end
        elseif comment_metadata.kind == "PullRequestComment" then
          self:do_add_pull_request_comment(comment_metadata)
        end
      end
    elseif comment_metadata.updating then
      -- A save during an in-flight update must be queued even if it restores savedBody.
      self:do_update_comment(comment_metadata, comment_metadata.body)
    elseif comment_metadata.body ~= comment_metadata.savedBody then
      -- comment is an existing comment
      self:do_update_comment(comment_metadata)
    end
  end

  -- Keep failed asynchronous saves visibly dirty; success callbacks clear this
  -- only after the rendered metadata matches the server response.
  if not self:has_local_changes() then
    vim.bo[bufnr].modified = false
    if self.reload_after_save then
      self:refresh_signs_after_save()
    end
  end
end

---Sync issue/PR/discussion title and body with GitHub
function OctoBuffer:do_save_title_and_body()
  local title_metadata = self.titleMetadata
  local desc_metadata = self.bodyMetadata
  local node = self:isIssue() and self:issue() or self:isPullRequest() and self:pullRequest() or self:discussion()
  local id = node.id
  if title_metadata.dirty or desc_metadata.dirty then
    -- trust but verify
    if string.find(title_metadata.body, "\n") then
      utils.print_err "Title can't contains new lines"
      return
    elseif title_metadata.body == "" then
      utils.print_err "Title can't be blank"
      return
    end

    -- Use f (raw-field) for body and title to avoid gh CLI interpreting @ as file path
    -- (see https://github.com/cli/cli/issues/5979 - -F interprets @, -f treats as literal)
    ---@type table<string, string>
    local input_f = { body = desc_metadata.body, title = title_metadata.body }
    ---@type table<string, string>
    local input_F = {}

    local query, jq ---@type string, string
    if self:isIssue() then
      query = mutations.update_issue
      jq = ".data.updateIssue.issue"
      input_F["id"] = id
    elseif self:isPullRequest() then
      query = mutations.update_pull_request
      jq = ".data.updatePullRequest.pullRequest"
      input_F["pullRequestId"] = id
    elseif self:isDiscussion() then
      query = mutations.update_discussion
      jq = ".data.updateDiscussion.discussion"
      input_F["discussionId"] = id
    end

    gh.api.graphql {
      query = query,
      f = { input = input_f },
      F = { input = input_F },
      jq = jq,
      opts = {
        cb = gh.create_callback {
          failure = utils.print_err,
          success = function(output)
            ---@type { title: string, body: string }
            local obj = vim.json.decode(output)

            if title_metadata.body == obj.title then
              title_metadata.savedBody = obj.title
              title_metadata.dirty = false
              self.titleMetadata = title_metadata
            end

            if desc_metadata.body == obj.body then
              desc_metadata.savedBody = obj.body
              desc_metadata.dirty = false
              self.bodyMetadata = desc_metadata
            end

            self:refresh_signs_after_save()
            utils.info "Saved!"
          end,
        },
      },
    }
  end
end

---@param comment_metadata CommentMetadata
function OctoBuffer:do_add_discussion_comment(comment_metadata)
  local f = {
    discussion_id = self:discussion().id,
    body = comment_metadata.body,
  }
  if comment_metadata.replyTo then
    f.reply_to_id = comment_metadata.replyTo
  end
  run_comment_mutation(self, comment_metadata, function(callback)
    gh.api.graphql {
      query = mutations.add_discussion_comment,
      f = f,
      jq = ".data.addDiscussionComment.comment",
      opts = { cb = callback },
    }
  end, function(output)
    local resp = vim.json.decode(output)
    validate_created_comment(resp.id, resp.body)
    comment_metadata.creating = nil
    if not has_comment_metadata(self, comment_metadata) then
      return
    end

    comment_metadata.id = resp.id
    comment_metadata.savedBody = resp.body
    if type(comment_metadata.replyTo) == "string" then
      comment_metadata.replyTo = { id = comment_metadata.replyTo }
    end
    if is_live_comment_metadata(self, comment_metadata) then
      self:update_metadata()
      self:refresh_signs_after_save()
    end
    apply_queued_create_body(self, comment_metadata)
  end)
end

---Add a new comment to the issue/PR
---@param comment_metadata CommentMetadata
function OctoBuffer:do_add_issue_comment(comment_metadata)
  -- create new issue comment
  local obj = self:isIssue() and self:issue() or self:pullRequest()
  local id = obj.id
  local add_query = graphql("add_issue_comment_mutation", id, comment_metadata.body)
  run_comment_mutation(self, comment_metadata, function(callback)
    gh.api.graphql {
      f = { query = add_query },
      opts = { cb = callback },
    }
  end, function(output)
    ---@type octo.mutations.AddIssueComment
    local resp = vim.json.decode(output)
    local node = vim.tbl_get(resp, "data", "addComment", "commentEdge", "node")
    if type(node) ~= "table" then
      error "GitHub returned no created issue comment"
    end
    validate_created_comment(node.id, node.body)
    comment_metadata.creating = nil
    if not has_comment_metadata(self, comment_metadata) then
      return
    end

    comment_metadata.id = node.id
    comment_metadata.savedBody = node.body
    if is_live_comment_metadata(self, comment_metadata) then
      self:update_metadata()
      self:refresh_signs_after_save()
    end
    apply_queued_create_body(self, comment_metadata)
  end)
end

---Replies to a review comment thread
---@param comment_metadata CommentMetadata
function OctoBuffer:do_add_thread_comment(comment_metadata)
  -- Keep late thread reconciliation on the review that dispatched this mutation.
  local originating_review = require("octo.reviews").get_current_review()
  if not originating_review then
    comment_metadata.creating = nil
    utils.error "Please start or resume a review first"
    return
  end

  local function submit_with_review_id(review_id, retried)
    comment_metadata.reviewId = review_id
    comment_metadata.reviewIdNeedsValidation = nil
    local query =
      graphql("add_pull_request_review_comment_mutation", comment_metadata.replyTo, comment_metadata.body, review_id)
    local settle_thread_mutation = begin_review_thread_mutation(originating_review)
    run_comment_mutation(
      self,
      comment_metadata,
      function(callback)
        gh.api.graphql {
          f = { query = query },
          opts = { cb = callback },
        }
      end,
      function(output)
        ---@type octo.mutations.AddPullRequestReviewComment
        local resp = vim.json.decode(output)
        local resp_comment = vim.tbl_get(resp, "data", "addPullRequestReviewComment", "comment")
        if type(resp_comment) ~= "table" then
          error "GitHub returned no created review comment"
        end
        validate_created_comment(resp_comment.id, resp_comment.body)
        comment_metadata.creating = nil
        if not has_comment_metadata(self, comment_metadata) then
          return
        end
        comment_metadata.id = resp_comment.id
        comment_metadata.savedBody = resp_comment.body
        apply_queued_create_body(self, comment_metadata, originating_review, true)

        local threads = resp_comment.pullRequest.reviewThreads.nodes
        if not is_live_comment_metadata(self, comment_metadata) then
          return
        end
        self:update_metadata()
        local comment_end = comment_metadata.endLine
        originating_review:update_threads(threads)
        self:refresh_signs_after_save()

        local thread_id ---@type string?
        for _, thread in ipairs(threads) do
          for _, created_comment in ipairs(thread.comments.nodes) do
            if created_comment.id == resp_comment.id then
              thread_id = thread.id
              break
            end
          end
        end
        local mark_id ---@type string?
        for existing_mark_id, thread_metadata in pairs(self.threadsMetadata) do
          if tostring(thread_metadata.threadId) == tostring(thread_id) then
            mark_id = existing_mark_id
          end
        end
        if mark_id and comment_end then
          -- Keep the last visually inserted reply inside the live thread after callbacks race.
          extend_thread_end(self, mark_id, comment_end)
        end
      end,
      settle_thread_mutation,
      function(message)
        if retried or not is_missing_review_id_error(message, comment_metadata.reviewId) then
          return false
        end
        originating_review.pending_id_needs_validation = true
        with_pending_review_id(originating_review, comment_metadata, function(replacement_id)
          submit_with_review_id(replacement_id, true)
        end, function(resolve_error)
          report_pending_comment_error(self, comment_metadata, resolve_error)
        end)
        return true
      end
    )
  end

  with_pending_review_id(originating_review, comment_metadata, function(review_id)
    submit_with_review_id(review_id, false)
  end, function(message)
    report_pending_comment_error(self, comment_metadata, message)
  end)
end

---@class NewReviewThreadTarget
---@field review Review
---@field layout Layout
---@field file FileEntry
---@field pull_request PullRequest?
---@field pull_request_id string?
---@field pull_request_repo string?
---@field pull_request_number integer?
---@field pull_request_hostname string?
---@field pull_request_base_oid string?
---@field pull_request_head_oid string?
---@field review_id string|-1
---@field review_level ReviewLevel
---@field path string
---@field side string
---@field subject_type octo.SubjectType?
---@field start_line integer?
---@field end_line integer?
---@field is_multiline boolean
---@field commit_oid string?
---@field position integer?
---@field pending_thread ThreadMetadata?
local function commit_diff_position(file, line, side)
  if file.status == "A" then
    return line
  end
  if type(file.diffhunks) ~= "table" then
    return nil, "Diff hunks not found"
  end

  local ranges
  if side == "RIGHT" then
    ranges = file.right_comment_ranges
  elseif side == "LEFT" then
    ranges = file.left_comment_ranges
  else
    return nil, "Comment side is not available in the selected commit diff"
  end
  if type(ranges) ~= "table" then
    return nil, side == "RIGHT" and "Right comment ranges not found" or "Left comment ranges not found"
  end

  local diffhunk = ""
  local idx = 0
  for index, range in ipairs(ranges) do
    if range[1] <= line and range[2] >= line then
      diffhunk = file.diffhunks[index]
      idx = index
      break
    end
  end
  if type(diffhunk) ~= "string" then
    return nil, "Cannot map the comment line to the selected commit diff"
  end

  local offset = 0
  for index, hunk in ipairs(file.diffhunks) do
    if index < idx then
      offset = offset + #vim.split(hunk, "\n")
    end
  end
  if not vim.startswith(diffhunk, "@@") then
    diffhunk = "@@ " .. diffhunk
  end

  local map = utils.generate_line2position_map(diffhunk)
  local positions = side == "RIGHT" and map.right_side_lines or map.left_side_lines
  local position = positions[tostring(line)]
  if type(position) ~= "number" then
    return nil, "Cannot map the comment line to the selected commit diff"
  end
  return position + offset - 1
end

---@param self OctoBuffer
---@param comment_metadata CommentMetadata
---@param review Review
---@return NewReviewThreadTarget? target
---@return string? error
local function capture_new_review_thread_target(self, comment_metadata, review)
  local layout = review.layout
  if not layout or type(layout.get_current_file) ~= "function" then
    return nil, "No review layout is open"
  end
  local file = layout:get_current_file()
  if not file then
    return nil, "No file selected"
  end

  local target = {
    review = review,
    layout = layout,
    file = file,
    pull_request = review.pull_request,
    review_id = review.id,
    review_level = review:get_level(),
    path = comment_metadata.path or file.path,
    side = comment_metadata.diffSide,
    subject_type = comment_metadata.subjectType,
    start_line = comment_metadata.snippetStartLine,
    end_line = comment_metadata.snippetEndLine,
    is_multiline = comment_metadata.snippetStartLine ~= comment_metadata.snippetEndLine,
    commit_oid = layout.right and layout.right.commit,
    pending_thread = find_thread_for_comment(self, comment_metadata),
  }
  if target.pull_request then
    target.pull_request_id = target.pull_request.id
    target.pull_request_repo = target.pull_request.repo
    target.pull_request_number = target.pull_request.number
    target.pull_request_hostname = target.pull_request.hostname
    target.pull_request_base_oid = target.pull_request.base_oid
    target.pull_request_head_oid = target.pull_request.head_oid
  end

  if target.review_level == "COMMIT" then
    local pending_thread = target.pending_thread
    local line = pending_thread and pending_thread.line
    target.path = file.path
    target.side = pending_thread and pending_thread.diffSide or comment_metadata.diffSide
    if type(line) ~= "number" then
      return nil, "Cannot find new review thread location"
    end
    if type(target.commit_oid) ~= "string" or type(target.path) ~= "string" then
      return nil, "Commit, path, and comment line are required to create a commit review thread"
    end
    local retained_root = pending_thread and utils.is_blank(pending_thread.replyTo)
    if retained_root and (pending_thread.commitOid ~= target.commit_oid or pending_thread.path ~= target.path) then
      return nil, "Retained comment location does not match the selected commit diff"
    end
    local position, position_error = commit_diff_position(file, line, target.side)
    if not position then
      return nil, position_error
    end
    target.position = position
  elseif type(target.path) ~= "string" then
    return nil, "No review comment path is available"
  end

  return target
end

---@param target NewReviewThreadTarget
---@return boolean
local function is_new_review_thread_target_valid(target)
  local review = target.review
  local layout = target.layout
  if review.layout ~= layout or layout.closed then
    return false
  end
  if type(layout.is_live) == "function" and not layout:is_live() then
    return false
  end
  if target.pull_request then
    local pull_request = review.pull_request
    if
      pull_request ~= target.pull_request
      or pull_request.id ~= target.pull_request_id
      or pull_request.repo ~= target.pull_request_repo
      or pull_request.number ~= target.pull_request_number
      or pull_request.hostname ~= target.pull_request_hostname
      or pull_request.base_oid ~= target.pull_request_base_oid
      or pull_request.head_oid ~= target.pull_request_head_oid
    then
      return false
    end
  end
  if
    (target.file.path and target.file.path ~= target.path)
    or (target.commit_oid and (not layout.right or layout.right.commit ~= target.commit_oid))
  then
    return false
  end
  if type(layout.files) == "table" and #layout.files > 0 then
    local file_is_live = false
    for _, file in ipairs(layout.files) do
      if file == target.file then
        file_is_live = true
        break
      end
    end
    if not file_is_live then
      return false
    end
  end
  return true
end

---Adds a new review comment thread to the captured review target.
---@param comment_metadata CommentMetadata
---@param target? NewReviewThreadTarget
---@param retried_review_id? boolean
---@return nil
function OctoBuffer:do_add_new_thread(comment_metadata, target, retried_review_id)
  --TODO: How to create a new thread on a line where there is already one

  if not target then
    -- Capture the review and diff coordinates before pending-review validation can yield.
    local review = require("octo.reviews").get_current_review()
    if not review then
      report_pending_comment_error(self, comment_metadata, "No current review is available for this comment")
      return
    end
    local target_error
    target, target_error = capture_new_review_thread_target(self, comment_metadata, review)
    if not target then
      report_pending_comment_error(self, comment_metadata, target_error or "Cannot capture review comment target")
      return
    end
  end
  local review = target.review
  if
    not retried_review_id
    and (comment_metadata.reviewIdNeedsValidation or review.pending_id_needs_validation or review.id == -1)
  then
    with_pending_review_id(review, comment_metadata, function(review_id)
      target.review_id = review_id
      comment_metadata.reviewId = review_id
      comment_metadata.reviewIdNeedsValidation = nil
      self:do_add_new_thread(comment_metadata, target, true)
    end, function(message)
      report_pending_comment_error(self, comment_metadata, message)
    end)
    return
  end
  if not is_new_review_thread_target_valid(target) then
    report_pending_comment_error(self, comment_metadata, "The captured review comment target is no longer valid")
    return
  end
  if target.review_id == -1 then
    report_pending_comment_error(self, comment_metadata, "Please start or resume a review first")
    return
  end
  target.review_id = target.review_id or review.id
  if type(target.review_id) ~= "string" or target.review_id == "" then
    report_pending_comment_error(self, comment_metadata, "Please start or resume a review first")
    return
  end
  comment_metadata.reviewId = target.review_id
  local review_level = target.review_level
  local isMultiline = target.is_multiline

  -- create new thread
  if review_level == "PR" then
    ---@type octo.mutations.AddPullRequestReviewThreadInput
    local input
    if target.subject_type == "FILE" then
      input = {
        pullRequestReviewId = target.review_id,
        body = comment_metadata.body,
        path = target.path,
        subjectType = "FILE",
      }
    else
      input = {
        pullRequestReviewId = target.review_id,
        body = comment_metadata.body,
        path = target.path,
        side = target.side,
        line = target.start_line,
        subjectType = "LINE",
      }

      if isMultiline then
        input["startLine"] = target.start_line
        input["line"] = target.end_line
      end
    end

    local settle_thread_mutation = begin_review_thread_mutation(review)
    run_comment_mutation(
      self,
      comment_metadata,
      function(callback)
        gh.api.graphql {
          query = mutations.add_pull_request_review_thread,
          F = { input = input },
          opts = { cb = callback },
        }
      end,
      function(output)
        ---@type octo.mutations.AddPullRequestReviewThread
        local resp = vim.tbl_get(vim.json.decode(output), "data", "addPullRequestReviewThread")
        if utils.is_blank(resp) then
          error "GitHub returned no review thread"
        end
        local new_comment = vim.tbl_get(resp, "thread", "comments", "nodes", 1)
        if type(new_comment) ~= "table" then
          error "GitHub returned no review comment"
        end
        validate_created_comment(new_comment.id, new_comment.body)
        comment_metadata.creating = nil

        -- Bind this response to the section containing the dispatched draft.
        local new_thread = find_thread_for_comment(self, comment_metadata)
        if new_thread then
          new_thread.threadId = resp.thread.id
          new_thread.replyTo = new_comment.id
        end
        if has_comment_metadata(self, comment_metadata) then
          comment_metadata.id = new_comment.id
          comment_metadata.savedBody = new_comment.body
          if is_live_comment_metadata(self, comment_metadata) then
            self:update_metadata()
            local review_threads = resp.thread.pullRequest.reviewThreads.nodes
            if review then
              review:update_threads(review_threads)
            end
            self:refresh_signs_after_save()
          end
          apply_queued_create_body(self, comment_metadata, review, true)
        end
      end,
      settle_thread_mutation,
      function(message)
        if retried_review_id or not is_missing_review_id_error(message, target.review_id) then
          return false
        end
        review.pending_id_needs_validation = true
        with_pending_review_id(review, comment_metadata, function(replacement_id)
          target.review_id = replacement_id
          comment_metadata.reviewId = replacement_id
          if not is_new_review_thread_target_valid(target) then
            report_pending_comment_error(
              self,
              comment_metadata,
              "The captured review comment target is no longer valid"
            )
            return
          end
          self:do_add_new_thread(comment_metadata, target, true)
        end, function(resolve_error)
          report_pending_comment_error(self, comment_metadata, resolve_error)
        end)
        return true
      end
    )
  elseif review_level == "COMMIT" then
    if isMultiline then
      comment_metadata.creating = nil
      utils.error "Can't create a multiline comment at the commit level"
      return
    else
      local pending_thread = target.pending_thread
      local commit_oid = target.commit_oid
      local path = target.path
      local position = target.position
      if type(commit_oid) ~= "string" or type(position) ~= "number" then
        report_pending_comment_error(self, comment_metadata, "Cannot capture the commit review comment location")
        return
      end

      local query = graphql(
        "add_pull_request_review_commit_thread_mutation",
        commit_oid,
        comment_metadata.body,
        target.review_id,
        path,
        position
      )
      local settle_thread_mutation = begin_review_thread_mutation(review)
      run_comment_mutation(
        self,
        comment_metadata,
        function(callback)
          gh.api.graphql {
            f = { query = query },
            opts = { cb = callback },
          }
        end,
        function(output)
          ---@type octo.mutations.AddPullRequestReviewCommitThread
          local resp = vim.json.decode(output).data.addPullRequestReviewComment
          local resp_comment = type(resp) == "table" and resp.comment or nil
          if type(resp_comment) ~= "table" then
            error "GitHub returned no review comment"
          end
          validate_created_comment(resp_comment.id, resp_comment.body)
          comment_metadata.creating = nil
          if has_comment_metadata(self, comment_metadata) then
            local threads = resp_comment.pullRequest.reviewThreads.nodes
            local created_thread
            for _, thread in ipairs(threads) do
              for _, created_comment in ipairs(thread.comments.nodes) do
                if created_comment.id == resp_comment.id then
                  created_thread = thread
                  break
                end
              end
              if created_thread then
                break
              end
            end
            if created_thread and pending_thread then
              pending_thread.threadId = created_thread.id
              pending_thread.replyTo = resp_comment.id
            end

            comment_metadata.id = resp_comment.id
            comment_metadata.savedBody = resp_comment.body
            if is_live_comment_metadata(self, comment_metadata) then
              self:update_metadata()
              if review then
                review:update_threads(threads)
              end
              self:refresh_signs_after_save()
            end
            apply_queued_create_body(self, comment_metadata, review, true)
          end
        end,
        settle_thread_mutation,
        function(message)
          if retried_review_id or not is_missing_review_id_error(message, target.review_id) then
            return false
          end
          review.pending_id_needs_validation = true
          with_pending_review_id(review, comment_metadata, function(replacement_id)
            target.review_id = replacement_id
            comment_metadata.reviewId = replacement_id
            if not is_new_review_thread_target_valid(target) then
              report_pending_comment_error(
                self,
                comment_metadata,
                "The captured review comment target is no longer valid"
              )
              return
            end
            self:do_add_new_thread(comment_metadata, target, true)
          end, function(resolve_error)
            report_pending_comment_error(self, comment_metadata, resolve_error)
          end)
          return true
        end
      )
    end
  end
end

---Replies a review thread w/o creating a new review
function OctoBuffer:do_add_pull_request_comment(comment_metadata)
  local current_review = require("octo.reviews").get_current_review()
  if not utils.is_blank(current_review) then
    comment_metadata.creating = nil
    utils.error "Please submit or discard the current review before adding a comment"
    return
  end
  run_comment_mutation(self, comment_metadata, function(callback)
    gh.run {
      args = {
        "api",
        "--method",
        "POST",
        string.format("/repos/%s/pulls/%d/comments/%s/replies", self.repo, self.number, comment_metadata.replyToRest),
        "-f",
        string.format([[body=%s]], utils.escape_char(comment_metadata.body)),
        "--jq",
        ".",
      },
      headers = { headers.json },
      cb = callback,
    }
  end, function(output)
    local resp = vim.json.decode(output)
    if type(resp) ~= "table" then
      error "GitHub returned no review comment"
    end
    validate_created_comment(resp.node_id, resp.body)
    comment_metadata.creating = nil
    if not has_comment_metadata(self, comment_metadata) then
      return
    end
    comment_metadata.id = resp.node_id
    comment_metadata.databaseId = resp.id
    comment_metadata.savedBody = resp.body
    comment_metadata.kind = "PullRequestReviewComment"
    comment_metadata.state = "SUBMITTED"
    apply_queued_create_body(self, comment_metadata, current_review, true)
    comment_metadata.replyTo = {
      id = comment_metadata.replyTo,
      url = string.format(
        "https://github.com/%s/pull/%d#discussion_r%s",
        self.repo,
        self.number,
        comment_metadata.replyToRest
      ),
    }
    if not is_live_comment_metadata(self, comment_metadata) then
      return
    end
    self:update_metadata()
    local mark_id = find_thread_mark_for_reply(self, comment_metadata)
    if mark_id and comment_metadata.endLine then
      extend_thread_end(self, mark_id, comment_metadata.endLine)
    end
    self:refresh_signs_after_save()
  end)
end

---Update a comment's metadata
---@param comment_metadata CommentMetadata
---@param body? string Body requested by a save while a prior update is in flight.
---@param originating_review? Review
---@param review_was_captured? boolean
function OctoBuffer:do_update_comment(comment_metadata, body, originating_review, review_was_captured)
  if comment_metadata.updating then
    comment_metadata.queuedBody = body or comment_metadata.body
    return
  end

  if comment_metadata.kind == "PullRequestReviewComment" and not review_was_captured then
    originating_review = require("octo.reviews").get_current_review()
  end

  local submitted_body = body or comment_metadata.body
  local update_query ---@type string?
  if comment_metadata.kind == "IssueComment" then
    update_query = graphql("update_issue_comment_mutation", comment_metadata.id, submitted_body)
  elseif comment_metadata.kind == "PullRequestReviewComment" then
    update_query = graphql("update_pull_request_review_comment_mutation", comment_metadata.id, submitted_body)
  elseif comment_metadata.kind == "PullRequestReview" then
    update_query = graphql("update_pull_request_review_mutation", comment_metadata.id, submitted_body)
  elseif comment_metadata.kind == "DiscussionComment" then
    update_query = graphql("update_discussion_comment_mutation", comment_metadata.id, submitted_body)
  end
  if not update_query then
    return
  end

  local settle_thread_mutation = comment_metadata.kind == "PullRequestReviewComment"
      and begin_review_thread_mutation(originating_review)
    or nil
  comment_metadata.updating = true
  run_comment_mutation(self, comment_metadata, function(callback)
    gh.api.graphql {
      f = { query = update_query },
      opts = { cb = callback },
    }
  end, function(output)
    ---@type octo.mutations.UpdateIssueComment|octo.mutations.UpdateDiscussionComment|octo.mutations.UpdatePullRequestReviewComment|octo.mutations.UpdatePullRequestReview
    local resp = vim.json.decode(output)

    local resp_comment ---@type { body: string }?
    local threads ---@type table[]?
    if comment_metadata.kind == "IssueComment" then
      resp_comment = resp.data.updateIssueComment.issueComment
    elseif comment_metadata.kind == "DiscussionComment" then
      resp_comment = resp.data.updateDiscussionComment.comment
    elseif comment_metadata.kind == "PullRequestReviewComment" then
      resp_comment = resp.data.updatePullRequestReviewComment.pullRequestReviewComment
      threads = resp_comment.pullRequest.reviewThreads.nodes
    elseif comment_metadata.kind == "PullRequestReview" then
      resp_comment = resp.data.updatePullRequestReview.pullRequestReview
    end
    if not resp_comment or type(resp_comment.body) ~= "string" then
      error "GitHub returned no updated comment body"
    end

    comment_metadata.updating = nil
    if utils.trim(submitted_body) == utils.trim(resp_comment.body) then
      comment_metadata.savedBody = resp_comment.body
    end
    local queued_body = comment_metadata.queuedBody
    comment_metadata.queuedBody = nil

    if is_live_comment_metadata(self, comment_metadata) then
      self:update_metadata()
      if threads and originating_review then
        originating_review:update_threads(threads)
      end
    end

    if queued_body and queued_body ~= submitted_body then
      self:do_update_comment(comment_metadata, queued_body, originating_review, true)
    end
    if is_live_comment_metadata(self, comment_metadata) then
      self:refresh_signs_after_save()
    end
  end, settle_thread_mutation)
end

---Update the buffer metadata
function OctoBuffer:update_metadata()
  if not self.ready then
    return
  end
  local metadata_objs = {} ---@type (TitleMetadata|BodyMetadata|CommentMetadata)[]
  if self.kind == "issue" or self.kind == "pull" or self.kind == "discussion" then
    table.insert(metadata_objs, self.titleMetadata)
    table.insert(metadata_objs, self.bodyMetadata)
  end
  for _, m in ipairs(self.commentsMetadata) do
    table.insert(metadata_objs, m)
  end

  for _, metadata in ipairs(metadata_objs) do
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
    local start_line, end_line, text = utils.get_extmark_region(self.bufnr, mark)
    metadata.body = text
    metadata.startLine = start_line
    metadata.endLine = end_line
    metadata.dirty = utils.trim(metadata.body) ~= utils.trim(metadata.savedBody) and true or false
  end
end

---Check whether the Octo buffer has unsaved local edits.
---@return boolean
function OctoBuffer:has_local_changes()
  if self.kind == "pull_diff" then
    return vim.bo[self.bufnr].modified
  end

  self:update_metadata()

  if self.titleMetadata and self.titleMetadata.dirty then
    return true
  end
  if self.bodyMetadata and self.bodyMetadata.dirty then
    return true
  end
  if self.commentsMetadata then
    for _, comment in ipairs(self.commentsMetadata) do
      if comment.dirty or comment.creating or comment.updating then
        return true
      end
    end
  end

  return false
end

---Refresh signs after an async save callback completes.
function OctoBuffer:refresh_signs_after_save()
  self:render_signs()
  local has_local_changes = self:has_local_changes()
  vim.bo[self.bufnr].modified = has_local_changes

  if config.values.ui.use_statuscolumn then
    require("octo.ui.statuscolumn").redraw(self.bufnr)
  end

  if self.reload_after_save and not has_local_changes then
    self.reload_after_save = false
    vim.schedule(function()
      if vim.api.nvim_buf_is_valid(self.bufnr) and octo_buffers[self.bufnr] == self then
        require("octo").load_buffer { bufnr = self.bufnr, retain_complete_render = true }
      end
    end)
  end
end

---Renders the signs in the signcolumn or statuscolumn
function OctoBuffer:render_signs()
  if self.kind == "pull_diff" then
    return
  end

  local use_signcolumn = config.values.ui.use_signcolumn
  local use_statuscolumn = config.values.ui.use_statuscolumn
  if not self.ready or (not use_statuscolumn and not use_signcolumn) then
    return
  end

  local issue_dirty = false

  -- update comment metadata (lines, etc.)
  self:update_metadata()

  -- clear all signs
  signs.unplace(self.bufnr)

  -- clear virtual texts
  vim.api.nvim_buf_clear_namespace(self.bufnr, constants.OCTO_EMPTY_MSG_VT_NS, 0, -1)

  local metadata ---@type (TitleMetadata|BodyMetadata|CommentMetadata)
  if self.kind == "issue" or self.kind == "pull" or self.kind == "discussion" then
    -- title
    metadata = self.titleMetadata
    if metadata then
      if metadata.dirty then
        issue_dirty = true
      end
      signs.place_signs(self.bufnr, metadata.startLine, metadata.endLine, metadata.dirty)
    end

    -- description
    metadata = self.bodyMetadata
    if metadata then
      if metadata.dirty then
        issue_dirty = true
      end
      signs.place_signs(self.bufnr, metadata.startLine, metadata.endLine, metadata.dirty)

      -- description virtual text
      if utils.is_blank(metadata.body) then
        local desc_vt = { { constants.NO_BODY_MSG, "OctoEmpty" } }
        writers.write_virtual_text(self.bufnr, constants.OCTO_EMPTY_MSG_VT_NS, metadata.startLine, desc_vt)
      end
    end
  end

  -- comments
  local comments_metadata = self.commentsMetadata
  for _, comment_metadata in ipairs(comments_metadata) do
    metadata = comment_metadata
    if metadata then
      if metadata.dirty or metadata.creating or metadata.updating or metadata.queuedBody then
        issue_dirty = true
      end
      signs.place_signs(self.bufnr, metadata.startLine, metadata.endLine, metadata.dirty)

      -- comment virtual text
      if utils.is_blank(metadata.body) then
        local comment_vt = { { constants.NO_BODY_MSG, "OctoEmpty" } }
        writers.write_virtual_text(self.bufnr, constants.OCTO_EMPTY_MSG_VT_NS, metadata.startLine, comment_vt)
      end
    end
  end

  -- reset modified option
  if not issue_dirty then
    vim.bo[self.bufnr].modified = false
  end
end

--- Checks if the buffer represents a review comment thread
function OctoBuffer:isReviewThread()
  return self.kind == "reviewthread"
end

function OctoBuffer:isDiscussion()
  return self.kind == "discussion"
end

function OctoBuffer:discussion()
  assert(self:isDiscussion(), "Not a discussion buffer")
  return self.node --[[@as octo.Discussion]]
end

--- Checks if the buffer represents a Pull Request
function OctoBuffer:isPullRequest()
  return self.kind == "pull"
end

function OctoBuffer:isPullRequestDiff()
  return self.kind == "pull_diff"
end

function OctoBuffer:pullRequest()
  assert(self:isPullRequest(), "Not a pull request buffer")
  return self.node --[[@as octo.PullRequest]]
end

--- Checks if the buffer represents an Issue
function OctoBuffer:isIssue()
  return self.kind == "issue"
end

function OctoBuffer:issue()
  assert(self:isIssue(), "Not an issue buffer")
  return self.node --[[@as octo.Issue]]
end

---Checks if the buffer represents a GitHub repo
function OctoBuffer:isRepo()
  return self.kind == "repo"
end

function OctoBuffer:repository()
  assert(self:isRepo(), "Not a repo buffer")
  return self.node --[[@as octo.Repository]]
end

function OctoBuffer:isRelease()
  return self.kind == "release"
end

function OctoBuffer:release()
  assert(self:isRelease(), "Not a release buffer")
  return self.node --[[@as octo.Release]]
end

---Gets the PR object for the current octo buffer with correct merge base
---@param callback function Callback function(pr) called when merge-base metadata is ready
---@param on_early? fun(pr: PullRequest): nil Called with shell metadata before merge-base resolution
---@param on_error? fun(message: string): nil
function OctoBuffer:get_pr(callback, on_early, on_error)
  if not self:isPullRequest() then
    utils.error "Not in a PR buffer"
    return
  end

  if not callback then
    utils.error "get_pr requires a callback function"
    return
  end

  if self.node._loadState == "shell" then
    self:when_complete(function()
      self:get_pr(callback, on_early, on_error)
    end, function(message)
      if on_error then
        on_error(message)
      else
        utils.error(message)
      end
    end)
    return
  end

  local PullRequest = require "octo.model.pull-request"
  local bufnr = vim.api.nvim_get_current_buf()

  local opts = {
    bufnr = bufnr,
    repo = self.repo,
    head_repo = self:pullRequest().headRepository.nameWithOwner,
    head_ref_name = self:pullRequest().headRefName,
    hostname = self.hostname,
    number = self.number,
    id = self:pullRequest().id,
  }

  PullRequest.create_with_merge_base(opts, self:pullRequest(), callback, on_early, on_error)
end

--- Get a issue/PR comment at cursor (if any)
function OctoBuffer:get_comment_at_cursor()
  local cursor = vim.api.nvim_win_get_cursor(0)
  return self:get_comment_at_line(cursor[1])
end

--- Get a issue/PR comment at a given line (if any)
function OctoBuffer:get_comment_at_line(line)
  for _, comment in ipairs(self.commentsMetadata) do
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    local extmark_start_line = mark[1] + 1
    local extmark_end_line = mark[3]["end_row"] + 1
    local body_start_line, body_end_line = utils.get_extmark_region(self.bufnr, mark)
    if body_start_line and body_end_line then
      body_start_line = body_start_line + 1
      body_end_line = body_end_line + 1

      if body_start_line <= line and body_end_line >= line then
        comment.bufferStartLine = extmark_start_line
        comment.bufferEndLine = extmark_end_line
        return comment
      end
    end
  end
end

---Navigate to a specific comment by its databaseId
---@param opts { id: string, databaseId: integer }
---@return boolean whether the target comment was found and focused
function OctoBuffer:navigate_to_comment(opts)
  for _, comment in ipairs(self.commentsMetadata) do
    if comment.databaseId == opts.databaseId or comment.id == opts.id then
      local mark =
        vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
      if not mark[1] then
        return false
      end
      local start_line = mark[1] + 1
      vim.api.nvim_win_set_cursor(0, { start_line + 1, 0 })
      vim.cmd "normal! zz"
      return true
    end
  end
  return false
end

---Gets the issue/PR body at cursor (if any)
function OctoBuffer:get_body_at_cursor()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local metadata = self.bodyMetadata
  local mark =
    vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
  local start_line = mark[1] + 1
  local end_line = mark[3]["end_row"] + 1
  if start_line + 1 <= cursor[1] and end_line - 2 >= cursor[1] then
    return metadata, start_line, end_line
  end
end

---Gets the review thread at cursor (if any)
function OctoBuffer:get_thread_at_cursor()
  local cursor = vim.api.nvim_win_get_cursor(0)
  return self:get_thread_at_line(cursor[1])
end

---Gets the review thread at a given line (if any)
---@param line integer
function OctoBuffer:get_thread_at_line(line)
  local thread_marks = vim.api.nvim_buf_get_extmarks(self.bufnr, constants.OCTO_THREAD_NS, 0, -1, { details = true })
  for _, mark in ipairs(thread_marks) do
    local thread = self.threadsMetadata[tostring(mark[1])]
    if thread then
      local header_row = mark[2]
      local startLine = header_row - 1
      local endLine = mark[4].end_row
      if startLine <= line and endLine >= line then
        thread.bufferStartLine = header_row
        thread.bufferEndLine = endLine
        return thread
      end
    end
  end
end

---Gets the reactions groups at cursor (if any)
function OctoBuffer:get_reactions_at_cursor()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local function get_live_reaction_line(metadata)
    if not metadata or not metadata.extmark or not metadata.reactionLine then
      return
    end
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(self.bufnr, constants.OCTO_COMMENT_NS, metadata.extmark, { details = true })
    if not mark[1] then
      return
    end
    local _, end_line = utils.get_extmark_region(self.bufnr, mark)
    return end_line and end_line + 3 or nil
  end

  if get_live_reaction_line(self.bodyMetadata) == cursor[1] then
    return self.node.id
  end

  for _, comment in ipairs(self.commentsMetadata) do
    if get_live_reaction_line(comment) == cursor[1] then
      return comment.id
    end
  end
end

---Find reaction metadata by its stable GraphQL subject id.
---@param subject_id string
---@return BodyMetadata|CommentMetadata|nil
function OctoBuffer:get_reaction_metadata(subject_id)
  if self.node.id == subject_id then
    return self.bodyMetadata
  end
  for _, comment in ipairs(self.commentsMetadata) do
    if comment.id == subject_id then
      return comment
    end
  end
end

---Update reaction metadata for the original mutation target, not the current cursor.
---@param subject_id string
---@param reaction_groups octo.ReactionGroupsFragment.reactionGroups[]
---@param reaction_line integer
function OctoBuffer:update_reactions_for_target(subject_id, reaction_groups, reaction_line)
  local metadata = self:get_reaction_metadata(subject_id)
  if not metadata then
    return
  end
  metadata.reactionGroups = reaction_groups
  if utils.count_reactions(reaction_groups) > 0 then
    metadata.reactionLine = reaction_line
  else
    metadata.reactionLine = nil
  end
end

---Get the updatedAt timestamp from the underlying node
---@return string|nil
function OctoBuffer:get_updated_at()
  if self.node and self.node.updatedAt then
    return self.node.updatedAt
  end
end

function OctoBuffer:get_diff_fingerprint()
  if self.node and self.node.diffFingerprint then
    return self.node.diffFingerprint
  end
  local base_ref_oid = self.node and self.node.baseRefOid or ""
  local head_ref_oid = self.node and self.node.headRefOid or ""
  if base_ref_oid ~= "" or head_ref_oid ~= "" then
    return base_ref_oid .. "..." .. head_ref_oid
  end
  return ""
end

return M
