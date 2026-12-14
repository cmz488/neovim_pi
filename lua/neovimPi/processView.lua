-- 过程摘要排版：摘要行、连续工具分组、调用详情与两种边线风格
-- 只单向读取 process 的状态，process 不引用本模块；transcript 直接调 M.render
local markdown = require("neovimPi.markdown")
local process = require("neovimPi.process")
local icons = require("neovimPi.processIcons")

local M = {}

-- 预览层级的正文行数上限，超过时提示再展开
local PREVIEW_ROWS = 8
-- 比这更窄时不画边线，标题单独成行
local MIN_FRAME = 12

local function seconds(value)
    if not value or value <= 0 then return nil end
    return ("%.1fs"):format(value / 1000)
end

-- 截断用的前缀：至多 width+1 个字符足够覆盖 width 列，超长行不必整行走一遍
-- 第二个返回值为真表示整行都在前缀里，调用方可以直接放行
local function scan_head(text, width)
    local count = width + 1
    while true do
        local head = vim.fn.strcharpart(text, 0, count)
        local too_wide = markdown.width(head) > width
        if too_wide or #head >= #text then return head, not too_wide end
        -- 零宽字符不占列，按字符数成倍扩大窗口
        count = count * 2
    end
end

-- 窄窗截断：按显示宽度裁剪，长词逐字切开，保留行首内容
local function clip(text, width)
    if not width or width <= 0 then return text end
    -- 字节数不超过列数时必然放得下，省掉一次整行扫描
    if #text <= width then return text end
    local head, fits = scan_head(text, width)
    if fits then return text end
    local keep, used = {}, 0
    for _, piece in ipairs(markdown.split_words(head)) do
        local size = markdown.width(piece)
        if used + size <= width - 1 then
            keep[#keep + 1] = piece
            used = used + size
        else
            -- 剩余空间按字符填满，避免超宽单词整段丢失
            for index = 1, vim.fn.strchars(piece) do
                local char = vim.fn.strcharpart(piece, index - 1, 1)
                local char_width = markdown.width(char)
                if used + char_width > width - 1 then break end
                keep[#keep + 1] = char
                used = used + char_width
            end
            break
        end
    end
    return table.concat(keep) .. "…"
end

-- 两种风格：rails 只在上下画横线，rounded 用圆角框把内容围起来
local STYLE = {}

STYLE.rails = {
    lead = function() return "" end,
    top = function(width, label)
        width = math.max(1, width)
        if not label then return string.rep("─", width) end
        local rest = width - 3 - markdown.width(label)
        if rest < 1 then return nil end
        return "─ " .. label .. " " .. string.rep("─", rest)
    end,
    bottom = function(width) return string.rep("─", math.max(1, width)) end,
}

STYLE.rounded = {
    lead = function() return "│ " end,
    top = function(width, label)
        local inner = math.max(2, width - 2)
        if not label then return "╭" .. string.rep("─", inner) .. "╮" end
        local rest = width - 5 - markdown.width(label)
        if rest < 1 then return nil end
        return "╭─ " .. label .. " " .. string.rep("─", rest) .. "╮"
    end,
    bottom = function(width)
        return "╰" .. string.rep("─", math.max(0, width - 2)) .. "╯"
    end,
}

--- 摘要与组头的分类计数：整轮按分类汇总，组内按到达顺序列出。
local function count_calls(calls)
    local counts, order = {}, {}
    for _, call in ipairs(calls) do
        local category = call.category
        if not counts[category] then
            counts[category] = 0
            order[#order + 1] = category
        end
        counts[category] = counts[category] + 1
    end
    local breakdown = {}
    for _, category in ipairs(order) do
        breakdown[#breakdown + 1] = { category = category, count = counts[category] }
    end
    return breakdown
end

--- 整轮的统计：调用次数、耗时合计、失败次数与分类计数。
local function collect(turn, groups)
    local calls, total, failed = {}, nil, 0
    for _, group in ipairs(groups) do
        for _, call in ipairs(group.calls) do calls[#calls + 1] = call end
        if group.duration then total = (total or 0) + group.duration end
        failed = failed + group.failed_count
    end
    return {
        count = #calls, total = total, failed = failed,
        breakdown = count_calls(calls), thoughts = #turn.thinking,
    }
end

--- 摘要片段；每个片段带一份图标版本，宽度不够时整体退回纯文字。
local function summary_parts(turn, stats, config)
    local plain, glyphed = {}, {}
    local function add(text, marked)
        plain[#plain + 1] = text
        glyphed[#glyphed + 1] = marked or text
    end
    if stats.count > 0 then
        add(("%d 次工具"):format(stats.count))
        local words, marked = {}, {}
        for _, entry in ipairs(stats.breakdown) do
            local text = ("%s %d"):format(entry.category, entry.count)
            words[#words + 1] = text
            local glyph = config.category(entry.category)
            marked[#marked + 1] = (glyph ~= "" and (glyph .. " ") or "") .. text
        end
        if #words > 0 then add(table.concat(words, " "), table.concat(marked, " ")) end
    end
    local spent = seconds(stats.total)
    -- 并发调用的耗时是各次执行之和，明确写成工具累计时间
    if spent then add("工具累计 " .. spent) end
    if stats.failed > 0 then add(("%d 次失败"):format(stats.failed)) end
    if stats.thoughts > 0 then add(("思考 %d 段"):format(stats.thoughts)) end
    add(process.state_text(turn))
    return plain, glyphed
end

--- 折叠时的摘要行；打开后同一段文字嵌进边线。
---@return string text 优先版本
---@return string plain 去掉图标的版本
local function head_line(turn, stats, config, width)
    local prefix = (turn.expanded and "▾" or "▸") .. " 过程 · "
    local parts, glyphed = summary_parts(turn, stats, config)
    local text = prefix .. table.concat(parts, " · ")
    if config.icons ~= "nerd" then return text, text end
    local marked = prefix .. table.concat(glyphed, " · ")
    if not width or markdown.width(marked) <= width then return marked, text end
    return text, text
end

--- 组头：分类计数带图标，附耗时与失败次数。
local function group_line(group, opened, config)
    local pieces = {}
    for _, entry in ipairs(group.breakdown) do
        local glyph = config.category(entry.category)
        pieces[#pieces + 1] = (glyph ~= "" and (glyph .. " ") or "")
            .. ("%s × %d"):format(entry.category, entry.count)
    end
    local suffix = ""
    local spent = seconds(group.duration)
    if spent then suffix = " · " .. spent end
    if group.failed_count > 0 then suffix = suffix .. (" · %d 次失败"):format(group.failed_count) end
    return "  " .. (opened and "▾" or "▸") .. " " .. table.concat(pieces, " ") .. suffix
end

--- 调用行：耗时、失败与差异。
local function call_line(call, config)
    local view = process.call_view(call)
    local detail = seconds(call.duration) or (call.done and "无耗时" or "进行中")
    if call.failed then
        local glyph = config.glyph("error")
        detail = detail .. " · " .. (glyph ~= "" and (glyph .. " ") or "") .. "失败"
    end
    if call.diff or call.partial_diff then detail = detail .. " · 差异" end
    return "    " .. (view > 0 and "▾" or "▸") .. " " .. call.name .. " · " .. detail
end

--- 差异行：增删行去掉标记，其他行原样保留。
---@param line string
---@return table { sign, text }
local function sign_row(line)
    local sign = line:sub(1, 1)
    if sign == "+" or sign == "-" then return { sign = sign, text = line:sub(2) } end
    return { sign = " ", text = line }
end

--- 取前 limit 行与全文行数：单遍扫描，长正文不必整份切分。
---@param text string
---@param limit integer
---@return string[] lines
---@return integer count
local function head_lines(text, limit)
    local rows, count, pos = {}, 1, 1
    while #rows < limit do
        local at = text:find("\n", pos, true)
        if not at then
            rows[#rows + 1] = text:sub(pos)
            return rows, count
        end
        rows[#rows + 1] = text:sub(pos, at - 1)
        count = count + 1
        pos = at + 1
    end
    while true do
        local at = text:find("\n", pos, true)
        if not at then return rows, count end
        count = count + 1
        pos = at + 1
    end
end

--- 一段正文的分段：预览只切前几行，全览才整份切分。
--- 结尾的换行符不算额外一行：工具输出常以换行结束，否则预览与全览会多报一行。
---@param text string
---@param view integer
---@return string[] lines
---@return integer count
local function split_body(text, view)
    local lines, count = head_lines(text, view == 1 and PREVIEW_ROWS or math.huge)
    if count > 1 and text:sub(-1) == "\n" then
        count = count - 1
        if #lines > count then lines[#lines] = nil end
    end
    return lines, count
end

-- 参数展示文本按参数对象缓存：同一份参数只编码压平一次，长参数不会每帧重做
-- 表参数以参数表为键，整体替换即换键；字符串参数按调用缓存，并记住原文供比对
local args_cache = setmetatable({}, { __mode = "k" })

--- 参数表编码成 JSON 对象文本：字段按编码后的长度升序，短字段在前、大内容在后。
--- 预览截断时路径这类短字段不会被大内容挤出可见区；键与值各自编码，引号、空格与中文都按 JSON 转义。
---@param args table
---@return string|nil 键不是字符串、没有字段或编码失败时返回 nil，由调用方退回整体编码
local function ordered_args(args)
    local fields = {}
    for key, value in pairs(args) do
        if type(key) ~= "string" then return nil end
        local ok, encoded = pcall(vim.json.encode, value)
        if not ok or type(encoded) ~= "string" then return nil end
        fields[#fields + 1] = { key = key, text = encoded, size = #encoded }
    end
    if #fields == 0 then return nil end
    table.sort(fields, function(left, right)
        if left.size ~= right.size then return left.size < right.size end
        return left.key < right.key
    end)
    local parts = {}
    for _, field in ipairs(fields) do
        parts[#parts + 1] = vim.json.encode(field.key) .. ":" .. field.text
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

--- 参数文本：对象按字段长短重排，JSON 字符串先解析成对象，其余原样保留。
--- 全览与预览用同一份文本，只是预览多一道宽度截断。
---@param args table|string
---@return string
local function args_text(args)
    if type(args) == "table" then
        local ordered = ordered_args(args)
        if ordered then return ordered end
        local ok, whole = pcall(vim.json.encode, args)
        if ok and type(whole) == "string" then return whole end
        return tostring(args)
    end
    local ok, decoded = pcall(vim.json.decode, args)
    if not ok or type(decoded) ~= "table" then return args end
    return ordered_args(decoded) or args
end

--- 取已缓存的参数文本；字符串参数换了原文就不复用。
---@param call table
---@param args table|string
---@return string|nil 空串表示这组参数没有可展示内容
local function cached_text(call, args)
    local cached = args_cache[type(args) == "table" and args or call]
    if type(cached) ~= "table" then return nil end
    if type(args) == "string" and cached.source ~= args then return nil end
    return cached.text
end

--- 写下参数文本；表参数条目不引用键，弱键表才不会把键自己钉住。
---@param call table
---@param args table|string
---@param text string
local function remember_text(call, args, text)
    if type(args) == "table" then
        args_cache[args] = { text = text }
    else
        args_cache[call] = { source = args, text = text }
    end
end

--- 参数摘要：一行、压平换行，保留参数里的实际空白；结果按参数缓存。
---@param call table
---@return string|nil
local function args_line(call)
    local args = call.args
    if args == nil then return nil end
    local cached = cached_text(call, args)
    if cached ~= nil then
        if cached == "" then return nil end
        return cached
    end
    local text = args_text(args)
    text = text:gsub("[\r\n]+", " ")
    if text == "" or text == "{}" then
        remember_text(call, args, "")
        return nil
    end
    remember_text(call, args, text)
    return text
end

--- 调用正文：参数、输出与差异；预览层级按行数截断并提示再展开。
---@param start? integer 行首已占的显示列，制表符与它对齐
---@param runtime? table 渲染期取值（tabstop）
local function body_rows(rows, call, view, start, runtime)
    if view < 1 then return end
    local origin = (start or 0) + #"      "
    local function put(text, clipping)
        -- 标签和差异符号也占显示列，只展开实际展示的行。
        local expanded = markdown.expand_tabs(text, origin, runtime)
        rows[#rows + 1] = { text = "      " .. expanded, clip = clipping }
    end
    local args = args_line(call)
    if args then put("参数 " .. args, view == 1) end
    local body = call.output or call.partial
    local diff = call.diff or call.partial_diff
    if body then
        -- 失败时这一块内容是失败原因
        local label = call.failed and "失败" or (call.done and "输出" or "执行中")
        local all, count = split_body(body, view)
        for _, line in ipairs(all) do put(label .. " " .. line, view == 1) end
        if count > #all then
            put(("… 其余 %d 行 · 再展开查看全部"):format(count - #all), view == 1)
        end
    end
    if diff then
        local all, count = split_body(diff, view)
        for _, line in ipairs(all) do
            local row = sign_row(line)
            put(row.sign .. row.text, view == 1)
        end
        if count > #all then
            put(("… 其余 %d 行差异 · 再展开查看全部"):format(count - #all), view == 1)
        end
    end
end

--- 思考行：段号与字符数；内容默认折叠。
local function thinking_line(block, index, config)
    local glyph = config.glyph("thinking")
    local marker = block.expanded and "▾" or "▸"
    return "  " .. marker .. " " .. (glyph ~= "" and (glyph .. " ") or "")
        .. ("思考 %d · %d 字"):format(index, vim.fn.strchars(block.text))
end

--- 打开后按到达顺序交错排列思考与工具组。
local function step_rows(turn, groups, config, start, runtime)
    local rows, items = {}, {}
    for index, block in ipairs(turn.thinking) do
        items[#items + 1] = { seq = block.seq or 0, kind = "thinking", index = index, block = block }
    end
    for index, group in ipairs(groups) do
        local first = group.calls[1]
        items[#items + 1] = { seq = first and first.seq or 0, kind = "group", index = index, group = group }
    end
    table.sort(items, function(left, right)
        if left.seq ~= right.seq then return left.seq < right.seq end
        return left.kind < right.kind
    end)
    for _, item in ipairs(items) do
        if item.kind == "thinking" then
            rows[#rows + 1] = { text = thinking_line(item.block, item.index, config), clip = true,
                kind = "thinking", index = item.index }
            if item.block.expanded then
                local text = markdown.expand_tabs(item.block.text, (start or 0) + #"      ", runtime)
                for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
                    rows[#rows + 1] = { text = "      " .. line, clip = false }
                end
            end
        else
            rows[#rows + 1] = { text = group_line(item.group,
                turn.group_expanded and turn.group_expanded[item.index], config), clip = true,
                kind = "group", index = item.index }
            for call_index, call in ipairs(item.group.calls) do
                local opened = turn.group_expanded and turn.group_expanded[item.index] and true or false
                if process.call_visible(call, opened) then
                    local view = process.call_view(call)
                    rows[#rows + 1] = { text = call_line(call, config), clip = true,
                        kind = "call", index = item.index, call = call_index }
                    body_rows(rows, call, view, start, runtime)
                end
            end
        end
    end
    return rows
end

--- 把待渲染的行拼成正文：带 kind 的行写入行映射，预览行按宽度截断。
local function append_rows(lines, rowmap, rows, lead, limit)
    for _, item in ipairs(rows) do
        if item.kind then
            rowmap[#rowmap + 1] = {
                row = #lines, kind = item.kind, index = item.index, call = item.call,
            }
        end
        local text = item.text
        if item.clip and limit then text = clip(text, limit) end
        lines[#lines + 1] = lead .. text
    end
end

--- 整轮收起时仍然露出的部分：写入的差异与失败的调用，普通工具与思考收起。
local function vital_rows(groups, config, start, runtime)
    local rows = {}
    for group_index, group in ipairs(groups) do
        for call_index, call in ipairs(group.calls) do
            if process.pinned(call) or call.failed then
                rows[#rows + 1] = { text = call_line(call, config), clip = true,
                    kind = "call", index = group_index, call = call_index }
                body_rows(rows, call, process.call_view(call), start, runtime)
            end
        end
    end
    return rows
end

--- 渲染一轮：摘要行、按需展开的过程与两种边线。
---@param turn table
---@param width integer|nil
---@param options? table 渲染期取值（tabstop），取自输出缓冲区
---@return string[] lines
---@return table[] rowmap
function M.render(turn, width, options)
    local config = icons.options()
    local groups = process.tool_groups(turn)
    local stats = collect(turn, groups)
    if stats.count == 0 and stats.thoughts == 0 then return {}, {} end
    local head, plain = head_line(turn, stats, config, width)
    local lines, rowmap = { head }, { { row = 0, kind = "turn" } }
    if not turn.expanded then
        -- 整轮收起：摘要下直接给写入差异与失败原因，其余仍收起
        local limit = type(width) == "number" and math.max(1, width) or nil
        append_rows(lines, rowmap, vital_rows(groups, config, 0, options), "", limit)
        return lines, rowmap
    end

    local style = STYLE[config.style] or STYLE.rails
    local framed = type(width) == "number" and width >= MIN_FRAME
    if framed then
        local top = style.top(width, head)
        -- 带图标的标题放不进边线时退回纯文字，免得计数被截掉
        if not top and plain ~= head then
            head, top = plain, style.top(width, plain)
            lines[1] = head
        end
        if top then
            lines[1] = top
        else
            -- 标题比边线还长：标题单独成行，再补一条无边线的横线
            lines[1] = clip(head, width)
            lines[2] = style.top(width, nil)
        end
    end

    local lead = framed and style.lead() or ""
    local limit = type(width) == "number" and math.max(1, width - markdown.width(lead)) or nil
    append_rows(lines, rowmap, step_rows(turn, groups, config, markdown.width(lead), options), lead, limit)
    if framed then lines[#lines + 1] = style.bottom(width) end
    return lines, rowmap
end

return M
