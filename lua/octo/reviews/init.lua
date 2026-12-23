local Layout = require("octo.reviews.layout").Layout
local Rev = require("octo.reviews.rev").Rev
local config = require "octo.config"
local gh = require "octo.gh"
local queries = require "octo.gh.queries"
local graphql = require "octo.gh.graphql"
local thread_panel = require "octo.reviews.thread-panel"
local window = require "octo.ui.window"
local writers = require "octo.ui.writers"
local constants = require "octo.constants"
local utils = require "octo.utils"
local ReviewThread = require("octo.reviews.thread").ReviewThread

---@alias ReviewLevel "COMMIT" | "PR"

---@class Review
---@field repo string
---@field number integer
---@field id string|-1
---@field threads table<string, octo.ReviewThread>
---@field files FileEntry[]
---@field thread_mutations_in_flight integer
---@field thread_refresh_needed boolean
---@field thread_refresh_invalidated boolean
---@field thread_refresh_in_flight boolean
---@field thread_refresh_error string?
---@field pending_id_needs_validation? boolean
---@field pending_review_resolution? { callbacks: { callback: fun(review_id: string): nil, on_error: fun(message: string): nil }[] }
---@field pending_thread_deletions? table<string, boolean>
---@field layout Layout
---@field pull_request PullRequest
local Review = {}
Review.__index = Review

local default_id = -1

---@param pull_request PullRequest
---@param node { baseRefOid: string, headRefOid: string }
---@return boolean
local function matches_pull_request_snapshot(pull_request, node)
  return pull_request.base_oid == node.baseRefOid and pull_request.head_oid == node.headRefOid
end

---Review constructor.
---@param pull_request PullRequest
---@return Review
function Review:new(pull_request)
  local this = {
    pull_request = pull_request,
    id = default_id,
    threads = {},
    files = {},
    thread_mutations_in_flight = 0,
    thread_refresh_needed = false,
    thread_refresh_invalidated = false,
    thread_refresh_in_flight = false,
    thread_refresh_error = nil,
  }
  setmetatable(this, self)
  return this
end

---Creates a new review
---@param callback fun(obj: octo.mutations.StartReview): nil
---@param on_error? fun(message: string): nil
function Review:create(callback, on_error, originating_layout, commit_oid)
  local function report_error(message)
    if on_error then
      on_error(message)
    else
      utils.error(message)
    end
  end

  commit_oid = commit_oid or self.pull_request.head_oid
  if type(commit_oid) ~= "string" or commit_oid == "" then
    report_error "Cannot start review without a captured head commit"
    return
  end

  local settle_thread_mutation = self:begin_thread_mutation()
  self:populate_threads(function(response)
    if originating_layout and not self:is_loading_layout(originating_layout) then
      settle_thread_mutation(false)
      return
    end
    local pull_request = vim.tbl_get(response, "data", "repository", "pullRequest")
    if type(pull_request) ~= "table" or not matches_pull_request_snapshot(self.pull_request, pull_request) then
      settle_thread_mutation(false)
      report_error "Pull request revision changed while loading review; reopen the review"
      return
    end

    if originating_layout and not self:is_loading_layout(originating_layout) then
      settle_thread_mutation(false)
      return
    end
    local query = graphql("start_review_mutation", self.pull_request.id, commit_oid)
    gh.api.graphql {
      f = { query = query },
      opts = {
        hostname = self.pull_request.hostname,
        cb = gh.create_callback {
          failure = function(message)
            settle_thread_mutation()
            report_error(message)
          end,
          success = function(output)
            local success, err = pcall(function()
              if originating_layout and not self:is_loading_layout(originating_layout) then
                return
              end
              callback(vim.json.decode(output))
            end)
            settle_thread_mutation()
            if not success then
              error(err)
            end
          end,
        },
      },
    }
  end, function(message)
    settle_thread_mutation(false)
    report_error(message)
  end)
end

---Get review threads without starting a review.
---@param callback fun(obj: octo.queries.ReviewThreads): nil
---@param on_error? fun(message: string): nil
function Review:populate_threads(callback, on_error)
  local all_threads = {} ---@type octo.ReviewThread[]
  local complete_response ---@type octo.queries.ReviewThreads?
  local first_base_oid, first_head_oid ---@type string?, string?
  local function fail(message)
    if on_error then
      on_error(message)
    else
      utils.error(message)
    end
  end

  ---@param before_cursor string?
  local function request_page(before_cursor)
    ---@type table<string, string|integer>
    local fields = { owner = self.pull_request.owner, name = self.pull_request.name, number = self.pull_request.number }
    if before_cursor then
      fields.beforeCursor = before_cursor
    end
    gh.api.graphql {
      query = queries.review_threads,
      F = fields,
      opts = {
        hostname = self.pull_request.hostname,
        cb = gh.create_callback {
          failure = fail,
          success = function(output)
            local response = vim.json.decode(output)
            local pull_request = vim.tbl_get(response, "data", "repository", "pullRequest")
            if type(pull_request) ~= "table" then
              fail "GitHub returned no review threads"
              return
            end
            local base_oid = pull_request.baseRefOid
            local head_oid = pull_request.headRefOid
            if
              type(base_oid) ~= "string"
              or type(head_oid) ~= "string"
              or base_oid ~= self.pull_request.base_oid
              or head_oid ~= self.pull_request.head_oid
              or (first_base_oid ~= nil and base_oid ~= first_base_oid)
              or (first_head_oid ~= nil and head_oid ~= first_head_oid)
            then
              fail "Pull request revision changed while loading review threads; reopen the review"
              return
            end
            first_base_oid = first_base_oid or base_oid
            first_head_oid = first_head_oid or head_oid

            local connection = pull_request.reviewThreads
            if type(connection) ~= "table" or type(connection.nodes) ~= "table" then
              fail "GitHub returned no review threads"
              return
            end
            if not complete_response then
              complete_response = response
            end
            vim.list_extend(all_threads, connection.nodes)

            local page_info = connection.pageInfo
            if type(page_info) == "table" and page_info.hasPreviousPage == true then
              if type(page_info.startCursor) ~= "string" or page_info.startCursor == "" then
                fail "GitHub returned no cursor for the previous review-thread page"
                return
              end
              request_page(page_info.startCursor)
              return
            end

            if type(complete_response) ~= "table" then
              fail "GitHub returned no review threads"
              return
            end
            local complete_pull_request = vim.tbl_get(complete_response, "data", "repository", "pullRequest")
            if type(complete_pull_request) ~= "table" or type(complete_pull_request.reviewThreads) ~= "table" then
              fail "GitHub returned no review threads"
              return
            end
            complete_pull_request.reviewThreads.nodes = all_threads
            complete_pull_request.reviewThreads.pageInfo = {
              hasPreviousPage = false,
              hasNextPage = false,
            }
            callback(complete_response)
          end,
        },
      },
    }
  end

  request_page(nil)
