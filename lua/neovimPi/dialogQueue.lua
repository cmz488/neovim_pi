-- 扩展请求的生命周期：期限、排队、ID 去重与唯一答复；窗口交给 dialogView
local rpc = require("neovimPi.rpc")
local view = require("neovimPi.dialogView")
local M = {}

--- 单调时钟（毫秒）：直接读 hrtime，不受 uv.now() 的事件循环缓存影响。
--- 请求期限只按它计算，排队、显示与答复前复核都用同一个时钟。
local function now()
    return vim.uv.hrtime() / 1e6
end

local expire -- 期限到了的收尾；答复前复核也要用

--- 每个会话的弹窗状态：待显示队列与当前请求。
---@param session table
---@return table
local function state(session)
    session.dialog = session.dialog or { queue = {}, current = nil }
    return session.dialog
end

--- 同一个进程内按请求 ID 去重；进程重启后新表，ID 可以复用。
---@param process table
---@return table
local function seen(process)
    process.dialog_seen = process.dialog_seen or {}
    return process.dialog_seen
end

--- 取当前项目的面板是否可见；没有面板模块时视为可见。
---@param session table
---@return boolean
local function panel_visible(session)
    local ok, panel = pcall(require, "neovimPi.panel")
    if not ok then return true end
    return panel.visible(session) ~= nil
end

local function stop_timer(request)
    if not request.timer then return end
    local timer = request.timer
    request.timer = nil
    pcall(timer.stop, timer)
end

--- 一条答复只发一次；已过期、已答复或进程已换时丢弃。
---@param session table
---@param request table
---@param payload table
---@return boolean ok
local function reply(session, request, payload)
    if request.state ~= "pending" then return false end
    -- 计时器可能还没被调度，这里按真实时钟复核一次，过期只收尾不写出
    if request.deadline and now() >= request.deadline then
        expire(session, request)
        return false
    end
    local process = request.process
    if not process or session.process ~= process then return false end
    request.state = "answered"
    payload.type = "extension_ui_response"
    payload.id = request.id
    if not rpc.write(process.rpc, payload) then
        require("neovimPi.transcript").add_error(session, "无法写入 pi 扩展答复")
        return false
    end
    return true
end

local function drop_queued(dialog, request)
    for index, item in ipairs(dialog.queue) do
        if item == request then
            table.remove(dialog.queue, index)
            return true
        end
    end
    return false
end

--- 只在暂时收起时保存编辑内容。
---@param request table
---@param stop boolean|nil 是否停掉超时计时
local function dismiss(request, stop)
    if stop then stop_timer(request) end
    view.close(request, not stop)
end

--- 当前请求收尾：关窗、让位给队列里的下一个，并按打开前的焦点恢复。
---@param session table
---@param request table
local function finish(session, request)
    if state(session).current ~= request then return end
    dismiss(request, true)
    state(session).current = nil
    vim.schedule(function()
        view.restore_focus(session, request)
        M.show_next(session)
    end)
end

--- 期限到了：撤销界面但不答复，pi 会按自己的超时收尾。
---@param session table
---@param request table
expire = function(session, request)
    stop_timer(request)
    if request.state ~= "pending" then return end
    request.state = "expired"
    local dialog = state(session)
    if dialog.current == request then
        dismiss(request, true)
        dialog.current = nil
        vim.schedule(function() M.show_next(session) end)
        return
    end
    drop_queued(dialog, request)
end

--- 主动关闭或取消：按取消答复，每个请求最多一次。
---@param session table
---@param request table
local function cancel(session, request)
    reply(session, request, { cancelled = true })
    finish(session, request)
end

--- 用户直接关窗或擦除缓冲区：仍在等待且仍是当前请求时按取消答复。
---@param session table
---@param request table
local function closed_by_user(session, request)
    if state(session).current ~= request or request.state ~= "pending" then return end
    cancel(session, request)
end

--- 浮窗的三个出口：答复、取消与用户关窗。
---@param session table
---@param request table
---@return table
local function handlers(session, request)
    return {
        answer = function(payload) M.answer(session, request, payload) end,
        cancel = function() cancel(session, request) end,
        closed = function() closed_by_user(session, request) end,
    }
