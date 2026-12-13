-- 提示草稿候选的共用步骤：草稿快照、失效判定、替换与光标定位
local api = vim.api
local M = {}

--- 读草稿的一行；行已消失时返回空串。
---@param buf integer
---@param row integer 1 起的行号
---@return string
local function line_at(buf, row)
    return api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
end

--- 两类候选共用一个序号，任一类型的新查询都让先前的请求失效。
---@param session table
local function advance(session)
    session.completion_seq = (session.completion_seq or 0) + 1
    return session.completion_seq
end

--- 发起一次查询：记下光标处的引用与草稿状态。
--- kind 携带该类候选的差异：name 供判定同类，stamp/stale 供该类的额外失效条件。
---@param session table
---@param locate fun(buf: integer, row: integer, col: integer): table|nil 光标处的引用
---@param kind table
---@return table|nil request
function M.begin(session, locate, kind)
    local buf = session.prompt
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    -- 只在草稿自己的窗口里发起查询，避免拿别的窗口的光标
    if api.nvim_get_current_buf() ~= buf then return end
    local cursor = api.nvim_win_get_cursor(0)
    local context = locate(buf, cursor[1], cursor[2])
    if not context then return end
    local request = {
        kind = kind.name,
        seq = advance(session),
        root = session.root,
        buf = buf,
        row = context.row,
        cursor_col = cursor[2],
        start_col = context.start_col,
        end_col = context.end_col,
        tick = api.nvim_buf_get_changedtick(buf),
    }
    if kind.stamp then kind.stamp(session, request) end
    return request
end

--- 请求是否仍然有效：同类、同一项目、同一草稿内容与同一光标行列，且没有更新的查询。
--- 光标离开同一列即失效；回到同一列时快照仍然成立，可以继续使用。
---@param session table
---@param request table|nil
---@param kind table
---@return boolean
function M.valid(session, request, kind)
    if type(request) ~= "table" or request.kind ~= kind.name then return false end
    if request.seq ~= session.completion_seq then return false end
    if kind.stale and kind.stale(session, request) then return false end
    if request.root ~= session.root then return false end
    local buf = request.buf
    if not buf or not api.nvim_buf_is_valid(buf) then return false end
    if api.nvim_buf_get_changedtick(buf) ~= request.tick then return false end
    if api.nvim_get_current_buf() ~= buf then return false end
    local cursor = api.nvim_win_get_cursor(0)
    return cursor[1] == request.row and cursor[2] == request.cursor_col
end

--- 引用范围内的草稿原文（含起始符号）。
---@param request table
---@return string
function M.text(request)
    return line_at(request.buf, request.row):sub(request.start_col + 1, request.end_col)
end

--- 引用之后的原文；分隔规则由各类型自己决定。
---@param request table
---@return string
function M.rest(request)
    return line_at(request.buf, request.row):sub(request.end_col + 1)
end

--- 用 text 替换引用范围，光标停在替换后的末尾，并让先前的请求失效。
---@param session table
---@param request table
---@param text string
function M.replace(session, request, text)
    local buf = request.buf
    local line = line_at(buf, request.row)
    local updated = line:sub(1, request.start_col) .. text .. line:sub(request.end_col + 1)
    api.nvim_buf_set_lines(buf, request.row - 1, request.row, false, { updated })
    local col = request.start_col + #text
    if api.nvim_win_get_buf(0) == buf then api.nvim_win_set_cursor(0, { request.row, col }) end
    -- 接受后引用已确定，旧候选不再适用
    advance(session)
end

return M
