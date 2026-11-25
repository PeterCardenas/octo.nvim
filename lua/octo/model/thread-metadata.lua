local M = {}

---@class ThreadMetadata
---@field threadId string
---@field replyTo string
---@field replyToRest string?
---@field reviewId string
---@field path string
---@field line number
---@field diffSide? string
---@field commitOid? string
---@field bufferStartLine? integer
---@field bufferEndLine? integer
---@field subjectType? octo.SubjectType
local ThreadMetadata = {}
ThreadMetadata.__index = ThreadMetadata

---ThreadMetadata constructor.
---@return ThreadMetadata
function ThreadMetadata:new(opts)
  ---@type ThreadMetadata
  local this = {
    threadId = opts.threadId,
    replyTo = opts.replyTo,
    replyToRest = opts.replyToRest,
    reviewId = opts.reviewId,
    path = opts.path,
    line = opts.line,
    diffSide = opts.diffSide,
    commitOid = opts.commitOid,
    subjectType = opts.subjectType,
  }
  setmetatable(this, self)
  return this
end

M.ThreadMetadata = ThreadMetadata

return M
