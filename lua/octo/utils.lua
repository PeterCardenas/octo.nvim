local config = require "octo.config"
local constants = require "octo.constants"
local gh = require "octo.gh"
local graphql = require "octo.gh.graphql"
local queries = require "octo.gh.queries"
local git = require "octo.git"
local notify = require "octo.notify"
local uri = require "octo.uri"
local vim = vim

local M = {}

---@class OctoRepo
---@field host string
---@field name string?
---@field repo string?

local repo_id_cache = {} ---@type table<string, string>
local repo_templates_cache = {} ---@type table<string, octo.queries.RepositoryTemplates.data.repository>
local repo_info_cache = {} ---@type table<string, octo.Repository>
local path_sep = package.config:sub(1, 1)

M.viewed_state_map = {
  DISMISSED = { icon = "󰀨 ", hl = "OctoRed" },
  VIEWED = { icon = "󰗠 ", hl = "OctoGreen" },
  UNVIEWED = { icon = "󰄰 ", hl = "OctoBlue" },
}

---@type table<DeploymentState, table<string, string>>
M.deployed_state_map = {
  ABANDONED = { "Abandoned", "OctoBubbleRed" },
  ACTIVE = { "Active", "OctoBubbleGreen" },
  DESTROYED = { "Destroyed", "OctoBubbleGray" },
  ERROR = { "Error", "OctoBubbleRed" },
  FAILURE = { "Failure", "OctoBubbleRed" },
  INACTIVE = { "Inactive", "OctoBubbleGrey" },
  IN_PROGRESS = { "In Progress", "OctoBubbleYellow" },
  PENDING = { "Pending", "OctoBubbleYellow" },
  QUEUED = { "Queued", "OctoBubbleYellow" },
  SUCCESS = { "Success", "OctoBubbleGreen" },
  WAITING = { "Waiting", "OctoBubbleYellow" },
}

M.state_msg_map = {
  APPROVED = "approved",
  CHANGES_REQUESTED = "requested changes",
  COMMENTED = "commented",
  DISMISSED = "dismissed",
  PENDING = "pending",
}

M.state_hl_map = {
  MERGED = "OctoStateMerged",
  CLOSED = "OctoStateClosed",
  DRAFT = "OctoStateDraft",
  COMPLETED = "OctoStateCompleted",
  NOT_PLANNED = "OctoStateNotPlanned",
  DUPLICATE = "OctoStateNotPlanned",
  OPEN = "OctoStateOpen",
  APPROVED = "OctoStateApproved",
  CHANGES_REQUESTED = "OctoStateChangesRequested",
  COMMENTED = "OctoStateCommented",
  DISMISSED = "OctoStateDismissed",
  PENDING = "OctoStatePending",
  QUEUED = "OctoStatePending",
  REVIEW_REQUIRED = "OctoStatePending",
  SUBMITTED = "OctoStateSubmitted",
}

M.state_icon_map = {
  MERGED = "⇌ ",
  CLOSED = "⚑ ",
  OPEN = "⚐ ",
  APPROVED = "✓ ",
  CHANGES_REQUESTED = "± ",
  COMMENTED = "☷ ",
  DISMISSED = " ",
  PENDING = " ",
  REVIEW_REQUIRED = " ",
}

M.state_message_map = {
  MERGED = "Merged",
  CLOSED = "Closed",
  OPEN = "Open",
  APPROVED = "Approved",
  CHANGES_REQUESTED = "Changes requested",
  COMMENTED = "Has review comments",
  DISMISSED = "Dismissed",
  PENDING = "Awaiting required review",
  REVIEW_REQUIRED = "Awaiting required review",
}

M.file_status_map = {
  modified = "M",
  added = "A",
  deleted = "D",
  removed = "D",
  renamed = "R",
}

---@type table<octo.StatusState, table<string, string>>
M.state_map = {
  ERROR = { symbol = "× ", hl = "OctoStateDismissed" },
  FAILURE = { symbol = "× ", hl = "OctoStateDismissed" },
  EXPECTED = { symbol = " ", hl = "OctoStatePending" },
  PENDING = { symbol = " ", hl = "OctoStatePending" },
  SUCCESS = { symbol = "✓ ", hl = "OctoStateApproved" },
}

M.mergeable_hl_map = {
  CONFLICTING = "OctoStateDismissed",
  MERGEABLE = "OctoStateApproved",
  UNKNOWN = "OctoStatePending",
}

M.mergeable_message_map = {
  CONFLICTING = "× CONFLICTING",
  MERGEABLE = "✓ MERGEABLE",
  UNKNOWN = " PENDING",
}

M.merge_state_hl_map = {
  BEHIND = "OctoNormal",
  BLOCKED = "OctoStateDismissed",
  CLEAN = "OctoStateApproved",
  DIRTY = "OctoStateDismissed",
  DRAFT = "OctoStateDraftFloat",
  HAS_HOOKS = "OctoStateApproved",
  UNKNOWN = "OctoStatePending",
  UNSTABLE = "OctoStateDismissed",
}

---@type table<octo.MergeStateStatus, string>
M.merge_state_message_map = {
  BEHIND = "- OUT-OF-DATE",
  BLOCKED = "× BLOCKED",
  CLEAN = "✓ CLEAN",
  DIRTY = "× DIRTY",
  DRAFT = "= DRAFT",
  HAS_HOOKS = "✓ HAS-HOOKS",
  UNKNOWN = " PENDING",
  UNSTABLE = "! UNSTABLE",
}

---@type table<octo.MergeQueueEntryState, { message: string, hl: string }>
M.merge_queue_state_map = {
  QUEUED = { message = "QUEUED", hl = "OctoStatePending" },
  AWAITING_CHECKS = { message = "AWAITING CHECKS", hl = "OctoStatePending" },
  MERGEABLE = { message = "✓ MERGEABLE", hl = "OctoStateApproved" },
  UNMERGEABLE = { message = "× UNMERGEABLE", hl = "OctoStateDismissed" },
  LOCKED = { message = "LOCKED", hl = "OctoStatePending" },
}

---@alias octo.PullRequestMergeMethod "MERGE"|"SQUASH"|"REBASE"

---@type table<octo.PullRequestMergeMethod, string>
M.auto_merge_method_map = {
  MERGE = "merge",
  REBASE = "rebase",
  SQUASH = "squash",
}

---@param str string
function M.trim(str)
  if type(vim.fn.trim) == "function" then
    return vim.fn.trim(str)
  elseif type(vim.trim) == "function" then
    return vim.trim(str)
  else
    return str:gsub("^%s*(.-)%s*$", "%1")
  end
end

---@param states string[]
function M.calculate_strongest_review_state(states)
  if vim.tbl_contains(states, "APPROVED") then
    return "APPROVED"
  elseif vim.tbl_contains(states, "CHANGES_REQUESTED") then
    return "CHANGES_REQUESTED"
  elseif vim.tbl_contains(states, "COMMENTED") then
    return "COMMENTED"
  elseif vim.tbl_contains(states, "PENDING") then
    return "PENDING"
  elseif vim.tbl_contains(states, "REVIEW_REQUIRED") then
    return "REVIEW_REQUIRED"
  end
end

---@type table<octo.ReactionContent, string>
M.reaction_map = {
  ["THUMBS_UP"] = "👍 ",
  ["THUMBS_DOWN"] = "👎 ",
  ["LAUGH"] = "😄 ",
  ["HOORAY"] = "🎉 ",
  ["CONFUSED"] = "😕 ",
  ["HEART"] = "❤️ ",
  ["ROCKET"] = "🚀 ",
  ["EYES"] = "👀 ",
}