end

function Review:browse()
  local layout = self:initiate()
  if not layout then
    return
  end
  self:populate_threads(function(resp)
    if not self:is_loading_layout(layout) then
      return
    end
    local pull_request = resp.data.repository.pullRequest
    if not matches_pull_request_snapshot(self.pull_request, pull_request) then
      self:fail_loading(layout, "Pull request revision changed while loading review; reopen the review")
      return
    end
    self:update_threads(pull_request.reviewThreads.nodes)
  end, function(message)
    self:fail_loading(layout, "Failed to load review threads: " .. message)
  end)
end

-- Starts a new review
function Review:start()
  local layout = self.layout and self:is_loading_layout(self.layout) and self.layout or self:initiate()
  if not layout then
    return
  end
  local commit_oid = self.pull_request.head_oid
  self:create(function(resp)
    self.id = resp.data.addPullRequestReview.pullRequestReview.id
    require("octo.reviews").close_browse_reviews_for_pull_request(self.pull_request)
    local threads = resp.data.addPullRequestReview.pullRequestReview.pullRequest.reviewThreads.nodes
    self:update_threads(threads, true)
  end, function(message)
    self:fail_loading(layout, "Failed to start review: " .. message)
  end, layout, commit_oid)
end

---Retrieves existing review
---@param callback fun(obj: octo.queries.PendingReviewThreads): nil
---@param on_error? fun(message: string): nil
function Review:retrieve(callback, on_error)
  gh.api.graphql {
    query = queries.pending_review_threads,
    F = { owner = self.pull_request.owner, name = self.pull_request.name, number = self.pull_request.number },
    opts = {
      hostname = self.pull_request.hostname,
      cb = gh.create_callback {
        failure = function(message)
          if on_error then
            on_error(message)
          else
            utils.error(message)
          end
        end,
        success = function(output)
          local resp = vim.json.decode(output)
          callback(resp)
        end,
      },
    },
  }
end

---@param review_nodes table[]
---@return string | nil
local function get_viewer_pending_review_id(review_nodes)
  for _, review in ipairs(review_nodes) do
    if review.viewerDidAuthor then
      return review.id
    end
  end
end

---Get the current state of this review ID.
---@param callback fun(state: "PENDING"|"SUBMITTED"|"MISSING"): nil
---@param on_error? fun(message: string): nil
function Review:retrieve_review_state(callback, on_error)
  local review_id = self.id
  if review_id == default_id then
    callback "MISSING"
    return
  end
  gh.api.graphql {
    query = queries.pending_review_status,
    F = { reviewId = review_id },
    opts = {
      hostname = self.pull_request.hostname,
      scope = { repo = self.pull_request.repo },
      cb = gh.create_callback {
        failure = function(message)
          if message:lower():find("could not resolve to a node", 1, true) then
            callback "MISSING"
          elseif on_error then
            on_error(message)
          else
            utils.error(message)
          end
        end,
        success = function(output)
          local response = vim.json.decode(output)
          local review = vim.tbl_get(response, "data", "node")
          if type(review) ~= "table" or review.id ~= review_id then
            callback "MISSING"
          elseif review.state == "PENDING" then
            callback "PENDING"
          else
            callback "SUBMITTED"
          end
        end,
      },
    },
  }
end

---Check whether this review ID still identifies a pending review.
---@param callback fun(is_pending: boolean): nil
---@param on_error? fun(message: string): nil
function Review:retrieve_review_pending(callback, on_error)
  self:retrieve_review_state(function(state)
    callback(state == "PENDING")
  end, on_error)
end

---@param callback fun(review_id: string | nil, threads: octo.ReviewThread[]): nil
---@param on_error? fun(message: string): nil
function Review:retrieve_pending_state(callback, on_error)
  self:retrieve(function(resp)
    local pull_request = resp.data.repository.pullRequest
    if not matches_pull_request_snapshot(self.pull_request, pull_request) then
      local message = "Pull request revision changed while loading review; reopen the review"
      if on_error then
        on_error(message)
      else
        utils.error(message)
      end
      return
    end
    callback(get_viewer_pending_review_id(pull_request.reviews.nodes), pull_request.reviewThreads.nodes)
  end, on_error)
end

---Resolve a stale review ID without creating a review after its layout closes.
---@param callback fun(review_id: string): nil
---@param on_error fun(message: string): nil
function Review:resolve_pending_review(callback, on_error)
  if self.pending_review_resolution then
    table.insert(self.pending_review_resolution.callbacks, { callback = callback, on_error = on_error })
    return
  end

  local resolution = { callbacks = { { callback = callback, on_error = on_error } } }
  self.pending_review_resolution = resolution
  local function finish(review_id, message)
    if self.pending_review_resolution ~= resolution then
      return
    end
    self.pending_review_resolution = nil
    for _, waiter in ipairs(resolution.callbacks) do
      if review_id then
        waiter.callback(review_id)
      else
        waiter.on_error(message or "Could not resolve the pending review")
      end
    end
  end

  local layout = self.layout
  local function use_current_pending_review(allow_create)
    self:retrieve_pending_state(function(review_id, threads)
      if review_id then
        self.id = review_id
        self.pending_id_needs_validation = false
        self:update_threads(threads)
        finish(review_id)
        return
      end
      if not allow_create then
        finish(nil, "The stored review was submitted and no current pending review exists")
        return
      end
      if not layout or not self:is_loading_layout(layout) then
        finish(nil, "No pending review found; the originating review layout is no longer open")
        return
      end
      self.id = default_id
      self:create(function(response)
        local new_review_id = vim.tbl_get(response, "data", "addPullRequestReview", "pullRequestReview", "id")
        if type(new_review_id) ~= "string" then
          finish(nil, "GitHub returned no new pending review ID")
          return
        end
        self.id = new_review_id
        self.pending_id_needs_validation = false
        finish(new_review_id)
      end, function(message)
        finish(nil, message)
      end, layout, layout.right.commit)
    end, function(message)
      finish(nil, message)
    end)
  end

  self:retrieve_review_state(function(state)
    if state == "PENDING" then
      self.pending_id_needs_validation = false
      finish(self.id --[[@as string]])
    elseif state == "SUBMITTED" then
      use_current_pending_review(false)
    else
      use_current_pending_review(true)
    end
  end, function(message)
    finish(nil, message)
  end)
