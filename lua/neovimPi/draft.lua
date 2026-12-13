-- 菜单共用的草稿保护：提交时取快照，取消或失败恢复光标，成功只删命令行
local api = vim.api
local M = {}

--- 快照所属的缓冲区与它的窗口；缓冲区已删掉时返回 nil。
---@param snapshot table|nil
---@return integer|nil buf, integer|nil win
local function target(snapshot)
    if type(snapshot) ~= "table" then return end
    local buf = snapshot.buf
    if type(buf) ~= "number" or not api.nvim_buf_is_loaded(buf) then return end
    return buf, vim.fn.bufwinid(buf)
end

--- 把光标放到指定行列，行与列都按缓冲区当前内容收窄。
local function place_cursor(win, row, col)
    local buf = api.nvim_win_get_buf(win)
    local count = api.nvim_buf_line_count(buf)
    row = math.min(math.max(row or 1, 1), count)
    local line = api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
    col = math.min(math.max(col or 0, 0), #line)
    pcall(api.nvim_win_set_cursor, win, { row, col })
end

--- 提交时的草稿快照：只记录命令行、光标与修改计数。
---@param session table
---@return table|nil
function M.snapshot(session)
    local buf = session.prompt
    if not buf or not api.nvim_buf_is_loaded(buf) then return end
    local win = vim.fn.bufwinid(buf)
    return {
        buf = buf,
        command = api.nvim_buf_get_lines(buf, 0, 1, false)[1],
        cursor = win > 0 and api.nvim_win_get_cursor(win) or nil,
        tick = api.nvim_buf_get_changedtick(buf),
    }
end

--- 取消或失败：缓冲区没再被改过时把光标放回提交时的位置。
---@param snapshot table|nil
function M.restore(snapshot)
    local buf, win = target(snapshot)
    if not buf or win <= 0 then return end
    if api.nvim_buf_get_changedtick(buf) ~= snapshot.tick then return end
    if snapshot.cursor == nil then return end
    place_cursor(win, snapshot.cursor[1], snapshot.cursor[2])
end

--- 成功：只删掉没被改写过的命令行，后面的正文与期间新增内容都保留。
---@param snapshot table|nil
function M.consume(snapshot)
    local buf, win = target(snapshot)
    if not buf then return end
    local command = snapshot.command
    if type(command) ~= "string" then return end
    -- 第一行已被改写：用户写下的是新内容，不再当成那条命令删除
    local first = api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    if first ~= command then return end
    -- 以菜单期间用户当前的光标为准，删掉命令行后整体上移一行
    local cursor = win > 0 and api.nvim_win_get_cursor(win) or snapshot.cursor
    api.nvim_buf_set_lines(buf, 0, 1, false, {})
    if win <= 0 then return end
    place_cursor(win, (cursor and cursor[1] or 1) - 1, cursor and cursor[2] or 0)
end

return M
