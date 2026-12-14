-- Markdown 渲染：只产出纯文本行与高亮片段，正文里不出现终端控制符
-- 渲染规则对齐 pi-tui 的 Markdown 组件（块级顺序、列表标记、表格列宽、围栏、代码块与数学）
local latex = require("neovimPi.latex")
-- 公式开关的默认值与兜底只在配置模块定义
local config = require("neovimPi.config")

local M = {}

--- 解码一个码点：返回码点、字符与下一个字节位；末尾返回 nil。
---@param text string
---@param index integer
---@return integer|nil code
---@return string|nil char
local function decode(text, index)
    local byte = text:byte(index)
    if not byte then return nil end
    local size, code = 1, byte
    if byte >= 0xF0 then size, code = 4, byte - 0xF0
    elseif byte >= 0xE0 then size, code = 3, byte - 0xE0
    elseif byte >= 0xC0 then size, code = 2, byte - 0xC0 end
    local char = text:sub(index, index + size - 1)
    for offset = 1, #char - 1 do
        code = code * 64 + (char:byte(offset + 1) - 0x80)
    end
    return code, char
end

-- 不占列的组合符：并入前一簇，不单独算宽度
local function combining(code)
    return (code >= 0x0300 and code <= 0x036F) or (code >= 0x0483 and code <= 0x0489)
        or (code >= 0x20D0 and code <= 0x20FF)
end

-- 区域指示符：成对表示一面旗帜
local function regional(code)
    return code >= 0x1F1E6 and code <= 0x1F1FF
end

-- 与前一簇相连的修饰：变体选择符、肤色修饰与标签字符
local function modifier(code)
    return (code >= 0xFE00 and code <= 0xFE0F) or (code >= 0x1F3FB and code <= 0x1F3FF)
        or (code >= 0xE0020 and code <= 0xE007F)
end

--- 取一个显示单元：基字符连同其组合符、修饰与 ZWJ 连接的下一个字符。
---@param text string
---@param index integer 起始字节位
---@return integer stop 下一个簇的起始字节位
---@return boolean special 含修饰、ZWJ 或旗帜对时为真，宽度交给 Neovim 定
local function cluster_end(text, index)
    local code, char = decode(text, index)
    if not code then return index + 1, false end
    local at, special, previous, after_zwj = index + #char, false, code, false
    while at <= #text do
        local next_code, next_char = decode(text, at)
        if not next_code then break end
        local join = after_zwj or next_code == 0x200D or combining(next_code) or modifier(next_code)
            or (regional(next_code) and regional(previous))
        if not join then break end
        if after_zwj or modifier(next_code) or regional(next_code) then special = true end
        after_zwj = next_code == 0x200D
        previous = next_code
        at = at + #next_char
    end
    return math.max(at, index + 1), special
end

-- 单码点宽度缓存：符号与表情区段首见时问一次 Neovim，之后走查表
local char_cells_cache = {}

--- 制表位：优先用调用方给的 tabstop（输出缓冲区），否则取当前缓冲区的值，取不到按 8。
---@param options table|nil
---@return integer
local function tab_step(options)
    local given = options and tonumber(options.tabstop)
    if given and given > 0 then return math.floor(given) end
    local ok, value = pcall(function() return tonumber(vim.bo.tabstop) end)
    if ok and value and value > 0 then return math.floor(value) end
    return 8
end

--- 单个码点的可见宽度：普通文字按估算表，符号与表情区段用 Neovim 的实际显示宽度。
---@param code integer
---@param char string
---@return integer
local function char_cells(code, char)
    local known = char_cells_cache[code]
    if known then return known end
    local width = latex.char_width(code)
    -- 符号与表情区段的实际宽度由 Neovim 定（含默认表情型字符），首见时问一次并缓存
    if code >= 0x1F000 or (code >= 0x2000 and code <= 0x2BFF) or (code >= 0x3000 and code <= 0x303F) then
        width = vim.fn.strdisplaywidth(char)
    end
    char_cells_cache[code] = width
    return width
end

--- 一个簇的可见宽度：普通文字走本地码点宽度，表情簇问 Neovim 的显示宽度。
local function cluster_width(text, from, stop, special)
    if special then return vim.fn.strdisplaywidth(text:sub(from, stop - 1)) end
    local total, at = 0, from
    while at < stop do
        local code, char = decode(text, at)
        if not code then break end
        total = total + char_cells(code, char)
        at = at + #char
    end
    return total
end

