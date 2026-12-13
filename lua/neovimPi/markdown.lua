-- Markdown 渲染：只产出纯文本行与高亮片段，正文里不出现终端控制符
-- 渲染规则对齐 pi-tui 的 Markdown 组件（块级顺序、列表标记、表格列宽、围栏代码块）
local M = {}

-- Neovim 的 Lua 没有全局 utf8 库，逐字节解码码点
local function codes(text)
    local index = 1
    return function()
        if index > #text then return nil end
        local byte = text:byte(index)
        local size, code = 1, byte
        if byte >= 0xF0 then size, code = 4, byte - 0xF0
        elseif byte >= 0xE0 then size, code = 3, byte - 0xE0
        elseif byte >= 0xC0 then size, code = 2, byte - 0xC0 end
        for offset = 1, size - 1 do
            local next_byte = text:byte(index + offset)
            if not next_byte then break end
            code = code * 64 + (next_byte - 0x80)
        end
        local char = text:sub(index, index + size - 1)
        index = index + size
        return code, char
    end
end

--- 可见宽度：CJK 与全角标点按两列算。
---@param text string
---@return integer
function M.width(text)
    local total = 0
    for code in codes(text) do
        local wide = (code >= 0x1100 and code <= 0x115F) or (code >= 0x2E80 and code <= 0xA4CF)
            or (code >= 0xAC00 and code <= 0xD7A3) or (code >= 0xF900 and code <= 0xFAFF)
            or (code >= 0xFE30 and code <= 0xFE6F) or (code >= 0xFF00 and code <= 0xFF60)
            or (code >= 0xFFE0 and code <= 0xFFE6) or (code >= 0x1F300 and code <= 0x1F9FF)
        total = total + (wide and 2 or 1)
    end
    return total
end