end

---@param review Review
---@param review_id string
---@param threads octo.ReviewThread[]
local function initiate_pending_review(review, review_id, threads)
  review.id = review_id
  require("octo.reviews").close_browse_reviews_for_pull_request(review.pull_request)
  review:update_threads(threads)
end

-- Resumes an existing review
function Review:resume()
  local layout = self:initiate()
  if not layout then
    return
  end
  self:retrieve_pending_state(function(review_id, threads)
    if not self:is_loading_layout(layout) then
      return
    end
    if not review_id then
      self:fail_loading(layout, "No pending reviews found for viewer")
      return
    end

    initiate_pending_review(self, review_id, threads)
  end, function(message)
    self:fail_loading(layout, "Failed to retrieve pending review: " .. message)
  end)
end

-- Resumes an existing review if there is any, else start one
function Review:start_or_resume()
  local layout = self:initiate()
  if not layout then
    return
  end
  self:retrieve_pending_state(function(review_id, threads)
    if not self:is_loading_layout(layout) then
      return
    end
    if not review_id then
      utils.info "No pending review, starting one"
      self:start()
      return
    end

    utils.info "Resuming review"
    initiate_pending_review(self, review_id, threads)
  end, function(message)
    self:fail_loading(layout, "Failed to retrieve pending review: " .. message)
  end)
end

---Register freshly fetched files as this review's files.
---Selects the first unread file when the user has not changed the selection.
---@param files FileEntry[]
---@param loading? boolean
function Review:set_files_and_select_first(files, loading)
  loading = loading or false
  local layout = self.layout
  if not layout or not self:is_loading_layout(layout) then
    return
  end

  local current_file = layout:get_current_file()
  local selected_file_idx ---@type integer?
  if current_file and not layout.user_selected_file then
    for idx, file in ipairs(files) do
      if file == current_file then
        selected_file_idx = idx
        break
      end
    end
  end

  if not selected_file_idx and not layout.user_selected_file then
    for idx, file in ipairs(files) do
      if file.viewed_state ~= "VIEWED" then
        selected_file_idx = idx
        break
      end
    end
    if not selected_file_idx and #files > 0 then
      selected_file_idx = 1
      layout.selection_pending = loading
    else
      layout.selection_pending = false
    end
  end

  if layout.selection_pending and not layout.user_selected_file then
    for idx, file in ipairs(files) do
      if file.viewed_state ~= "VIEWED" then
        selected_file_idx = idx
        layout.selection_pending = false
        break
      end
    end
  end

  layout.files = files
  layout.file_panel.loading = loading
  if selected_file_idx then
    layout.selected_file_idx = selected_file_idx
  end
  layout:update_files(true)
end

---@param layout Layout
---@return boolean
function Review:is_loading_layout(layout)
  return self.layout == layout and layout:is_live() and not layout.failed
end

---@param layout Layout
---@param message string
function Review:fail_loading(layout, message)
  if not self:is_loading_layout(layout) then
    return
  end
  layout.failed = true
  self:close_layout(layout)
  utils.error(message)
end

---@param layout Layout
function Review:close_layout(layout)
  if self.layout == layout then
    require("octo.reviews").close_review(self)
  end
end

---Fetch the file list while other review requests are in flight.
---@param layout Layout
function Review:load_changed_files(layout)
  self.pull_request:get_changed_files(function(files)
    if self:is_loading_layout(layout) then
      self:set_files_and_select_first(files, false)
    end
  end, function(files)
    if self:is_loading_layout(layout) then
      self:set_files_and_select_first(files, true)
    end
  end, function(message)
    self:fail_loading(layout, "Failed to load changed files: " .. message)
  end)
end

---Resume file requests after the exact merge base becomes available.
function Review:merge_base_ready()
  local layout = self.layout
  if not layout or not self:is_loading_layout(layout) then
    return
  end
  layout.left = self.pull_request.left
  layout.file_panel:render()
  layout.file_panel:redraw()
  local selected_file = layout:get_current_file()
  if selected_file then
    selected_file:fetch(false, nil, nil, self)
  end
  for _, file in ipairs(layout.files) do
    if
      file ~= selected_file
      and not file.left_fetched
      and not file.left_fetching
      and (file.right_fetched or file.right_fetching)
    then
      file:fetch(false, nil, nil, self)
    end
  end
  layout:prefetch_nearby_files()
end

---Updates layout to focus on a single commit
---@param right string
---@param left string
function Review:focus_commit(right, left)
  local pr = self.pull_request
  local generation = (self.layout_generation or 0) + 1
  self.layout_generation = generation
  if self.layout then
    self.layout:close()
  end
  local layout = Layout:new {
    right = Rev:new(right),
    left = Rev:new(left),
    files = {},
  }
  self.layout = layout
  layout:open(self)
  local function cb(files)
    if self.layout_generation ~= generation or not self:is_loading_layout(layout) then
      return
    end
    self:set_files_and_select_first(files)
  end
  if right == self.pull_request.right.commit and left == self.pull_request.left.commit then
    pr:get_changed_files(cb)
  else
    pr:get_commit_changed_files(layout.right, cb)
  end
end

---Initiates (starts/resumes) a review
---@param opts? { left?: Rev, right?: Rev }
function Review:initiate(opts)
  opts = opts or {}
  local pr = self.pull_request
  local conf = config.values
  if conf.use_local_fs and not utils.in_pr_branch(pr) then
    local choice = vim.fn.confirm("Currently not in PR branch, would you like to checkout?", "&Yes\n&No", 2)
    if choice == 1 then
      utils.checkout_pr_sync { repo = pr.repo, pr_number = pr.number }
    end
  end

  local left, right = opts.left or pr.left, opts.right or pr.right
  if not left.commit or not right.commit then
    utils.error "Cannot start review without commits"
    return
  end

  if self.id ~= default_id then
    require("octo.reviews").close_browse_reviews_for_pull_request(pr)
  end

  if self.layout and self:is_loading_layout(self.layout) then
    return self.layout
  end

  -- Open the loading layout before waiting for independent review requests.
  self.layout_generation = (self.layout_generation or 0) + 1
  self.layout = Layout:new {
    left = opts.left or (pr.left_ready == false and Rev:new "" or pr.left),
    right = opts.right or pr.right,
    files = {},
  }
  self.layout.file_panel.loading = true
  self.layout:open(self)
  self:load_changed_files(self.layout)
  return self.layout
