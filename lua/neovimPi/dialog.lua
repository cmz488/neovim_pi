-- 扩展原生弹窗的入口：select、confirm、input、editor 交给队列与浮窗，其余交给界面模块
local queue = require("neovimPi.dialogQueue")
local M = {}

local DIALOG_METHODS = { select = true, confirm = true, input = true, editor = true }

--- 处理 extension_ui_request；需要用户回应的排队，提示类界面交给 ui。
--- 排队、隐藏与历史载入都不重置期限。
---@param session table
---@param process table
---@param record table
function M.request(session, process, record)
    -- 通知、状态、组件、标题与编辑器写入不等待回答，交给界面模块
    if not DIALOG_METHODS[record.method] then
        require("neovimPi.ui").request(session, process, record)
        return
    end
    queue.request(session, process, record)
end

-- 生命周期操作直接沿用队列入口，外部调用方式保持不变。
M.show_current = queue.show_current
M.show_next = queue.show_next
M.hide = queue.hide
M.reset = queue.reset
M.pending = queue.pending

return M