---@generic TItem
---@param tbl TItem[]
---@param first integer
---@param last integer
---@param step integer?
---@return TItem[]
function M.tbl_slice(tbl, first, last, step)
  local sliced = {} ---@type any[]
  for i = first or 1, last or #tbl, step or 1 do
    sliced[#sliced + 1] = tbl[i]
  end
  return sliced
end

---@diagnostic disable-next-line: duplicate-set-field
function table.pack(...)
  return { n = select("#", ...), ... }
end

---@param s any
---@return boolean
function M.is_blank(s)
  return (
    s == nil
    or s == vim.NIL
    or (type(s) == "string" and string.match(s, "%S") == nil)
    or (type(s) == "table" and next(s) == nil)
  )
end

---@param url string
---@param aliases table<string, string>
function M.parse_remote_url(url, aliases)
  -- filesystem path
  if vim.startswith(url, "/") or vim.startswith(url, ".") then
    return {
      host = nil,
      repo = url,
    }
  end
  -- remove trailing ".git"
  url = string.gsub(url, "%.git$", "")
  -- remove protocol scheme
  url = string.gsub(url, "^[^:]+://", "")
  -- remove user
  url = string.gsub(url, "^[^@]+@", "")
  -- if url contains two slashes
  local segments = vim.split(url, "/")
  ---@type string, string
  local host, repo
  if #segments == 3 or (#segments == 4 and segments[4] == "") then
    host = segments[1]
    repo = segments[2] .. "/" .. segments[3]
  elseif #segments == 2 then
    local chunks = vim.split(url, ":")
    host = chunks[1]
    repo = chunks[#chunks]
  end

  for alias, rhost in pairs(aliases) do
    alias = alias:gsub("%-", "%%-")
    ---@type string
    host = host:gsub("^" .. alias .. "$", rhost, 1)
  end
  if not M.is_blank(host) and not M.is_blank(repo) then
    ---@type OctoRepo
    return {
      host = host,
      repo = repo,
    }
  end
end

---Parse local git remotes from git cli
function M.parse_git_remote()
  local conf = config.values
  local aliases = conf.ssh_aliases
  local lines, stderr = git.run { "remote", "-v" }
  if not M.is_blank(stderr) then
    return {}
  end
  ---@type table<string, OctoRepo>
  local remotes = {}
  for _, line in ipairs(lines) do
    local name, url = line:match "^(%S+)%s+(%S+)"
    if name then
      local remote = M.parse_remote_url(url, aliases)
      if remote then
        remotes[name] = remote
      end
    end
  end
  return remotes
end

---Returns first host and repo information found in a list of remote values
---If no argument is provided, defaults to matching against config's default remote
---@param remote string[] | nil list of local remotes to match against
---@return OctoRepo
function M.get_remote(remote)
  local conf = config.values
  local remotes = M.parse_git_remote()
  for _, name in ipairs(remote or conf.default_remote) do
    if remotes[name] then
      return remotes[name]
    end
  end
  -- return github.com as default host
  return {
    host = "github.com",
    repo = nil,
  }
end

---@param repo string
---@param number integer
---@param opts? { winid?: integer }
function M.open_buffer(repo, number, opts)
  local owner, name = M.split_repo(repo)
  -- Combined query: issueOrPullRequest covers issues+PRs; discussion is a
  -- separate field. GitHub returns a partial error when discussion is not
  -- found, but data is still intact, so we read stdout directly and ignore
  -- the expected NOT_FOUND partial errors.
  gh.api.graphql {
    query = queries.issue_kind,
    fields = { owner = owner, name = name, number = number },
    opts = {
      cb = function(stdout, _stderr)
        if M.is_blank(stdout) then
          M.error("No issue, PR, or discussion found with number: " .. number)
          return
        end
        ---@type boolean, octo.queries.IssueKind
        local ok, decoded = pcall(vim.json.decode, stdout)
        if not ok or not decoded.data then
          M.error("No issue, PR, or discussion found with number: " .. number)
          return
        end
        local repo_data = decoded.data.repository
        local iop = repo_data.issueOrPullRequest
        local discussion = repo_data.discussion
        local function open_resolved_buffer()
          if not M.is_blank(iop) and iop.__typename == "Issue" then
            M.get_issue(number, repo)
          elseif not M.is_blank(iop) and iop.__typename == "PullRequest" then
            M.get_pull_request(number, repo)
          elseif not M.is_blank(discussion) and discussion.__typename == "Discussion" then
            M.get_discussion(number, repo)
          else
            M.error("No issue, PR, or discussion found with number: " .. number)
          end
        end
        if opts and opts.winid then
          if not vim.api.nvim_win_is_valid(opts.winid) then
            M.error "Target window closed before opening issue or PR"
            return
          end
          vim.api.nvim_win_call(opts.winid, open_resolved_buffer)
        else
          open_resolved_buffer()
        end
      end,
    },
  }
end

function M.get_remote_url()
  local host = M.get_remote_host()
  local remote_name = M.get_remote_name()
  if not host or not remote_name then
    M.error "No remote repository found"
    return
  end
  return "https://" .. host .. "/" .. remote_name
end

function M.get_all_remotes()
  return vim.tbl_values(M.parse_git_remote())
end

---@param remote table|nil
---@return string?
function M.get_remote_name(remote)
  return M.get_remote(remote).repo
end

function M.get_remote_host(remote)
  return M.get_remote(remote).host
end

---Host used when nothing names one.
---@return string
function M.get_default_host()
  if not M.is_blank(config.values.github_hostname) then
    return config.values.github_hostname
  end
  return M.get_remote_host() or "github.com"
end

---@param commit string
---@param cb fun(exists: boolean)
function M.commit_exists(commit, cb)
  git.start({ "cat-file", "-t", commit }, function(stdout)
    cb(M.trim(table.concat(stdout, "\n")) == "commit")
  end)
end

---Add a milestone to an issue or PR
---@param issue boolean true if issue, false if PR
---@param number number issue or PR number
---@param milestone_name string milestone name
function M.add_milestone(issue, number, milestone_name)
  local command = issue and "issue" or "pr"

  gh[command].edit {
    number,
    milestone = milestone_name,
    opts = {
      cb = gh.create_callback {
        success = function(_)
          M.info("Added milestone " .. milestone_name)
        end,
      },
    },
  }
end

---Remove a milestone from an issue or PR
---@param issue boolean true if issue, false if PR
---@param number number issue or PR number
function M.remove_milestone(issue, number)
  local command = issue and "issue" or "pr"

  gh[command].edit {
    number,
    remove_milestone = true,
    opts = {
      cb = gh.create_callback {
        success = function(_)
          M.info "Removed milestone"
        end,
      },
    },
  }
end

---https://docs.github.com/en/rest/issues/milestones?apiVersion=2022-11-28#create-a-milestone
---Create a new milestone
---@param title string
---@param description string
function M.create_milestone(title, description)
  if M.is_blank(title) then
    M.error "Title is required to create milestone"
    return
  end

  local owner, name = M.split_repo(M.get_remote_name() --[[@as string]])
  local endpoint = string.format("repos/%s/%s/milestones", owner, name)

  gh.api.post {
    endpoint,
    f = {
      title = title,
      description = description,
      state = "open",
    },
    opts = {
      cb = gh.create_callback {
        success = function(_)
          M.info("Created milestone " .. title)
        end,
      },
    },
  }
end

---Extract progress information from a milestone payload
---@param milestone { title: string, state: string, openIssueCount: number?, closedIssueCount: number?, progressPercentage: number? }?
---@return { open: number, closed: number, total: number, percentage: number }?
function M.get_milestone_progress(milestone)
  if not milestone or not milestone.openIssueCount then
    return nil
  end

  local open = milestone.openIssueCount or 0
  local closed = milestone.closedIssueCount or 0
  local total = open + closed

  if total == 0 then
    return nil
  end

  return {
    open = open,
    closed = closed,
    total = total,
    percentage = math.floor(milestone.progressPercentage or 0),
  }
end

local function branch_switch_message()
  local output = vim.fn.system "git branch --show-current"
  M.info("Switched to " .. vim.fn.trim(output))
end

function M.develop_issue(issue_repo, issue_number, branch_repo)
  if M.is_blank(branch_repo) then
    branch_repo = M.get_remote_name()
  end

  gh.issue.develop {
    issue_number,
    repo = issue_repo,
    checkout = true,
    branch_repo = branch_repo,
    opts = {
      cb = gh.create_callback {
        success = branch_switch_message,
      },
    },
  }
end

---@param path string
---@param commit string
---@param cb fun(lines: string[])
function M.get_file_at_commit(path, commit, cb)
  vim.system(
    { "git", "show", string.format("%s:%s", commit, path) },
    { text = true },
    vim.schedule_wrap(function(result)
      cb(vim.split(result.stdout or "", "\n"))
    end)
  )
end

---@param repo string
---@return string
function M.repo_identity(repo)
  return repo:lower()
end

---@param left string?
---@param right string?
---@return boolean
function M.repos_equal(left, right)
  return left ~= nil and right ~= nil and M.repo_identity(left) == M.repo_identity(right)
end

function M.in_pr_repo()
  local buffer = M.get_current_buffer()
  if not buffer then
    M.error "Not in Octo buffer"
    return
  end
  if not buffer:isPullRequest() then
    M.error "Not in Octo PR buffer"
    return
  end

  local local_repo = M.get_remote_name()
  if not local_repo then
    M.error "No remote repository found"
    return false
  end
  if not M.repos_equal(buffer:pullRequest().baseRepository.nameWithOwner, local_repo) then
    M.error(
      string.format(
        "Not in PR repo. Expected %s, got %s",
        buffer:pullRequest().baseRepository.nameWithOwner,
        local_repo
      )
    )
    return false
  else
    return true
  end
end

--- Determines if we are locally are in a branch matching the pr head ref
--- @param pr PullRequest
--- @return boolean
function M.in_pr_branch_locally_tracked(pr)
  local cmd = "git rev-parse --abbrev-ref --symbolic-full-name @{u}"
  local cmd_out = vim.fn.system(cmd)
  if vim.v.shell_error ~= 0 then
    return false
  end

  local local_branch_with_local_remote = vim.split(string.gsub(cmd_out, "%s+", ""), "/")
  local local_remote = local_branch_with_local_remote[1]
  local local_branch = table.concat(local_branch_with_local_remote, "/", 2)

  -- Github repos are case insensitive, ignore case when comparing to local remotes
  local local_repo = M.get_remote_name { local_remote }

  if M.repos_equal(local_repo, pr.head_repo) and local_branch == pr.head_ref_name then
    return true
  end

  return false
end

-- the gh cli stores the remote info for a PR branch in a branch specific
-- config value.
--
-- this function searches for the upstream info, if it exists, for the current
-- checked out branch, within git config branch specific values.
--
-- if a config value is found the upstream branch name is returned, verbatim.
-- if no config value is found an empty string is returned.
--
-- this is useful when you want to determine if the currently checked out branch
-- maps to a PR HEAD, when 'gh pr checkout' is used.
---@param pr PullRequest
function M.get_upstream_branch_from_config(pr)
  local branch_cmd = "git rev-parse --abbrev-ref HEAD"
  local branch = vim.fn.system(branch_cmd)
  if vim.v.shell_error ~= 0 then
    return ""
  end

  if #branch == 0 then
    return ""
  end

  -- trim white space off branch
  branch = string.gsub(branch, "%s+", "")

  local merge_config_cmd = string.format('git config --get-regexp "^branch\\.%s\\.merge"', branch)

  local merge_config = vim.fn.system(merge_config_cmd)
  if vim.v.shell_error ~= 0 then
    return ""
  end

  if #merge_config == 0 then
    return ""
  end

  -- split merge_config to key, value with space delimiter
  local merge_config_kv = vim.split(merge_config, "%s+")
  -- use > 2 since there maybe some garbage white space at the end of the map.
  if #merge_config_kv < 2 then
    return ""
  end

  local upstream_branch_ref = merge_config_kv[2]

  -- branch config can be in "refs/pull/{pr_number}/head" format
  if string.find(upstream_branch_ref, "^refs/pull/") then
    local pr_number = vim.split(upstream_branch_ref, "/")[3]
    -- tonumber handles any whitespace/quoting issues
    if tonumber(pr_number) == tonumber(pr.number) then
      return branch
    end
  else
    -- branch config can also be in "refs/heads/{upstream_branch_name} format"
    local upstream_branch_name = string.gsub(upstream_branch_ref, "^refs/heads/", "")
    return upstream_branch_name
  end

  return ""
end

-- Determines if we are locally in a branch matting the pr head ref when
-- the remote and branch information is stored in the branch's git config values
-- The gh CLI tool stores remote info directly in {branch.{branch}.x} configuration
-- fields and does not create a remote
---@param pr PullRequest
function M.in_pr_branch_config_tracked(pr)
  return M.get_upstream_branch_from_config(pr):lower() == pr.head_ref_name
end

--- Determines if we are locally are in a branch matching the pr head ref
--- @param pr PullRequest
--- @return boolean
function M.in_pr_branch(pr)
  return M.in_pr_branch_locally_tracked(pr) or M.in_pr_branch_config_tracked(pr)
end

---@param pr_number integer
function M.checkout_pr(pr_number)
  gh.pr.checkout {
    pr_number,
    opts = {
      cb = function(_, stderr, status)
        if status == 0 then
          branch_switch_message()
        else
          M.error(stderr)
        end
      end,
    },
  }
end

---@class CheckoutPrSyncOpts
---@field repo string
---@field pr_number number

---@param opts CheckoutPrSyncOpts
---@return nil
function M.checkout_pr_sync(opts)
  gh.pr.checkout {
    opts.pr_number,
    repo = opts.repo,
    opts = {
      mode = "sync",
    },
  }
  branch_switch_message()
end

M.merge_queue_to_flag = {
  queue = "--queue",
  auto = "--auto",
}

M.merge_method_to_flag = {
  squash = "--squash",
  rebase = "--rebase",
  merge = "--merge",
}

---@param args string[]
---@param method string
function M.insert_merge_flag(args, method)
  table.insert(args, M.merge_method_to_flag[method])
end

---@param args string[]
---@param delete boolean
function M.insert_delete_flag(args, delete)
  if delete then
    table.insert(args, "--delete-branch")
  end
end

---Merges a PR by number
function M.merge_pr(pr_number)
  local conf = config.values
  local args = { "pr", "merge", pr_number }

  M.insert_merge_flag(args, conf.default_merge_method)
  M.insert_delete_flag(args, conf.default_delete_branch)

  gh.run {
    args = args,
    cb = function(_, stderr, code)
      if code == 0 then
        M.info("Merged PR " .. pr_number .. "!")
      elseif not M.is_blank(stderr) then
        M.error(stderr)
      end
    end,
  }
end

--- Formats a integer a large integer by taking the most significant digits with a suffix.
--- e.g. 123456789 -> 12.3m
---@param n integer
---@param is_capitalized boolean
function M.format_large_int(n, is_capitalized)
  if n < 1000 then
    return tostring(n)
  end
  local suffixes = is_capitalized and { "K", "M", "B", "T" } or { "k", "m", "b", "t" }
  local i = 0
  while n >= 1000 do
    i = i + 1
    n = n / 1000
  end
  return string.format("%.1f%s", n, suffixes[i])
end

---Formats number of seconds as a duration string
---@param seconds integer
---@return string
function M.format_seconds(seconds)
  if seconds < 60 then
    return seconds .. "s"
  end
  local minutes = math.floor(seconds / 60)
  seconds = seconds % 60
  if minutes < 60 then
    if seconds == 0 then
      return string.format("%dm", minutes)
    end
    return string.format("%dm%ds", minutes, seconds)
  end
  local hours = math.floor(minutes / 60)
  minutes = minutes % 60
  if hours < 24 then
    if minutes == 0 then
      return string.format("%dh", hours)
    end
    return string.format("%dh%dm", hours, minutes)
  end
  local days = math.floor(hours / 24)
  hours = hours % 24
  if hours == 0 then
    return string.format("%dd", days)
  end
  return string.format("%dd%dh", days, hours)
end

---Formats a Unix epoch timestamp as relative time until that moment
---@param unix_timestamp number|string Unix epoch seconds
---@return string Formatted relative time (e.g., "54m 12s")
function M.format_reset_time(unix_timestamp)
  local timestamp = tonumber(unix_timestamp)
  if not timestamp then
    return "unknown"
  end

  local now = os.time()
  local seconds_until = timestamp - now

  if seconds_until <= 0 then
    return "now"
  end

  return M.format_seconds(seconds_until)
end

---Formats a string as a date
---@param date_string string ISO 8601 date string in UTC format
---@return integer time in seconds since epoch
function M.parse_utc_date(date_string)
  -- Parse the input date string (assumed to be in UTC)
  local year, month, day, hour, min, sec = date_string:match "(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)Z"
  return os.time {
    year = year,
    month = month,
    day = day,
    hour = hour,
    min = min,
    sec = sec,
    isdst = false, -- Input is in UTC
  }
end

---Relative date options
---@class DateOpts
---@field minutes? integer
---@field hours? integer
---@field days? integer
---@field weeks? integer

---@param opts DateOpts
---@param reference? string|osdate|number Optional reference date (ISO string or os.time() or os.date table)
function M.relative_date(opts, reference)
  ---@type integer
  local ref_ts
  if type(reference) == "string" then
    ref_ts = M.parse_utc_date(reference)
  elseif type(reference) == "table" then
    ref_ts = os.time(reference)
  elseif type(reference) == "number" then
    ref_ts = reference
  else
    ref_ts = os.time()
  end

  local delta = (opts.minutes or 0) * 60
    + (opts.hours or 0) * 3600
    + (opts.days or 0) * 86400
    + (opts.weeks or 0) * 604800
  local new_ts = ref_ts - delta

  return os.date("!%Y-%m-%dT%H:%M:%SZ", new_ts)
end

---@param start_date string
---@param end_date string
---@return integer number of seconds between the two dates
function M.seconds_between(start_date, end_date)
  return os.difftime(M.parse_utc_date(end_date), M.parse_utc_date(start_date))
end

---Formats a string as a date
---@param date_string string ISO 8601 date string in UTC format
---@param round_under_one_minute? boolean defaults to true
---@return string
function M.format_date(date_string, round_under_one_minute)
  if date_string == nil then
    return ""
  end

  round_under_one_minute = round_under_one_minute == nil and true or round_under_one_minute

  local parsedTimeUTC = M.parse_utc_date(date_string)

  -- Get the offset of your local time zone from UTC
  local localTime = os.time()
  local utcTime = os.time(os.date "!*t" --[[@as osdateparam]])
  local timeZoneOffset = os.difftime(localTime, utcTime)

  -- Convert the parsed UTC time to local time
  local parsedTimeLocal = parsedTimeUTC + timeZoneOffset

  -- Calculate the time difference in seconds
  local diff = os.time() - parsedTimeLocal

  -- Determine if it's in the past or future
  local suffix = " ago"
  if diff < 0 then
    diff = -diff
    suffix = " from now"
  end

  -- Calculate time components
  local days = math.floor(diff / 86400)
  diff = diff % 86400
  local hours = math.floor(diff / 3600)
  diff = diff % 3600
  local minutes = math.floor(diff / 60)
  local seconds = diff % 60

  -- Check if the difference is more than 30 days
  if days > 30 then
    local dateOutput = os.date("*t", parsedTimeLocal)
    if dateOutput.year == os.date("*t", localTime).year then
      -- "Month Day"
      return os.date("%B %d", parsedTimeLocal) --[[@as string]]
    else
      -- "Year Month Day"
      return os.date("%Y %B %d", parsedTimeLocal) --[[@as string]]
    end
  end

  -- Return the human-readable format for differences within 30 days
  if days > 0 then
    return days .. " day" .. (days ~= 1 and "s" or "") .. suffix
  elseif hours > 0 then
    return hours .. " hour" .. (hours ~= 1 and "s" or "") .. suffix
  elseif minutes > 0 then
    return minutes .. " minute" .. (minutes ~= 1 and "s" or "") .. suffix
  elseif round_under_one_minute then
    return "now"
  else
    return seconds .. " second" .. (seconds ~= 1 and "s" or "") .. suffix
  end
end

---Gets repo internal GitHub ID
---@param repo string
function M.get_repo_id(repo)
  local cache_key = M.repo_identity(repo)
  if repo_id_cache[cache_key] then
    return repo_id_cache[cache_key]
  end

  local owner, name = M.split_repo(repo)
  local id = gh.api.graphql {
    query = queries.repository_id,
    fields = { owner = owner, name = name },
    jq = ".data.repository.id",
    opts = { mode = "sync" },
  }
  -- A failed lookup must not outlive the access problem that caused it.
  if not M.is_blank(id) then
    repo_id_cache[cache_key] = id
  end
  return id
end

-- Checks if the current cwd is in a git repo
function M.cwd_is_git()
  local cmd = "git rev-parse --is-inside-work-tree"
  local out = vim.fn.system(cmd)
  out = out:gsub("%s+", "")
  return out == "true"
end

---Gets repo info
---@param repo string
function M.get_repo_info(repo)
  local cache_key = M.repo_identity(repo)
  if repo_info_cache[cache_key] then
    return repo_info_cache[cache_key]
  end

  local owner, name = M.split_repo(repo)
  local output = gh.api.graphql {
    query = queries.repository,
    fields = { owner = owner, name = name },
    jq = ".data.repository",
    opts = { mode = "sync" },
  }
  if not output then
    M.error "Failed to get repo info"
    return
  end
  ---@type octo.Repository
  local info = vim.json.decode(output)
  repo_info_cache[cache_key] = info
  return info
end

---Gets repo's templates
---@param repo string
function M.get_repo_templates(repo)
  local cache_key = M.repo_identity(repo)
  if repo_templates_cache[cache_key] then
    return repo_templates_cache[cache_key]
  end

  local owner, name = M.split_repo(repo)
  local output = gh.api.graphql {
    query = queries.repository_templates,
    fields = { owner = owner, name = name },
    jq = ".data.repository",
    opts = { mode = "sync" },
  }
  if not output then
    M.error "Failed to get repo templates"
    return
  end
  ---@type octo.queries.RepositoryTemplates.data.repository
  local templates = vim.json.decode(output)

  -- add an option to not use a template
  table.insert(templates.issueTemplates, {
    name = "DO NOT USE A TEMPLATE",
    about = "Create issue with no template",
    title = "",
    body = "",
  })

  repo_templates_cache[cache_key] = templates
  return templates
end

---@param text string
---@param cb fun(results: any[], page: any): nil
function M.callback_per_page(text, cb)
  local results = {}
  local page = ""
  for _, line in ipairs(vim.split(text, "\n")) do
    if not M.is_blank(line) then
      page = page .. line
      local ok, decoded_page = pcall(vim.json.decode, page)
      if ok then
        cb(results, decoded_page)
        page = ""
      end
    end
  end
  if not M.is_blank(page) then
    cb(results, vim.json.decode(page))
  end
  return results
end

---Helper method to aggregate an API paginated response
---@param text string
---@return table[]
function M.get_pages(text)
  return M.callback_per_page(text, table.insert)
end

---Helper method to aggregate an API paginated response
---@param text string
function M.get_flatten_pages(text)
  return M.callback_per_page(text, vim.list_extend)
end

--- Helper method to aggregate an API paginated response
---@param text string
---@param aggregation_key string
---@return table
function M.aggregate_pages(text, aggregation_key)
  -- aggregation key can be at any level (eg: comments)
  -- take the first response and extend it with elements from the
  -- subsequent responses
  local responses = M.get_pages(text)
  local base_resp = responses[1]
  if #responses > 1 then
    ---@type any
    local base_page = M.get_nested_prop(base_resp, aggregation_key)
    for i = 2, #responses do
      ---@type any
      local extra_page = M.get_nested_prop(responses[i], aggregation_key)
      vim.list_extend(base_page, extra_page)
    end
  end
  return base_resp
end

--- Helper method to aggregate an API paginated response
---@param obj table<string, unknown>
---@param prop string
---@return unknown
function M.get_nested_prop(obj, prop)
  local parts = vim.split(prop, "%.")
  if #parts == 1 then
    return obj[prop]
  else
    local part = parts[1]
    local remaining = table.concat(M.tbl_slice(parts, 2, #parts), ".")
    return M.get_nested_prop(obj[part], remaining)
  end
end

---Escapes a characters on a string to be used as a JSON string
---@param s string
---@return string
function M.escape_char(s)
  local escaped = string.gsub(s, "[\\]", {
    ["\\"] = "\\\\",
  })
  return escaped
end

--- Backwards compatible wrapper
M.get_repo_uri = uri.get_repo_uri
M.get_issue_uri = uri.get_issue_uri
M.get_pull_request_uri = uri.get_pull_request_uri
M.get_pull_request_diff_uri = uri.get_pull_request_diff_uri
M.get_discussion_uri = uri.get_discussion_uri
M.get_release_uri = uri.get_release_uri

---Helper method opening octo buffers
function M.get(kind, ...)
  if kind == "issue" then
    M.get_issue(...)
  elseif kind == "pull_request" then
    M.get_pull_request(...)
  elseif kind == "discussion" then
    M.get_discussion(...)
  elseif kind == "repo" then
    M.get_repo(...)
  elseif kind == "release" then
    M.get_release(...)
  end
end

local open_commands = { edit = "edit ", split = "split " }

---Open a buffer by name. Names come from GitHub, so they must never act as Ex text: escaping
---disarms `|`, backticks and `+command`, but not a newline, which starts another command. Neovim
---would run a `term://` name as a program. `nvim_cmd` is no alternative: it runs `+command` names.
---@param command "edit"|"split"
---@param name string unescaped file name or octo:// URI
function M.open_name(command, name)
  local prefix = assert(open_commands[command], "open_name only edits or splits")
  if name:find "%c" or name:lower():find("term:/", 1, true) then
    M.error("Refusing to open " .. name:gsub("%c", "?"))
    return
  end
  vim.cmd(prefix .. vim.fn.fnameescape(name))
end

function M.get_repo(_, repo)
  M.open_name("edit", M.get_repo_uri(_, repo))
end

function M.get_issue(...)
  M.open_name("edit", M.get_issue_uri(...))
end

function M.get_pull_request(...)
  M.open_name("edit", M.get_pull_request_uri(...))
end

function M.get_discussion(...)
  M.open_name("edit", M.get_discussion_uri(...))
end

function M.get_release(...)
  M.open_name("edit", M.get_release_uri(...))
end

---@param comment_type string?
---@param comment_id string?
---@return integer?
local function resolve_comment_id(comment_type, comment_id)
  local comment_fragments = { "issuecomment-", "pullrequestreview-", "discussion_r" }
  if not vim.tbl_contains(comment_fragments, comment_type) then
    return nil
  end
  local id = tonumber(comment_id)
  return id and math.floor(id)
end

---@alias octo.URLKind "issue"|"pull"|"discussion"|"release"

---@param url string
---@return string?, string?, string?, octo.URLKind?, integer?
function M.parse_url(url)
  local hostname, repo, kind, number, comment_type, comment_id =
    string.match(url, constants.URL_ISSUE_PATTERN_WITH_COMMENT)
  local id = resolve_comment_id(comment_type, comment_id)
  if not hostname then
    hostname, repo, kind, number = string.match(url, constants.URL_ISSUE_PATTERN)
  end
  if repo and number and kind == "issues" then
    return hostname, repo, number, "issue", id
  elseif repo and number and kind == "pull" then
    return hostname, repo, number, kind, id
  elseif repo and number and kind == "discussions" then
    return hostname, repo, number, "discussion", id
  elseif not repo then
    hostname, repo, kind, number = string.match(url, constants.URL_RELEASE_PATTERN)
    if repo and number and kind == "releases" then
      return hostname, repo, number, "release"
    end
  end
end

--- Fetch file from GitHub repo at a given commit
---@param repo string
---@param commit string
---@param path string
---@param cb fun(lines: string[]): nil
---@param on_error? fun(message: string): nil
---@param hostname? string GitHub Enterprise hostname for this repository
function M.get_file_contents(repo, commit, path, cb, on_error, hostname)
  local owner, name = M.split_repo(repo)
  gh.api.graphql {
    query = queries.file_content,
    f = { owner = owner, name = name, expression = commit .. ":" .. path },
    jq = ".data.repository.object.text",
    opts = {
      hostname = hostname,
      cb = gh.create_callback {
        failure = function(message)
          if on_error then
            on_error(message)
          else
            M.error(message)
          end
        end,
        success = function(blob)
          local lines = {}
          if blob then
            lines = vim.split(blob, "\n")
          end
          cb(lines)
        end,
      },
    },
  }
end

---@generic TParams
---@param delay integer
---@param callback fun(...: TParams)
---@param ... TParams
function M.set_timeout(delay, callback, ...)
  local timer = vim.uv.new_timer()
  if not timer then
    M.error "Failed to create timer"
    return
  end
  local args = { ... }
  vim.uv.timer_start(timer, delay, 0, function()
    vim.uv.timer_stop(timer)
    vim.uv.close(timer)
    callback(unpack(args))
  end)
  return timer
end

---@param bufnr integer
function M.getwin4buf(bufnr)
  local tabpage = vim.api.nvim_get_current_tabpage()
  local wins = vim.api.nvim_tabpage_list_wins(tabpage)
  for _, w in ipairs(wins) do
    if bufnr == vim.api.nvim_win_get_buf(w) then
      return w
    end
  end
  return -1
end

---@param start_col integer
---@param end_col integer
function M.cursor_in_col_range(start_col, end_col)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local col = cursor[2] + 1
  if start_col and end_col then
    if start_col <= col and col <= end_col then
      return true
    end
  end
  return false
end

---@param repo string
function M.split_repo(repo)
  local owner = vim.split(repo, "/")[1]
  local name = vim.split(repo, "/")[2]
  return owner, name
end

---@param pattern string
---@param line? string
---@param offset? integer
function M.extract_pattern_at_cursor(pattern, line, offset)
  line = line or vim.api.nvim_get_current_line()
  offset = offset or 0
  if offset > 0 and pattern:sub(1, 1) == "^" then
    return
  end
  local res = table.pack(line:find(pattern))
  if #res == 0 then
    return
  end
  ---@type integer
  local start_col = res[1]
  ---@type integer
  local end_col = res[2]
  if M.cursor_in_col_range(offset + start_col, offset + end_col) then
    return unpack(M.tbl_slice(res, 3, #res))
  elseif end_col == #line then
    return
  end
  return M.extract_pattern_at_cursor(pattern, line:sub(end_col + 1), offset + end_col)
end

---@param current_repo string?
function M.extract_issue_at_cursor(current_repo)
  ---@type string?, string?
  local repo, number = M.extract_pattern_at_cursor(constants.LONG_ISSUE_PATTERN)
  if not repo or not number then
    number = M.extract_pattern_at_cursor(constants.SHORT_ISSUE_PATTERN)
    if number then
      repo = current_repo
    end
  end
  if not repo or not number then
    number = M.extract_pattern_at_cursor(constants.SHORT_ISSUE_LINE_BEGINNING_PATTERN)
    if number then
      repo = current_repo
    end
  end
  if not repo or not number then
    ---@type string?, string?
    local comment_type, comment_id
    _, repo, _, number, comment_type, comment_id = M.extract_pattern_at_cursor(constants.URL_ISSUE_PATTERN_WITH_COMMENT)
    local resolved_comment_id = resolve_comment_id(comment_type, comment_id)
    if resolved_comment_id then
      return repo, number, resolved_comment_id
    end
    _, repo, _, number = M.extract_pattern_at_cursor(constants.URL_ISSUE_PATTERN)
  end
  if not repo or not number then
    local url = M.extract_pattern_at_cursor(constants.MARKDOWN_URL_PATTERN)
    if url then
      ---@type octo.URLKind?, integer?
      local kind, comment_id
      _, repo, number, kind, comment_id = M.parse_url(url)
      if kind == "release" then
        return
      else
        return repo, number, comment_id
      end
    end
  end
  local casted_number = tonumber(number)
  return repo, casted_number and math.floor(casted_number) or nil
end

---@param str string
---@param pattern string
function M.pattern_split(str, pattern)
  -- https://gist.github.com/boredom101/0074f1af6bd5cd6c7848ac6af3e88e85
  local words = {} ---@type string[]
  for word in str:gmatch(pattern) do
    words[#words + 1] = word
  end
  return words
end

---@param text string
---@param width integer
function M.text_wrap(text, width)
  -- https://gist.github.com/boredom101/0074f1af6bd5cd6c7848ac6af3e88e85

  width = width or math.floor((vim.fn.winwidth(0) * 3) / 4)
  local lines = M.pattern_split(text, "[^\r\n]+")
  local widthLeft ---@type integer
  local result = {} ---@type string[]
  local line = {}

  -- Insert each source line into the result, one-by-one
  for k = 1, #lines do
    local sourceLine = lines[k]
    widthLeft = width -- all the width is left
    local words = M.pattern_split(sourceLine, "%S+")
    for l = 1, #words do
      local word = words[l]
      -- If the word is longer than an entire line:
      if #word > width then
        -- In case the word is longer than multiple lines:
        while #word > width do
          -- Fit as much as possible
          table.insert(line, word:sub(0, widthLeft))
          table.insert(result, table.concat(line, " "))

          -- Take the rest of the word for next round
          word = word:sub(widthLeft + 1)
          widthLeft = width
          line = {}
        end

        -- The rest of the word that could share a line
        line = { word }
        widthLeft = width - (#word + 1)

        -- If we have no space left in the current line
      elseif (#word + 1) > widthLeft then
        table.insert(result, table.concat(line, " "))

        -- start next line
        line = { word }
        widthLeft = width - (#word + 1)

        -- if we could fit the word on the line
      else
        table.insert(line, word)
        widthLeft = widthLeft - (#word + 1)
      end
    end

    -- Insert the rest of the source line
    table.insert(result, table.concat(line, " "))
    line = {}
  end
  return result
end

---@param reaction_groups octo.ReactionGroupsFragment.reactionGroups[]
function M.count_reactions(reaction_groups)
  local reactions_count = 0
  for _, group in ipairs(reaction_groups) do
    if group.users.totalCount > 0 then
      reactions_count = reactions_count + 1
    end
  end
  return reactions_count
end

---@param bufnr integer
function M.get_sorted_comment_lines(bufnr)
  local lines = {} ---@type integer[]
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, constants.OCTO_COMMENT_NS, 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    table.insert(lines, mark[2])
  end
  table.sort(lines)
  return lines
end

---@param bufnr integer
function M.is_thread_placed_in_buffer(thread, bufnr)
  local split, path = M.get_split_and_path(bufnr)
  if split == thread.diffSide and path == thread.path then
    return true
  end
  return false
end

---@param bufnr integer
---@return string?, string?
function M.get_split_and_path(bufnr)
  local ok, props = pcall(vim.api.nvim_buf_get_var, bufnr, "octo_diff_props")
  if ok and props then
    return props.split, props.path
  end
end

---@param bufnr integer
function M.in_diff_window(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local ok, props = pcall(vim.api.nvim_buf_get_var, bufnr, "octo_diff_props")
  if ok and props then
    return true
  end
  return false
end

-- clear buffer undo history
function M.clear_history()
  ---@type integer
  local old_undolevels = vim.o.undolevels
  vim.o.undolevels = -1
  vim.cmd [[exe "normal a \<BS>"]]
  vim.o.undolevels = old_undolevels
end

---@param value number
---@param min number
---@param max number
function M.clamp(value, min, max)
  if value < min then
    return min
  end
  if value > max then
    return max
  end
  return value
end

---@param name string
function M.find_named_buffer(name)
  for _, v in ipairs(vim.api.nvim_list_bufs()) do
    if vim.fn.bufname(v) == name then
      return v
    end
  end
  return nil
end

---@param name string
function M.wipe_named_buffer(name)
  local bn = M.find_named_buffer(name)
  if bn then
    local win_ids = vim.fn.win_findbuf(bn)
    for _, id in ipairs(win_ids) do
      if vim.fn.win_gettype(id) ~= "autocmd" then
        vim.api.nvim_win_close(id, true)
      end
    end

    vim.api.nvim_buf_set_name(bn, "")
    vim.schedule(function()
      pcall(vim.api.nvim_buf_delete, bn, {})
    end)
  end
end

---@param s string
---@param new_length integer
function M.str_shorten(s, new_length)
  if string.len(s) > new_length - 1 then
    return "…" .. s:sub(string.len(s) - new_length + 1, string.len(s))
  end
  return s
end

---Get a path relative to another path.
---@param path string
---@param relative_to string
---@return string
function M.path_relative(path, relative_to)
  local p, _ = path:gsub("^" .. M.path_to_matching_str(M.path_add_trailing(relative_to)), "")
  return p
end

---@param path string
function M.path_to_matching_str(path)
  return path:gsub("(%-)", "(%%-)"):gsub("(%.)", "(%%.)"):gsub("(%_)", "(%%_)")
end

---@param path string
function M.path_add_trailing(path)
  if path:sub(-1) == path_sep then
    return path
  end

  return path .. path_sep
end

---Get the path to the parent directory of the given path. Returns `nil` if the
---path has no parent.
---@param path string
---@param remove_trailing boolean
---@return string|nil
function M.path_parent(path, remove_trailing)
  path = " " .. M.path_remove_trailing(path)
  local i = path:match("^.+()" .. path_sep)
  if not i then
    return nil
  end
  path = path:sub(2, i)
  if remove_trailing then
    path = M.path_remove_trailing(path)
  end
  return path
end

---@param path string
function M.path_remove_trailing(path)
  local p, _ = path:gsub(path_sep .. "$", "")
  return p
end

---Get the basename of the given path.
---@param path string
---@return string
function M.path_basename(path)
  path = M.path_remove_trailing(path)
  local i = path:match("^.*()" .. path_sep)
  if not i then
    return path
  end
  return path:sub(i + 1, #path)
end

---@param path string
---@return string?
function M.path_extension(path)
  path = M.path_basename(path)
  return path:match ".*%.(.*)"
end

---@param paths string[]
function M.path_join(paths)
  return table.concat(paths, path_sep)
end

---Extract diffhunks from a diff file
---@param diff string
function M.extract_diffhunks_from_diff(diff)
  local lines = vim.split(diff, "\n")
  local diffhunks = {} ---@type table<string, string>
  local current_diffhunk = {}
  local current_path ---@type string
  local state ---@type string
  for _, line in ipairs(lines) do
    if vim.startswith(line, "diff --git ") then
      if #current_diffhunk > 0 then
        diffhunks[current_path] = table.concat(current_diffhunk, "\n")
        current_diffhunk = {}
      end
      state = "diff"
    elseif vim.startswith(line, "index ") and state == "diff" then
      state = "index"
    elseif vim.startswith(line, "--- a/") and state == "index" then
      state = "fileA"
    elseif vim.startswith(line, "+++ b/") and state == "fileA" then
      current_path = string.sub(line, 7)
      state = "fileB"
    elseif vim.startswith(line, "@@") and state == "fileB" then
      state = "diffhunk"
      table.insert(current_diffhunk, line)
    elseif state == "diffhunk" then
      table.insert(current_diffhunk, line)
    end
  end
  return diffhunks
end

---Calculate valid comment ranges
---@param patch string?
function M.process_patch(patch)
  -- @@ -from,no-of-lines in the file before  +from,no-of-lines in the file after @@
  -- The no-of-lines values may not be immediately obvious.
  -- The 'before' value is the sum of the 3 lead context lines, the number of - lines, and the 3 trailing context lines
  -- The 'after' values is the sum of 3 lead context lines, the number of + lines and the 3 trailing lines.
  -- In some cases there are additional intermediate context lines which are also added to those numbers.
  -- So the total number of lines displayed is commonly neither of the no-of-lines values!

  if not patch then
    return
  end
  local hunks = {} ---@type string[]
  local left_ranges = {} ---@type [integer, integer][]
  local right_ranges = {} ---@type [integer, integer][]
  local hunk_strings = vim.split(patch:gsub("^@@", ""), "\n@@")
  for _, hunk in ipairs(hunk_strings) do
    local header = vim.split(hunk, "\n")[1]
    ---@type integer?, integer?, integer, integer, integer, integer
    local found, _, left_start, left_length, right_start, right_length =
      string.find(header, "^%s*%-(%d+),(%d+)%s+%+(%d+),(%d+)%s*@@")
    if found then
      table.insert(hunks, hunk)
      table.insert(left_ranges, { tonumber(left_start), math.max(left_start + left_length - 1, 0) })
      table.insert(right_ranges, { tonumber(right_start), math.max(right_start + right_length - 1, 0) })
    else
      ---@type integer?, integer?, integer, integer, integer
      found, _, left_start, left_length, right_start = string.find(header, "^%s*%-(%d+),(%d+)%s+%+(%d+)%s*@@")
      if found then
        right_length = right_start + 1
        table.insert(hunks, hunk)
        table.insert(left_ranges, { tonumber(left_start), math.max(left_start + left_length - 1, 0) })
        table.insert(right_ranges, { tonumber(right_start), math.max(right_start + right_length - 1, 0) })
      end
    end
  end
  return hunks, left_ranges, right_ranges
end

---calculate GitHub diffstat histogram bar
---@param stats { additions: integer, deletions: integer }
function M.diffstat(stats)
  -- round up to closest multiple of 5
  local total = stats.additions + stats.deletions
  if total == 0 then
    return {
      total = 0,
      additions = 0,
      deletions = 0,
      neutral = 5,
    }
  end
  local mod = total % 5
  local round = total - mod
  if mod > 0 then
    round = round + 5
  end
  -- calculate insertion to deletion ratio
  local unit = round / 5
  local additions = math.floor((0.5 + stats.additions) / unit)
  local deletions = math.floor((0.5 + stats.deletions) / unit)
  local neutral = 5 - additions - deletions
  return {
    total = total,
    additions = additions,
    deletions = deletions,
    neutral = neutral,
  }
end

---@param bufnr integer
---@param mark vim.api.keyset.get_extmark_item_by_id
function M.get_extmark_region(bufnr, mark)
  -- extmarks are placed on
  -- start line - 1 (except for line 0)
  -- end line + 2
  local start_line = mark[1] + 1
  if start_line == 1 then
    start_line = 0
  end
  local end_line = mark[3]["end_row"] - 2
  if start_line > end_line then
    end_line = start_line
  end
  -- Indexing is zero-based, end-exclusive, so adding 1 to end line
  local status, lines = pcall(vim.api.nvim_buf_get_lines, bufnr, start_line, end_line + 1, true)
  if status and lines then
    local text = vim.fn.join(lines, "\n")
    return start_line, end_line, text
  end
end

local fork_timeout = 5 * 60 * 1000

function M.fork_repo()
  local buffer = M.get_current_buffer()

  if not buffer or not buffer:isRepo() then
    return
  end
  M.info(string.format("Cloning %s. It can take a few minutes", buffer.repo))
  gh.run {
    args = { "repo", "fork", buffer.repo, "--clone=false" },
    timeout = fork_timeout,
    cb = function(stdout, stderr, status)
      -- gh reports a successful fork on stderr.
      local report = status == 0 and M.info or M.error
      report(vim.trim(stdout .. "\n" .. stderr))
    end,
  }
end

---For backward compatibility
M.notify = notify.notify
M.info = notify.info
M.error = notify.error

---@param cb fun(pr: PullRequest):nil
---@param on_early? fun(pr: PullRequest): nil
---@param on_error? fun(message: string): nil
function M.get_pull_request_for_current_branch(cb, on_early, on_error)
  local metadata_query = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      id
      number
      headRepository { nameWithOwner }
      headRefName
      headRefOid
      baseRefName
      baseRefOid
      changedFiles
      files(first: 100) {
        nodes {
          path
          viewerViewedState
        }
      }
    }
  }
}
]]
  local branch_query = [[
query($owner: String!, $name: String!, $ref: String!) {
  repository(owner: $owner, name: $name) {
    ref(qualifiedName: $ref) {
      associatedPullRequests(first: 10) {
        nodes {
          id
          number
          state
          baseRepository { nameWithOwner }
          headRepository { nameWithOwner }
          headRefName
          headRefOid
          baseRefName
          baseRefOid
          changedFiles
          files(first: 100) {
            nodes {
              path
              viewerViewedState
            }
          }
        }
      }
    }
  }
}
]]

  local function report_error(message)
    if on_error then
      on_error(message)
    else
      M.error(message)
    end
  end

  local function create_pull_request(obj, repo, head_repo, hostname)
    if type(obj) ~= "table" or type(obj.number) ~= "number" then
      return false
    end
    local PullRequest = require "octo.model.pull-request"
    local opts = {
      repo = repo,
      head_repo = head_repo,
      number = obj.number,
      id = obj.id,
      head_ref_name = obj.headRefName,
      hostname = hostname,
    }
    PullRequest.create_with_merge_base(opts, obj, cb, on_early, on_error)
    return true
  end

  local function load_pull_request_metadata(base_repo, number, id, head_repo, hostname)
    local owner, name = M.split_repo(base_repo)
    gh.api.graphql {
      query = metadata_query,
      F = { owner = owner, name = name, number = number },
      opts = {
        hostname = hostname,
        cb = function(output, stderr, status)
          if (status ~= nil and status ~= 0) or (stderr and not M.is_blank(stderr)) or M.is_blank(output) then
            report_error("Failed to fetch pull request metadata: " .. (stderr or "empty response"))
            return
          end
          local ok, response = pcall(vim.json.decode, output)
          local obj
          if ok and type(response) == "table" and type(response.data) == "table" then
            local repo_data = response.data.repository
            if type(repo_data) == "table" then
              obj = repo_data.pullRequest
            end
          end
          if type(obj) ~= "table" then
            report_error "Failed to decode pull request metadata"
            return
          end
          obj.id = id or obj.id
          local head_repository_name = type(obj.headRepository) == "table" and obj.headRepository.nameWithOwner or nil
          local resolved_head_repo = head_repository_name or head_repo or base_repo
          if not create_pull_request(obj, base_repo, resolved_head_repo, hostname) then
            report_error "Pull request metadata is incomplete"
          end
        end,
      },
    }
  end

  local function current_branch_head_repository()
    local branch = vim.trim(vim.fn.system { "git", "branch", "--show-current" })
    if branch == "" or vim.v.shell_error ~= 0 then
      return
    end
    local remote_name = vim.trim(vim.fn.system { "git", "config", "--get", "branch." .. branch .. ".remote" })
    if remote_name == "." then
      return
    end
    local remotes = M.parse_git_remote()
    local remote
    if remote_name == "" then
      remote = M.get_remote()
    else
      remote = remotes[remote_name]
      if
        (not remote or not remote.repo)
        and (remote_name:find("://", 1, true) or remote_name:match "^[^/]+@[^:]+:[^/]+/")
      then
        remote = M.parse_remote_url(remote_name, config.values.ssh_aliases)
      end
    end
    if not remote or not remote.repo then
      return
    end
    return branch, remote
  end

  local function choose_associated_pull_request(nodes, head_repo)
    if type(nodes) ~= "table" then
      return
    end
    local matching = {}
    local open = {}
    for _, pull_request in ipairs(nodes) do
      local candidate_head_repo = type(pull_request.headRepository) == "table"
          and pull_request.headRepository.nameWithOwner
        or nil
      if candidate_head_repo and M.repos_equal(candidate_head_repo, head_repo) and pull_request.headRefName then
        matching[#matching + 1] = pull_request
        if pull_request.state == "OPEN" then
          open[#open + 1] = pull_request
        end
      end
    end
    if #open == 1 then
      return open[1]
    end
    if #matching == 1 then
      return matching[1]
    end
  end

  local function fallback_to_gh_pr_view(hostname)
    gh.run {
      args = { "pr", "view", "--json", "id,number,headRepositoryOwner,headRepository,isCrossRepository,url" },
      -- gh infers the repository from the current directory, like get_remote_name.
      scope = { repo = M.get_remote_name() },
      cb = function(output, stderr, status)
        if (status ~= nil and status ~= 0) or M.is_blank(output) then
          report_error(stderr and not M.is_blank(stderr) and stderr or "No PR found for current branch")
          return
        end

        ---@class octo.PullRequestViewJson
        ---@field id string
        ---@field number integer
        ---@field headRepositoryOwner { login: string, name: string }
        ---@field headRepository { name: string }
        ---@field isCrossRepository boolean
        ---@field url string
        ---@type octo.PullRequestViewJson
        local ok, pr = pcall(vim.json.decode, output)
        if not ok or type(pr) ~= "table" or not pr.number then
          report_error "Failed to decode PR details for current branch"
          return
        end

        local base_repo
        if pr.isCrossRepository then
          local url_suffix = pr.url and pr.url:match "[^/]+/[^/]+/pull/%d+$"
          if not url_suffix then
            report_error "Failed to identify the base repository for current branch PR"
            return
          end
          local owner, name = url_suffix:match "^([^/]+)/([^/]+)/pull/%d+$"
          base_repo = owner and name and owner .. "/" .. name or nil
        else
          local head_owner = type(pr.headRepositoryOwner) == "table" and pr.headRepositoryOwner.login
          local head_name = type(pr.headRepository) == "table" and pr.headRepository.name
          base_repo = head_owner and head_name and head_owner .. "/" .. head_name or nil
        end
        if not base_repo then
          report_error "Failed to identify the repository for current branch PR"
          return
        end
        load_pull_request_metadata(base_repo, pr.number, pr.id, nil, hostname)
      end,
    }
  end

  local branch, head_repository = current_branch_head_repository()
  if not branch or not head_repository then
    fallback_to_gh_pr_view()
    return
  end

  local owner, name = M.split_repo(head_repository.repo)
  gh.api.graphql {
    query = branch_query,
    F = { owner = owner, name = name, ref = "refs/heads/" .. branch },
    opts = {
      hostname = head_repository.host,
      cb = function(output, stderr, status)
        if (status ~= nil and status ~= 0) or (stderr and not M.is_blank(stderr)) or M.is_blank(output) then
          fallback_to_gh_pr_view(head_repository.host)
          return
        end
        local ok, response = pcall(vim.json.decode, output)
        local nodes
        if ok and type(response) == "table" and type(response.data) == "table" then
          local repo_data = response.data.repository
          local ref = type(repo_data) == "table" and repo_data.ref or nil
          local connection = type(ref) == "table" and ref.associatedPullRequests or nil
          nodes = type(connection) == "table" and connection.nodes or nil
        end
        local pull_request = choose_associated_pull_request(nodes, head_repository.repo)
        local base_repository = pull_request and pull_request.baseRepository
        local base_repo = type(base_repository) == "table" and base_repository.nameWithOwner or nil
        if
          not pull_request
          or not base_repo
          or not create_pull_request(pull_request, base_repo, head_repository.repo, head_repository.host)
        then
          fallback_to_gh_pr_view(head_repository.host)
        end
      end,
    },
  }
end

---@param winnr integer
---@param bufnrs? integer[]
local function close_preview_window(winnr, bufnrs)
  vim.schedule(function()
    -- exit if we are in one of ignored buffers
    if bufnrs and vim.tbl_contains(bufnrs, vim.api.nvim_get_current_buf()) then
      return
    end

    local augroup = "preview_window_" .. winnr
    pcall(vim.api.nvim_del_augroup_by_name, augroup)
    pcall(vim.api.nvim_win_close, winnr, true)
  end)
end

--- Creates autocommands to close a preview window when events happen.
---
---@param events string[] list of events
---@param winnr integer window id of preview window
---@param bufnrs integer[] list of buffers where the preview window will remain visible
---@see autocmd-events
function M.close_preview_autocmd(events, winnr, bufnrs)
  local augroup = vim.api.nvim_create_augroup("preview_window_" .. winnr, {
    clear = true,
  })

  -- close the preview window when entered a buffer that is not
  -- the floating window buffer or the buffer that spawned it
  vim.api.nvim_create_autocmd("BufEnter", {
    group = augroup,
    callback = function()
      close_preview_window(winnr, bufnrs)
    end,
  })

  if #events > 0 then
    vim.api.nvim_create_autocmd(events, {
      buffer = bufnrs[2],
      callback = function()
        close_preview_window(winnr)
      end,
    })
  end
end

---@param login string
function M.get_user_id(login)
  local id = gh.api.graphql {
    query = queries.user,
    fields = { login = login },
    jq = ".data.user.id",
    opts = { mode = "sync", scope = "account" },
  }

  if id == "" then
    return
  end

  return id --[[@as string]]
end

---@param label string
function M.get_label_id(label)
  local buffer = M.get_current_buffer()
  if not buffer then
    M.error "Not in Octo buffer"
    return
  end

  local owner, name = M.split_repo(buffer.repo)
  local jq = ([[
    .data.repository.labels.nodes
    | map(select(.name == "{label}"))
    | .[0].id
  ]]):gsub("{label}", label)
  local id = gh.api.graphql {
    query = queries.repo_labels,
    fields = { owner = owner, name = name },
    jq = jq,
    opts = { mode = "sync", hostname = buffer.hostname },
  }
  if id == "" then
    return
  end

  return id
end

--- Generate maps from diffhunk line to code line:
---@param diffhunk string
function M.generate_position2line_map(diffhunk)
  local diffhunk_lines = vim.split(diffhunk, "\n")
  local diff_directive = diffhunk_lines[1]
  -- Unified diff headers omit ",1" for single-line ranges, e.g. "@@ -12 +12 @@".
  local left_offset, right_offset = string.match(diff_directive, "^@@%s*%-(%d+),?%d*%s%+(%d+),?%d*%s*@@")
  left_offset = tonumber(left_offset) or 0
  right_offset = tonumber(right_offset) or 0
  local right_side_lines = {} ---@type table<integer, integer>
  local left_side_lines = {} ---@type table<integer, integer>
  local right_side_line = right_offset
  local left_side_line = left_offset
  for i = 2, #diffhunk_lines do
    local line = diffhunk_lines[i]
    if vim.startswith(line, "+") then
      right_side_lines[i] = right_side_line
      right_side_line = right_side_line + 1
    elseif vim.startswith(line, "-") then
      left_side_lines[i] = left_side_line
      left_side_line = left_side_line + 1
    elseif not vim.startswith(line, "-") and not vim.startswith(line, "+") then
      right_side_lines[i] = right_side_line
      left_side_lines[i] = left_side_line
      right_side_line = right_side_line + 1
      left_side_line = left_side_line + 1
    end
  end
  ---@type { left_side_lines: table<integer, integer>, right_side_lines: table<integer, integer>, right_offset: integer, left_offset: integer }
  return {
    left_side_lines = left_side_lines,
    right_side_lines = right_side_lines,
    right_offset = right_offset,
    left_offset = left_offset,
  }
end

---Generates map from buffer line to diffhunk position
---@param diffhunk string
function M.generate_line2position_map(diffhunk)
  local map = M.generate_position2line_map(diffhunk)
  ---@type table<string, integer>, table<string, integer>
  local left_side_lines, right_side_lines = {}, {}
  for k, v in pairs(map.left_side_lines) do
    left_side_lines[tostring(v)] = k
  end
  for k, v in pairs(map.right_side_lines) do
    right_side_lines[tostring(v)] = k
  end
  ---@type { left_side_lines: table<string, integer>, right_side_lines: table<string, integer>, right_offset: integer, left_offset: integer }
  return {
    left_side_lines = left_side_lines,
    right_side_lines = right_side_lines,
    right_offset = map.right_offset,
    left_offset = map.left_offset,
  }
end

---Extract REST Id from comment
---@param comment_url string
function M.extract_rest_id(comment_url)
  if M.is_blank(comment_url) then
    return
  end
  local rest_id = ""
  local sep = "_r"
  for i in string.gmatch(comment_url, "([^" .. sep .. "]+)") do
    rest_id = i
  end
  return rest_id
end

--- Apply mappings to a buffer
---@param kind string
---@param bufnr? integer
function M.apply_mappings(kind, bufnr)
  local mappings = require "octo.mappings"
  local conf = config.values
  for action, value in pairs(conf.mappings[kind]) do
    if
      not M.is_blank(value)
      and not M.is_blank(action)
      and not M.is_blank(value.lhs)
      and not M.is_blank(mappings[action])
    then
      if M.is_blank(value.desc) then
        value.desc = ""
      end
      local mapping_opts = { silent = true, noremap = true, desc = value.desc }
      if bufnr then
        mapping_opts.buffer = bufnr
      end
      local mode = value.mode or "n"
      vim.keymap.set(mode, value.lhs, mappings[action], mapping_opts)
    end
  end
end

---Returns the starting and ending lines to be commented based on the calling context.
---@param calling_context "line" | "visual" | "motion"
---@return integer|nil, integer|nil
function M.get_lines_from_context(calling_context)
  ---@type integer|nil
  local line_number_start = nil
  ---@type integer|nil
  local line_number_end = nil
  if calling_context == "line" then
    line_number_start = vim.fn.line "."
    line_number_end = line_number_start
  elseif calling_context == "visual" then
    line_number_start = vim.fn.line "v"
    line_number_end = vim.fn.line "."
  elseif calling_context == "motion" then
    line_number_start = vim.fn.getpos("'[")[2]
    line_number_end = vim.fn.getpos("']")[2]
  end
  -- Ensure line_number_start is always <= line_number_end
  if line_number_start and line_number_end and line_number_start > line_number_end then
    local temp = line_number_start
    line_number_start = line_number_end
    line_number_end = temp
  end
  return line_number_start, line_number_end
end

---@param vim_mapping string
function M.convert_vim_mapping_to_fzf(vim_mapping)
  local fzf_mapping = string.gsub(vim_mapping, "<[cC]%-(.*)>", "ctrl-%1")
  fzf_mapping = string.gsub(fzf_mapping, "<[amAM]%-(.*)>", "alt-%1")
  return string.lower(fzf_mapping)
end

--- Logic to determine the state displayed for issue or PR
---@param isIssue boolean
---@param state octo.IssueState|octo.PullRequestState
---@param stateReason? octo.IssueStateReason
---@param isDraft? boolean
---@param isQueued? boolean whether the pull request is in a merge queue
---@return string
function M.get_displayed_state(isIssue, state, stateReason, isDraft, isQueued)
  if isIssue and state == "CLOSED" then
    return (not M.is_blank(stateReason) and stateReason) or state
  end

  if state == "CLOSED" or state == "MERGED" then
    return state
  end

  if isDraft then
    return "DRAFT"
  end

  if isQueued then
    return "QUEUED"
  end

  return state
end

--- @class EntryObject
--- @field state octo.IssueState
--- @field isDraft boolean
--- @field stateReason octo.IssueStateReason
--- @field isAnswered boolean
--- @field closed boolean

--- @class Entry
--- @field kind string
--- @field obj EntryObject

--- @class Icon
--- @field [1] string The icon
--- @field [2] string|nil The highlight group for the icon
--- @see octo.ui.colors for the available highlight groups

-- Symbols found with "Telescope symbols"
M.icons = {
  issue = {
    open = { " ", "OctoGreen" },
    closed = { " ", "OctoPurple" },
    not_planned = { " ", "OctoGrey" },
    duplicate = { " ", "OctoGrey" },
  },
  pull_request = {
    open = { " ", "OctoGreen" },
    draft = { " ", "OctoGrey" },
    queued = { " ", "OctoYellow" },
    merged = { " ", "OctoPurple" },
    closed = { " ", "OctoRed" },
  },
  discussion = {
    answered = { " ", "OctoPurple" },
    resolved = { " ", "OctoPurple" },
    outdated = { " ", "OctoGrey" },
    duplicate = { " ", "OctoGrey" },
  },
  notification = {
    issue = {
      unread = { " ", "OctoBlue" },
      read = { " ", "OctoGrey" },
    },
    pull_request = {
      unread = { " ", "OctoBlue" },
      read = { " ", "OctoGrey" },
    },
    discussion = {
      unread = { " ", "OctoBlue" },
      read = { " ", "OctoGrey" },
    },
    release = {
      unread = { " ", "OctoBlue" },
      read = { " ", "OctoGrey" },
    },
  },
  unknown = { " " },
}

--- Get the icon for issue or pull request entries
---@param entry Entry: The entry to get the icon for
---@return Icon: The icon for the entry
function M.get_issue_pr_icon(entry)
  local kind = entry.kind

  if kind == "issue" then
    local state = entry.obj.state
    local stateReason = entry.obj.stateReason

    if state == "OPEN" then
      return M.icons.issue.open
    elseif state == "CLOSED" and stateReason == "NOT_PLANNED" then
      return M.icons.issue.not_planned
    elseif state == "CLOSED" and stateReason == "DUPLICATE" then
      return M.icons.issue.duplicate
    elseif state == "CLOSED" then
      return M.icons.issue.closed
    end
  elseif kind == "pull_request" then
    local state = entry.obj.state
    local isDraft = entry.obj.isDraft

    if state == "MERGED" then
      return M.icons.pull_request.merged
    elseif state == "CLOSED" then
      return M.icons.pull_request.closed
    elseif isDraft then
      return M.icons.pull_request.draft
    elseif state == "OPEN" then
      return M.icons.pull_request.open
    end
  end

  return M.icons.unknown
end

--- Get the icon for discussion entries (for pickers)
---@param entry Entry: The entry to get the icon for
---@return Icon: The icon for the entry
function M.get_discussion_icon(entry)
  local closed = entry.obj.closed
  local isAnswered = entry.obj.isAnswered
  local stateReason = entry.obj.stateReason

  if not closed then
    return M.icons.notification.discussion.unread
  elseif isAnswered ~= vim.NIL and isAnswered then
    return M.icons.discussion.answered
  elseif stateReason == "RESOLVED" then
    return M.icons.discussion.resolved
  elseif stateReason == "OUTDATED" then
    return M.icons.discussion.outdated
  elseif stateReason == "DUPLICATE" then
    return M.icons.discussion.duplicate
  else
    return M.icons.discussion.answered
  end
end

--- Get the icon for any entry (notifications, etc.)
---@param entry Entry: The entry to get the icon for
---@return Icon: The icon for the entry
function M.get_icon(entry)
  local kind = entry.kind

  if kind == "issue" or kind == "pull_request" then
    return M.get_issue_pr_icon(entry)
  elseif kind == "discussion" then
    return M.get_discussion_icon(entry)
  end

  return M.icons.unknown
end

---@param url string
---@param register? string
function M.copy_url(url, register)
  register = register or "+"
  vim.fn.setreg(register, url, "c")
  local message = register ~= "+" and "(" .. register .. " register)" or "to the system clipboard (+ register)"
  M.info("Copied '" .. url .. "' " .. message)
end

---@param sha string
---@param register? string
function M.copy_sha(sha, register)
  register = register or "+"
  vim.fn.setreg(register, sha, "c")
  local message = register ~= "+" and "(" .. register .. " register)" or "to the system clipboard (+ register)"
  M.info("Copied SHA '" .. sha:sub(1, 7) .. "' " .. message)
end

---@param opts { prompt: string }
function M.input(opts)
  vim.fn.inputsave()
  local value = vim.fn.input(opts)
  vim.fn.inputrestore()

  return value
end

---@return OctoBuffer?
function M.get_current_buffer()
  local bufnr = vim.api.nvim_get_current_buf()
  return octo_buffers[bufnr]
end

---@return string?
function M.get_current_repo()
  local buffer = M.get_current_buffer()
  if buffer and buffer.repo then
    return buffer.repo
  end

  local review = require("octo.reviews").get_current_review()
  if review and review.pull_request and review.pull_request.repo then
    return review.pull_request.repo
  end

  if not M.cwd_is_git() then
    return
  end

  return M.get_remote_name()
end

---@param discussion octo.Discussion
function M.count_discussion_replies(discussion)
  local total_replies = 0
  for _, comment in ipairs(discussion.comments.nodes) do
    if type(comment) == "table" and comment ~= vim.NIL then
      local replies = comment.replies
      if type(replies) == "table" and replies ~= vim.NIL and type(replies.totalCount) == "number" then
        total_replies = total_replies + replies.totalCount
      end
    end
  end

  return total_replies
end

---@param msg string
function M.print_err(msg)
  vim.api.nvim_echo({ { msg } }, true, { err = true })
end

---@param tbl table<any, any>
---@param key any
---@return any
function M.pop_key(tbl, key)
  local value = tbl[key]
  tbl[key] = nil
  return value
end

---Insert text under the current cursor position
---@param text string
---@return nil
function M.put_text_under_cursor(text)
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor_pos = vim.api.nvim_win_get_cursor(0)
  vim.api.nvim_buf_set_lines(bufnr, cursor_pos[1], cursor_pos[1], false, vim.split(text, "\n"))
end

---@param data table
---@return string
local get_content_by_priority = function(data)
  local priority = { "root", "docs", "github" }
  for _, loc in ipairs(priority) do
    if not M.is_blank(data[loc]) and not M.is_blank(data[loc].text) then
      return data[loc].text
    end
  end
  return ""
end

---@param repo string Full name of repository
M.display_contributing_file = function(repo)
  local owner, name = M.split_repo(repo)
  gh.api.graphql {
    query = queries.contributing_file,
    F = { owner = owner, name = name },
    jq = ".data.repository",
    opts = {
      cb = gh.create_callback {
        success = function(data)
          data = vim.json.decode(data)
          local content = get_content_by_priority(data)

          if M.is_blank(content) then
            M.error("No CONTRIBUTING.md found for " .. repo)
            return
          end

          local _, bufnr = require("octo.ui.window").create_centered_float {
            header = "CONTRIBUTING.md",
            content = vim.split(content, "\n"),
          }

          vim.bo[bufnr].filetype = "markdown"
          vim.bo[bufnr].modifiable = false
          vim.bo[bufnr].readonly = true
        end,
      },
    },
  }
end

---Populate the Octo search command with options
---@param opts { include_current_repo: boolean, query: string? }
function M.create_base_search_command(opts)
  local cmd = ":Octo search "
  if opts.include_current_repo then
    local repo = M.get_remote_name()
    if repo ~= nil then
      cmd = cmd .. "repo:" .. repo .. " "
    else
      M.error "No remote found"
    end
  end
  if opts.query then
    cmd = cmd .. opts.query
  end

  vim.fn.feedkeys(vim.api.nvim_replace_termcodes(cmd, true, true, true), "n")
end

---Set a filetype from a file extension that GitHub reported. The value is untrusted, so it must
---never become part of an Ex command.
---@param bufnr integer
---@param extension string?
function M.set_filetype_from_extension(bufnr, extension)
  if type(extension) == "string" then
    -- Vim rejects values that cannot be a filetype.
    pcall(vim.api.nvim_set_option_value, "filetype", (extension:gsub("^%.", "")), { buf = bufnr })
  end
end

---@param str string
---@return string
function M.title_case(str)
  return (str:gsub("(%a)([%w_'.]*)", function(first, rest)
    return first:upper() .. rest:lower()
  end))
end

---@param str string
---@return string
function M.remove_underscore(str)
  return (str:gsub("_", " "))
end

return M