--- 把制表符展开成对齐到制表位的空格。
--- 展开在排版前完成，后面的宽度、折行与高亮字节坐标都按同一份文本算。
---@param text string|nil
---@param start? integer 每行行首的起始显示列（例如引用与列表前缀占掉的列）
---@param options? table { tabstop }
---@return string
function M.expand_tabs(text, start, options)
    local body = text or ""
    if not body:find("\t", 1, true) then return body end
    local step, origin = tab_step(options), start or 0
    local out, column, at = {}, origin, 1
    while at <= #body do
        local byte = body:byte(at)
        if byte == 9 then
            local spaces = step - (column % step)
            out[#out + 1] = string.rep(" ", spaces)
            column = column + spaces
            at = at + 1
        elseif byte == 10 then
            out[#out + 1] = "\n"
            column = origin
            at = at + 1
        else
            local stop, special = cluster_end(body, at)
            out[#out + 1] = body:sub(at, stop - 1)
            column = column + cluster_width(body, at, stop, special)
            at = stop
        end
    end
    return table.concat(out)
end

--- 可见宽度：CJK 与全角按两列算，组合符与零宽字符不占列，制表符补到下一个制表位。
--- 表情的 ZWJ 连接、肤色修饰、变体选择符与旗帜成对按一个显示单元计。
---@param text string
---@param start? integer 起始显示列，制表符与它对齐
---@param options? table { tabstop }
---@return integer 从起始列起占用的列数
function M.width(text, start, options)
    local body = text or ""
    local step, origin = tab_step(options), start or 0
    local column, at = origin, 1
    while at <= #body do
        local byte = body:byte(at)
        if byte == 9 then
            column = column + step - (column % step)
            at = at + 1
        else
            local stop, special = cluster_end(body, at)
            column = column + cluster_width(body, at, stop, special)
            at = stop
        end
    end
    return column - origin
end

--- 按显示宽度裁剪一行；只用于装饰线，正文不改写。
---@param text string
---@param width? integer
---@return string
function M.clip(text, width)
    local limit = math.max(0, width or 0)
    local used, out, at = 0, {}, 1
    local body = text or ""
    while at <= #body do
        local stop, special = cluster_end(body, at)
        local cluster = body:sub(at, stop - 1)
        local size = cluster_width(body, at, stop, special)
        if used + size > limit then break end
        out[#out + 1] = cluster
        used = used + size
        at = stop
    end
    return table.concat(out)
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
            -- 超长片段逐簇切开，保证每行不超宽且不拆散表情
            for _, cluster in ipairs(M.clusters(piece)) do
                if used + cluster.width > limit then flush() end
                current[#current + 1] = cluster.text
                used = used + cluster.width
            end
        else
            current[#current + 1] = piece
            used = used + piece_width
        end
    end
    if #current > 0 or #lines == 0 then flush() end
    return lines
end

--- 切成可折行的片段：空格与 CJK 字符各自独立，英文单词保持完整，表情整簇不拆。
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
    local body = text or ""
    local at = 1
    while at <= #body do
        local stop, special = cluster_end(body, at)
        local cluster = body:sub(at, stop - 1)
        if cluster == " " or cluster_width(body, at, stop, special) >= 2 then
            flush()
            pieces[#pieces + 1] = cluster
        else
            buffer[#buffer + 1] = cluster
        end
        at = stop
    end
    flush()
    return pieces
end

--- 把一个显示单元一个显示单元地取出来，附带各自的可见宽度。
---@param text string
---@return table[] { text, width }
function M.clusters(text)
    local list = {}
    local body = text or ""
    local at = 1
    while at <= #body do
        local stop, special = cluster_end(body, at)
        list[#list + 1] = { text = body:sub(at, stop - 1), width = cluster_width(body, at, stop, special) }
        at = stop
    end
    return list
end

--- 渲染一段数学：失败或不受支持时返回 nil，由调用方保留原文。
---@param source string
---@param display boolean
---@return string|nil
local function render_math(source, display)
    local ok, rendered = pcall(latex.render, source, { display = display, width = M.width })
    if not ok or type(rendered) ~= "string" or rendered == "" then return nil end
    return rendered
end

-- 行内扫描的起始字符：转义、行内代码、数学与强调
local INLINE_START = "[%$\\`%*_~%[]"

--- 找未转义的分隔符：前面连续反斜杠为偶数才算。
local function find_unescaped(text, needle, from)
    local at = text:find(needle, from, true)
    while at do
        local slashes, probe = 0, at - 1
        while probe >= 1 and text:sub(probe, probe) == "\\" do
            slashes = slashes + 1
            probe = probe - 1
        end
        if slashes % 2 == 0 then return at end
        at = text:find(needle, at + #needle, true)
    end
    return nil
end

--- 行内公式判定：返回 { content, finish }；未闭合或像金额/变量时返回 nil。
---@param text string
---@param index integer 起始字节位
---@return table|nil
local function match_math(text, index)
    local tail = text:sub(index)
    local opening, closing
    if tail:sub(1, 2) == "$$" then
        opening, closing = "$$", "$$"
    elseif tail:sub(1, 2) == "\\(" then
        opening, closing = "\\(", "\\)"
    elseif tail:sub(1, 2) == "\\[" then
        opening, closing = "\\[", "\\]"
    elseif tail:sub(1, 1) == "$" and tail:match("^%$%s") == nil then
        opening, closing = "$", "$"
    else
        return nil
    end
    local content_start = index + #opening
    local close_at = find_unescaped(text, closing, content_start)
    if not close_at then return nil end
    local content = text:sub(content_start, close_at - 1)
    if opening == "$" then
        local after = text:sub(close_at + 1)
        local shell_variable = content:match("^[A-Z_][A-Z0-9_]*[^A-Za-z0-9_%s]?$") ~= nil
            and after:match("^[A-Za-z_][A-Za-z0-9_]*") ~= nil
        -- 行内公式不跨行；金额、shell 变量与代码里的 $ 都留给正文
        if content:match("%s$") or after:match("^%d") or shell_variable or content:find("`", 1, true) then
            return nil
        end
    end
    if content == "" then return nil end
    return { content = content, finish = close_at + #closing }
end

-- 行内强调：与旧版的匹配规则一致，只是改成逐段递归
local EMPHASIS = {
    { pattern = "^%*%*([^%*]+)%*%*", group = "PiMarkdownBold" },
    { pattern = "^__([^_]+)__", group = "PiMarkdownBold" },
    { pattern = "^~~([^~]+)~~", group = "PiMarkdownStrike" },
    { pattern = "^%*([^%*]+)%*", group = "PiMarkdownItalic" },
    { pattern = "^_([^_]+)_", group = "PiMarkdownItalic" },
}

local scan_inline

local function emit_text(state, text)
    if text == "" then return end
    state.parts[#state.parts + 1] = text
    state.length = state.length + #text
    if state.column then state.column = state.column + M.width(text) end
end

--- 写入不含样式的文本：带制表符时按当前显示列展开成空格，字节长度跟着变化。
local function emit_plain(state, text)
    if not state.column or not text:find("\t", 1, true) then
        emit_text(state, text)
        return
    end
    local step, at = state.tabstop, 1
    while at <= #text do
        local tab = text:find("\t", at, true)
        if not tab then
            emit_text(state, text:sub(at))
            return
        end
        emit_text(state, text:sub(at, tab - 1))
        emit_text(state, string.rep(" ", step - (state.column % step)))
        at = tab + 1
    end
end

local function emit_styled(state, text, group)
    local from = state.length
    emit_plain(state, text)
    if group and state.length > from then
        state.marks[#state.marks + 1] = { col = from, end_col = state.length, group = group }
    end
end

--- 行内代码：连续的同样数量的反引号成对。
local function match_code(text, index)
    local ticks = text:match("^(`+)", index)
    if not ticks then return nil end
    local from = index + #ticks
    local close_at = text:find(ticks, from, true)
    while close_at and text:sub(close_at + #ticks, close_at + #ticks) == "`" do
        close_at = text:find(ticks, close_at + #ticks + 1, true)
    end
    if not close_at then return nil end
    return { content = text:sub(from, close_at - 1), finish = close_at + #ticks }
end

--- 认一个行内结构；返回下一个字节位，认不出返回 nil。
local function try_inline_token(text, index, state, depth)
    local char = text:sub(index, index)
    if char == "$" or char == "\\" then
        local math = match_math(text, index)
        if math then
            local rendered = state.render_latex and render_math(math.content, false) or nil
            if rendered then
                emit_styled(state, rendered, "PiMath")
            else
                emit_styled(state, text:sub(index, math.finish - 1), nil)
            end
            return math.finish
        end
    end
    if char == "`" then
        local span = match_code(text, index)
        if span then
            emit_styled(state, span.content, "PiMarkdownCode")
            return span.finish
        end
    end
    if char == "\\" then
        local escaped = text:sub(index + 1, index + 1)
        if escaped ~= "" and escaped:match("[%p]") then
            emit_text(state, escaped)
            return index + 2
        end
        return nil
    end
    if char == "*" or char == "_" or char == "~" then
        if depth > 4 then return nil end
        local tail = text:sub(index)
        for _, rule in ipairs(EMPHASIS) do
            local _, to, inner = tail:find(rule.pattern)
            if inner and #inner > 0 then
                local from = state.length
                scan_inline(inner, state, depth + 1)
                if state.length > from then
                    state.marks[#state.marks + 1] = { col = from, end_col = state.length, group = rule.group }
                end
                return index + to
            end
        end
        return nil
    end
    if char == "[" then
        local label = text:match("^%[([^%]]+)%]%b()", index)
        if label then
            local whole = text:match("^%[[^%]]+%]%b()", index)
            emit_styled(state, label, "PiMarkdownLink")
            return index + #whole
        end
        return nil
    end
    return nil
end

--- 扫描一段行内文本，把纯文本与样式片段累积到 state。
scan_inline = function(text, state, depth)
    local index, length = 1, #text
    while index <= length do
        local char = text:sub(index, index)
        if char == "\t" then
            emit_plain(state, char)
            index = index + 1
        elseif char:find(INLINE_START) == nil then
            local stop = text:find(INLINE_START, index + 1)
            local chunk = text:sub(index, (stop or length + 1) - 1)
            emit_plain(state, chunk)
            index = index + #chunk
        else
            local next_index = try_inline_token(text, index, state, depth)
            if next_index then
                index = next_index
            else
                emit_text(state, char)
                index = index + 1
            end
        end
    end
end

--- 解析行内标记：转义、行内代码、数学与强调。
--- 行内公式里的矩阵与堆叠上下标会打出多行，plain 因此可能带换行，写入缓冲区前必须按 \n 拆行。
---@param text string
---@param base? integer 本行已占用的列数
---@param options? table 渲染选项，renderLatex 为 false 时保留公式原文
---@return string plain
---@return table[] marks
---@param start? integer 本段文本行首的显示列（例如引用、列表前缀占掉的列）
function M.inline(text, base, options, start)
    local body = text or ""
    local state = {
        parts = {},
        length = 0,
        marks = {},
        render_latex = not options or options.renderLatex ~= false,
    }
    -- 只在有制表符时跟踪显示列：展开成空格后，后续样式字节坐标仍按同一份文本算
    if body:find("\t", 1, true) then
        state.column = start or base or 0
        state.tabstop = tab_step(options)
    end
    scan_inline(body, state, 0)
    local shift = base or 0
    local marks = {}
    for _, mark in ipairs(state.marks) do
        marks[#marks + 1] = { col = mark.col + shift, end_col = mark.end_col + shift, group = mark.group }
    end
    return table.concat(state.parts), marks
end

--- 表行切分：只有不在公式、行内代码与转义里的竖线才算列分隔。
---@param line string
---@return string[]
local function split_row(line)
    local body = vim.trim(line)
    local cells, buffer = {}, {}
    local function flush_cell()
        cells[#cells + 1] = vim.trim(table.concat(buffer))
        buffer = {}
    end
    local index = 1
    while index <= #body do
        local char = body:sub(index, index)
        local span = nil
        if char == "$" or char == "\\" then
            local math = match_math(body, index)
            if math then span = math.finish end
        end
        if not span and char == "`" then
            local code = match_code(body, index)
            if code then span = code.finish end
        end
        if span then
            buffer[#buffer + 1] = body:sub(index, span - 1)
            index = span
        elseif char == "\\" then
            buffer[#buffer + 1] = body:sub(index, index + 1)
            index = index + 2
        elseif char == "|" then
            flush_cell()
            index = index + 1
        else
            buffer[#buffer + 1] = char
            index = index + 1
        end
    end
    if #buffer > 0 then flush_cell() end
    -- 行首竖线切出的空单元格不是数据
    if #cells > 0 and body:sub(1, 1) == "|" then table.remove(cells, 1) end
    if #cells == 0 then cells[1] = "" end
    return cells
end

local function is_separator(line)
    return line:match("^%s*|?[%s%-:|]+|?%s*$") ~= nil and line:find("%-") ~= nil and line:find("|") ~= nil
end

--- 一段区间里是否出现表格表头，独立公式不跨越表格。
local function contains_table_start(source, from, to)
    for at = from, math.min(to, #source) - 1 do
        local header, delimiter = source[at] or "", source[at + 1] or ""
        if is_separator(delimiter) and (header:find("|", 1, true) or delimiter:find("|", 1, true)) then
            return true
        end
    end
    return false
end

-- 数学块：$$…$$ 与 \[…\] 必须在行首，缩进不超过三列
local function find_display_block(source, index, opener, closer)
    local line = source[index]
    local indent = line:match("^(%s*)")
    if #indent > 3 then return nil end
    local body = line:sub(#indent + 1)
    if body:sub(1, #opener) ~= opener then return nil end
    local rest = body:sub(#opener + 1)
    local escaped_closer = vim.pesc(closer)
    local same_line = rest:match("^(.-)" .. escaped_closer .. "%s*$")
    if same_line then
        if vim.trim(same_line) == "" then return nil end
        return { finish = index, text = same_line, from = index }
    end
    local parts = {}
    if rest ~= "" then parts[#parts + 1] = rest end
    for probe = index + 1, #source do
        local content = source[probe]:match("^(.-)" .. escaped_closer .. "[ \t]*$")
        if content then
            if content ~= "" then parts[#parts + 1] = content end
            if #parts == 0 then return nil end
            return { finish = probe, text = table.concat(parts, "\n"), from = index }
        end
        parts[#parts + 1] = source[probe]
    end
    return nil
end

-- 单独成行的显示数学环境：equation、align、cases 与矩阵族
local DISPLAY_ENVIRONMENTS = {
    equation = true, ["equation*"] = true, displaymath = true,
    align = true, ["align*"] = true, alignat = true, ["alignat*"] = true,
    aligned = true, alignedat = true, gather = true, ["gather*"] = true, gathered = true,
    multline = true, ["multline*"] = true, eqnarray = true, ["eqnarray*"] = true, split = true,
    cases = true, ["cases*"] = true,
    array = true, matrix = true, smallmatrix = true,
    pmatrix = true, bmatrix = true, Bmatrix = true, vmatrix = true, Vmatrix = true,
}

local function find_environment_block(source, index)
    local environment, rest = source[index]:match("^%s*\\begin{([A-Za-z]+%*?)}(.*)$")
    if not environment or not DISPLAY_ENVIRONMENTS[environment] then return nil end
    -- 环境名之后只允许列格式，例如 \begin{array}{cc}
    if rest:match("^%s*$") == nil and rest:match("^%s*{[^}]*}%s*$") == nil then return nil end
    local closer = "\\end{" .. environment .. "}"
    for probe = index + 1, #source do
        if vim.trim(source[probe]) == closer then
            local lines = {}
            for at = index, probe do lines[#lines + 1] = source[at] end
            return { finish = probe, text = table.concat(lines, "\n"), from = index }
        end
    end
    return nil
end

--- 代码块的语言标记：围栏后的第一个词。
local function fence_language(line)
    return (line:match("^%s*[`~]+%s*(%S*)") or ""):gsub("^%{", ""):gsub("[{},]?$", "")
end

local MATH_LANGUAGES = { latex = true, tex = true, math = true, ltx = true }

-- rails 与 rounded 的字形，和 messageView 的边框同一套语义：横线样式不画侧边
local EDGES = {
    rails = { top = "─", top_right = "─", bottom = "─", bottom_right = "─", side = "" },
    rounded = { top = "╭", top_right = "╮", bottom = "╰", bottom_right = "╯", side = "│" },
}

--- 代码块画成带语言标记的框：样式取自配置，字形来自 EDGES，不写死圆角。
--- 盒式框放不下时退回横线样式；流式未闭合时不画收尾线。
---@param language string
---@param body string[]
---@param limit integer
---@param unclosed boolean
---@param style? string "rails" 或 "rounded"
---@return table[] entries { text, groups, label_marks }
local function render_code_block(language, body, limit, unclosed, style)
    local requested = EDGES[style] or EDGES.rails
    local label = language or ""
    local content = 0
    for _, line in ipairs(body) do content = math.max(content, M.width(line)) end
    content = math.max(content, M.width(label) + 1)
    -- 盒式框放不下时整套字形退回横线样式，不混用圆角与无边线
    local boxed = requested.side ~= "" and content + 4 <= limit
    local edge = boxed and requested or EDGES.rails
    local width = boxed and content + 4 or math.min(limit, math.max(content + 2, M.width(label) + 5))
    local head = edge.top .. "─ " .. label .. " "
    local header = head .. string.rep("─", math.max(0, width - M.width(head) - 1)) .. edge.top_right
    local entries = {
        {
            text = M.clip(header, limit),
            groups = { "PiBorder" },
            label_marks = { { col = #(edge.top .. "─ "), end_col = #(edge.top .. "─ ") + #label, group = "PiCode" } },
        },
    }
    for _, line in ipairs(body) do
        local row = "  " .. line
        if boxed then
            row = edge.side .. " " .. line .. string.rep(" ", math.max(0, width - 4 - M.width(line))) .. " " .. edge.side
        end
        entries[#entries + 1] = { text = row, groups = { "PiCode" } }
    end
    if not unclosed then
        local footer = edge.bottom .. string.rep("─", math.max(0, width - 2)) .. edge.bottom_right
        entries[#entries + 1] = { text = M.clip(footer, limit), groups = { "PiBorder" } }
    end
    return entries
end

-- 表格先渲染单元格再分配列宽，超宽单元格折行；只加分隔，不写补齐空格

--- 把行内结果按渲染行拆开，样式片段折算成每行内的字节列。
---@param plain string
---@param inline_marks table[]
---@return table[] rows { text, start, marks }
local function split_inline_lines(plain, inline_marks)
    local rows = {}
    for part in ((plain or "") .. "\n"):gmatch("(.-)\n") do
        rows[#rows + 1] = { text = part, start = 0, marks = {} }
    end
    local offset = 0
    for _, row in ipairs(rows) do
        row.start = offset
        offset = offset + #row.text + 1
    end
    for _, mark in ipairs(inline_marks or {}) do
        local mark_from, mark_to = mark.col or 0, mark.end_col or 0
        for _, row in ipairs(rows) do
            local from = math.max(mark_from, row.start)
            local to = math.min(mark_to, row.start + #row.text)
            if to > from then
                row.marks[#row.marks + 1] = { col = from - row.start, end_col = to - row.start, group = mark.group }
            end
        end
    end
    return rows
end

--- 单元格按列宽折行，片段带自己的字节起点，样式跟着落到折出来的行上。
---@param rows table[] split_inline_lines 的结果
---@param limit integer
---@return table[] entries { text, marks }
local function wrap_cell(rows, limit)
    local entries = {}
    for _, row in ipairs(rows) do
        local offset = 0
        for _, segment in ipairs(M.wrap(row.text, limit)) do
            local entry = { text = segment, marks = {} }
            for _, mark in ipairs(row.marks) do
                local from = math.max(mark.col, offset)
                local to = math.min(mark.end_col, offset + #segment)
                if to > from then
                    entry.marks[#entry.marks + 1] = { col = from - offset, end_col = to - offset, group = mark.group }
                end
            end
            entries[#entries + 1] = entry
            offset = offset + #segment
        end
    end
    return entries
end

--- 一个已折行单元格里最宽那一行的可见宽度。
---@param entries table[]
---@return integer
local function widest_line(entries)
    local widest = 0
    for _, entry in ipairs(entries) do widest = math.max(widest, M.width(entry.text)) end
    return widest
end

-- 表格分隔符：常规在两列之间留单列竖线；压紧后不留空格，给内容腾出列
local SEPARATOR = {
    normal = { gap = " │ ", cells = 3, rule = "─┼─" },
    compact = { gap = "│", cells = 1, rule = "┼" },
}
-- 每列下限：常规 3 列沿用原样，压紧后至少要放下两个全角字才算可读
local NORMAL_MIN = 3
local COMPACT_MIN = 4

--- 渲染每格并按渲染后的可见宽度量列，源码宽度不参与。
---@param rows string[][]
---@param columns integer
---@param options? table
---@param floor? integer 每列的最小宽度
---@return table[][] laid_out 每行每格的折行结果
---@return integer[] widths
local function layout_cells(rows, columns, options, floor)
    local lowest = floor or NORMAL_MIN
    local cells, widths = {}, {}
    for index = 1, columns do widths[index] = lowest end
    for row_index, row in ipairs(rows) do
        cells[row_index] = {}
        for index = 1, columns do
            local plain, inline_marks = M.inline(row[index] or "", 0, options)
            local laid_out = split_inline_lines(plain, inline_marks)
            cells[row_index][index] = laid_out
            widths[index] = math.max(widths[index], widest_line(laid_out))
        end
    end
    return cells, widths
end

--- 一组列宽加分隔符占用的总列数。
local function total_width(widths, separator)
    local total = (#widths - 1) * separator.cells
    for index = 1, #widths do total = total + widths[index] end
    return total
end

--- 总宽超限时从最宽的列开始收，收到下限为止。
---@param widths integer[]
---@param width integer
---@param separator table
---@param floor? integer
local function shrink_widths(widths, width, separator, floor)
    local lowest = floor or NORMAL_MIN
    local total = total_width(widths, separator)
    while total > width do
        local widest, at = 0, 1
        for index = 1, #widths do
            if widths[index] > widest then widest, at = widths[index], index end
        end
        if widest <= lowest then break end
        widths[at] = widest - 1
        total = total - 1
    end
end

--- 按显示宽度补空格：中文按两列算，已够宽时原样返回。
---@param text string
---@param width integer
---@return string
local function pad_cell(text, width)
    local missing = width - M.width(text)
    if missing <= 0 then return text end
    return text .. string.rep(" ", missing)
end

--- 拼一行表格：非末列按分配宽度补齐，末列不补，行尾空白裁掉。
---@param folded table[][] 每格的折行结果
---@param widths integer[]
---@param offset integer 本行取每格的第几条
---@param separator table
---@return string line
---@return integer[] lead
local function build_row_line(folded, widths, offset, separator)
    local parts, lead, at = {}, {}, 0
    for index = 1, #widths do
        local entry = folded[index][offset]
        local text = entry and entry.text or ""
        if index < #widths then text = pad_cell(text, widths[index]) end
        parts[index] = text
        lead[index] = at
        at = at + #text + #separator.gap
    end
    -- 末列为空续行时连接符会留下行尾空格，裁掉才算干净的表格行
    local line = table.concat(parts, separator.gap)
    if parts[#parts]:match("^ *$") then line = (line:gsub(" +$", "")) end
    return line, lead
end

--- 把各格的样式片段挪到整行的绝对字节列。
---@param folded table[][] 每格的折行结果
---@param lead integer[]
---@param offset integer
---@return table[] marks
local function row_marks_of(folded, lead, offset)
    local found = {}
    for index = 1, #lead do
        local entry = folded[index][offset]
        for _, mark in ipairs(entry and entry.marks or {}) do
            found[#found + 1] = {
                col = lead[index] + mark.col, end_col = lead[index] + mark.end_col, group = mark.group,
            }
        end
    end
    return found
end

--- 追加一行表格：单元格按列宽折行，行高取最高的一格。
---@param laid_out table[] 本行各格的渲染结果
---@param widths integer[]
---@param lines string[]
---@param marks table[]
local function append_table_row(laid_out, widths, lines, marks, separator)
    local folded, height = {}, 1
    for index = 1, #widths do
        folded[index] = wrap_cell(laid_out[index] or {}, widths[index])
        height = math.max(height, #folded[index])
    end
    for offset = 1, height do
        local line, lead = build_row_line(folded, widths, offset, separator)
        lines[#lines + 1] = line
        marks[#marks + 1] = { row = #lines - 1, col = 0, end_col = #line, group = "PiMarkdownTable" }
        for _, mark in ipairs(row_marks_of(folded, lead, offset)) do
            mark.row = #lines - 1
            mark.end_col = math.min(mark.end_col, #line)
            if mark.end_col > mark.col then marks[#marks + 1] = mark end
        end
    end
end

--- 表头下的分隔线：每列长度与渲染后的列宽一致。
---@param widths integer[]
---@param lines string[]
---@param marks table[]
local function append_table_rule(widths, lines, marks, separator)
    local rule = {}
    for index = 1, #widths do rule[index] = string.rep("─", widths[index]) end
    lines[#lines + 1] = table.concat(rule, separator.rule)
    marks[#marks + 1] = { row = #lines - 1, col = 0, end_col = #lines[#lines], group = "PiMarkdownTableBorder" }
end

--- 按给定列宽与分隔符拼出整张表。
---@param cells table[][] 每行每格的折行结果
---@param widths integer[]
---@param separator table
---@return string[] lines
---@return table[] marks
local function build_table(cells, widths, separator)
    local lines, marks = {}, {}
    for row_index = 1, #cells do
        append_table_row(cells[row_index], widths, lines, marks, separator)
        if row_index == 1 then append_table_rule(widths, lines, marks, separator) end
    end
    return lines, marks
end

--- 表头每个单元格渲染后的文字，纵向排版时当字段名用。
---@param fold table[][] 表头各格的渲染结果
---@return string[]
local function header_keys(fold)
    local keys = {}
    for column, entries in ipairs(fold or {}) do
        local parts = {}
        for _, entry in ipairs(entries) do parts[#parts + 1] = entry.text end
        keys[column] = table.concat(parts, " ")
    end
    return keys
end

--- 连单列竖线都放不下时的可读降级：一行一个字段，键取表头，值保留渲染后的样式。
---@param cells table[][]
---@param width integer
---@return string[] lines
---@return table[] marks
local function render_stacked(cells, width)
    local keys = header_keys(cells[1])
    local lines, marks = {}, {}
    for row_index = 2, #cells do
        if row_index > 2 then lines[#lines + 1] = "" end
        for column = 1, #keys do
            local key = M.clip(keys[column] or "", math.max(2, math.floor(width / 2)))
            local head = key ~= "" and (key .. ": ") or ""
            local lead = M.width(head)
            local budget = math.max(1, width - lead)
            local folded = wrap_cell(cells[row_index][column] or {}, budget)
            if #folded == 0 then folded = { { text = "", marks = {} } } end
            for offset, entry in ipairs(folded) do
                local prefix = offset == 1 and head or string.rep(" ", lead)
                local line = prefix .. entry.text
                local row = #lines
                lines[#lines + 1] = line
                marks[#marks + 1] = { row = row, col = 0, end_col = #prefix, group = "PiMarkdownTableBorder" }
                marks[#marks + 1] = { row = row, col = #prefix, end_col = #line, group = "PiMarkdownTable" }
                for _, mark in ipairs(entry.marks) do
                    marks[#marks + 1] = {
                        row = row, col = #prefix + mark.col, end_col = #prefix + mark.end_col, group = mark.group,
                    }
                end
            end
        end
    end
    return lines, marks
end

--- 渲染表格：单元格走行内解析，列宽按渲染后的可见宽度分配。
--- 常规分隔符放不下时先压紧，仍放不下才按行纵向排版，任何一步都不输出超宽行。
---@param rows string[][]
---@param width integer
---@param options? table 渲染选项，renderLatex 为 false 时单元格保留公式原文
---@return string[] lines
---@return table[] marks
local function render_table(rows, width, options)
    local columns = 0
    for _, row in ipairs(rows) do columns = math.max(columns, #row) end
    if columns == 0 then return {}, {} end
    local cells, natural = layout_cells(rows, columns, options, NORMAL_MIN)
    local widths = vim.deepcopy(natural)
    shrink_widths(widths, width, SEPARATOR.normal, NORMAL_MIN)
    local fits_normal = total_width(widths, SEPARATOR.normal) <= width
    -- 某列被压到放不下两个全角字时，常规分隔符等于吃掉内容列，先换压紧分隔符
    local cramped = false
    for index, value in ipairs(widths) do
        if value < COMPACT_MIN and natural[index] > value then cramped = true end
    end
    if fits_normal and not cramped then
        return build_table(cells, widths, SEPARATOR.normal)
    end
    local tight_cells, tight = layout_cells(rows, columns, options, COMPACT_MIN)
    shrink_widths(tight, width, SEPARATOR.compact, COMPACT_MIN)
    if total_width(tight, SEPARATOR.compact) <= width then
        return build_table(tight_cells, tight, SEPARATOR.compact)
    end
    if fits_normal then return build_table(cells, widths, SEPARATOR.normal) end
    return render_stacked(cells, width)
end

--- 渲染 Markdown。
---@param text string
---@param width? integer 可用列数
---@param runtime? table 渲染期取值（tabstop），与配置合并
---@return table { lines = string[], marks = table[], open = boolean }
function M.render(text, width, runtime)
    local limit = math.max(10, width or 80)
    ---@type table
    local options = config.get()
    if type(runtime) == "table" and runtime.tabstop then options.tabstop = runtime.tabstop end
    local lines, marks = {}, {}
    local source = vim.split(text or "", "\n", { plain = true })
    local index, open = 1, false
    local function inline(text, start)
        return M.inline(text, 0, options, start)
    end
    -- 写入一行：整行样式覆盖整行，行内片段裁到本行字节范围内
    local function emit_line(text, groups, row_marks)
        lines[#lines + 1] = text
        if groups then
            for _, group in ipairs(groups) do
                marks[#marks + 1] = { row = #lines - 1, col = 0, end_col = #text, group = group }
            end
        end
        local size = #text
        for _, mark in ipairs(row_marks or {}) do
            local from = math.max(0, math.min(mark.col or 0, size))
            local to = math.max(from, math.min(mark.end_col or from, size))
            if to > from then
                marks[#marks + 1] = { row = #lines - 1, col = from, end_col = to, group = mark.group }
            end
        end
    end

    -- 写入一段行内文本：矩阵与堆叠上下标会打出多行，按真实行拆开并重新折算样式片段。
    -- prefix 只加在首行，续行用 continuation 对齐；后续行号由 emit_line 递增。
    local function emit_inline(prefix, continuation, plain, groups, inline_marks)
        local start = 0
        for index, part in ipairs(vim.split(plain, "\n", { plain = true })) do
            local lead = index == 1 and (prefix or "") or (continuation or "")
            local stop = start + #part
            local row_marks = {}
            for _, mark in ipairs(inline_marks or {}) do
                row_marks[#row_marks + 1] = {
                    col = #lead + math.max(mark.col, start) - start,
                    end_col = #lead + math.min(mark.end_col, stop) - start,
                    group = mark.group,
                }
            end
            emit_line(lead .. part, groups, row_marks)
            start = stop + 1
        end
    end

    -- 排版结果能否整行放进当前宽度；二维排版不能逐行折行
    local function fits(lines)
        for _, line in ipairs(lines) do
            if M.width(line) > limit then return false end
        end
        return true
    end

    -- 独立公式：渲染成多行排版；关闭、过窄或语法不支持时按原始行逐字保留
    local function emit_math_block(block)
        local rendered = nil
        if options.renderLatex ~= false then rendered = render_math(block.text, true) end
        local layout = rendered and vim.split(rendered, "\n", { plain = true }) or nil
        if layout and fits(layout) then
            for _, line in ipairs(layout) do emit_line(line, { "PiMath" }) end
        else
            for at = block.from, block.finish do emit_line(source[at] or "", nil) end
        end
        return block.finish
    end

    -- 数学围栏：闭合后才排版；未闭合保留围栏内原文，排不了仍按代码块显示
    local function emit_math_fence(body, unclosed)
        local layout = nil
        if not unclosed and options.renderLatex ~= false then
            local rendered = render_math(body, true)
            layout = rendered and vim.split(rendered, "\n", { plain = true }) or nil
        end
        if layout and fits(layout) then
            for _, line in ipairs(layout) do emit_line(line, { "PiMath" }) end
            return
        end
        if unclosed then
            for _, line in ipairs(vim.split(body, "\n", { plain = true })) do emit_line(line, nil) end
            return
        end
        for _, entry in ipairs(render_code_block("math", vim.split(body, "\n", { plain = true }), limit, false,
            options.style)) do
            emit_line(entry.text, entry.groups, entry.label_marks)
        end
    end

    while index <= #source do
        local line = source[index]
        local math_block
        if line:match("^%s*%$%$") then
            math_block = find_display_block(source, index, "$$", "$$")
        elseif line:match("^%s*\\%[") then
            math_block = find_display_block(source, index, "\\[", "\\]")
        elseif line:find("\\begin{", 1, true) then
            math_block = find_environment_block(source, index)
        end
        if math_block and contains_table_start(source, math_block.from, math_block.finish) then
            math_block = nil
        end
        if math_block then
            index = emit_math_block(math_block) + 1
        elseif line:match("^%s*```") or line:match("^%s*~~~") then
            local marker = line:match("^%s*([`~]+)")
            local language = fence_language(line)
            local body = {}
            index = index + 1
            local closed = false
            while index <= #source do
                local current = source[index]
                if current:match("^%s*" .. vim.pesc(marker) .. "+%s*$") then
                    closed = true
                    index = index + 1
                    break
                end
                body[#body + 1] = M.expand_tabs(current, 0, options)
                index = index + 1
            end
            if not closed then
                open = true
                -- 流式：结尾只有部分围栏字符时先不显示，避免代码块抖动
                local last = body[#body]
                if last and #last < #marker and last:match("^" .. vim.pesc(marker:sub(1, 1)) .. "+$") then
                    body[#body] = nil
                end
            end
            if MATH_LANGUAGES[language] and #body > 0 then
                emit_math_fence(table.concat(body, "\n"), not closed)
            else
                for _, entry in ipairs(render_code_block(language, body, limit, not closed, options.style)) do
                    emit_line(entry.text, entry.groups, entry.label_marks)
                end
            end
        elseif line:match("^%s*#+%s") then
            local level = math.min(6, #(line:match("^%s*(#+)")))
            local plain, inline_marks = inline(vim.trim((line:gsub("^%s*#+%s*", ""))))
            emit_inline("", "", plain, { "PiMarkdownHeading" .. level }, inline_marks)
            index = index + 1
        elseif line:match("^%s*>") then
            local plain, inline_marks = inline((line:gsub("^%s*>%s?", "")), M.width("│ "))
            emit_inline("│ ", "│ ", plain, { "PiMarkdownQuote" }, inline_marks)
            index = index + 1
        elseif line:match("^%s*[-%*_][%s%-%*_]*$") and line:match("%-%-%-") then
            emit_line(string.rep("─", math.min(limit, 40)), { "PiMarkdownHr" })
            index = index + 1
        elseif line:find("|") and is_separator(source[index + 1] or "") then
            local rows = { split_row(line) }
            index = index + 2
            while index <= #source and source[index]:find("|") do
                rows[#rows + 1] = split_row(source[index])
                index = index + 1
            end
            local table_lines, table_marks = render_table(rows, limit, options)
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
            local plain, inline_marks = inline(vim.trim(rest), M.width(bullet))
            emit_inline(bullet, string.rep(" ", M.width(bullet)), plain, nil, inline_marks)
            index = index + 1
        elseif vim.trim(line) == "" then
            emit_line("", nil)
            index = index + 1
        else
            local plain, inline_marks = inline(line)
            emit_inline("", "", plain, nil, inline_marks)
            index = index + 1
        end
    end
    return { lines = lines, marks = marks, open = open }
end

--- 渲染不可用时的降级：保留原文行，只去掉围栏标记。
---@param text string
---@return table { lines = string[], marks = table[], open = boolean }
---@param options? table { tabstop }
function M.plain(text, options)
    local lines = {}
    for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
        if not line:match("^%s*```") and not line:match("^%s*~~~") then
            lines[#lines + 1] = M.expand_tabs(line, 0, options)
        end
    end
    return { lines = lines, marks = {}, open = false }
end

return M
