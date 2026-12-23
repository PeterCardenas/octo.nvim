--- Runs git. The program is fixed here so that callers cannot launch anything else.
local _, Job = pcall(require, "plenary.job")

local M = {}

---@param args string[]
---@return string[] stdout lines
---@return string stderr
function M.run(args)
  ---@diagnostic disable-next-line: missing-fields
  local job = Job:new { command = "git", args = args, cwd = vim.fn.getcwd() }
  job:sync()
  return job:result(), table.concat(job:stderr_result(), "\n")
end

---@param args string[]
---@param callback fun(stdout: string[])
function M.start(args, callback)
  ---@diagnostic disable-next-line: missing-fields
  Job:new({
    enable_recording = true,
    command = "git",
    args = args,
    on_exit = vim.schedule_wrap(function(job)
      callback(job:result())
    end),
  }):start()
end

return M