--- 按宽度折行；中文按字断，英文优先在空格处断，长词强制断开。
---@param text string
---@param width integer
---@return string[]
function M.wrap(text, width)
    local limit = math.max(1, width or 1)
    if text == "" then return { "" } end
    local lines, current, used = {}, {}, 0
    local function flush()
        lines[#lines + 1] = table.concat(current)
        current, used = {}, 0
    end
    for _, piece in ipairs(M.split_words(text)) do
        local piece_width = M.width(piece)
        if used > 0 and used + piece_width > limit then flush() end
        if piece_width > limit and piece:match("^%s*$") == nil then
            -- 超长片段逐字切开，保证每行不超宽
            for _, char in codes(piece) do
                local one_width = M.width(char)
                if used + one_width > limit then flush() end
                current[#current + 1] = char
                used = used + one_width
            end
        else
            current[#current + 1] = piece
            used = used + piece_width
        end
    end
    if #current > 0 or #lines == 0 then flush() end
    return lines
end

--- 切成可折行的片段：空格与 CJK 字符各自独立，英文单词保持完整。
---@param text string
---@return string[]
function M.split_words(text)
    local pieces, buffer = {}, {}
    local function flush()
        if #buffer > 0 then
            pieces[#pieces + 1] = table.concat(buffer)
            buffer = {}
        end
    end
    for _, char in codes(text) do
        local wide = M.width(char) == 2
        if char == " " or wide then
            flush()
            pieces[#pieces + 1] = char
        else
            buffer[#buffer + 1] = char
        end
    end
    flush()
    return pieces
end

-- 行内样式：加粗、斜体、行内代码、删除线、链接
local INLINE = {
    { pattern = "%*%*([^%*]+)%*%*", group = "PiMarkdownBold" },
    { pattern = "__([^_]+)__", group = "PiMarkdownBold" },
    { pattern = "`([^`]+)`", group = "PiMarkdownCode" },
    { pattern = "~~([^~]+)~~", group = "PiMarkdownStrike" },
    { pattern = "%*([^%*]+)%*", group = "PiMarkdownItalic" },
    { pattern = "_([^_]+)_", group = "PiMarkdownItalic" },
    { pattern = "%[([^%]]+)%]%b()", group = "PiMarkdownLink" },
}

--- 去掉行内标记，返回纯文本与样式片段。
---@param text string
---@param base integer 本行已占用的列数
---@return string plain
---@return table[] marks
function M.inline(text, base)
    local plain, marks, offset = text, {}, base or 0
    for _, rule in ipairs(INLINE) do
        local position = 1
        while true do
            local start_at, end_at, inner = plain:find(rule.pattern, position)
            if not start_at then break end
            local before = plain:sub(1, start_at - 1)
            local after = plain:sub(end_at + 1)
            local replacement = inner
            if rule.group == "PiMarkdownLink" then replacement = (inner:match("^(.-)%]%b()$") or inner) end
            plain = before .. replacement .. after
            -- extmark 用字节列，中文等多字节字符必须按字节算
            local col = #before + offset
            marks[#marks + 1] = { col = col, end_col = col + #replacement, group = rule.group }
            position = start_at + #replacement
        end
    end
    return plain, marks
end

--- 把行内标记整体后移 prefix 的字节长度，并裁到本行范围内。
---@param inline_marks table[] 以整段文本字节列计的标记
---@param shift integer 前缀占用的字节数
---@param line string 实际写入缓冲区的整行
---@return table[]
local function shift_marks(inline_marks, shift, line)
    local limit = #line
    local result = {}
    for _, mark in ipairs(inline_marks) do
        local from = math.min(mark.col + (shift or 0), limit)
        local to = math.min(mark.end_col + (shift or 0), limit)
        if to > from then
            result[#result + 1] = { col = from, end_col = to, group = mark.group }
        end
    end
    return result
end

local function split_row(line)
    local cells = {}
    local body = line:gsub("^%s*|", ""):gsub("|%s*$", "")
    for cell in (body .. "|"):gmatch("(.-)|") do cells[#cells + 1] = vim.trim(cell) end
    return cells
end

local function is_separator(line)
    return line:match("^%s*|?[%s%-:|]+|?%s*$") ~= nil and line:find("%-") ~= nil and line:find("|") ~= nil
end

-- 表格按可用宽度分配列宽，超宽单元格折行；只加分隔，不写补齐空格
local function render_table(rows, width)
    local columns = 0
    for _, row in ipairs(rows) do columns = math.max(columns, #row) end
    if columns == 0 then return {} end
    local widths = {}
    for index = 1, columns do widths[index] = 3 end
    for _, row in ipairs(rows) do
        for index = 1, columns do
            widths[index] = math.max(widths[index], M.width(row[index] or ""))
        end
    end
    local total = 0
    for index = 1, columns do total = total + widths[index] end
    total = total + (columns - 1) * 3
    while total > width do
        local widest, at = 0, 1
        for index = 1, columns do
            if widths[index] > widest then widest, at = widths[index], index end
        end
        if widest <= 3 then break end
        widths[at] = widest - 1
        total = total - 1
    end
    local lines, marks = {}, {}
    for row_index, row in ipairs(rows) do
        local cells = {}
        for index = 1, columns do
            cells[index] = M.wrap(row[index] or "", widths[index])
        end
        local height = 1
        for index = 1, columns do height = math.max(height, #cells[index]) end
        for offset = 1, height do
            local parts = {}
            for index = 1, columns do
                parts[index] = cells[index][offset] or ""
            end
            lines[#lines + 1] = table.concat(parts, " │ ")
            marks[#marks + 1] = { row = #lines - 1, col = 0, end_col = #lines[#lines], group = "PiMarkdownTable" }
        end
        if row_index == 1 then
            local rule = {}
            for index = 1, columns do rule[index] = string.rep("─", widths[index]) end
            lines[#lines + 1] = table.concat(rule, "─┼─")
            marks[#marks + 1] = { row = #lines - 1, col = 0, end_col = #lines[#lines], group = "PiMarkdownTableBorder" }
        end
    end
    return lines, marks
end

--- 渲染 Markdown。
---@param text string
---@param width integer 可用列数
---@return table { lines = string[], marks = table[], open = boolean }
function M.render(text, width)
    local limit = math.max(10, width or 80)
    local lines, marks = {}, {}
    local source = vim.split(text or "", "\n", { plain = true })
    local index, open = 1, false
    local function emit(line, groups, row_marks)
        lines[#lines + 1] = line
        if groups then
            for _, group in ipairs(groups) do
                marks[#marks + 1] = { row = #lines - 1, col = 0, end_col = #line, group = group }
            end
        end
        for _, mark in ipairs(row_marks or {}) do
            mark.row = #lines - 1
            marks[#marks + 1] = mark
        end
    end
    while index <= #source do
        local line = source[index]
        if line:match("^%s*```") or line:match("^%s*~~~") then
            local marker = line:match("^%s*([`~]+)")
            index = index + 1
            local closed = false
            while index <= #source do
                local current = source[index]
                if current:match("^%s*" .. vim.pesc(marker) .. "+%s*$") then
                    closed = true
                    index = index + 1
                    break
                end
                local plain = current
                emit("  " .. plain, { "PiMarkdownCodeBlock" })
                index = index + 1
            end
            if not closed then open = true end
        elseif line:match("^%s*#+%s") then
            local level = math.min(6, #(line:match("^%s*(#+)")))
            local plain, inline_marks = M.inline(vim.trim((line:gsub("^%s*#+%s*", ""))))
            emit(plain, { "PiMarkdownHeading" .. level }, shift_marks(inline_marks, 0, plain))
            index = index + 1
        elseif line:match("^%s*>") then
            local plain, inline_marks = M.inline((line:gsub("^%s*>%s?", "")))
            emit("│ " .. plain, { "PiMarkdownQuote" }, shift_marks(inline_marks, #"│ ", "│ " .. plain))
            index = index + 1
        elseif line:match("^%s*[-%*_][%s%-%*_]*$") and line:match("%-%-%-") then
            emit(string.rep("─", math.min(limit, 40)), { "PiMarkdownHr" })
            index = index + 1
        elseif line:find("|") and is_separator(source[index + 1] or "") then
            local rows = { split_row(line) }
            index = index + 2
            while index <= #source and source[index]:find("|") do
                rows[#rows + 1] = split_row(source[index])
                index = index + 1
            end
            local table_lines, table_marks = render_table(rows, limit)
            local first_row = #lines
            for _, value in ipairs(table_lines) do lines[#lines + 1] = value end
            for _, mark in ipairs(table_marks) do
                -- 复制一份再换算绝对行号，避免原地修改影响后续匹配
                marks[#marks + 1] = {
                    row = first_row + mark.row, col = mark.col, end_col = mark.end_col, group = mark.group,
                }
            end
        elseif line:match("^%s*([%-%*%+]%s+)") or line:match("^%s*%d+[%.%)]%s+") then
            local bullet, rest = line:match("^%s*([%-%*%+]%s+)()"), nil
            if bullet then
                rest = line:sub(#bullet + 1)
                bullet = "• "
            else
                local number, at = line:match("^%s*(%d+[%.%)])%s+()")
                bullet, rest = (number or "• ") .. " ", line:sub(at)
            end
            local plain, inline_marks = M.inline(vim.trim(rest))
            emit(bullet .. plain, nil, shift_marks(inline_marks, #bullet, bullet .. plain))
            index = index + 1
        elseif vim.trim(line) == "" then
            emit("", nil)
            index = index + 1
        else
            local plain, inline_marks = M.inline(line)
            emit(plain, nil, shift_marks(inline_marks, 0, plain))
            index = index + 1
        end
    end
    return { lines = lines, marks = marks, open = open }
end

--- 渲染不可用时的降级：保留原文行，只去掉围栏标记。
---@param text string
---@return table { lines = string[], marks = table[], open = boolean }
function M.plain(text)
    local lines = {}
    for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
        if not line:match("^%s*```") and not line:match("^%s*~~~") then lines[#lines + 1] = line end
    end
    return { lines = lines, marks = {}, open = false }
end

return M