end

---Counts pending comments with non-empty bodies in review threads
---@see octo.PullRequestReviewState for explanation of why we check pullRequestReview.state
---@param threads octo.ReviewThread[]
---@return integer count The number of pending comments with content
local function count_pending_comments(threads)
  local count = 0
  for _, thread in ipairs(threads) do
    for _, comment in ipairs(thread.comments.nodes) do
      if comment.pullRequestReview.state == "PENDING" and not utils.is_blank(utils.trim(comment.body)) then
        count = count + 1
      end
    end
  end
  return count
end

---Discard the current review
---@param opts? { skip_confirm?: boolean } Options for discarding the review
function Review:discard(opts)
  opts = opts or {}
  local skip_confirm = opts.skip_confirm or false

  gh.api.graphql {
    query = queries.pending_review_threads,
    F = { owner = self.pull_request.owner, name = self.pull_request.name, number = self.pull_request.number },
    opts = {
      hostname = self.pull_request.hostname,
      cb = function(output, stderr)
        if stderr and not utils.is_blank(stderr) then
          utils.error(stderr)
        elseif output then
          ---@type octo.queries.PendingReviewThreads
          local resp = vim.json.decode(output)
          if #resp.data.repository.pullRequest.reviews.nodes == 0 then
            utils.error "No pending reviews found"
            return
          end
          self.id = resp.data.repository.pullRequest.reviews.nodes[1].id

          local pending_count = count_pending_comments(resp.data.repository.pullRequest.reviewThreads.nodes)
          local choice = 1
          if pending_count > 0 and not skip_confirm then
            local message = string.format(
              "%d pending comment%s will be deleted, are you sure?",
              pending_count,
              pending_count == 1 and "" or "s"
            )
            choice = vim.fn.confirm(message, "&Yes\n&No\n&Cancel", 2)
          end

          if choice == 1 then
            local delete_query = graphql("delete_pull_request_review_mutation", self.id --[[@as string]])
            gh.api.graphql {
              f = { query = delete_query },
              opts = {
                hostname = self.pull_request.hostname,
                cb = gh.create_callback {
                  success = function()
                    self.id = default_id
                    self.threads = {}
                    self.files = {}
                    utils.info "Pending review discarded"
                    require("octo.reviews").close_review(self)
                  end,
                },
              },
            }
          end
        end
      end,
    },
  }
end

---@return fun(refresh?: boolean): nil
function Review:begin_thread_mutation()
  self.thread_mutations_in_flight = (self.thread_mutations_in_flight or 0) + 1
  -- A refresh that overlaps a mutation stays stale even if that mutation settles first.
  if self.thread_refresh_in_flight then
    self.thread_refresh_invalidated = true
  end
  local settled = false

  return function(refresh)
    if settled then
      return
    end
    settled = true
    self.thread_mutations_in_flight = math.max((self.thread_mutations_in_flight or 1) - 1, 0)
    if refresh ~= false then
      self.thread_refresh_needed = true
    end
    if self.thread_mutations_in_flight == 0 and self.thread_refresh_needed then
      self.thread_refresh_needed = false
      self:refresh_threads_after_mutations()
    end
  end
end

---@param thread_id string | integer
function Review:mark_thread_deleted(thread_id)
  self.pending_thread_deletions = self.pending_thread_deletions or {}
  self.pending_thread_deletions[tostring(thread_id)] = true
end

function Review:refresh_threads_after_mutations()
  if (self.thread_mutations_in_flight or 0) > 0 or self.thread_refresh_in_flight then
    return
  end

  self.thread_refresh_in_flight = true
  self.thread_refresh_invalidated = false
  local function retry_if_invalidated()
    local invalidated = self.thread_refresh_invalidated
    self.thread_refresh_in_flight = false
    self.thread_refresh_invalidated = false
    if invalidated and (self.thread_mutations_in_flight or 0) == 0 then
      self:refresh_threads_after_mutations()
    end
    return invalidated
  end

  self:populate_threads(function(response)
    local invalidated = retry_if_invalidated()
    if (self.thread_mutations_in_flight or 0) > 0 or invalidated then
      return
    end
    local connection = vim.tbl_get(response, "data", "repository", "pullRequest", "reviewThreads")
    local threads = type(connection) == "table" and connection.nodes or nil
    if type(threads) ~= "table" then
      self.thread_refresh_error = "GitHub returned no review threads after comment mutation"
      utils.error(self.thread_refresh_error)
      return
    end
    self.thread_refresh_error = nil
    self:update_threads(threads, false, true)
  end, function(message)
    local invalidated = retry_if_invalidated()
    if not invalidated then
      self.thread_refresh_error = message
      utils.error("Failed to refresh review threads: " .. message)
    end
  end)
end

---@param threads octo.ReviewThread[]
---@param seed_during_start? boolean
---@param authoritative? boolean
function Review:update_threads(threads, seed_during_start, authoritative)
  local mutation_count = self.thread_mutations_in_flight or 0
  if mutation_count > 0 and not (seed_during_start and mutation_count == 1) then
    return
  end

  local server_threads = {}
  local updated_threads = {}
  for _, thread in ipairs(threads) do
    if thread.subjectType == "FILE" then
      -- File-level threads have no meaningful line numbers.
      thread.line = 0
      thread.startLine = 0
      thread.originalLine = 0
      thread.originalStartLine = 0
      thread.startDiffSide = thread.diffSide
    else
      if thread.line == vim.NIL then
        thread.line = thread.originalLine
      end
      if thread.startLine == vim.NIL then
        thread.startLine = thread.line
        thread.startDiffSide = thread.diffSide
        thread.originalStartLine = thread.originalLine
      end
    end
    local thread_id = tostring(thread.id)
    server_threads[thread_id] = thread
    if not thread.isOutdated then
      updated_threads[thread_id] = thread
    end
  end
  local deleted_thread_ids = {}
  if authoritative then
    for thread_id in pairs(self.pending_thread_deletions or {}) do
      if not server_threads[thread_id] then
        deleted_thread_ids[thread_id] = true
      end
    end
    self.pending_thread_deletions = {}
  end
  self.threads = updated_threads
  self:reconcile_open_thread_headers(server_threads, deleted_thread_ids)
  local layout = self.layout
  if layout and self:is_loading_layout(layout) then
    layout.file_panel:render()
    layout.file_panel:redraw()
    local file = layout:get_current_file()
    if file and file:is_ready_to_render() then
      file:place_signs(self)
    end
  end
