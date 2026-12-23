---@diagnostic disable
local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
local notifications = require "octo.notifications"
local builtin = require "fzf-lua.previewer.builtin"
local gh = require "octo.gh"
local headers = require "octo.gh.headers"
local queries = require "octo.gh.queries"
local utils = require "octo.utils"
local writers = require "octo.ui.writers"
local config = require "octo.config"

local M = {}

---Inherit from the "buffer_or_file" previewer
---@class octo.fzf-lua.Previewer : fzf-lua.previewer.BufferOrFile
M.bufferPreviewer = builtin.buffer_or_file:extend()

function M.bufferPreviewer:new(o, opts, fzf_win)
  M.bufferPreviewer.super.new(self, o, opts, fzf_win)
  setmetatable(self, M.bufferPreviewer)
  -- self.title = true
  return self
end

function M.bufferPreviewer:parse_entry(entry_str)
  -- Assume an arbitrary entry in the format of 'file:line'
  local path, line = entry_str:match "([^:]+):?(.*)"
  return {
    path = path,
    line = tonumber(line) or 1,
    col = 1,
  }
end

-- Disable line numbering and word wrap
function M.bufferPreviewer:gen_winopts()
  local new_winopts = {
    wrap = false,
    number = false,
  }
  return vim.tbl_extend("force", self.winopts, new_winopts)
end

function M.bufferPreviewer:update_border(title)
  self.win:update_preview_title(title)
  self.win:update_preview_scrollbar()
end

function M.issue(formatted_issues, title)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    self.title = title or "Issues"
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_issues[entry_str]

    local number = entry.value
    local octo = require "octo"
    local function render_preview(obj, is_cached)
      if self.preview_bufnr ~= tmpbuf or not vim.api.nvim_buf_is_valid(tmpbuf) then
        return
      end
      if entry.kind == "discussion" then
        writers.discussion_preview(obj, tmpbuf)
      else
        writers.issue_preview(obj, tmpbuf)
      end
      octo.set_cached_indicator(tmpbuf, is_cached)
    end
    if entry.kind == "pull" or entry.kind == "pull_request" then
      octo.load_pull_preview(entry.repo, number, nil, render_preview)
    else
      octo.load_preview(entry.repo, entry.kind, number, nil, render_preview)
    end

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.ordinal)
  end

  return previewer
end

---@param search_type? "ISSUE"|"DISCUSSION"|"REPOSITORY"
function M.search(search_type)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    local TITLES = {
      ISSUE = "Issues",
      DISCUSSION = "Discussions",
      REPOSITORY = "Repositories",
    }
    self.title = TITLES[search_type] or "unknown"
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local match = string.gmatch(entry_str, "[^%s]+")
    local kind = match()
    local owner = match()
    local name = match()
    local number = tonumber(match())

    local repo = owner .. "/" .. name
    local octo = require "octo"
    local function render_preview(obj, is_cached)
      if self.preview_bufnr ~= tmpbuf or not vim.api.nvim_buf_is_valid(tmpbuf) then
        return
      end
      if kind == "discussion" then
        writers.discussion_preview(obj, tmpbuf)
      else
        writers.issue_preview(obj, tmpbuf)
      end
      vim.b[tmpbuf].bufpath =
        string.format("octo://%s/%s/%s/%s", owner, name, kind == "pull_request" and "pull" or kind, number)
      vim.bo[tmpbuf].filetype = "octo"
      octo.set_cached_indicator(tmpbuf, is_cached)
    end
    if kind == "pull" or kind == "pull_request" then
      octo.load_pull_preview(repo, number, nil, render_preview)
    else
      octo.load_preview(repo, kind, number, nil, render_preview)
    end

    self:set_preview_buf(tmpbuf)
    -- self:update_border(number.." "..description)
    self.win:update_preview_scrollbar()
  end

  return previewer
end

---@param formatted_commits table<string, table>
---@param repo string
---@param hostname? string
function M.commit(formatted_commits, repo, hostname)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_commits[entry_str]

    local lines = {}
    vim.list_extend(lines, { string.format("Commit: %s", entry.value) })
    vim.list_extend(lines, { string.format("Author: %s", entry.author) })
    vim.list_extend(lines, { string.format("Date: %s", entry.date) })
    vim.list_extend(lines, { "" })
    vim.list_extend(lines, vim.split(entry.msg, "\n"))
    vim.list_extend(lines, { "" })

    vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, lines)
    vim.bo[tmpbuf].filetype = "git"
    vim.api.nvim_buf_add_highlight(tmpbuf, -1, "OctoDetailsLabel", 0, 0, string.len "Commit:")
    vim.api.nvim_buf_add_highlight(tmpbuf, -1, "OctoDetailsLabel", 1, 0, string.len "Author:")
    vim.api.nvim_buf_add_highlight(tmpbuf, -1, "OctoDetailsLabel", 2, 0, string.len "Date:")

    gh.api.get {
      "/repos/{repo}/commits/{sha}",
      format = { repo = repo, sha = entry.value },
      paginate = true,
      opts = {
        hostname = hostname,
        headers = { headers.diff },
        cb = function(output, stderr, status)
          if self.preview_bufnr ~= tmpbuf or not vim.api.nvim_buf_is_valid(tmpbuf) then
            return
          end
          local diff = status == 0 and output or "Failed to read commit: " .. (stderr or "")
          vim.api.nvim_buf_set_lines(tmpbuf, #lines, -1, false, vim.split(diff, "\n"))
        end,
      },
    }

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.ordinal)
  end

  return previewer
