local gh = require "octo.gh"
local utils = require "octo.utils"

local vim = vim

local M = {}

--[[
Opens a url in your default browser, bypassing gh.

@param url The url to open.
]]
---@param url string
function M.open_in_browser_raw(url)
  local os_name = vim.uv.os_uname().sysname
  local is_windows = vim.uv.os_uname().version:match "Windows"
  -- Tag names and query strings may contain characters the shell would interpret.
  local quoted_url = "'" .. url:gsub("'", "%%27") .. "'"

  if os_name == "Darwin" then
    os.execute("open " .. quoted_url)
  elseif os_name == "Linux" then
    os.execute("xdg-open " .. quoted_url)
  elseif is_windows then
    os.execute("start " .. url)
  end
end

---@param number integer|string
---@param owner string
local function open_project_in_browser(number, owner)
  -- Whether the owner is a user or an organization changes the URL, so gh has to look it up.
  gh.project.view {
    number,
    owner = owner,
    format = "json",
    jq = ".url",
    opts = { cb = gh.create_callback { success = M.open_in_browser_raw } },
  }
end

---@param kind? "issue"|"pull_request"|"discussion"|"repo"|"gist"|"project"|"workflow_run"|"release"
---@param repo? string|{ url: string }
---@param number? integer|string
---@param hostname? string host of the repository, defaults to the one of the current directory
function M.open_in_browser(kind, repo, number, hostname)
  local remote = hostname or utils.get_remote_host()
  if not remote then
    utils.error "Cannot find repo remote host"
    return
  end

  if not kind and not repo then
    local buffer = utils.get_current_buffer()
    if not buffer then
      repo = utils.get_remote_name()
      if not repo then
        utils.error "No remote repository found"
        return
      end
      kind = "repo"
    elseif buffer:isDiscussion() then
      M.open_in_browser_raw(buffer:discussion().url)
      return
    else
      remote = buffer.hostname or remote
      repo = buffer.repo
      number = buffer.number
      if buffer:isPullRequest() then
        kind = "pull_request"
      elseif buffer:isIssue() then
        kind = "issue"
      elseif buffer:isRepo() then
        kind = "repo"
      elseif buffer:isRelease() then
        kind = "release"
        number = buffer:release().tagName
      end
    end
  end

  -- These pages have predictable URLs, so opening them needs neither gh nor an account.
  if kind == "pr" or kind == "pull_request" then
    M.open_in_browser_raw(string.format("https://%s/%s/pull/%d", remote, repo, number))
  elseif kind == "issue" then
    M.open_in_browser_raw(string.format("https://%s/%s/issues/%d", remote, repo, number))
  elseif kind == "repo" then
    assert(repo, "repo is required")
    M.open_in_browser_raw(type(repo) == "table" and repo.url or string.format("https://%s/%s", remote, repo))
  elseif kind == "gist" then
    local gists = remote:lower() == "github.com" and "https://gist.github.com" or "https://" .. remote .. "/gist"
    M.open_in_browser_raw(gists .. "/" .. number)
  elseif kind == "project" then
    open_project_in_browser(number --[[@as integer|string]], repo --[[@as string]])
  elseif kind == "workflow_run" then
    M.open_in_browser_raw(
      string.format("https://%s/%s/actions/runs/%s", remote, repo or utils.get_remote_name(), number)
    )
  elseif kind == "release" then
    local tag = vim.uri_encode(tostring(number), "rfc2396")
    M.open_in_browser_raw(string.format("https://%s/%s/releases/tag/%s", remote, repo, tag))
  end
end

local function open_file_if_found(path, line)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type then
    utils.open_name("edit", path)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    return true
  end
  return false
end

function M.go_to_file()
  local bufnr = vim.api.nvim_get_current_buf()
  ---@type string?
  local path = ""
  local line = vim.api.nvim_win_get_cursor(0)[1]
  if utils.in_diff_window(bufnr) then
    _, path = utils.get_split_and_path(bufnr)
  else
    local buffer = octo_buffers[bufnr]
    if not buffer then
      return
    end
    if not buffer:isPullRequest() then
      return
    end
    local _thread = buffer:get_thread_at_cursor()
    path, line = _thread.path, _thread.line
  end
  local result = open_file_if_found(utils.path_join { vim.fn.getcwd(), path }, line)
  if not result then
    local cmd = "git rev-parse --show-toplevel"
    local git_root = vim.fn.system(cmd):gsub("\n", "")
    result = open_file_if_found(utils.path_join { git_root, path }, line)
  end
  if not result then
    utils.error "Cannot find file in CWD or git path"
  end
end

function M.go_to_issue()
  local repo, number = utils.extract_issue_at_cursor(utils.get_current_repo())
  if not repo or not number then
    return
  end
  utils.open_buffer(repo, number)
end

function M.next_comment()
  local buffer = utils.get_current_buffer()
  if buffer and buffer.kind then
    local cursor = vim.api.nvim_win_get_cursor(0)
    local current_line = cursor[1]
    local lines = utils.get_sorted_comment_lines(buffer.bufnr)
    if not buffer:isReviewThread() then
      -- skil title and body
      lines = utils.tbl_slice(lines, 3, #lines)
    end
    if not lines or not current_line then
      return
    end

    if #lines == 0 then
      return
    end

    ---@type integer?
    local target
    if current_line < lines[1] + 1 then
      -- go to first comment
      target = lines[1] + 1
    elseif current_line > lines[#lines] + 1 then
      -- do not move
      target = current_line - 1
    else
      for i = #lines, 1, -1 do
        if current_line >= lines[i] + 1 then
          target = lines[i + 1] + 1
          break
        end
      end
    end
    vim.api.nvim_win_set_cursor(0, { target + 1, cursor[2] })
  end
end

function M.prev_comment()
  local buffer = utils.get_current_buffer()
  if buffer and buffer.kind then
    local cursor = vim.api.nvim_win_get_cursor(0)
    local current_line = cursor[1]
    local lines = utils.get_sorted_comment_lines(buffer.bufnr)
    lines = utils.tbl_slice(lines, 3, #lines)
    if not lines or not current_line then
      return
    end

    if #lines == 0 then
      return
    end

    ---@type integer?
    local target
    if current_line > lines[#lines] + 2 then
      -- go to last comment
      target = lines[#lines] + 1
    elseif current_line <= lines[1] + 2 then
      -- do not move
      target = current_line - 1
    else
      for i = 1, #lines, 1 do
        if current_line <= lines[i] + 2 then
          target = lines[i - 1] + 1
          break
        end
      end
    end
    vim.api.nvim_win_set_cursor(0, { target + 1, cursor[2] })
  end
end

return M
