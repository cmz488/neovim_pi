-- 扩展的非对话界面：通知、状态、文本组件、标题与编辑器写入
local api = vim.api
local M = {}

local WIDGET_NS = api.nvim_create_namespace("neovimPiWidget")

local NOTICE_KIND = { info = "extinfo", warning = "extwarn", error = "exterror" }
local PLACEMENTS = { aboveEditor = true, belowEditor = true }

--- 每个会话的扩展界面状态；按项目隔离，进程退出时清空。
---@param session table
---@return table
local function state(session)
    session.ext = session.ext or {
        statuses = {},
        order = {},
        widgets = {},
        marks = {},
    }
    return session.ext
end

--- 提示缓冲区；面板隐藏或已被删除时没有。
---@param session table
---@return integer|nil
local function prompt_buffer(session)
    local buf = session.prompt
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    if vim.bo[buf].filetype ~= "piprompt" then return end
    return buf
end

local function prompt_window(session)
    local buf = prompt_buffer(session)
    if not buf then return end
    local win = vim.fn.bufwinid(buf)
    if win > 0 then return win end
end

--- 扩展状态片段，按设置顺序排在状态栏里；越早设置的优先级越高。
--- 优先级数值越大越先被舍弃：核心字段最大到 4，扩展一律排在它们之后。
---@param session table
---@return { text: string, priority: number }[]
function M.status_parts(session)
    local ext = session.ext
    if not ext then return {} end
    local parts = {}
    for _, key in ipairs(ext.order) do
        local text = ext.statuses[key]
        if type(text) == "string" and text ~= "" then
            parts[#parts + 1] = { text = text, priority = 5 + #parts * 0.1 }
        end
    end
    return parts
end

--- 扩展设置的标题；没有时为空。
---@param session table
---@return string|nil
function M.title_text(session)
    local ext = session.ext
    if not ext or type(ext.title) ~= "string" or ext.title == "" then return end
    return ext.title
end

--- 组件锚点：上方贴第 0 行，下方贴缓冲区最后一行，行数变化时随之移动。
---@param widget table
---@param buf integer
---@return integer
local function anchor_row(widget, buf)
    if widget.placement == "belowEditor" then return api.nvim_buf_line_count(buf) - 1 end
    return 0
end

--- 删掉某个组件当前的附件；行数与登记一并清掉。
---@param session table
---@param key string
local function drop_mark(session, key)
    local ext = state(session)
    local mark = ext.marks[key]
    local buf = prompt_buffer(session)
    -- 只在附件登记的那个缓冲区上删，避免缓冲区换过后误删同号的标记
    if mark and buf and ext.render_buf == buf then
        pcall(api.nvim_buf_del_extmark, buf, WIDGET_NS, mark)
    end
    ext.marks[key] = nil
end

--- 缓冲区换过就作废旧附件登记；旧缓冲区已被擦除，只需重置记录。
---@param ext table
---@param buf integer
local function bind_buffer(ext, buf)
    if ext.render_buf == buf then return end
    ext.render_buf = buf
    ext.marks = {}
end

--- 缓冲区文本变化时重算下方组件的位置。
---@param session table
---@param buf integer
local function watch(session, buf)
    local ext = state(session)
    if ext.watch_buf == buf then return end
    ext.watch_buf = buf
    -- 每次文本变化都按新的行数重摆下方组件；回调在安全上下文里再执行
    api.nvim_buf_attach(buf, false, {
        on_lines = function()
            vim.schedule(function()
                if api.nvim_buf_is_valid(buf) then M.refresh(session) end
            end)
        end,
        on_detach = function()
            if ext.watch_buf == buf then ext.watch_buf = nil end
        end,
    })
end

--- 按组件键重画文本组件；同一键只留一个附件，位置随行数变化。
---@param session table
---@param key string
local function apply_widget(session, key)
    local ext = state(session)
    local buf = prompt_buffer(session)
    if not buf then return end
    bind_buffer(ext, buf)
    watch(session, buf)
    local widget = ext.widgets[key]
    if not widget or #widget.lines == 0 then
        drop_mark(session, key)
        return
    end
    local row = anchor_row(widget, buf)
    local mark = ext.marks[key]
    if mark then
        -- 整段替换时 Neovim 会自己搬动 extmark，缓存行号不可信，按实际位置判断
        local actual = api.nvim_buf_get_extmark_by_id(buf, WIDGET_NS, mark, {})
        if actual[1] == row then return end
        drop_mark(session, key)
    end
    local virt_lines = {}
    for _, line in ipairs(widget.lines) do
        virt_lines[#virt_lines + 1] = { { line, "Comment" } }
    end
    ext.marks[key] = api.nvim_buf_set_extmark(buf, WIDGET_NS, row, 0, {
        virt_lines = virt_lines,
        virt_lines_above = widget.placement ~= "belowEditor",
    })
end

--- 把组件按当前缓冲区重新摆一遍：行数变化、重写与重开都走这里。
---@param session table
function M.refresh(session)
    local ext = session.ext
    if not ext then return end
    local buf = prompt_buffer(session)
    if not buf then return end
    bind_buffer(ext, buf)
    watch(session, buf)
    for key in pairs(ext.widgets) do
        apply_widget(session, key)
    end
end

--- 状态栏与标题变化后刷新一次；面板隐藏时不动窗口。
local function refresh_panel(session)
    local ok, panel = pcall(require, "neovimPi.panel")
    if not ok then return end
    pcall(panel.update_status, session)
end

local function set_status(session, record)
    local ext = state(session)
    local key = record.statusKey or "pi"
    -- 扩展常带 ANSI 颜色码：存之前清掉，避免 ^[[38;5;2m 这种乱码画进状态栏
    local text = record.statusText
    if type(text) == "string" then text = vim.trim(require("neovimPi.status").sanitize(text)) end
    if type(text) == "string" and text ~= "" then
        if ext.statuses[key] == nil then ext.order[#ext.order + 1] = key end
        ext.statuses[key] = text
    else
        if ext.statuses[key] ~= nil then
            ext.statuses[key] = nil
            for index, item in ipairs(ext.order) do
                if item == key then
                    table.remove(ext.order, index)
                    break
                end
            end
        end
    end
    refresh_panel(session)
end

local function set_widget(session, record)
    local ext = state(session)
    local key = record.widgetKey or "pi"
    local lines = record.widgetLines
    if type(lines) == "table" then
        local widget_lines = {}
        for _, line in ipairs(lines) do
            if type(line) == "string" then widget_lines[#widget_lines + 1] = line end
        end
        if #widget_lines == 0 then
            ext.widgets[key] = nil
        else
            ext.widgets[key] = {
                lines = widget_lines,
                placement = PLACEMENTS[record.widgetPlacement] and record.widgetPlacement or "aboveEditor",
            }
        end
    else
        ext.widgets[key] = nil
    end
    drop_mark(session, key)
    apply_widget(session, key)
end

local function set_title(session, record)
    local ext = state(session)
    -- 标题与状态同一条通道，控制码一并清掉
    local title = type(record.title) == "string" and require("neovimPi.status").sanitize(record.title) or nil
    ext.title = title ~= nil and vim.trim(title) or nil
    if ext.title == "" then ext.title = nil end
    refresh_panel(session)
end

local function notify(session, record)
    local transcript = require("neovimPi.transcript")
    local level = NOTICE_KIND[record.notifyType] and record.notifyType or "info"
    local message = type(record.message) == "string" and record.message or ""
    transcript.add_extension_notice(session, message, level)
end

--- 草稿是否为空：全空行视为空，可以安全写入。
local function draft_blank(buf)
    for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if line ~= "" then return false end
    end
    return true
end

local function snippet(text)
    local first = vim.split(text, "\n", { plain = true })[1] or ""
    if vim.fn.strdisplaywidth(first) > 40 then
        first = vim.fn.strcharpart(first, 0, 40) .. "…"
    end
    return first
end

--- 扩展写入编辑器：空草稿直接写入，非空草稿保留原样并提示，绝不自动发送。
local function set_editor_text(session, record)
    local buf = prompt_buffer(session)
    if not buf then return end
    local text = type(record.text) == "string" and record.text or ""
    if not draft_blank(buf) then
        local transcript = require("neovimPi.transcript")
        transcript.add_extension_notice(session,
            ("扩展请求写入编辑器，草稿非空已保留：%s"):format(snippet(text)), "warning")
        return
    end
    local lines = vim.split(text, "\n", { plain = true })
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local win = prompt_window(session)
    if win then
        local row = math.max(#lines, 1)
        pcall(api.nvim_win_set_cursor, win, { row, #lines[row] })
    end
    M.refresh(session)
end

--- 处理非对话类扩展请求：不写答复，也不改动当前焦点。
---@param session table
---@param process table
---@param record table
function M.request(session, process, record)
    if session.process ~= process then return end
    local method = record.method
    if method == "notify" then return notify(session, record) end
    if method == "setStatus" then return set_status(session, record) end
    if method == "setWidget" then return set_widget(session, record) end
    if method == "setTitle" then return set_title(session, record) end
    if method == "set_editor_text" or method == "setEditorText" then
        return set_editor_text(session, record)
    end
end

--- 进程退出或会话切换时清空扩展留下的状态、组件与标题。
---@param session table
function M.reset(session)
    local ext = session.ext
    if not ext then return end
    local buf = prompt_buffer(session)
    if buf then
        for _, mark in pairs(ext.marks) do
            pcall(api.nvim_buf_del_extmark, buf, WIDGET_NS, mark)
        end
    end
    ext.statuses = {}
    ext.order = {}
    ext.widgets = {}
    ext.marks = {}
    ext.render_buf = nil
    ext.title = nil
    refresh_panel(session)
end

return M