end

---@param buffer OctoBuffer
---@param start_row integer
---@param end_row integer
---@return boolean
local function has_live_draft_in_thread_section(buffer, start_row, end_row)
  for _, comment in ipairs(buffer.commentsMetadata or {}) do
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(buffer.bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    if not mark[1] or not mark[3] or type(mark[3].end_row) ~= "number" then
      return true
    end
    if mark[1] >= start_row and mark[1] < end_row then
      local _, _, live_body = utils.get_extmark_region(buffer.bufnr, mark)
      if
        tonumber(comment.id) == -1
        or comment.dirty
        or comment.creating
        or comment.updating
        or comment.queuedBody
        or type(comment.savedBody) ~= "string"
        or live_body ~= comment.savedBody
      then
        return true
      end
    end
  end
  return false
end

---@param buffer OctoBuffer
---@param mark_id integer
---@param start_row integer
---@param end_row integer
---@param metadata ThreadMetadata
local function remove_missing_thread_section(buffer, mark_id, start_row, end_row, metadata)
  if tonumber(metadata.threadId) == -1 or has_live_draft_in_thread_section(buffer, start_row, end_row) then
    return
  end

  local removed_comments = {}
  for _, comment in ipairs(buffer.commentsMetadata or {}) do
    local mark =
      vim.api.nvim_buf_get_extmark_by_id(buffer.bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    if mark[1] and mark[1] >= start_row and mark[1] < end_row then
      removed_comments[comment.extmark] = true
      vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_COMMENT_NS, comment.extmark)
      if comment.vtExtmark then
        vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_COMMENT_VT_NS, comment.vtExtmark)
      end
    end
  end
  local comments = {}
  for _, comment in ipairs(buffer.commentsMetadata or {}) do
    if not removed_comments[comment.extmark] then
      comments[#comments + 1] = comment
    end
  end
  buffer.commentsMetadata = comments
  vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_THREAD_NS, mark_id)
  buffer.threadsMetadata[tostring(mark_id)] = nil
  vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_THREAD_HEADER_VT_NS, start_row, end_row)
  vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_COMMENT_VT_NS, start_row, end_row)
  vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_REACTIONS_VT_NS, start_row, end_row)
  vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_DIFFHUNK_VT_NS, start_row, end_row)
  vim.api.nvim_buf_set_lines(buffer.bufnr, start_row, end_row, false, {})
end

---@param server_threads table<string, octo.ReviewThread>
---@param deleted_thread_ids table<string, boolean>
function Review:reconcile_open_thread_headers(server_threads, deleted_thread_ids)
  local pull_request = self.pull_request
  if type(pull_request.repo) ~= "string" or type(pull_request.number) ~= "number" then
    return
  end
  local hostname = (pull_request.hostname or "github.com"):lower()
  local repo = pull_request.repo:lower()
  for bufnr, buffer in pairs(_G.octo_buffers or {}) do
    local matches_snapshot = type(buffer.repo) == "string"
      and buffer.repo:lower() == repo
      and buffer.number == pull_request.number
      and (buffer.hostname or "github.com"):lower() == hostname
    if
      matches_snapshot
      and (buffer.kind == "reviewthread" or buffer.kind == "pull")
      and vim.api.nvim_buf_is_valid(bufnr)
    then
      local was_modified = vim.bo[bufnr].modified
      local pruned_section = false
      local thread_marks = vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_THREAD_NS, 0, -1, { details = true })
      -- Prune from bottom to top so each splice leaves the remaining rows stable.
      table.sort(thread_marks, function(left, right)
        return left[2] > right[2]
      end)
      for _, mark in ipairs(thread_marks) do
        local metadata = (buffer.threadsMetadata or {})[tostring(mark[1])]
        local thread_id = metadata and tostring(metadata.threadId)
        local thread = thread_id and server_threads[thread_id]
        if thread then
          local first_comment = thread.comments.nodes[1]
          local commit = first_comment and first_comment.originalCommit
          writers.write_review_thread_header(bufnr, {
            path = thread.path,
            start_line = thread.originalStartLine ~= vim.NIL and thread.originalStartLine or thread.originalLine,
            end_line = thread.originalLine,
            commit = commit and commit.abbreviatedOid or "",
            isOutdated = thread.isOutdated,
            isResolved = thread.isResolved,
            resolvedBy = thread.resolvedBy,
            subjectType = thread.subjectType,
          }, mark[2])
        elseif
          metadata
          and thread_id
          and deleted_thread_ids[thread_id]
          and mark[4]
          and type(mark[4].end_row) == "number"
        then
          remove_missing_thread_section(buffer, mark[1], mark[2], mark[4].end_row, metadata)
          pruned_section = true
        end
      end
      if pruned_section then
        vim.bo[bufnr].modified = was_modified
      end
    end
  end
end

function Review:collect_submit_info()
  if self.id == default_id then
    utils.error "No review in progress"
    return
  end
  if self.submit_review_win then
    utils.error "Review submit window already open"
    return
  end

  local conf = config.values
  local winid, bufnr = window.create_centered_float {
    header = string.format(
      "Press %s to approve, %s to comment or %s to request changes",
      conf.mappings.submit_win.approve_review.lhs,
      conf.mappings.submit_win.comment_review.lhs,
      conf.mappings.submit_win.request_changes.lhs
    ),
  }
  self.submit_review_win = {
    winid = winid,
    bufnr = bufnr,
  }
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(winid),
    once = true,
    callback = function()
      self.submit_review_win = nil
    end,
  })
  vim.api.nvim_set_current_win(winid)
  vim.bo[bufnr].filetype = "markdown"
  vim.bo[bufnr].syntax = "octo"
  utils.apply_mappings("submit_win", bufnr)
  vim.cmd [[normal G]]
end

