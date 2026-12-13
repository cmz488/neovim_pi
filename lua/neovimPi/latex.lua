-- LaTeX 数学排版：把 TeX 子集渲染成 Unicode 文本，规则对齐 pi-tui 1.8.0 的 renderLatex
-- 输出只含普通字符与空格；二维排布（分式、上下标、矩阵）在字符网格里画出来
local symbols = require("neovimPi.latexSymbols")

local M = {}

-- 私有区标记：排版节点与保护空格在文本里的占位，最终输出前全部消掉
local function private_char(offset)
    local code = 0xF0000 + offset
    return string.char(
        0xF0 + math.floor(code / 0x40000),
        0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40,
        0x80 + code % 0x40
    )
end

local LAYOUT_START = private_char(0)
local LAYOUT_END = private_char(1)
local PROTECTED_SPACE = private_char(2)
local NAMED_OPERATOR_START = private_char(4)
local NAMED_OPERATOR_END = private_char(5)
local NEGATIVE_SPACE = "\0"

--- 按 UTF-8 解码成字符数组。
---@param text string
---@return string[]
local function chars(text)
    local result = {}
    local index, length = 1, #text
    while index <= length do
        local byte = text:byte(index)
        local size = 1
        if byte >= 0xF0 then size = 4
        elseif byte >= 0xE0 then size = 3
        elseif byte >= 0xC0 then size = 2 end
        result[#result + 1] = text:sub(index, index + size - 1)
        index = index + size
    end
    return result
end

--- 字符数组的一段；越界自动裁剪。
local function slice(list, from, to)
    local out = {}
    from = math.max(1, from or 1)
    to = math.min(#list, to or #list)
    for index = from, to do out[#out + 1] = list[index] end
    return table.concat(out)
end

local function codepoint(char)
    local byte = char:byte(1) or 0
    if byte < 0x80 then return byte end
    if byte >= 0xF0 then
        return (byte - 0xF0) * 0x40000 + ((char:byte(2) or 0x80) - 0x80) * 0x1000
            + ((char:byte(3) or 0x80) - 0x80) * 0x40 + ((char:byte(4) or 0x80) - 0x80)
    end
    if byte >= 0xE0 then
        return (byte - 0xE0) * 0x1000 + ((char:byte(2) or 0x80) - 0x80) * 0x40 + ((char:byte(3) or 0x80) - 0x80)
    end
    return (byte - 0xC0) * 0x40 + ((char:byte(2) or 0x80) - 0x80)
end

--- 单个码点的可见宽度：组合符为 0，CJK 与全角为 2。
---@param code integer
---@return integer
function M.char_width(code)
    code = code or 0
    if code == 0 then return 0 end
    if code >= 0x0300 and code <= 0x036F then return 0 end
    if code >= 0x0483 and code <= 0x0489 then return 0 end
    if code >= 0x20D0 and code <= 0x20FF then return 0 end
    if code >= 0x200B and code <= 0x200F then return 0 end
    if code >= 0xFE00 and code <= 0xFE0F then return 0 end
    local wide = (code >= 0x1100 and code <= 0x115F) or (code >= 0x2E80 and code <= 0xA4CF)
        or (code >= 0xAC00 and code <= 0xD7A3) or (code >= 0xF900 and code <= 0xFAFF)
        or (code >= 0xFE30 and code <= 0xFE6F) or (code >= 0xFF00 and code <= 0xFF60)
        or (code >= 0xFFE0 and code <= 0xFFE6) or (code >= 0x1F300 and code <= 0x1F9FF)
    return wide and 2 or 1
end

--- 默认宽度实现；markdown 会传入自己的宽度函数，两边保持一致。
---@param text string
---@return integer
function M.width(text)
    local total = 0
    for _, char in ipairs(chars(text)) do total = total + M.char_width(codepoint(char)) end
    return total
end

local function trim(text)
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function trim_end(text)
    return (text:gsub("%s+$", ""))
end

local function trim_start(text)
    return (text:gsub("^%s+", ""))
end

local function split_lines(text)
    local lines = {}
    local start = 1
    while true do
        local at = text:find("\n", start, true)
        if not at then
            lines[#lines + 1] = text:sub(start)
            return lines
        end
        lines[#lines + 1] = text:sub(start, at - 1)
        start = at + 1
    end
end

--- 按字面分隔符切分，保留空片段，与 JS 的 split 一致。
local function split_cells(text, separator)
    local parts, start = {}, 1
    while true do
        local at = text:find(separator, start, true)
        if not at then
            parts[#parts + 1] = text:sub(start)
            return parts
        end
        parts[#parts + 1] = text:sub(start, at - 1)
        start = at + #separator
    end
end

local function is_whitespace(char)
    return char ~= nil and char ~= "" and char:match("^%s$") ~= nil
end

local function is_space_or_tab(char)
    return char == " " or char == "\t"
end

local function is_ascii_letter(char)
    return char ~= nil and char:match("^[A-Za-z]$") ~= nil
end

local function is_digit(char)
    return char ~= nil and char:match("^[0-9]$") ~= nil
end

--- 近似 \p{L}：ASCII 字母与绝大多数字母块，排除常见符号与标点块。
local function is_letter(char)
    local byte = char:byte(1) or 0
    if byte < 0x80 then return char:match("^[A-Za-z]$") ~= nil end
    local code = codepoint(char)
    if code < 0xAA then return false end
    if code >= 0x2100 and code <= 0x214F then return true end
    if code >= 0x2000 and code <= 0x2BFF then return false end
    if code >= 0x3000 and code <= 0x303F then return false end
    if code >= 0xFE30 and code <= 0xFE6F then return false end
    if code >= 0xFF00 and code <= 0xFF20 then return false end
    if code >= 0xE000 and code <= 0xF8FF then return false end
    if code >= 0xF0000 then return false end
    return true
end

local function is_letter_or_digit(char)
    return is_letter(char) or is_digit(char)
end

local function find_chars(list, needle, from)
    local size = #needle
    if size == 0 then return from end
    for index = from, #list - size + 1 do
        local matched = true
        for offset = 0, size - 1 do
            if list[index + offset] ~= needle[offset + 1] then
                matched = false
                break
            end
        end
        if matched then return index end
    end
    return nil
end

local function replace_characters(value, replacements)
    local out = {}
    for _, char in ipairs(chars(value)) do
        local replacement = replacements[char]
        if replacement == nil then return nil end
        out[#out + 1] = replacement
    end
    return table.concat(out)
end

local function normalize_script_value(value)
    value = trim(value)
    return (value:gsub("%s*([=+%-])%s*", "%1"))
end

local function format_unicode_script(value, kind)
    local table_for_kind = kind == "sub" and symbols.subscripts or symbols.superscripts
    return replace_characters(normalize_script_value(value), table_for_kind)
end

local function format_script(value, kind)
    local normalized = normalize_script_value(value)
    local unicode = format_unicode_script(normalized, kind)
    if unicode ~= nil then return unicode end
    local prefix = kind == "sub" and "_" or "^"
    if #chars(normalized) == 1 or (kind == "sub" and normalized:match("^[A-Za-z]+$") ~= nil) then
        return prefix .. normalized
    end
    return prefix .. "(" .. normalized .. ")"
end

local function is_simple_value(value, with_letters)
    if value == "" then return false end
    for _, char in ipairs(chars(value)) do
        local simple = is_digit(char) or char == "."
        if not simple and with_letters then simple = is_letter(char) end
        if not simple then return false end
    end
    return true
end

local function format_fraction(numerator, denominator)
    numerator = trim(numerator)
    denominator = trim(denominator)
    local simple_numerator = is_simple_value(numerator, true)
    local simple_denominator = is_simple_value(denominator, false) or #chars(denominator) == 1
    local top = simple_numerator and numerator or ("(" .. numerator .. ")")
    local bottom = simple_denominator and denominator or ("(" .. denominator .. ")")
    return top .. "/" .. bottom
end

local function format_root(value, symbol)
    value = trim(value)
    local simple = is_simple_value(value, true)
    local body = simple and value or ("(" .. value .. ")")
    return (symbol or "√") .. body
end

--- 命名算子左右补空格：紧贴字母时补一个，被括号包住时不补。
local function apply_operator_spacing(value)
    local list = chars(value)
    local out = {}
    for index, char in ipairs(list) do
        if char == NAMED_OPERATOR_START then
            local previous = out[#out]
            local attach = previous ~= nil and (is_letter_or_digit(previous) or previous == ")"
                or previous == "]" or previous == "}" or previous == LAYOUT_END)
            if attach then out[#out + 1] = " " end
        elseif char == NAMED_OPERATOR_END then
            local following = list[index + 1]
            local attach = following ~= nil and (is_letter_or_digit(following) or following == "√"
                or following == LAYOUT_START)
            if attach then out[#out + 1] = " " end
        else
            out[#out + 1] = char
        end
    end
    return table.concat(out)
end

--- 收尾：压缩空白、去掉行首尾空格、丢掉多余空行。
local function normalize_output(value)
    local text = apply_operator_spacing(value)
    text = text:gsub(NAMED_OPERATOR_START, "")
    text = text:gsub(NAMED_OPERATOR_END, "")
    local raw = split_lines(text)
    local kept = {}
    for index, line in ipairs(raw) do
        line = trim((line:gsub("[ \t]+", " ")))
        if #line > 0 or (index > 1 and index < #raw) then kept[#kept + 1] = line end
    end
    return trim(table.concat(kept, "\n"))
end

local render_layout, node_layout, pad_layout_line, join_layouts

--- 渲染一段布局文本里的节点，返回多行结果。
function render_layout(source, nodes, width_fn)
    local rendered_lines = {}
    local first_baseline = 0
    for _, source_line in ipairs(split_lines(source)) do
        local list = chars(source_line)
        local layouts = {}
        local position = 1
        local previous
        local index = 1
        while index <= #list do
            local node, after = nil, nil
            if list[index] == LAYOUT_START then
                local digits, probe = {}, index + 1
                while probe <= #list and is_digit(list[probe]) do
                    digits[#digits + 1] = list[probe]
                    probe = probe + 1
                end
                if #digits > 0 and probe <= #list and list[probe] == LAYOUT_END then
                    node = nodes[tonumber(table.concat(digits))]
                    after = probe + 1
                end
            end
            if not node then
                index = index + 1
            else
                if index > position then
                    local gap = slice(list, position, index - 1)
                    local trimmed = previous and trim_start(gap) or gap
                    trimmed = trim_end(trimmed)
                    local keep_leading = previous ~= nil and previous.type == "matrix" and gap:match("^%s") ~= nil
                    local keep_trailing = node.type == "matrix" and gap:match("%s$") ~= nil
                    local text = trimmed
                    if #trimmed > 0 then
                        text = (keep_leading and " " or "") .. trimmed .. (keep_trailing and " " or "")
                    elseif keep_leading or keep_trailing then
                        text = " "
                    end
                    layouts[#layouts + 1] = { lines = { text }, width = width_fn(text), baseline = 0 }
                end
                layouts[#layouts + 1] = node_layout(node, nodes, width_fn)
                position = after
                index = after
                previous = node
            end
        end
        if position <= #list then
            local tail = slice(list, position, #list)
            local trimmed = previous and trim_start(tail) or tail
            local text = trimmed
            if previous ~= nil and previous.type == "matrix" and tail:match("^%s") ~= nil then
                text = " " .. trimmed
            end
            layouts[#layouts + 1] = { lines = { text }, width = width_fn(text), baseline = 0 }
        end
        local joined = join_layouts(layouts, width_fn)
        if #rendered_lines == 0 then first_baseline = joined.baseline end
        for _, line in ipairs(joined.lines) do rendered_lines[#rendered_lines + 1] = line end
    end
    local width = 0
    for _, line in ipairs(rendered_lines) do width = math.max(width, width_fn(line)) end
    return { lines = rendered_lines, width = width, baseline = first_baseline }
end

--- 一个布局节点画成的块：分式上下排列，算子带上下限，其余按节点自身行与基线。
function node_layout(node, nodes, width_fn)
    if node.type == "fraction" then
        local numerator = render_layout(node.numerator, nodes, width_fn)
        local denominator = render_layout(node.denominator, nodes, width_fn)
        local content_width = math.max(numerator.width, denominator.width, 1)
        local width = content_width + 2
        local lines = {}
        for _, line in ipairs(numerator.lines) do
            lines[#lines + 1] = pad_layout_line(line, width, true, width_fn)
        end
        lines[#lines + 1] = " " .. string.rep("─", content_width) .. " "
        for _, line in ipairs(denominator.lines) do
            lines[#lines + 1] = pad_layout_line(line, width, true, width_fn)
        end
        return { lines = lines, width = width, baseline = #numerator.lines }
    end
    if node.type == "operator" then
        local content_width = math.max(width_fn(node.operator),
            node.lower == nil and 0 or width_fn(node.lower),
            node.upper == nil and 0 or width_fn(node.upper))
        local lines = {}
        if node.upper ~= nil then
            lines[#lines + 1] = pad_layout_line(node.upper, content_width, true, width_fn) .. " "
        end
        lines[#lines + 1] = pad_layout_line(node.operator, content_width, true, width_fn) .. " "
        if node.lower ~= nil then
            lines[#lines + 1] = pad_layout_line(node.lower, content_width, true, width_fn) .. " "
        end
        return { lines = lines, width = content_width + 1, baseline = node.upper == nil and 0 or 1 }
    end
    if node.type == "script" then
        local upper, lower
        if node.upper ~= nil then upper = render_layout(node.upper, nodes, width_fn) end
        if node.lower ~= nil then lower = render_layout(node.lower, nodes, width_fn) end
        local width = math.max(upper == nil and 0 or upper.width, lower == nil and 0 or lower.width)
        local lines = {}
        if upper then
            for _, line in ipairs(upper.lines) do
                lines[#lines + 1] = pad_layout_line(line, width, false, width_fn)
            end
        end
        lines[#lines + 1] = string.rep(" ", width)
        if lower then
            for _, line in ipairs(lower.lines) do
                lines[#lines + 1] = pad_layout_line(line, width, false, width_fn)
            end
        end
        return { lines = lines, width = width, baseline = upper == nil and 0 or #upper.lines }
    end
    local width = 0
    for _, line in ipairs(node.lines) do width = math.max(width, width_fn(line)) end
    local lines = {}
    for _, line in ipairs(node.lines) do lines[#lines + 1] = pad_layout_line(line, width, false, width_fn) end
    return { lines = lines, width = width, baseline = node.baseline or 0 }
end

function pad_layout_line(line, width, centered, width_fn)
    local padding = math.max(0, width - width_fn(line))
    local left = centered and math.floor(padding / 2) or 0
    return string.rep(" ", left) .. line .. string.rep(" ", padding - left)
end

--- 并排拼块：按基线对齐，右侧补齐，行尾空格去掉。
function join_layouts(layouts, width_fn)
    if #layouts == 0 then return { lines = { "" }, width = 0, baseline = 0 } end
    local baseline, below, total_width = 0, 0, 0
    for _, layout in ipairs(layouts) do
        baseline = math.max(baseline, layout.baseline)
        below = math.max(below, #layout.lines - layout.baseline - 1)
        total_width = total_width + layout.width
    end
    local lines = {}
    for row = 0, baseline + below do
        local parts = {}
        for _, layout in ipairs(layouts) do
            local source_row = row - baseline + layout.baseline + 1
            if source_row >= 1 and source_row <= #layout.lines then
                parts[#parts + 1] = pad_layout_line(layout.lines[source_row] or "", layout.width, false, width_fn)
            else
                parts[#parts + 1] = string.rep(" ", layout.width)
            end
        end
        lines[#lines + 1] = trim_end(table.concat(parts))
    end
    return { lines = lines, width = total_width, baseline = baseline }
end

local Parser = {}
Parser.__index = Parser

local function new_parser(source, nodes, display, width_fn)
    local self = setmetatable({}, Parser)
    self.m_chars = chars(source or "")
    self.m_count = #self.m_chars
    self.m_index = 1
    self.m_nodes = nodes
    self.m_display = display == true
    self.m_supported = true
    self.m_stackFractions = true
    self.m_scriptDepth = 0
    self.m_width = width_fn
    return self
end

function Parser:slice(from, to)
    return slice(self.m_chars, from, to)
end

function Parser:render()
    local rendered = self:parse_sequence(nil)
    if not self.m_supported or self.m_index ~= self.m_count + 1 then return nil end
    return normalize_output(rendered)
end

function Parser:parse_sequence(end_character)
    local result = ""
    while self.m_index <= self.m_count do
        local char = self.m_chars[self.m_index]
        if end_character ~= nil and char == end_character then
            self.m_index = self.m_index + 1
            return result
        end
        if char == "}" then
            self.m_supported = false
            return result
        end
        if char == "{" then
            self.m_index = self.m_index + 1
            result = result .. self:parse_sequence("}")
        elseif char == "\\" then
            local command = self:parse_command()
            if command == NEGATIVE_SPACE then
                result = trim_end(result)
                if result:sub(-#NAMED_OPERATOR_END) == NAMED_OPERATOR_END then
                    result = result:sub(1, -#NAMED_OPERATOR_END - 1)
                end
            else
                result = result .. command
            end
        elseif char == "^" or char == "_" then
            self.m_index = self.m_index + 1
            result = trim_end(result)
            local script = self:parse_scripts(char)
            if result:sub(-#NAMED_OPERATOR_END) == NAMED_OPERATOR_END then
                result = result:sub(1, -#NAMED_OPERATOR_END - 1) .. script .. NAMED_OPERATOR_END
            else
                result = result .. script
            end
        elseif is_whitespace(char) then
            result = result .. self:parse_whitespace()
        elseif char == "=" or char == "<" or char == ">" then
            result = trim_end(result) .. " " .. char .. " "
            self.m_index = self.m_index + 1
        elseif char == "&" then
            self.m_index = self.m_index + 1
        elseif char == "~" then
            self.m_index = self.m_index + 1
            result = result .. " "
        elseif char == "." and self:attach_to_matrix(result, char) then
            -- 小数点并入前一个矩阵节点的最后一行，避免拆行
        else
            result = result .. char
            self.m_index = self.m_index + 1
        end
    end
    if end_character ~= nil then self.m_supported = false end
    return result
end

--- 把紧跟矩阵节点的小数点并进该节点；返回是否已处理。
function Parser:attach_to_matrix(result, char)
    local escaped = LAYOUT_START:gsub("(%W)", "%%%1")
    local index = result:match(".*" .. escaped .. "(%d+)" .. LAYOUT_END:gsub("(%W)", "%%%1") .. "$")
    local node = index and self.m_nodes[tonumber(index)]
    if node == nil or node.type ~= "matrix" then return false end
    node.lines[#node.lines] = (node.lines[#node.lines] or "") .. char
    self.m_index = self.m_index + 1
    return true
end

function Parser:parse_scripts(initial_marker)
    local scripts, order = {}, {}
    local function parse(marker)
        local kind = marker == "_" and "sub" or "sup"
        self.m_scriptDepth = self.m_scriptDepth + 1
        scripts[kind] = self:parse_required_argument(false)
        self.m_scriptDepth = self.m_scriptDepth - 1
        order[#order + 1] = kind
    end
    parse(initial_marker)
    local next_index = self.m_index
    while next_index <= self.m_count and is_whitespace(self.m_chars[next_index]) do
        next_index = next_index + 1
    end
    local next_marker = self.m_chars[next_index]
    if (next_marker == "^" or next_marker == "_") and next_marker ~= initial_marker then
        self.m_index = next_index + 1
        parse(next_marker)
    end
    local sub_unicode = scripts.sub ~= nil and format_unicode_script(scripts.sub, "sub") or nil
    local sup_unicode = scripts.sup ~= nil and format_unicode_script(scripts.sup, "sup") or nil

    local can_use_layout = true
    for _, value in pairs({ sub = scripts.sub, sup = scripts.sup }) do
        if value ~= nil then
            local flat = value:find("/", 1, true) ~= nil
            local multi = value:find(LAYOUT_START, 1, true) == nil and #chars(value) > 1
                and value:match("[A-Z*∗]") == nil
            if flat or multi then can_use_layout = false end
        end
    end
    local needs_layout = self.m_display and can_use_layout and (
        self.m_scriptDepth > 0
        or (scripts.sub ~= nil and sub_unicode == nil)
        or (scripts.sup ~= nil and sup_unicode == nil))
    if not needs_layout then
        local parts = {}
        for _, kind in ipairs(order) do
            if kind == "sub" then
                parts[#parts + 1] = sub_unicode ~= nil and sub_unicode or format_script(scripts.sub or "", kind)
            else
                parts[#parts + 1] = sup_unicode ~= nil and sup_unicode or format_script(scripts.sup or "", kind)
            end
        end
        return table.concat(parts)
    end
    local lower = nil
    local upper = nil
    if scripts.sub ~= nil then lower = normalize_output(scripts.sub) end
    if scripts.sup ~= nil then upper = normalize_output(scripts.sup) end
    local index = self:push_node({ type = "script", lower = lower, upper = upper })
    return LAYOUT_START .. index .. LAYOUT_END
end

function Parser:push_node(node)
    self.m_nodes[#self.m_nodes + 1] = node
    return #self.m_nodes
end

function Parser:parse_whitespace()
    while self.m_index <= self.m_count and is_whitespace(self.m_chars[self.m_index]) do
        self.m_index = self.m_index + 1
    end
    return " "
end

function Parser:parse_command()
    self.m_index = self.m_index + 1
    if self.m_index > self.m_count then
        self.m_supported = false
        return ""
    end
    local first = self.m_chars[self.m_index]
    if first == "\n" or first == "\r" then
        self.m_index = self.m_index + 1
        if first == "\r" and self.m_chars[self.m_index] == "\n" then self.m_index = self.m_index + 1 end
        return " "
    end
    local command
    if is_ascii_letter(first) then
        local start = self.m_index
        while self.m_index <= self.m_count and is_ascii_letter(self.m_chars[self.m_index]) do
            self.m_index = self.m_index + 1
        end
        command = self:slice(start, self.m_index - 1)
    else
        command = first
        self.m_index = self.m_index + 1
    end
    return self:command_value(command)
end

function Parser:command_value(command)
    if command == "\\" then return "\n" end
    if symbols.spacingCommands[command] then return " " end
    if symbols.negativeSpacingCommands[command] then return NEGATIVE_SPACE end
    if symbols.fontSwitchCommands[command] then
        while self.m_index <= self.m_count and is_whitespace(self.m_chars[self.m_index]) do
            self.m_index = self.m_index + 1
        end
        return ""
    end
    if symbols.ignoredCommands[command] then return "" end
    if command == "{" or command == "}" or command == "$" or command == "%" or command == "#"
        or command == "_" or command == "&" then
        return command
    end
    if command == "|" then return "‖" end
    if command == "not" then return self:parse_negation() end
    if symbols.limitOperators[command] then return self:parse_operator(command, "bracket", true, true) end
    local symbol = symbols.symbols[command]
    if symbol ~= nil then
        if symbols.displayLimitSymbols[command] then return self:parse_operator(symbol, "script", true) end
        local spaced = command == "cdot" or command == "times" or symbols.relationCommands[command]
        return spaced and (" " .. symbol .. " ") or symbol
    end
    if symbols.namedOperators[command] then
        return NAMED_OPERATOR_START .. command .. NAMED_OPERATOR_END
    end
    if symbols.sizeCommands[command] then return "" end
    if command == "left" or command == "middle" or command == "right" then
        if self.m_chars[self.m_index] == "." then self.m_index = self.m_index + 1 end
        return ""
    end
    return self:command_argument_value(command)
end

--- 带参数的命令：分式、根式、环境、定界符与装饰。
function Parser:command_argument_value(command)
    if command == "frac" or command == "dfrac" or command == "tfrac" then
        local should_stack = self.m_display and self.m_stackFractions and command ~= "tfrac"
        local numerator = self:parse_required_argument(not should_stack)
        local denominator = self:parse_required_argument(not should_stack)
        if not should_stack then return format_fraction(numerator, denominator) end
        local index = self:push_node({
            type = "fraction",
            numerator = normalize_output(numerator),
            denominator = normalize_output(denominator),
        })
        return LAYOUT_START .. index .. LAYOUT_END
    end
    if command == "sqrt" then
        local degree = self:parse_optional_argument()
        degree = degree ~= nil and trim(degree) or nil
        local value = self:parse_required_argument()
        if degree == nil or degree == "2" then return format_root(value) end
        if degree == "3" then return format_root(value, "∛") end
        if degree == "4" then return format_root(value, "∜") end
        return format_script(degree, "sup") .. format_root(value)
    end
    if command == "boxed" or command == "fbox" then
        return "[" .. trim(self:parse_required_argument()) .. "]"
    end
    if command == "binom" or command == "dbinom" or command == "tbinom" then
        local top = self:parse_required_argument()
        local bottom = self:parse_required_argument()
        return "(" .. top .. " choose " .. bottom .. ")"
    end
    local accent = symbols.accents[command]
    if accent ~= nil then
        local value = self:parse_required_argument()
        if #chars(value) == 1 then return value .. accent end
        return command .. "(" .. value .. ")"
    end
    if command == "mathbb" then
        local out = {}
        for _, char in ipairs(chars(self:parse_required_argument())) do
            out[#out + 1] = symbols.blackboard[char] or char
        end
        return table.concat(out)
    end
    if command == "operatorname" then
        local starred = self.m_chars[self.m_index] == "*"
        if starred then self.m_index = self.m_index + 1 end
        local operator = trim(normalize_output(self:parse_required_argument()))
        return self:parse_operator(operator, "bracket", starred, true)
    end
    if command == "mod" or command == "bmod" then return " mod " end
    if command == "pmod" or command == "pod" then
        local value = trim(self:parse_required_argument())
        return command == "pmod" and (" (mod " .. value .. ")") or (" (" .. value .. ")")
    end
    if command == "overset" or command == "stackrel" then
        local upper = self:parse_required_argument()
        local value = trim(self:parse_required_argument())
        return value .. format_script(upper, "sup")
    end
    if command == "underset" then
        local lower = self:parse_required_argument()
        local value = trim(self:parse_required_argument())
        return value .. format_script(lower, "sub")
    end
    if symbols.plainWrappers[command] then
        local value = self:parse_required_argument()
        if command:match("^text") or command == "mbox" then return value end
        return trim(value)
    end
    if command == "begin" then return self:parse_environment() end
    if command == "end" then
        self.m_supported = false
        return ""
    end
    self.m_supported = false
    return "\\" .. command
end

function Parser:parse_negation()
    local value = trim(self:parse_required_argument(false))
    local negated = symbols.negatedSymbols[value]
    if negated ~= nil then return " " .. negated .. " " end
    local list = chars(value)
    if #list == 0 then
        self.m_supported = false
        return ""
    end
    return " " .. list[1] .. "̸" .. slice(list, 2, #list) .. " "
end

function Parser:parse_operator(operator, inline_lower_style, display_limits, spaced)
    local use_display_limits = display_limits
    local modifier_index = self.m_index
    while modifier_index <= self.m_count and is_space_or_tab(self.m_chars[modifier_index]) do
        modifier_index = modifier_index + 1
    end
    if self.m_chars[modifier_index] == "\\" then
        local rest = self:slice(modifier_index + 1, self.m_count)
        local name = rest:match("^([A-Za-z]+)")
        if (name == "limits" or name == "nolimits") and rest:match("^" .. name .. "[A-Za-z]") == nil then
            use_display_limits = name == "limits"
            self.m_index = modifier_index + 1 + #name
        end
    end
    local lower, upper
    while true do
        local script_index = self.m_index
        while script_index <= self.m_count and is_space_or_tab(self.m_chars[script_index]) do
            script_index = script_index + 1
        end
        local kind = self.m_chars[script_index]
        if kind ~= "_" and kind ~= "^" then break end
        self.m_index = script_index + 1
        local value = (normalize_output(self:parse_required_argument(false)):gsub(" ", ""))
        if kind == "_" then
            if lower ~= nil then self.m_supported = false end
            lower = value
        else
            if upper ~= nil then self.m_supported = false end
            upper = value
        end
    end
    if self.m_display and use_display_limits and (lower ~= nil or upper ~= nil) then
        local index = self:push_node({ type = "operator", operator = operator, lower = lower, upper = upper })
        return LAYOUT_START .. index .. LAYOUT_END
    end
    local rendered = operator
    if lower ~= nil then
        rendered = rendered .. (inline_lower_style == "bracket" and ("[" .. lower .. "]") or format_script(lower, "sub"))
    end
    if upper ~= nil then rendered = rendered .. format_script(upper, "sup") end
    if spaced then return " " .. rendered .. " " end
    return rendered
end

function Parser:parse_required_argument(stack_fractions)
    local previous = self.m_stackFractions
    self.m_stackFractions = previous and (stack_fractions ~= false)
    local value = self:parse_argument_value()
    self.m_stackFractions = previous
    return value
end

function Parser:parse_argument_value()
    while self.m_index <= self.m_count and is_whitespace(self.m_chars[self.m_index]) do
        self.m_index = self.m_index + 1
    end
    if self.m_index > self.m_count then
        self.m_supported = false
        return ""
    end
    local char = self.m_chars[self.m_index]
    if char == "{" then
        self.m_index = self.m_index + 1
        return self:parse_sequence("}")
    end
    if char == "\\" then return self:parse_command() end
    self.m_index = self.m_index + 1
    return char
end

function Parser:parse_optional_argument()
    while self.m_index <= self.m_count and is_space_or_tab(self.m_chars[self.m_index]) do
        self.m_index = self.m_index + 1
    end
    if self.m_chars[self.m_index] ~= "[" then return nil end
    local closing = find_chars(self.m_chars, { "]" }, self.m_index + 1)
    if closing == nil then
        self.m_supported = false
        return nil
    end
    local value = self:slice(self.m_index + 1, closing - 1)
    self.m_index = closing + 1
    return self:render_nested(value)
end

function Parser:read_raw_group()
    while self.m_index <= self.m_count and is_space_or_tab(self.m_chars[self.m_index]) do
        self.m_index = self.m_index + 1
    end
    if self.m_chars[self.m_index] ~= "{" then
        self.m_supported = false
        return nil
    end
    self.m_index = self.m_index + 1
    local start, depth = self.m_index, 1
    while self.m_index <= self.m_count do
        local char = self.m_chars[self.m_index]
        if char == "\\" then
            self.m_index = self.m_index + 2
        elseif char == "{" then
            depth = depth + 1
            self.m_index = self.m_index + 1
        elseif char == "}" then
            depth = depth - 1
            if depth == 0 then
                local value = self:slice(start, self.m_index - 1)
                self.m_index = self.m_index + 1
                return value
            end
            self.m_index = self.m_index + 1
        else
            self.m_index = self.m_index + 1
        end
    end
    self.m_supported = false
    return nil
end

--- 按 \\ 切环境里的行，行尾的 \\[4pt] 一并吃掉。
local function split_environment_rows(body)
    local list = chars(body)
    local rows, current, index = {}, {}, 1
    while index <= #list do
        if list[index] == "\\" and list[index + 1] == "\\" then
            local skip = index + 2
            if list[skip] == "[" then
                local probe = skip + 1
                while probe <= #list and list[probe] ~= "\n" do
                    if list[probe] == "]" then
                        skip = probe + 1
                        break
                    end
                    probe = probe + 1
                end
            end
            rows[#rows + 1] = table.concat(current)
            current = {}
            index = skip
        else
            current[#current + 1] = list[index]
            index = index + 1
        end
    end
    rows[#rows + 1] = table.concat(current)
    return rows
end

local ALIGN_ENVIRONMENTS = {
    aligned = true, align = true, ["align*"] = true, alignedat = true, alignat = true, ["alignat*"] = true,
    gather = true, gathered = true, multline = true, ["multline*"] = true, split = true,
}

local ALIGNED_AT_ENVIRONMENTS = { alignedat = true, alignat = true, ["alignat*"] = true }

local MATRIX_ENVIRONMENTS = {
    array = true, matrix = true, smallmatrix = true, pmatrix = true, bmatrix = true,
    Bmatrix = true, vmatrix = true, Vmatrix = true,
}

function Parser:parse_environment()
    local environment = self:read_raw_group()
    if environment == nil then return "" end
    local end_marker = chars("\\end{" .. environment .. "}")
    local closing = find_chars(self.m_chars, end_marker, self.m_index)
    if closing == nil then
        self.m_supported = false
        return ""
    end
    local body = self:slice(self.m_index, closing - 1)
    self.m_index = closing + #end_marker
    if environment == "equation" or environment == "equation*" or environment == "displaymath" then
        return trim(self:render_nested(body))
    end
    if ALIGN_ENVIRONMENTS[environment] then
        local aligned_at = ALIGNED_AT_ENVIRONMENTS[environment] ~= nil
        local aligned_body = aligned_at and (body:gsub("^%s*{[^}]*}", "")) or body
        local rows = {}
        for _, row in ipairs(split_environment_rows(aligned_body)) do
            local cells = split_cells(row, "&")
            local source
            if aligned_at then
                local pairs_out = {}
                local index = 1
                while index <= #cells do
                    pairs_out[#pairs_out + 1] = (cells[index] or "") .. (cells[index + 1] or "")
                    index = index + 2
                end
                source = table.concat(pairs_out, " ")
            else
                source = table.concat(cells)
            end
            local rendered = trim(self:render_nested(source))
            if #rendered > 0 then rows[#rows + 1] = rendered end
        end
        return table.concat(rows, "\n")
    end
    if environment == "cases" or environment == "cases*" then return self:render_cases(body) end
    if MATRIX_ENVIRONMENTS[environment] then
        local matrix_body = environment == "array" and (body:gsub("^%s*{[^}]*}", "")) or body
        return self:render_matrix(environment, matrix_body)
    end
    self.m_supported = false
    return body
end

local function strip_trailing_comma(value)
    return (value:gsub(",%s*$", ""))
end

function Parser:render_cases(body)
    local rows = {}
    for _, row in ipairs(split_environment_rows(body)) do
        local cells = {}
        local any = false
        for _, cell in ipairs(split_cells(row, "&")) do
            local rendered = trim(self:render_nested(cell, false))
            cells[#cells + 1] = rendered
            if #rendered > 0 then any = true end
        end
        if any then rows[#rows + 1] = cells end
    end
    local value_width = 0
    for _, row in ipairs(rows) do
        value_width = math.max(value_width, self.m_width(strip_trailing_comma(row[1] or "")))
    end
    local contents = {}
    for _, row in ipairs(rows) do
        local value = strip_trailing_comma(row[1] or "")
        local condition = row[2] or ""
        if #condition == 0 then
            contents[#contents + 1] = value
        else
            local prefix = condition:match("^[Ii][Ff]%f[%W]") or condition:match("^[Ww][Hh][Ee][Nn]%f[%W]")
                or condition:match("^[Ff][Oo][Rr]%f[%W]") or condition:match("^[Oo][Tt][Hh][Ee][Rr][Ww][Ii][Ss][Ee]%f[%W]")
            local gap = value_width - self.m_width(value)
            contents[#contents + 1] = value .. string.rep(PROTECTED_SPACE, gap)
                .. (prefix and " " or " if ") .. condition
        end
    end
    if #contents <= 1 then
        return #contents == 0 and "" or ("⎧ " .. contents[1])
    end
    local middle = math.floor(#contents / 2)
    local visual_rows = {}
    for index, content in ipairs(contents) do visual_rows[index] = content end
    if #contents % 2 == 0 then
        visual_rows[#visual_rows + 1] = false
        for index = #visual_rows, middle + 2, -1 do
            visual_rows[index] = visual_rows[index - 1]
        end
        visual_rows[middle + 1] = false
    end
    local lines = {}
    for index, content in ipairs(visual_rows) do
        local delimiter = "⎨"
        if index == 1 then delimiter = "⎧"
        elseif index == #visual_rows then delimiter = "⎩" end
        if content == false then
            lines[#lines + 1] = delimiter
        else
            lines[#lines + 1] = delimiter .. " " .. content
        end
    end
    local node_index = self:push_node({ type = "matrix", lines = lines, baseline = middle })
    return LAYOUT_START .. node_index .. LAYOUT_END
end

local MATRIX_DELIMITERS = {
    pmatrix = { "⎛", "⎞", "⎜", "⎟", "⎝", "⎠" },
    bmatrix = { "⎡", "⎤", "⎢", "⎥", "⎣", "⎦" },
    Bmatrix = { "⎧", "⎫", "⎨", "⎬", "⎩", "⎭" },
    vmatrix = { "│", "│", "│", "│", "│", "│" },
    Vmatrix = { "║", "║", "║", "║", "║", "║" },
}

function Parser:render_matrix(environment, body)
    local matrix = {}
    for _, row in ipairs(split_environment_rows(body)) do
        local cells, any = {}, false
        for _, cell in ipairs(split_cells(row, "&")) do
            local rendered = trim(self:render_nested(cell, false))
            cells[#cells + 1] = rendered
            if #rendered > 0 then any = true end
        end
        if any then matrix[#matrix + 1] = cells end
    end
    local column_count = 0
    for _, row in ipairs(matrix) do column_count = math.max(column_count, #row) end
    local column_widths = {}
    for column = 1, column_count do
        column_widths[column] = 0
        for _, row in ipairs(matrix) do
            column_widths[column] = math.max(column_widths[column], self.m_width(row[column] or ""))
        end
    end
    local rows = {}
    for _, row in ipairs(matrix) do
        local cells = {}
        for column = 1, column_count do
            local cell = row[column] or ""
            local gap = math.max(0, column_widths[column] - self.m_width(cell))
            cells[#cells + 1] = cell .. string.rep(PROTECTED_SPACE, gap)
        end
        rows[#rows + 1] = table.concat(cells, " │ ")
    end
    local lines
    if environment == "array" or environment == "matrix" or environment == "smallmatrix" then
        lines = rows
    else
        local delimiter = MATRIX_DELIMITERS[environment]
        if delimiter == nil then
            self.m_supported = false
            return table.concat(rows, "\n")
        end
        lines = {}
        for index, row in ipairs(rows) do
            local left = index == 1 and delimiter[1] or (index == #rows and delimiter[5] or delimiter[3])
            local right = index == 1 and delimiter[2] or (index == #rows and delimiter[6] or delimiter[4])
            lines[#lines + 1] = left .. " " .. row .. " " .. right
        end
    end
    if #lines <= 1 then return lines[1] or "" end
    local node_index = self:push_node({ type = "matrix", lines = lines, baseline = 0 })
    return LAYOUT_START .. node_index .. LAYOUT_END
end

function Parser:render_nested(source, stack_fractions)
    local nested = new_parser(source, self.m_nodes, self.m_display and stack_fractions ~= false, self.m_width)
    local rendered = nested:render()
    if rendered == nil then
        self.m_supported = false
        return source
    end
    return rendered
end

--- 渲染数学公式。
---@param source string TeX 片段
---@param options? table { display = boolean, width = fun(text:string):integer }
---@return string|nil 渲染结果，含不支持的语法时返回 nil
function M.render(source, options)
    options = options or {}
    local width_fn = options.width or M.width
    local nodes = {}
    local parser = new_parser(source or "", nodes, options.display == true, width_fn)
    local rendered = parser:render()
    if rendered == nil then return nil end
    if #nodes == 0 then return (rendered:gsub(PROTECTED_SPACE, " ")) end
    local layout = render_layout(rendered, nodes, width_fn)
    local indentation = math.huge
    for _, line in ipairs(layout.lines) do
        if line:match("^%s*$") == nil then
            indentation = math.min(indentation, #line - #trim_start(line))
        end
    end
    if indentation == math.huge then indentation = 0 end
    local out = {}
    for _, line in ipairs(layout.lines) do out[#out + 1] = trim_end(line:sub(indentation + 1)) end
    return (trim_end(table.concat(out, "\n")):gsub(PROTECTED_SPACE, " "))
end

return M
