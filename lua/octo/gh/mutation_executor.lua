--- Runs every request that is not proven to be a read: exactly once, as gh's active account.
--- It must only ever depend on the transport. scripts/lint_gh_gateway.lua rejects any other
--- require, so account resolution cannot reach a mutation.
local transport = require "octo.gh.transport"

local M = {}

---@param request octo.gh.Request
---@param callback fun(stdout: string, stderr: string, status: integer)
function M.execute(request, callback)
  local hostname = request.args[1] == "api" and transport.resolve_hostname(request.hostname) or nil
  transport.run(request, hostname, transport.active_env(), callback)
end

return M