---@param event "APPROVE" | "COMMENT" | "REQUEST_CHANGES"
function Review:submit(event)
  local review_id = self.id
  if review_id == -1 then
    utils.error "No review in progress"
    return
  end
  review_id = review_id --[[@as string]]
  local body = ""
  local winid ---@type integer?
  if self.submit_review_win then
    local bufnr = self.submit_review_win.bufnr
    winid = self.submit_review_win.winid
    self.submit_review_win = nil
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    body = utils.escape_char(utils.trim(table.concat(lines, "\n")))
  end
  local query = graphql("submit_pull_request_review_mutation", review_id, event, body, { escape = false })
  gh.api.graphql {
    f = { query = query },
    opts = {
      cb = gh.create_callback {
        success = function()
          utils.info "Review was submitted successfully!"
          pcall(vim.api.nvim_win_close, winid, 0)
          self.layout:close()
        end,
      },
    },
  }
end

function Review:show_pending_comments()
  local pending_threads = {}
  for _, thread in
    ipairs(vim.tbl_values(self.threads) --[[@as octo.ReviewThread[] ]])
  do
    for _, comment in ipairs(thread.comments.nodes) do
      if comment.pullRequestReview.state == "PENDING" and not utils.is_blank(utils.trim(comment.body)) then
        table.insert(pending_threads, thread)
      end
    end
  end
  if #pending_threads == 0 then
    utils.error "No pending comments found"
    return
  else
    require("octo.picker").pending_threads(pending_threads)
  end
end

---@param isSuggestion boolean
function Review:add_comment(isSuggestion)
  -- check if we are on the diff layout and return early if not
  local bufnr = vim.api.nvim_get_current_buf()
  local split, path = utils.get_split_and_path(bufnr)
  if not split or not path then
    return
  end

  local file = self.layout:get_current_file()
  if not file then
    return
  end

  -- get visual selected line range, used if coming from a keymap where current
  -- mode can be evaluated.
  local line1, line2 = utils.get_lines_from_context "visual"
  -- if we came from the command line the command options will provide line
  -- range
  if OctoLastCmdOpts ~= nil then
    line1 = OctoLastCmdOpts.line1
    line2 = OctoLastCmdOpts.line2
  end

  ---@type [integer, integer][], integer
  local comment_ranges, current_bufnr
  if split == "RIGHT" then
    comment_ranges = file.right_comment_ranges
    current_bufnr = file.right_bufid
  elseif split == "LEFT" then
    comment_ranges = file.left_comment_ranges
    current_bufnr = file.left_bufid
  else
    return
  end
  if not current_bufnr or not comment_ranges then
    utils.error "Failed to create comment"
    return
  end

  local diff_hunk ---@type string
  for i, range in ipairs(comment_ranges) do
    if range[1] <= line1 and range[2] >= line2 then
      diff_hunk = file.diffhunks[i]
      break
    end
  end
  if not diff_hunk then
    utils.error "Cannot place comments outside diff hunks"
    return
  end
  if not vim.startswith(diff_hunk, "@@") then
    diff_hunk = "@@ " .. diff_hunk
  end

  self.layout:ensure_layout()

  local alt_win = file:get_alternative_win(split)
  if vim.api.nvim_win_is_valid(alt_win) then
    local pr = file.pull_request

    -- create a thread stub representing the new comment

    ---@type string, string
    local commit, commit_abbrev
    if split == "LEFT" then
      commit = self.layout.left.commit
      commit_abbrev = self.layout.left:abbrev()
    elseif split == "RIGHT" then
      commit = self.layout.right.commit
      commit_abbrev = self.layout.right:abbrev()
    end
    local threads = {
      ReviewThread:stub {
        line1 = line1,
        line2 = line2,
        file_path = file.path,
        split = split,
        diff_hunk = diff_hunk,
        commit = commit,
        commit_abbrev = commit_abbrev,
        review_id = self.id,
      },
    }

    -- Make sure review thread panel is visible if not already
    -- The thread panel could be hidden if user has `reviews.auto_show_threads` set to false in their config
    -- or, less likely, if the add comment command is invoked before the autocmd has concluded,
    thread_panel.show_review_threads(false)
    local thread_buffer = thread_panel.create_thread_buffer(threads, pr.repo, pr.number, split, file.path)
    if thread_buffer then
      table.insert(file.associated_bufs, thread_buffer.bufnr)
      vim.api.nvim_win_set_buf(alt_win, thread_buffer.bufnr)
      vim.api.nvim_set_current_win(alt_win)
      if isSuggestion then
        local lines = vim.api.nvim_buf_get_lines(current_bufnr, line1 - 1, line2 --[[@as integer]], false)
        local suggestion = { "```suggestion" }
        vim.list_extend(suggestion, lines)
        table.insert(suggestion, "```")
        vim.api.nvim_buf_set_lines(thread_buffer.bufnr, -3, -2, false, suggestion)
        vim.bo[thread_buffer.bufnr].modified = false
      end
      thread_buffer:configure()
      vim.cmd [[diffoff!]]
      vim.cmd [[normal! vvGk]]
      vim.cmd [[startinsert]]

      vim.keymap.set("n", "q", function()
        thread_panel.hide_thread_buffer(split, file)
        local file_win = file:get_win(split)
        if vim.api.nvim_win_is_valid(file_win) then
          vim.api.nvim_set_current_win(file_win)
        end
      end, { buffer = thread_buffer.bufnr })
    end
  else
    utils.error("Cannot find diff window " .. alt_win)
  end
end

---Add a file-level review comment (not tied to a specific line).
function Review:add_file_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  local split, path = utils.get_split_and_path(bufnr)
  if not split or not path then
    return
  end

  local file = self.layout:get_current_file()
  if not file then
    return
  end

  local review_level = self:get_level()
  if review_level == "COMMIT" then
    utils.error "File-level comments are not supported at the commit level"
    return
  end

  self.layout:ensure_layout()

  local alt_win = file:get_alternative_win(split)
  if vim.api.nvim_win_is_valid(alt_win) then
    local pr = file.pull_request

    local commit = self.layout.right.commit
    local commit_abbrev = self.layout.right:abbrev()

    local threads = {
      ReviewThread:stub {
        line1 = nil,
        line2 = nil,
        file_path = file.path,
        split = split,
        diff_hunk = "",
        commit = commit,
        commit_abbrev = commit_abbrev,
        review_id = self.id,
        subjectType = "FILE",
      },
    }

    thread_panel.show_review_threads(false)
    local thread_buffer = thread_panel.create_thread_buffer(threads, pr.repo, pr.number, split, file.path)
    if thread_buffer then
      table.insert(file.associated_bufs, thread_buffer.bufnr)
      vim.api.nvim_win_set_buf(alt_win, thread_buffer.bufnr)
      vim.api.nvim_set_current_win(alt_win)
      thread_buffer:configure()
      vim.cmd [[diffoff!]]
      vim.cmd [[normal! vvGk]]
      vim.cmd [[startinsert]]

      vim.keymap.set("n", "q", function()
        thread_panel.hide_thread_buffer(split, file)
        local file_win = file:get_win(split)
        if vim.api.nvim_win_is_valid(file_win) then
          vim.api.nvim_set_current_win(file_win)
        end
      end, { buffer = thread_buffer.bufnr })
    end
  else
    utils.error("Cannot find diff window " .. alt_win)
  end
