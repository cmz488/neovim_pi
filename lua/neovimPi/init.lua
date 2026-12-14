local api = vim.api
local config = require("neovimPi.config")
local theme = require("neovimPi.theme")
local panel = require("neovimPi.panel")
local piSession = require("neovimPi.session")
local sessions = {}
local M = {}

-- 主题、风格或宽度变化后刷新已开面板的边线与状态栏
local function refresh_panels()
    for _, session in pairs(sessions) do panel.update_status(session) end
end

theme.on_change(refresh_panels)

--- 可选配置：风格、图标集、公式开关、主题与高亮覆盖；零配置即可用。
---@param opts { style: string|nil, icons: string|nil, renderLatex: boolean|nil, theme: string|nil, highlights: table|nil }|nil
---@return table 生效后的配置
function M.setup(opts)
    opts = type(opts) == "table" and opts or {}
    local applied = config.setup(opts)
    theme.apply({ theme = opts.theme, highlights = opts.highlights })
    return applied
end

local function project()
    if vim.b.piRoot then return vim.b.piRoot end
    local file = vim.bo.buftype == "" and api.nvim_buf_get_name(0) or ""
    local path = file ~= "" and file or vim.fn.getcwd()
    return vim.fs.root(path, ".git") or vim.fn.getcwd()
end

local function current()
    return sessions[project()]
end

--- 取一个项目的会话，首次访问时登记，并接上状态栏刷新。
---@param root string
---@return table session
function M.session_at(root)
    local session = sessions[root]
    if session then return session end
    session = piSession.new(root)
    -- 状态变化时刷新面板底部状态栏，不改动其他窗口
    session.on_status = function(updated) panel.update_status(updated) end
    sessions[root] = session
    return session
end

local function submit(session)
    return function(text) piSession.send(session, text) end
end

local function abort(session)
    return function() piSession.abort(session) end
end

-- 同一标签页只展示一个项目的面板；其余项目的进程、内容和草稿各自保留
local function hide_others(active)
    local dialog = require("neovimPi.dialog")
    for _, session in pairs(sessions) do
        if session ~= active then
            if panel.visible_anywhere(session) then panel.hide(session) end
            -- 面板已隐藏时浮窗仍可能存在，切项目时也要收起
            dialog.hide(session)
        end
    end
end

function M.open()
    if vim.fn.executable("pi") ~= 1 then
        return vim.notify("PATH 中找不到 pi", vim.log.levels.ERROR)
    end
    return M.open_root(project())
end

--- 显示指定项目的面板：进程已在运行时只摆窗口，不新建进程。
---@param root string
---@return table|nil session
function M.open_root(root)
    local session = M.session_at(root)
    hide_others(session)
    local ok, err = pcall(panel.show, session, submit(session), abort(session))
    if not ok then
        vim.notify("pi: " .. tostring(err), vim.log.levels.ERROR)
        return
    end
    if not session.process then piSession.start(session) end
    return session
end

--- 当前标签页里可见的面板项目根；没有可见面板时返回 nil。
---@return string|nil
function M.visible_root()
    local tab = api.nvim_get_current_tabpage()
    for root, session in pairs(sessions) do
        local win = panel.visible(session)
        if win and api.nvim_win_get_tabpage(win) == tab then return root end
    end
end

--- :restart 之后的恢复：重建双窗、还原草稿与光标，再把 pi 切回原会话；不发送提示。
---@param state table restart.lua 采集的状态
function M.restore(state)
    if vim.fn.executable("pi") ~= 1 then
        return vim.notify("PATH 中找不到 pi", vim.log.levels.ERROR)
    end
    local session = M.session_at(state.root)
    if type(state.draft) == "string" then session.draft = state.draft end
    if type(state.cursor) == "table" then session.cursor = state.cursor end
    if type(state.width) == "number" then session.width = state.width end
    M.open_root(state.root)
    if type(state.session_file) == "string" and state.session_file ~= "" then
        require("neovimPi.restart").resume_session(session, state.session_file)
    end
end

function M.hide()
    local session = current()
    if not session then return end
    -- 面板可能在别的标签页：那里也要收起，但不改变当前焦点
    if panel.visible_anywhere(session) then return panel.hide(session) end
    -- 面板已经隐藏时，扩展请求仍可能用 :PiDialog 开着浮窗
    require("neovimPi.dialog").hide(session)
end