end

--- 唯一答复：先回包再收尾，两者都只对当前请求生效。
---@param session table
---@param request table
---@param payload table
function M.answer(session, request, payload)
    reply(session, request, payload)
    finish(session, request)
end

--- 展示当前请求；面板隐藏时由 :PiDialog 主动打开。
---@param session table
---@return table|nil request
function M.show_current(session)
    local request = state(session).current
    if not request or request.win then return request end
    view.present(session, request, handlers(session, request))
    return request
end

--- 展示队列里的下一个请求；过期请求直接跳过，面板隐藏时只提示。
---@param session table
---@return table|nil request
function M.show_next(session)
    local dialog = state(session)
    if dialog.current then return dialog.current end
    local request = table.remove(dialog.queue, 1)
    if not request then return end
    if request.state ~= "pending" then return M.show_next(session) end
    if request.process ~= session.process then
        request.state = "expired"
        return M.show_next(session)
    end
    if request.deadline and now() >= request.deadline then
        request.state = "expired"
        stop_timer(request)
        return M.show_next(session)
    end
    dialog.current = request
    if panel_visible(session) then
        M.show_current(session)
    else
        vim.notify(("pi 等待%s：%s（执行 :PiDialog 处理）"):format(
            view.method_text(request.method), request.title or ""), vim.log.levels.WARN)
    end
    return request
end

--- 收起弹窗但不答复；面板隐藏时用，期限照常计算。
---@param session table
function M.hide(session)
    local dialog = state(session)
    if not dialog.current then return end
    dismiss(dialog.current, false)
end

--- 接收一条弹窗请求：登记、计时、去重后排队。
---@param session table
---@param process table
---@param record table
function M.request(session, process, record)
    -- 同一进程内同一 ID 只处理一次：正在展示、排队、已答复、已超时都丢弃
    if record.id == nil or record.id == vim.NIL or record.id == "" then return end
    local registry = seen(process)
    if registry[record.id] then return end
    local request = {
        id = record.id,
        method = record.method,
        process = process,
        title = record.title or "",
        message = record.message,
        options = type(record.options) == "table" and record.options or {},
        prefill = record.prefill,
        placeholder = record.placeholder,
        timeout = tonumber(record.timeout),
        state = "pending",
        index = 1,
        received = now(),
    }
    -- 去重只需要编号，已完成的编辑内容随请求一起释放。
    registry[record.id] = true
    -- 期限从收到请求开始算，不受显示时机影响
    if request.timeout and request.timeout > 0 then
        request.deadline = request.received + request.timeout
        request.timer = vim.defer_fn(function()
            expire(session, request)
        end, request.timeout)
    end
    -- 没有任何选项的选择请求无法回答，直接按取消处理
    if request.method == "select" and #request.options == 0 then
        stop_timer(request)
        reply(session, request, { cancelled = true })
        return
    end
    local dialog = state(session)
    dialog.queue[#dialog.queue + 1] = request
    M.show_next(session)
end

--- 进程退出、会话切换或面板关闭时撤销未完成的弹窗。
---@param session table
---@param process table|nil 只撤销这个进程的请求；省略时全部撤销
function M.reset(session, process)
    local dialog = session.dialog
    if not dialog then return end
    local keep = {}
    for _, request in ipairs(dialog.queue) do
        if process and request.process ~= process then
            keep[#keep + 1] = request
        else
            request.state = "expired"
            stop_timer(request)
        end
    end
    dialog.queue = keep
    local current = dialog.current
    if current and (not process or current.process == process) then
        current.state = "expired"
        dismiss(current, true)
        dialog.current = nil
    end
end

--- 当前是否有待处理请求（面板状态栏与命令用）。
---@param session table
---@return table|nil request
function M.pending(session)
    local dialog = session.dialog
    if not dialog then return end
    local function alive(request)
        if request.state ~= "pending" then return false end
        return not request.deadline or now() < request.deadline
    end
    if dialog.current and alive(dialog.current) then return dialog.current end
    for _, request in ipairs(dialog.queue) do
        if alive(request) then return request end
    end
end

return M
