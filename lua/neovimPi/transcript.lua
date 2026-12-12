local api = vim.api
local M = {}

-- 条目类型的行首标记；回复正文不加标记，便于复制原文
local PREFIX = { user = "> ", error = "[错误] ", stderr = "[stderr] ", exit = "[退出] " }

local function to_lines(text, prefix)
    local result = {}
    for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
        result[#result + 1] = prefix .. line
    end
    return result
end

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

-- 只呈现正文；思考与工具块留给后续任务
local function summary(blocks)
    local parts = {}
    for _, block in ipairs(ordered(blocks)) do
        if block.type == "text" and block.text and block.text ~= "" then
            parts[#parts + 1] = block.text
        end
    end
    return table.concat(parts, "\n\n")
end

local function entry_lines(entry)
    local result = to_lines(entry.text or "", PREFIX[entry.kind] or "")
    result[#result + 1] = ""
    return result
end

local function at_bottom(win)
    local bottom = api.nvim_win_call(win, function() return vim.fn.line("w$") end)
    return bottom >= api.nvim_buf_line_count(api.nvim_win_get_buf(win))
end

-- 只替换变化的行；窗口停在末尾时继续跟随新内容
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
    local buf = session.view
    if not buf or not api.nvim_buf_is_valid(buf) then return entry end
    session.entries = session.entries or {}
    entry.index = #session.entries + 1
    entry.lines = {}
    session.entries[entry.index] = entry
    local lines = entry_lines(entry)
    -- 空缓冲区只有一个空行，首条记录直接替换它，避免开头多一行空白
    local empty = api.nvim_buf_line_count(buf) == 1
        and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
    entry.start = empty and 1 or api.nvim_buf_line_count(buf) + 1
    write_region(session, entry.start, empty and 1 or 0, lines)
    entry.lines = lines
    return entry
end

local function update_entry(session, entry)
    if not entry.start then return entry end
    local lines = entry_lines(entry)
    local old = entry.lines or {}
    local common = 0
    while common < #old and common < #lines and old[common + 1] == lines[common + 1] do
        common = common + 1
    end
    if common == #old and common == #lines then return entry end
    local tail = {}
    for index = common + 1, #lines do tail[#tail + 1] = lines[index] end
    write_region(session, entry.start + common, #old - common, tail)
    local delta = #lines - #old
    entry.lines = lines
    for index = entry.index + 1, #session.entries do
        local later = session.entries[index]
        later.start = later.start + delta
    end
    return entry
end

local function detach(session, entry)
    if not entry.start then return end
    local count = #entry.lines
    write_region(session, entry.start, count, {})
    table.remove(session.entries, entry.index)
    for index = entry.index, #session.entries do
        local later = session.entries[index]
        later.index = index
        later.start = later.start - count
    end
end

local function add(session, kind, text)
    insert_entry(session, { kind = kind, text = text })
end

--- 进程启动后写入一行记录，重启时与旧内容分开。
function M.banner(session, root)
    add(session, "banner", "pi 已连接 · " .. root)
end

--- 本地记录用户发出的提示。
function M.add_user(session, text)
    add(session, "user", text)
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

--- 开始一条流式回复。
function M.start_assistant(session)
    session.streaming = insert_entry(session, { kind = "assistant", text = "", blocks = {} })
    return session.streaming
end

--- 应用一条增量：正文追加，text_end 换成权威内容。
---@param update table assistantMessageEvent
function M.apply_update(session, update)
    local entry = session.streaming or M.start_assistant(session)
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
    entry.text = summary(entry.blocks)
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
    entry.text = summary(blocks)
    if entry.text == "" then return detach(session, entry) end
    update_entry(session, entry)
end

return M