end

---Get the review level, aka whether the review is at commit or PR level
---@return ReviewLevel
function Review:get_level()
  if
    self.layout.left.commit == self.pull_request.left.commit
    and self.layout.right.commit == self.pull_request.right.commit
  then
    return "PR"
  end
  return "COMMIT"
end

local M = {}

---@type table<string, Review>
M.reviews = {}

M.Review = Review

---@class octo.ReviewTarget
---@field id? string
---@field repo string
---@field number integer

---@param pull_request PullRequest
---@return octo.ReviewTarget
local function get_review_target(pull_request)
  return {
    id = pull_request.id,
    repo = pull_request.repo,
    number = pull_request.number,
  }
end

---@param review Review
---@param target octo.ReviewTarget
---@return boolean
local function review_matches_target(review, target)
  local review_pr = review.pull_request
  local matches_id = target.id and review_pr.id == target.id
  local matches_number = utils.repos_equal(review_pr.repo, target.repo)
    and tonumber(review_pr.number) == tonumber(target.number)
  return matches_id or matches_number
end

---@param target octo.ReviewTarget
---@return Review[]
local function get_reviews_for_target(target)
  local matches = {}

  for _, review in pairs(M.reviews) do
    if review_matches_target(review, target) then
      table.insert(matches, review)
    end
  end

  return matches
end

---@param target octo.ReviewTarget
---@return Review | nil, boolean
local function get_review_for_target(target)
  local matches = get_reviews_for_target(target)
  if #matches <= 1 then
    return matches[1], false
  end

  utils.error(string.format("Found multiple active reviews for PR #%s", target.number))
  return nil, true
end

---@param pull_request PullRequest
---@return Review | nil, boolean
local function get_or_create_review_for_pull_request(pull_request)
  local review, duplicate_reviews = get_review_for_target(get_review_target(pull_request))
  if duplicate_reviews then
    return nil, true
  end

  return review or Review:new(pull_request), false
end

---@param review Review
---@return boolean
local function focus_review(review)
  if not review or not review.layout then
    return false
  end

  review.layout:ensure_layout()
  if review.layout.tabpage and vim.api.nvim_tabpage_is_valid(review.layout.tabpage) then
    vim.api.nvim_set_current_tabpage(review.layout.tabpage)
    return true
  end

  return false
end

---@param buffer OctoBuffer
---@return Review | nil, boolean
local function get_review_for_pull_request_buffer(buffer)
  if not buffer:isPullRequest() then
    return nil, false
  end

  return get_review_for_target {
    id = buffer:pullRequest().id,
    repo = buffer.repo,
    number = buffer.number,
  }
end

---@param winid integer
---@param bufnr integer
---@return Review | nil
local function get_review_for_submit_window(winid, bufnr)
  for _, review in pairs(M.reviews) do
    local submit_review_win = review.submit_review_win
    if submit_review_win and (submit_review_win.winid == winid or submit_review_win.bufnr == bufnr) then
      return review
    end
  end
end

---@param review Review
local function close_submit_review_win(review)
  local submit_review_win = review.submit_review_win
  if not submit_review_win then
    return
  end

  review.submit_review_win = nil

  if submit_review_win.winid and vim.api.nvim_win_is_valid(submit_review_win.winid) then
    pcall(vim.api.nvim_win_close, submit_review_win.winid, true)
  end
end

local function cleanup_invalid_reviews()
  for key, review in pairs(M.reviews) do
    local layout = review.layout
    local tabpage = layout and layout.tabpage
    if not tabpage or not vim.api.nvim_tabpage_is_valid(tabpage) then
      close_submit_review_win(review)
      M.reviews[key] = nil
    end
  end
end

---@param review Review | nil
---@return boolean
local function is_browse_review(review)
  return review ~= nil and review.id == default_id
end

---@param review Review
---@return boolean
local function focus_existing_review(review)
  if not review then
    return false
  end

  if review.id ~= default_id then
    if not focus_review(review) then
      utils.error "A pending review is already active for this PR"
    end
    return true
  end

  return false
end

---@param review Review
---@return Review | nil
local function prepare_review_for_pending_action(review)
  if focus_existing_review(review) then
    return
  end

  if is_browse_review(review) and review.layout then
    return Review:new(review.pull_request)
  end

  return review
end

---@param isSuggestion boolean
function M.add_review_comment(isSuggestion)
  local review = M.get_current_review()

  if not review then
    error "Could not find review"
  end

  -- we maybe in browse mode, where no review has been started.
  if review.id == -1 then
    utils.error "Please start or resume a review first"
    return
  end

  review:add_comment(isSuggestion)
end

function M.add_file_comment()
  local review = M.get_current_review()

  if not review then
    error "Could not find review"
  end

  if review.id == -1 then
    utils.error "Please start or resume a review first"
    return
  end

  review:add_file_comment()
end

---@param thread ReviewThread
function M.jump_to_pending_review_thread(thread)
  local current_review = M.get_current_review()
  if not current_review then
    return
  end
  for _, file in ipairs(current_review.layout.files) do
    if thread.path == file.path then
      current_review.layout:ensure_layout()
      current_review.layout:set_current_file(file)
      local win = file:get_win(thread.diffSide)
      if vim.api.nvim_win_is_valid(win) then
        local review_level = current_review:get_level()
        -- jumping to the original position in case we are reviewing any commit
        -- jumping to the PR position if we are reviewing the last commit
        -- This may result in a jump to the wrong line when the review is neither in the last commit or the original one
        local line = review_level == "COMMIT" and thread.originalStartLine or thread.startLine
        vim.api.nvim_set_current_win(win)
        vim.api.nvim_win_set_cursor(win, { line, 0 })
      else
        utils.error "Cannot find diff window"
      end
      break
    end
  end
