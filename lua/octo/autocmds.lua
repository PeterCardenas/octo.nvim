local vim = vim
local config = require "octo.config"

local create = vim.api.nvim_create_augroup
local define = vim.api.nvim_create_autocmd

local M = {}

create("octobuffer_autocmds", { clear = false })

function M.setup()
  create("octo_autocmds", { clear = true })

  define({ "BufEnter" }, {
    group = "octo_autocmds",
    pattern = { "octo://*" },
    callback = function()
      require("octo").configure_octo_buffer()
    end,
  })

  if config.values.use_local_fs then
    define({ "BufEnter" }, {
      group = "octo_autocmds",
      pattern = { "*" },
      callback = function()
        local current_buffer = vim.api.nvim_buf_get_name(0)
        if not current_buffer:match "^octo://" then
          require("octo").update_layout_for_current_file()
        end
      end,
    })
  end

  define({ "BufUnload" }, {
    group = "octo_autocmds",
    pattern = { "octo://*" },
    callback = function(ev)
      require("octo").invalidate_load(ev.buf)
    end,
  })

  define({ "BufFilePost" }, {
    group = "octo_autocmds",
    pattern = { "*" },
    callback = function(ev)
      require("octo").invalidate_load(ev.buf)
    end,
  })

  define({ "BufDelete", "BufWipeout" }, {
    group = "octo_autocmds",
    pattern = { "octo://*" },
    callback = function(ev)
      require("octo").invalidate_load(ev.buf)
      require("octo.polling").untrack_buffer(ev.buf)
      -- Explicitly remove the vim.on_key callback for details fold arrow updates
      local on_key_ns = vim.api.nvim_create_namespace("octo_details_on_key_" .. ev.buf)
      vim.on_key(nil, on_key_ns)
      _G.octo_buffers[ev.buf] = nil
    end,
  })

  define({ "BufReadCmd" }, {
    group = "octo_autocmds",
    pattern = { "octo://*" },
    callback = function(ev)
      require("octo").load_buffer { bufnr = ev.buf, discard_local_changes = vim.v.cmdbang == 1 }
    end,
  })
  define({ "BufWriteCmd" }, {
    group = "octo_autocmds",
    pattern = { "octo://*" },
    callback = function()
      require("octo").save_buffer()
    end,
  })
  define({ "CursorHold" }, {
    group = "octo_autocmds",
    pattern = { "*" },
    callback = function()
      require("octo").on_cursor_hold()
    end,
  })
  if config.values.reviews.auto_show_threads then
    define({ "CursorMoved" }, {
      group = "octo_autocmds",
      pattern = { "*" },
      callback = function()
        require("octo.reviews.thread-panel").show_review_threads(false)
      end,
    })
  end
  define({ "TabClosed" }, {
    group = "octo_autocmds",
    pattern = { "*" },
    callback = function()
      require("octo.reviews").cleanup_closed_tab(tonumber(vim.fn.expand "<afile>"))
    end,
  })
  define({ "TabEnter" }, {
    group = "octo_autocmds",
    pattern = { "*" },
    callback = function()
      require("octo.reviews").on_tab_enter()
    end,
  })
  define({ "TabLeave" }, {
    group = "octo_autocmds",
    pattern = { "*" },
    callback = function()
      require("octo.reviews").on_tab_leave()
    end,
  })
  define({ "WinLeave" }, {
    group = "octo_autocmds",
    pattern = { "*" },
    callback = function()
      require("octo.reviews").on_win_leave()
    end,
  })
end

function M.update_signs(bufnr)
  -- Clear existing sign-update autocommands for this buffer to prevent
  -- duplication across configure() calls (e.g. :e triggers both
  -- create_buffer and BufEnter, each calling configure()).
  pcall(vim.api.nvim_clear_autocmds, { group = "octobuffer_autocmds", buffer = bufnr })

  define({ "TextChanged", "TextChangedI" }, {
    group = "octobuffer_autocmds",
    buffer = bufnr,
    callback = function()
      require("octo").render_signs()
    end,
  })
end

return M
