---@diagnostic disable
local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
local gh = require "octo.gh"
local headers = require "octo.gh.headers"
local writers = require "octo.ui.writers"
local previewers = require "telescope.previewers"
local ts_utils = require "telescope.utils"
local notifications = require "octo.notifications"
local defaulter = ts_utils.make_default_callable
local workflow_runs_previewer = require("octo.workflow_runs").previewer

local vim = vim

local discussion = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      local bufnr = self.state.bufnr

      if not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end

      if self.state.bufname == entry.value and vim.api.nvim_buf_line_count(bufnr) ~= 1 then
        return
      end

      local number = entry.value
      require("octo").load_preview(entry.repo, "discussion", number, nil, function(obj, is_cached)
        if not vim.api.nvim_buf_is_valid(bufnr) then
          return
        end
        writers.discussion_preview(obj, bufnr)
        require("octo").set_cached_indicator(bufnr, is_cached)
      end)
    end,
  }
end)

local issue = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      local bufnr = self.state.bufnr

      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(bufnr) == 1 then
        local number = entry.value
        local octo = require "octo"
        local function render_preview(obj, is_cached)
          if not vim.api.nvim_buf_is_loaded(bufnr) then
            return
          end
          writers.issue_preview(obj, bufnr)
          octo.set_cached_indicator(bufnr, is_cached)
        end
        if entry.kind == "pull" or entry.kind == "pull_request" then
          octo.load_pull_preview(entry.repo, number, nil, render_preview)
        else
          octo.load_preview(entry.repo, entry.kind, number, nil, render_preview)
        end
      end
    end,
  }
end)

--- Supports Issues, Pull Requests, and Discussions
local notification = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      local bufnr = self.state.bufnr

      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(bufnr) == 1 then
        opts.preview_fn(bufnr, entry)
      end
    end,
  }
end)

local gist = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      local bufnr = self.state.bufnr
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(bufnr) == 1 then
        local file = entry.gist.files[1]
        if file.text then
          vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.split(file.text, "\n"))
        else
          vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, entry.gist.description)
        end
        require("octo.utils").set_filetype_from_extension(bufnr, file.extension)
      end
    end,
  }
end)

local commit = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    keep_last_buf = true,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(self.state.bufnr) == 1 then
        local lines = {}
        vim.list_extend(lines, { string.format("Commit: %s", entry.value) })
        vim.list_extend(lines, { string.format("Author: %s", entry.author) })
        vim.list_extend(lines, { string.format("Date: %s", entry.date) })
        vim.list_extend(lines, { "" })
        vim.list_extend(lines, vim.split(entry.msg, "\n"))
        vim.list_extend(lines, { "" })
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)

        local bufnr = self.state.bufnr
        gh.api.get {
          "/repos/{repo}/commits/{sha}",
          format = { repo = opts.repo, sha = entry.value },
          paginate = true,
          opts = {
            hostname = opts.hostname,
            headers = { headers.diff },
            cb = function(output, stderr, status)
              if not vim.api.nvim_buf_is_valid(bufnr) then
                return
              end
              local diff = status == 0 and output or "Failed to read commit: " .. (stderr or "")
              vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, vim.split(diff, "\n"))
              vim.bo[bufnr].filetype = "diff"
              vim.api.nvim_buf_add_highlight(bufnr, -1, "OctoDetailsLabel", 0, 0, string.len "Commit:")
              vim.api.nvim_buf_add_highlight(bufnr, -1, "OctoDetailsLabel", 1, 0, string.len "Author:")
              vim.api.nvim_buf_add_highlight(bufnr, -1, "OctoDetailsLabel", 2, 0, string.len "Date:")
            end,
          },
        }
      end
    end,
  }
end, {})

local changed_files = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    keep_last_buf = true,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(self.state.bufnr) == 1 then
        local diff = entry.change.patch
        if diff then
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.split(diff, "\n"))
          vim.bo[self.state.bufnr].filetype = "diff"
        end
      end
    end,
  }
end, {})

local review_thread = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      local bufnr = self.state.bufnr
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(bufnr) == 1 then
        local buffer = OctoBuffer:new {
          bufnr = bufnr,
        }
        buffer:configure()
        writers.write_threads(bufnr, { entry.thread })
        vim.api.nvim_buf_call(bufnr, function()
          vim.cmd [[setlocal foldmethod=manual]]
          vim.cmd [[normal! zR]]
        end)
      end
    end,
  }
end, {})

local issue_template = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(self.state.bufnr) == 1 then
        local template = entry.template.body
        if template then
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.split(template, "\n"))
          vim.bo[self.state.bufnr].filetype = "markdown"
        end
      end
    end,
  }
end, {})

local workflow_runs = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    define_preview = workflow_runs_previewer,
  }
end, {})

local release = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(self.state.bufnr) == 1 then
        local data = entry.obj
        if data then
          gh.release.view {
            data.tagName,
            repo = data.repo,
            json = "body",
            jq = ".body",
            opts = {
              cb = gh.create_callback {
                success = function(body)
                  vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.split(body, "\n"))
                  --- wrap lines
                  vim.api.nvim_set_option_value("filetype", "markdown", {
                    scope = "local",
                    buf = self.state.bufnr,
                  })
                end,
              },
            },
          }
        end
      end
    end,
  }
end, {})

local comment_edit = defaulter(function(opts)
  return previewers.new_buffer_previewer {
    title = opts.preview_title,
    get_buffer_by_name = function(_, entry)
      return entry.value
    end,
    define_preview = function(self, entry)
      if self.state.bufname ~= entry.value or vim.api.nvim_buf_line_count(self.state.bufnr) == 1 then
        local edit = entry.obj
        if edit and edit.diff and edit.diff ~= vim.NIL and edit.diff ~= "" then
          vim.api.nvim_buf_set_lines(
            self.state.bufnr,
            0,
            -1,
            false,
            vim.split(edit.diff:gsub("\r\n", "\n"):gsub("\r", "\n"), "\n")
          )
          vim.api.nvim_set_option_value("filetype", "diff", { scope = "local", buf = self.state.bufnr })
        else
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, { "(no diff available)" })
        end
      end
    end,
  }
end, {})

return {
  workflow_runs = workflow_runs,
  discussion = discussion,
  issue = issue,
  gist = gist,
  commit = commit,
  changed_files = changed_files,
  review_thread = review_thread,
  issue_template = issue_template,
  notification = notification,
  release = release,
  comment_edit = comment_edit,
}
