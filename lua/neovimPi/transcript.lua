local api = vim.api
local messageView = require("neovimPi.messageView")
local process = require("neovimPi.process")
local processView = require("neovimPi.processView")
local M = {}

-- Markdown 高亮：只上色，不改动正文文本
local HIGHLIGHT_GROUPS = {
    PiMarkdownHeading1 = { bold = true, fg = "#c8a2ff" },
    PiMarkdownHeading2 = { bold = true, fg = "#c8a2ff" },
    PiMarkdownHeading3 = { bold = true, fg = "#d7b3ff" },
    PiMarkdownHeading4 = { bold = true, fg = "#d7b3ff" },
    PiMarkdownHeading5 = { bold = true, fg = "#e0c7ff" },
    PiMarkdownHeading6 = { bold = true, fg = "#e0c7ff" },
    PiMarkdownBold = { bold = true },
    PiMarkdownItalic = { italic = true },
    PiMarkdownStrike = { strikethrough = true },
    PiMarkdownCode = { fg = "#8fd3a6" },
    PiMarkdownCodeBlock = { fg = "#8fd3a6" },
    PiMarkdownQuote = { fg = "#9aa4b2", italic = true },
    PiMarkdownHr = { fg = "#5b6472" },
    PiMarkdownLink = { underline = true, fg = "#7cc4ff" },
    PiMarkdownTable = { fg = "#c9d1d9" },
    PiMarkdownTableBorder = { fg = "#5b6472" },
}

local namespace = api.nvim_create_namespace("neovimPiMarkdown")

local function define_highlights()
    for name, spec in pairs(HIGHLIGHT_GROUPS) do
        api.nvim_set_hl(0, name, vim.tbl_extend("force", { default = true }, spec))
    end
end

define_highlights()

-- 条目类型的行首标记；用户与回复正文不加标记，装饰由 messageView 承载
local PREFIX = {
    error = "[错误] ",
    stderr = "[stderr] ",
    exit = "[退出] ",
    notice = "[中断] ",
    model = "[模型] ",
    session = "[会话] ",
    thinking = "[思考] ",
    extinfo = "[通知] ",
    extwarn = "[警告] ",
    exterror = "[扩展错误] ",
    tool = "[结果] ",
}