end

function M.changed_files(formatted_files)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_files[entry_str]

    local diff = entry.change.patch
    if diff then
      vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, vim.split(diff, "\n"))
      vim.bo[tmpbuf].filetype = "git"
    end

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.ordinal)
  end

  return previewer
end

function M.review_thread(formatted_threads)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_threads[entry_str]

    local buffer = OctoBuffer:new {
      bufnr = tmpbuf,
    }
    buffer:configure()
    buffer:render_threads { entry.thread }
    vim.api.nvim_buf_call(tmpbuf, function()
      vim.cmd [[setlocal foldmethod=manual]]
      vim.cmd [[normal! zR]]
    end)

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.ordinal)
  end

  return previewer
end

function M.gist(formatted_gists)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()

    local entry = formatted_gists[entry_str]

    local file = entry.gist.files[1]
    if file.text then
      vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, vim.split(file.text, "\n"))
    else
      vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, entry.gist.description)
    end
    utils.set_filetype_from_extension(tmpbuf, file.extension)

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.gist.description)
  end

  return previewer
end

function M.repo(formatted_repos)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_repos[entry_str]

    local repo_name_owner = vim.split(entry_str, " ")[1]
    local owner, name = utils.split_repo(repo_name_owner)

    local buffer = OctoBuffer:new {
      bufnr = tmpbuf,
      repo = repo_name_owner,
    }
    buffer.kind = "repo"
    buffer:configure()

    local function cb(output, _)
      -- when the entry changes `preview_bufnr` will also change (due to `set_preview_buf`)
      -- and `tmpbuf` within this context is already cleared and invalidated
      if self.preview_bufnr == tmpbuf and vim.api.nvim_buf_is_valid(tmpbuf) then
        local resp = vim.json.decode(output)
        buffer.node = resp.data.repository
        buffer.kind = "repo"
        buffer:render_repo()
      end
    end
    gh.api.graphql {
      query = queries.repository,
      f = { owner = owner, name = name },
      paginate = true,
      jq = ".",
      opts = { cb = cb },
    }
    self:set_preview_buf(tmpbuf)

    ---@type string, string
    local stargazer, fork
    if config.values.picker_config.use_emojis then
      stargazer = string.format("💫: %s", utils.format_large_int(entry.repo.stargazerCount))
      fork = string.format("🔱: %s", utils.format_large_int(entry.repo.forkCount))
    else
      stargazer = string.format("s: %s", utils.format_large_int(entry.repo.stargazerCount))
      fork = string.format("f: %s", utils.format_large_int(entry.repo.forkCount))
    end
    self:update_border(string.format("%s (%s, %s)", repo_name_owner, stargazer, fork))
  end

  return previewer
end

function M.issue_template(formatted_templates)
  ---@type octo.fzf-lua.Previewer
  local previewer = M.bufferPreviewer:extend()

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_templates[entry_str]
    local template = entry.template.body

    if template then
      vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, vim.split(template, "\n"))
      vim.bo[tmpbuf].filetype = "markdown"
    end

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.value)
    self.win:update_preview_scrollbar()
  end

  return previewer
end

---@param formatted_notifications table<string, octo.NotificationEntry>
---@param cached_notification_infos table<string, any>
---@return fzf-lua.previewer.BufferOrFile
function M.notifications(formatted_notifications, cached_notification_infos)
  local previewer = M.bufferPreviewer:extend() ---@type fzf-lua.previewer.BufferOrFile

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer() ---@type integer
    local entry = formatted_notifications[entry_str]
    local number = entry.value
    local owner, name = utils.split_repo(entry.repo)
    local kind = entry.kind
    local preview_inner = notifications.get_preview_fn(kind)
    ---@param bufnr integer
    local function preview(obj, bufnr)
      preview_inner(obj, bufnr)
      vim.b[bufnr].bufpath =
        string.format("octo://%s/%s/%s", entry.repo, entry.kind == "pull_request" and "pull" or entry.kind, number)
    end
    local cached_notification = cached_notification_infos[entry.ordinal]

    if cached_notification then
      preview(cached_notification, tmpbuf)
      require("octo").set_cached_indicator(tmpbuf, true)
    end

    notifications.fetch_preview(owner, name, number, kind, function(obj, is_cached)
      cached_notification_infos[entry.ordinal] = obj
      if self.preview_bufnr == tmpbuf and vim.api.nvim_buf_is_valid(tmpbuf) then
        preview(obj, tmpbuf)
        require("octo").set_cached_indicator(tmpbuf, is_cached == true)
      end
    end)
    self:set_preview_buf(tmpbuf)
    self:update_border(entry.value)
    self.win:update_preview_scrollbar()
  end

  return previewer
end

function M.workflow_run(formatted_runs)
  local previewer = M.bufferPreviewer:extend() ---@type fzf-lua.previewer.BufferOrFile

  function previewer:new(o, opts, fzf_win)
    M.bufferPreviewer.super.new(self, o, opts, fzf_win)
    setmetatable(self, previewer)
    return self
  end

  function previewer:populate_preview_buf(entry_str)
    local tmpbuf = self:get_tmp_buffer()
    local entry = formatted_runs[entry_str]

    local wf_module = require "octo.workflow_runs"
    wf_module.previewer({ state = { bufnr = tmpbuf } }, { value = { id = entry.id } })

    self:set_preview_buf(tmpbuf)
    self:update_border(entry.display)
  end

  return previewer
end

return M