end

--- Get the review associated with a specific tabpage.
--- @param tabpage? integer
--- @return Review | nil
function M.get_tab_review(tabpage)
  tabpage = tabpage or vim.api.nvim_get_current_tabpage()
  return M.reviews[tostring(tabpage)]
end

--- Get the current review from the review tab, submit float, or PR buffer.
--- @return Review | nil
function M.get_current_review()
  local submit_review = get_review_for_submit_window(vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf())
  if submit_review then
    return submit_review
  end

  local buffer = utils.get_current_buffer()
  if buffer and buffer:isReviewThread() and buffer.repo and buffer.number then
    local review, duplicate_reviews = get_review_for_target { repo = buffer.repo, number = buffer.number }
    if duplicate_reviews then
      return
    end
    return review
  end

  if buffer and buffer:isPullRequest() then
    local review, duplicate_reviews = get_review_for_pull_request_buffer(buffer)
    if duplicate_reviews then
      return
    end

    -- PR buffers resolve review state by exact PR identity and must not fall
    -- back to whichever review happens to own the current tabpage.
    return review
  end

  local current_review = M.get_tab_review()
  if current_review then
    return current_review
  end
end

--- Get the diff Layout of the review if any
--- @return Layout | nil
function M.get_current_layout()
  local current_review = M.get_tab_review()
  if current_review then
    return current_review.layout
  end
end

function M.on_tab_enter()
  local current_review = M.get_tab_review()
  if current_review and current_review.layout then
    current_review.layout:on_enter()
  end
end

function M.on_tab_leave()
  local current_review = M.get_tab_review()
  if current_review and current_review.layout then
    current_review.layout:on_leave()
  end
end

function M.on_win_leave()
  local current_review = M.get_tab_review()
  if current_review and current_review.layout then
    current_review.layout:on_win_leave()
  end
end

function M.cleanup_closed_tab(tabpage)
  cleanup_invalid_reviews()
end

---@param pull_request PullRequest
function M.close_browse_reviews_for_pull_request(pull_request)
  for _, review in ipairs(get_reviews_for_target(get_review_target(pull_request))) do
    if review.id == default_id then
      M.close_review(review)
    end
  end
end

---@param review Review
function M.close_review(review)
  if not review then
    return
  end

  close_submit_review_win(review)

  local layout = review.layout
  if not layout then
    return
  end

  local tabpage = layout.tabpage
  if tabpage and vim.api.nvim_tabpage_is_valid(tabpage) then
    layout:close()
  else
    M.cleanup_closed_tab(tabpage)
  end
end

function M.close_current_review()
  local current_review = M.get_current_review()
  if not current_review then
    utils.error "Please start or resume a review first"
    return
  end

  M.close_review(current_review)
end

--- Get the pull request associated with current buffer.
--- Fall back to pull request associated with the current branch if not in an Octo buffer.
--- @param cb fun(pull_request: PullRequest?): nil
---@param on_early? fun(pull_request: PullRequest): nil
---@param on_error? fun(message: string): nil
local function get_pr_from_buffer_or_current_branch(cb, on_early, on_error)
  local buffer = utils.get_current_buffer()

  if not buffer then
    -- We are not in an octo buffer, try and fallback to the current branch's pr
    utils.get_pull_request_for_current_branch(cb, on_early, on_error)
    return
  end

  if buffer:isPullRequest() then
    buffer:get_pr(cb, on_early, on_error)
  else
    utils.get_pull_request_for_current_branch(cb, on_early, on_error)
  end
end

---@param cb fun(review: Review): nil
---@param on_ready? fun(review: Review): nil
---@param on_error? fun(message: string, review: Review?): nil
local function with_current_pr_review(cb, on_ready, on_error)
  local current_review = M.get_current_review()
  if current_review then
    cb(current_review)
    if on_ready then
      on_ready(current_review)
    end
    return
  end

  local review ---@type Review?
  local started = false
  local function use_pull_request(pull_request, metadata_ready)
    if not pull_request then
      return
    end

    if not review then
      local duplicate_reviews
      review, duplicate_reviews = get_or_create_review_for_pull_request(pull_request)
      if duplicate_reviews then
        review = nil
        return
      end
    else
      review.pull_request = pull_request
    end
    if not review then
      return
    end

    if not started then
      started = true
      cb(review)
    end
    if metadata_ready and on_ready then
      on_ready(review)
    end
  end

  get_pr_from_buffer_or_current_branch(function(pull_request)
    use_pull_request(pull_request, true)
  end, function(pull_request)
    use_pull_request(pull_request, false)
  end, function(message)
    if on_error then
      on_error(message, review)
    elseif review and review.layout then
      review:fail_loading(review.layout, message)
    else
      utils.error(message)
    end
  end)
end

---@param method "start" | "resume" | "start_or_resume"
local function run_review_action(method)
  local active_review ---@type Review?
  with_current_pr_review(function(review)
    active_review = prepare_review_for_pending_action(review)
    if active_review then
      active_review[method](active_review)
    end
  end, function(review)
    local ready_review = active_review or review
    ready_review:merge_base_ready()
  end, function(message, review)
    local failed_review = active_review or review
    if failed_review and failed_review.layout then
      failed_review:fail_loading(failed_review.layout, message)
    else
      utils.error(message)
    end
  end)
end

function M.browse_review()
  with_current_pr_review(function(review)
    if not is_browse_review(review) then
      utils.error "Cannot browse when a review has been started"
      return
    end

    if review.layout then
      focus_review(review)
      return
    end

    review:browse()
  end, function(review)
    review:merge_base_ready()
  end, function(message, review)
    if review and review.layout then
      review:fail_loading(review.layout, message)
    else
      utils.error(message)
    end
  end)
end

function M.start_review()
  run_review_action "start"
end

function M.resume_review()
  run_review_action "resume"
end

function M.start_or_resume_review()
  run_review_action "start_or_resume"
end

function M.discard_review()
  local current_review = M.get_current_review()
  if current_review and current_review.id ~= -1 then
    current_review:discard()
  else
    utils.error "Please start or resume a review first"
  end
end

function M.submit_review()
  local current_review = M.get_current_review()
  if current_review and current_review.id ~= -1 then
    current_review:collect_submit_info()
  else
    utils.error "Please start or resume a review first"
  end
end

return M