-- contentIndex 从 0 开始，可能跳号，按编号顺序取出内容块
local function ordered(blocks)
    local keys = {}
    for key in pairs(blocks) do
        if type(key) == "number" then keys[#keys + 1] = key end
    end
    table.sort(keys)
    local result = {}
    for _, key in ipairs(keys) do result[#result + 1] = blocks[key] end
    return result
end

--- 把内容块拼成输出区正文：只取文本块，思考与工具由过程摘要承载。
---@param blocks table
---@return string
function M.summary(blocks)
    local parts = {}
    for _, block in ipairs(ordered(blocks or {})) do
        if type(block) == "table" and block.type == "text" then
            local text = block.text or ""
            if text ~= "" then parts[#parts + 1] = text end
        end
    end
    return table.concat(parts, "\n\n")
end

--- 输出区窗口；面板隐藏时没有。
local function loaded_view(session)
    local buf = session.view
    if buf and api.nvim_buf_is_loaded(buf) then return buf end
end

local function win_of(session)
    local buf = loaded_view(session)
    if not buf then return end
    local win = vim.fn.bufwinid(buf)
    if win > 0 then return win end
end

--- 可用宽度：输出区窗口宽度，取不到时用 80。
local function view_width(session)
    local win = win_of(session)
    if win then return math.max(10, api.nvim_win_get_width(win)) end
    return 80
end

--- 渲染期取值：制表符按输出缓冲区自己的制表位展开，与 Neovim 的显示一致。
---@param session table
---@return table { tabstop }
local function runtime_of(session)
    local buf = loaded_view(session)
    local step = buf and vim.bo[buf].tabstop or vim.o.tabstop
    return { tabstop = step }
end

--- 渲染正文：助手回复走 Markdown，其他条目保留原样文本。
--- 行首类型标记交给 messageView，折行时前缀与正文一起算宽度。
---@return string[] lines
---@return table[] marks 相对行号的样式片段
local function render_entry(session, entry)
    return messageView.rows(entry, view_width(session), PREFIX[entry.kind] or "", runtime_of(session))
end

--- 给一条条目挂上装饰；上一条的类型决定轮内留白。
local function decorate(session, buf, entry, width)
    local previous = session.entries[(entry.index or 1) - 1]
    messageView.attach(buf, entry, width or view_width(session), entry.start == 1,
        previous and previous.kind or nil)
end

--- 行数变化会挪动下一条的边界，重挂它，标题与边框才跟着正文走。
local function refresh_follower(session, entry)
    local buf = loaded_view(session)
    local follower = session.entries[(entry.index or 0) + 1]
    if not buf or not follower or not follower.start then return end
    decorate(session, buf, follower)
end

local function entry_lines(session, entry)
    if entry.kind == "process" then
        local lines, rowmap = processView.render(entry.turn, view_width(session), runtime_of(session))
        entry.rowmap = rowmap
        return lines
    end
    local lines, marks = render_entry(session, entry)
    entry.marks = marks
    return lines
end

--- 是否停在末尾：光标在末行就算，窗口末行与缓冲区行数一并参考。
--- 跟随输出时我们把光标放在末行，只按窗口末行判断会在窗口没有重绘时误判。
local function at_bottom(win)
    local buf = api.nvim_win_get_buf(win)
    local count = api.nvim_buf_line_count(buf)
    if api.nvim_win_get_cursor(win)[1] >= count then return true end
    return vim.fn.line("w$", win) >= count
end

-- 只替换变化的行；窗口停在末尾时继续跟随新内容
--- 按样式片段上色；只加高亮，不改正文。
local function paint_marks(session, entry)
    local buf = session.view
    if not buf or not api.nvim_buf_is_valid(buf) or not entry.start then return end
    for _, mark in ipairs(entry.marks or {}) do
        local row = entry.start + (mark.row or 0) - 1
        if row >= 0 and row < api.nvim_buf_line_count(buf) then
            local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
            local from = math.max(0, math.min(mark.col or 0, #line))
            local to = math.max(from, math.min(mark.end_col or from, #line))
            if to > from then
                -- 贴住行首：行内容被替换时高亮留在原行，不漂到下一条
                pcall(api.nvim_buf_set_extmark, buf, namespace, row, from, {
                    end_col = to, hl_group = mark.group, priority = 10, right_gravity = false,
                })
            end
        end
    end
end

local function write_region(session, first, count, lines)
    local buf = session.view
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local win = vim.fn.bufwinid(buf)
    local follow = win > 0 and at_bottom(win)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, first - 1, first - 1 + count, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].modified = false
    if follow and win > 0 and api.nvim_buf_line_count(buf) > 0 then
        api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 })
    end
end

local function insert_entry(session, entry)
    session.entries = session.entries or {}
    entry.index = #session.entries + 1
    entry.lines = {}
    session.entries[entry.index] = entry
    -- 输出区被擦除时继续收消息，重建时再计算行号与高亮。
    local buf = loaded_view(session)
    if not buf then return entry end
    local lines = entry_lines(session, entry)
    -- 空缓冲区只有一个空行，首条记录直接替换它，避免开头多一行空白
    local empty = api.nvim_buf_line_count(buf) == 1
        and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
    entry.start = empty and 1 or api.nvim_buf_line_count(buf) + 1
    entry.lines = lines
    write_region(session, entry.start, empty and 1 or 0, lines)
    paint_marks(session, entry)
    decorate(session, buf, entry)
    return entry
end

local function update_entry(session, entry)
    local buf = loaded_view(session)
    if not buf or not entry.start then return entry end
    local lines = entry_lines(session, entry)
    local old = entry.lines or {}
    local common = 0
    while common < #old and common < #lines and old[common + 1] == lines[common + 1] do
        common = common + 1
    end
    -- 正文没变时只刷新上色与装饰，避免多余行改动
    if common == #old and common == #lines then
        decorate(session, buf, entry)
        return entry
    end
    local tail = {}
    for index = common + 1, #lines do tail[#tail + 1] = lines[index] end
    write_region(session, entry.start + common, #old - common, tail)
    entry.lines = lines
    api.nvim_buf_clear_namespace(buf, namespace, entry.start - 1, entry.start - 1 + #lines)
    paint_marks(session, entry)
    decorate(session, buf, entry)
    local delta = #lines - #old
    for index = entry.index + 1, #session.entries do
        local later = session.entries[index]
        later.start = later.start + delta
    end
    if delta ~= 0 then refresh_follower(session, entry) end
    return entry
end

local function detach(session, entry)
    if session.entries[entry.index] ~= entry then return end
    local count = #entry.lines
    local buf = loaded_view(session)
    if buf and entry.start then
        -- 上边线挂在条目首行之前那一行，竖边挂在被删的行上，删行本身带不走它们
        messageView.clear_range(buf, entry.start, entry.start + count - 1)
        write_region(session, entry.start, count, {})
    end
    table.remove(session.entries, entry.index)
    for index = entry.index, #session.entries do
        local later = session.entries[index]
        later.index = index
        if later.start then later.start = later.start - count end
    end
    if loaded_view(session) then refresh_follower(session, entry) end
end

local function add(session, kind, text)
    return insert_entry(session, { kind = kind, text = text })
end

--- 进程启动后写入一行记录，重启时与旧内容分开。
function M.banner(session, root)
    add(session, "banner", "pi 已连接 · " .. root)
end

--- 本地记录用户发出的提示；时间就是这次发送的本地时刻。
---@return table|nil entry
function M.add_user(session, text)
    return insert_entry(session, { kind = "user", text = text, at = os.time() })
end

--- 撤回已回显但未被 pi 接受的提示，输出区不留下假记录。
---@param entry table|nil
function M.retract(session, entry)
    if entry then detach(session, entry) end
end

--- 呈现本地提示，例如已中断当前任务。
function M.add_notice(session, text)
    add(session, "notice", text)
end

--- 呈现会话管理结果。
function M.add_session(session, text)
    add(session, "session", text)
end

--- 呈现模型切换结果。
function M.add_model(session, text)
    add(session, "model", text)
end

--- 呈现思考级别切换结果。
function M.add_thinking(session, text)
    add(session, "thinking", text)
end

--- 呈现扩展发来的通知；level 是 info、warning 或 error。
function M.add_extension_notice(session, text, level)
    add(session, level == "warning" and "extwarn" or (level == "error" and "exterror" or "extinfo"), text)
end

--- 呈现命令失败或协议错误。
function M.add_error(session, text)
    add(session, "error", text)
end

--- 原样呈现 stderr 日志，不与协议记录混在一起。
function M.add_stderr(session, text)
    add(session, "stderr", text)
end

--- 呈现进程退出原因。
function M.add_exit(session, code)
    add(session, "exit", ("pi 退出，状态码 %s"):format(tostring(code)))
end

--- 确保当前这轮的过程条目存在；没有过程内容时不创建。
---@return table|nil entry
function M.ensure_process(session)
    if session.process_entry then return session.process_entry end
    if not session.turn then return end
    local lines = processView.render(session.turn, view_width(session), runtime_of(session))
    if #lines == 0 then return end
    local entry = insert_entry(session, { kind = "process", turn = session.turn })
    -- 正文先到时把过程条目挪到它前面，摘要始终排在正文之上
    local body = session.streaming
    if body and body.index and entry.index > body.index then
        table.remove(session.entries, entry.index)
        table.insert(session.entries, body.index, entry)
        M.redraw(session, 0)
    end
    session.process_entry = entry
    return entry
end

--- 过程内容有更新时重绘这一条。
function M.refresh_process(session)
    local entry = M.ensure_process(session)
    if entry then update_entry(session, entry) end
end

--- 折叠或展开光标所在的那一层：整轮、思考段或工具组。
---@param session table
---@param row integer|nil 1 起的缓冲区行号
---@return boolean ok
function M.toggle(session, row)
    if not row then return false end
    for _, entry in ipairs(session.entries or {}) do
        if entry.kind == "process" and entry.start and entry.lines then
            local offset = row - entry.start
            if offset >= 0 and offset < #entry.lines then
                local target = { kind = "turn" }
                for _, item in ipairs(entry.rowmap or {}) do
                    if item.row == offset then target = item end
                end
                local turn = entry.turn
                if target.kind == "thinking" then
                    local block = turn.thinking[target.index]
                    if block then block.expanded = not block.expanded end
                elseif target.kind == "group" then
                    turn.group_expanded = turn.group_expanded or {}
                    turn.group_expanded[target.index] = not turn.group_expanded[target.index]
                elseif target.kind == "call" then
                    local groups = process.tool_groups(turn)
                    local group = groups[target.index]
                    local call = group and group.calls[target.call]
                    if call then process.cycle_call(call) end
                else
                    turn.expanded = not turn.expanded
                end
                M.redraw(session, 0)
                return true
            end
        end
    end
    return false
end

--- 取当前回复条目，没有则新建；announced 表示这条消息已收到 message_start。
--- 增量先到时条目已存在，随后的 message_start 属于同一条消息，接续它而不另起一条。
local function entry_for(session, announced)
    local current = session.streaming
    if current and (not announced or not current.announced) then
        current.announced = current.announced or announced
        return current
    end
    local entry = insert_entry(session, { kind = "assistant", text = "", blocks = {}, announced = announced })
    session.streaming = entry
    return entry
end

-- 历史一次取全量，界面按页显示；翻页时靠顶部新增行数保持阅读位置
local HISTORY_PAGE = 20

local function paint(session, lines)
    local buf = session.view
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].modified = false
end

--- 行号在重排后会指向别的内容：按旧行文本重新找同一行，找不到才用行号算术的结果。
---@return integer|nil 1 起的新行号
local function relocate(lines, needle, from)
    if not needle or needle == "" then return end
    for index = from, #lines do
        if lines[index] == needle then return index end
    end
    for index = math.min(from - 1, #lines), 1, -1 do
        if lines[index] == needle then return index end
    end
end

--- 重绘全部条目；added 是顶部新增的行数，用来保持阅读位置。
--- 折行与折叠会改变上方行数，热行号会漂；有旧行文本时按文本钉住阅读位置。
function M.redraw(session, added)
    local buf = loaded_view(session)
    if not buf then
        for index, entry in ipairs(session.entries) do entry.index = index end
        return
    end
    local win = win_of(session)
    local saved = win and api.nvim_win_call(win, function() return vim.fn.winsaveview() end) or nil
    local at_end = win and at_bottom(win)
    local anchor_top, anchor_cursor
    if saved then
        local current = api.nvim_buf_get_lines(buf, 0, -1, false)
        anchor_top = current[tonumber(saved.topline) or 1]
        anchor_cursor = current[tonumber(saved.lnum) or 1]
    end
    local lines = {}
    for index, entry in ipairs(session.entries or {}) do
        entry.index = index
        entry.lines = entry_lines(session, entry)
        entry.start = #lines + 1
        for _, line in ipairs(entry.lines) do lines[#lines + 1] = line end
    end
    if #lines == 0 then lines = { "" } end
    api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    messageView.clear(buf)
    paint(session, lines)
    local width = view_width(session)
    for _, entry in ipairs(session.entries or {}) do
        paint_marks(session, entry)
        decorate(session, buf, entry, width)
    end
    if not win then return end
    api.nvim_win_call(win, function()
        if at_end then
            api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 })
            return
        end
        local top = math.max(1, (tonumber(saved.topline) or 1) + (added or 0))
        local lnum = math.max(1, math.min((tonumber(saved.lnum) or 1) + (added or 0), api.nvim_buf_line_count(buf)))
        top = math.min(top, api.nvim_buf_line_count(buf))
        top = relocate(lines, anchor_top, top) or top
        lnum = relocate(lines, anchor_cursor, lnum) or lnum
        vim.fn.winrestview({ topline = top, lnum = lnum, col = saved.col, curswant = saved.curswant })
    end)
end

--- 窗口宽度变化后按新宽度重排，保留阅读位置。
---@param session table
function M.reflow(session)
    local win = win_of(session)
    if not win then return end
    local width = api.nvim_win_get_width(win)
    if session.width == width then return end
    session.width = width
    M.redraw(session, 0)
end

--- 一条回复的原始 Markdown：只拼正文块，保留围栏与空行。
--- 有结构化块却没有正文时返回空串：entry.text 是过程摘要，不能当正文复制。
---@param entry table
---@return string
function M.reply_text(entry)
    if not entry or entry.kind ~= "assistant" then return "" end
    local blocks = ordered(entry.blocks or {})
    if #blocks == 0 then
        -- 没有结构化块时才用存下的纯正文
        return entry.text or ""
    end
    local parts = {}
    for _, block in ipairs(blocks) do
        if block.type == "text" and type(block.text) == "string" and block.text ~= "" then
            parts[#parts + 1] = block.text
        end
    end
    return table.concat(parts, "\n\n")
end

--- 输出区某一行所属的回复。
--- 有光标行时只在它之前回溯：过程条目往上找最近一条有正文的回复，找不到就是没有。
--- 没有光标行（输入区）时才取全局最近一条正文回复。
---@param session table
---@param row integer|nil 1 起的缓冲区行号
---@return string text 原始 Markdown
---@return string where "cursor" 表示光标所在回复，"latest" 表示输入区取最近回复，"none" 表示没有正文
function M.reply_at(session, row)
    local entries = session.entries or {}
    local function row_entry(target)
        for index, entry in ipairs(entries) do
            local first, lines = entry.start, entry.lines
            if first and lines then
                local last = first + #lines - 1
                if target >= first and target <= last then return index end
            end
        end
        return #entries
    end
    if row then
        local from = row_entry(row)
        for index = from, 1, -1 do
            local entry = entries[index]
            if entry.kind == "assistant" then
                local text = M.reply_text(entry)
                if text ~= "" then return text, "cursor" end
            end
        end
        return "", "none"
    end
    local latest
    for _, entry in ipairs(entries) do
        if entry.kind == "assistant" and M.reply_text(entry) ~= "" then latest = entry end
    end
    if latest then return M.reply_text(latest), "latest" end
    return "", "none"
end

-- 历史条目紧跟 banner；实时条目都追加在历史之后
local function history_start(session)
    local first = session.entries[1]
    if first and first.kind == "banner" then return 2 end
    return 1
end

local function history_visible(history)
    local count = math.min(#history.items, history.shown)
    local list = {}
    for index = #history.items - count + 1, #history.items do
        list[#list + 1] = history.items[index]
    end
    return list
end

--- 载入会话历史，只显示最近一页。
---@param items table[]
---@return integer 显示的条数
function M.set_history(session, items)
    if type(items) ~= "table" or #items == 0 then return 0 end
    local history = { items = items, shown = math.min(#items, HISTORY_PAGE) }
    session.history = history
    local at = history_start(session)
    for offset, item in ipairs(history_visible(history)) do
        item.start = nil
        table.insert(session.entries, at + offset - 1, item)
    end
    M.redraw(session, 0)
    return history.shown
end

--- 清空输出区与历史缓存；会话切换或新建后从 pi 重新读取。
---@param session table
function M.clear(session)
    session.entries = {}
    session.streaming = nil
    session.history = nil
    session.turn = nil
    session.process_entry = nil
    local buf = session.view
    if not buf or not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) then return end
    api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
    messageView.clear(buf)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
    vim.bo[buf].modifiable = false
end

--- 往前多加载一页历史，保留阅读位置。
---@return boolean ok
---@return string 说明
function M.older(session)
    local history = session.history
    if not history then return false, "当前会话没有历史" end
    if history.shown >= #history.items then return false, "已经是最早的历史" end
    local before = history.shown
    history.shown = math.min(#history.items, before + HISTORY_PAGE)
    local at, added = history_start(session), 0
    for offset = 1, history.shown - before do
        local item = history.items[#history.items - history.shown + offset]
        item.start = nil
        added = added + #entry_lines(session, item)
        table.insert(session.entries, at + offset - 1, item)
    end
    M.redraw(session, added)
    return true, ("已加载更早的 %d 条，共 %d 条"):format(history.shown - before, history.shown)
end

--- 处理 message_start：接续已由增量开启的回复，否则另起一条。
function M.start_assistant(session)
    return entry_for(session, true)
end

--- 应用一条增量：正文追加，text_end 换成权威内容。
---@param update table assistantMessageEvent
function M.apply_update(session, update)
    local entry = entry_for(session, false)
    local index = tonumber(update.contentIndex) or 0
    local block = entry.blocks[index]
    if update.type == "text_start" then
        entry.blocks[index] = { type = "text", text = "" }
    elseif update.type == "text_delta" then
        if not block or block.type ~= "text" then
            block = { type = "text", text = "" }
            entry.blocks[index] = block
        end
        block.text = (block.text or "") .. (update.delta or "")
    elseif update.type == "text_end" then
        entry.blocks[index] = { type = "text", text = update.content or (block and block.text) or "" }
    end
    entry.text = M.summary(entry.blocks)
    update_entry(session, entry)
end

--- 用 message_end 的完整消息替换整条回复，避免增量与最终结果重复。
---@param message table AssistantMessage
function M.finish_assistant(session, message)
    local content = type(message.content) == "table" and message.content or {}
    local entry = session.streaming
    if not entry and #content == 0 then return end
    entry = entry or M.start_assistant(session)
    session.streaming = nil
    local blocks = {}
    for index, block in ipairs(content) do blocks[index - 1] = block end
    entry.blocks = blocks
    entry.text = M.summary(blocks)
    -- 标题用 pi 实际给出的模型名与时间，历史与实时同源
    if type(message.model) == "string" and message.model ~= "" then entry.model = message.model end
    if type(message.timestamp) == "number" then entry.at = message.timestamp end
    if entry.text == "" then return detach(session, entry) end
    update_entry(session, entry)
end

return M