--- 把当前文件的路径插入草稿；只插路径，不读取文件内容，也不发送。
function M.add_file()
    local session = current()
    if not session then return end
    local name = api.nvim_buf_get_name(0)
    if name == "" then return vim.notify("pi: 当前缓冲区没有文件路径", vim.log.levels.WARN) end
    local root = session.root
    local path = name
    if name:sub(1, #root) == root then
        path = name:sub(#root + 2)
    end
    if not require("neovimPi.candidates").insert(session, "@" .. path) then
        return vim.notify("pi: 没有可插入的提示输入框", vim.log.levels.WARN)
    end
    vim.notify("pi: 已插入文件路径 " .. path, vim.log.levels.INFO)
end

--- 选区的原文：命令范围与视觉标记一致时按视觉类型精确取，显式行范围按指定行取。
---@param range integer|nil 命令给出的范围，0 表示没有范围
---@param line1 integer|nil 范围起始行
---@param line2 integer|nil 范围结束行
---@return string[]|nil lines
local function selected_lines(range, line1, line2)
    local start = vim.fn.getpos("'<")
    local finish = vim.fn.getpos("'>")
    local marked = start[2] > 0 and finish[2] > 0
    if type(range) == "number" and range > 0 and type(line1) == "number" and type(line2) == "number" then
        -- 范围与视觉标记对不上时按指定行取，避免插入上一次的旧选区
        if not marked or start[2] ~= line1 or finish[2] ~= line2 then
            local ok, lines = pcall(api.nvim_buf_get_lines, 0, line1 - 1, line2, false)
            return ok and lines or nil
        end
    elseif not marked then
        return nil
    end
    -- getregion 按视觉模式取选区，列按字节处理，中文与部分行都对
    local mode = vim.fn.visualmode()
    local ok, region = pcall(vim.fn.getregion, start, finish, { type = mode == "" and "v" or mode })
    if not ok or type(region) ~= "table" or #region == 0 then return nil end
    return region
end

--- 把视觉选区插入草稿；只插所选文字，不发送。
--- 视觉模式下按 : 会被 Vim 补上可视范围，范围与标记一致时按字符、行、块精确取；
--- 显式行范围与标记不一致时取指定行，不会插入旧的视觉选区。
---@param range integer|nil
---@param line1 integer|nil
---@param line2 integer|nil
function M.add_selection(range, line1, line2)
    local session = current()
    if not session then return end
    local lines = selected_lines(range, line1, line2)
    if not lines then
        return vim.notify("pi: 没有可用的视觉选区", vim.log.levels.WARN)
    end
    local text = table.concat(lines, "\n")
    if not require("neovimPi.candidates").insert(session, text) then
        return vim.notify("pi: 没有可插入的提示输入框", vim.log.levels.WARN)
    end
    vim.notify(("pi: 已插入 %d 行所选内容"):format(#lines), vim.log.levels.INFO)
end

--- 加载更早的一页会话历史。
function M.older()
    local session = current()
    if not session then return end
    local ok, message = piSession.older(session)
    vim.notify("pi: " .. message, ok and vim.log.levels.INFO or vim.log.levels.WARN)
end

--- 复制一条回复的原始 Markdown：输出区按光标所在回复，输入区取最近回复。
function M.copy()
    local session = current()
    if not session then return end
    local row
    if session.view and api.nvim_get_current_buf() == session.view then
        row = api.nvim_win_get_cursor(0)[1]
    end
    local text, where = require("neovimPi.transcript").reply_at(session, row)
    if text == "" or where == "none" then
        -- 没有正文回复时不覆盖寄存器里已有的内容
        return vim.notify("pi: 还没有可复制的正文回复", vim.log.levels.WARN)
    end
    vim.fn.setreg(vim.v.register, text)
    vim.notify(("pi: 已复制%s回复到寄存器 %s"):format(where == "cursor" and "光标所在" or "最近一条", vim.v.register),
        vim.log.levels.INFO)
end

--- 打开待处理的扩展弹窗；面板隐藏时用它回应请求。
function M.dialog()
    local session = current()
    if not session then return end
    local dialog = require("neovimPi.dialog")
    if not dialog.pending(session) then
        return vim.notify("pi: 没有待处理的请求", vim.log.levels.INFO)
    end
    dialog.show_next(session)
    dialog.show_current(session)
end

--- 中断当前项目的任务。
function M.abort()
    local session = current()
    if session then piSession.abort(session) end
end

function M.toggle()
    local session = current()
    if session and panel.visible_anywhere(session) then return M.hide() end
    M.open()
end

function M.quit()
    local root = project()
    local session = sessions[root]
    if not session then return end
    M.hide()
    piSession.stop(session)
    for _, buf in ipairs({ session.view, session.prompt }) do
        if buf and api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    end
    sessions[root] = nil
end

function M.shutdown()
    for _, session in pairs(sessions) do piSession.stop(session) end
end

return M
