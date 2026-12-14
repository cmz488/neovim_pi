-- 消息外观：复刻 pi-tidy 的横线与圆角边框、角色标题、时间与类型层级
-- 装饰只走 extmark 虚拟行与高亮，真实正文保留纯文本，行号、软折行与复制不受影响
local api = vim.api
local markdown = require("neovimPi.markdown")
local M = {}

local namespace = api.nvim_create_namespace("neovimPiMessageView")

-- 统一由主题模块注册高亮，首次加载时遵循当前背景色。
require("neovimPi.theme")

-- 外观取值与角色字形只在配置模块定义：这里只读，不复制默认值与兜底字形
local config = require("neovimPi.config")

-- pi 的时间戳是毫秒；早于 2000 年的值不是真实会话时间，宁可不写
local MIN_TIME = 946684800

local function epoch(at)
    if type(at) ~= "number" or at <= 0 then return nil end
    local value = at >= 1e11 and math.floor(at / 1000) or math.floor(at)
    if value < MIN_TIME then return nil end
    return value
end

--- 消息时间：当天只写时分，跨日加月日；没有真实时间时返回空串。
---@param at number|nil 秒或毫秒时间戳
---@param now number|nil 当天的时间戳，测试可注入
---@return string
local function time_text(at, now)
    local value = epoch(at)
    if not value then return "" end
    local date = os.date("*t", value)
    local clock = ("%02d:%02d"):format(date.hour, date.min)
    local today = os.date("*t", now or os.time())
    if date.year == today.year and date.yday == today.yday then return clock end
    return ("%02d-%02d %s"):format(date.month, date.day, clock)
end

local ROLE = {
    user = { key = "user", group = "PiUser", name = "你" },
    assistant = { key = "assistant", group = "PiAssistant", name = "助手" },
}

--- 条目标题：用户是「你」，助手是 pi 给出的实际模型名，缺失时用「助手」。
---@param entry table
---@return table|nil { name = string, group = string, icon = string, time = string }
local function title(entry)
    local role = ROLE[entry.kind]
    if not role then return end
    local name = role.name
    if entry.kind == "assistant" and type(entry.model) == "string" and entry.model ~= "" then
        name = entry.model
    end
    return { name = name, group = role.group, icon = config.icon(role.key), time = time_text(entry.at) }
end

-- rails 与 rounded 只差两端字形：侧面不画出实体列，正文列的字节不受装饰影响
local EDGE = {
    rounded = { top = "╭", top_right = "╮", bottom = "╰", bottom_right = "╯" },
    rails = { top = "─", top_right = "─", bottom = "─", bottom_right = "─" },
}

-- 需要边框的条目类型与边框颜色
local FRAME = {
    user = "PiUser",
    assistant = "PiAssistant",
    error = "PiError",
    exterror = "PiError",
    exit = "PiError",
    extwarn = "PiWarning",
}

-- 警告与错误在边框上带图标，与正文里的方括号前缀一起构成层级
local SEVERITY = { error = "error", exterror = "error", exit = "error", extwarn = "warning" }

-- 圆角风格的左右竖边：竖边是虚拟文本，正文、复制与行号都不含它们
local RAIL_LEFT = "│ "
local RAIL_RIGHT = "│"
-- 左竖边 2 列、右竖边前留 1 列、竖边 1 列
local RAIL_CELLS = 4
-- 再窄时正文放不下竖边，退回只有上下边线
local MIN_RAIL_WIDTH = 14

-- 同一轮内留一行，轮次之间留两行
local GAP_RUN = 2
local GAP_PART = 1

--- 按可用列数折一行，返回每段的字节区间；样式片段靠区间搬回原文同一串字节。
---@param text string
---@param limit integer
---@return table[] { text = string, from = integer, to = integer }
local function fold_line(text, limit)
    local whole = { { text = text, from = 1, to = #text + 1 } }
    if #text <= limit or limit < 1 then return whole end
    local pieces, current, used, start, span = {}, {}, 0, 1, 0
    local function flush()
        if span == 0 then return end
        local line = table.concat(current)
        local kept = line:gsub("%s+$", "")
        pieces[#pieces + 1] = { text = kept, from = start, to = start + #kept }
        start = start + span
        current, used, span = {}, 0, 0
    end
    local function push(chunk)
        current[#current + 1] = chunk
        used = used + markdown.width(chunk)
        span = span + #chunk
    end
    for _, piece in ipairs(markdown.split_words(text)) do
        local size = markdown.width(piece)
        if used > 0 and used + size > limit then flush() end
        if size > limit then
            -- 单个片段本身超宽：逐字切开，保证每行都不越界
            for char in piece:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                if used > 0 and used + markdown.width(char) > limit then flush() end
                push(char)
            end
        else
            push(piece)
        end
    end
    flush()
    if #pieces == 0 then return whole end
    return pieces
end

--- 行首类型标记：每条渲染行都带同一个前缀，样式片段跟着平移。
local function prefix_rows(lines, marks, prefix)
    if not prefix or prefix == "" then return lines, marks or {} end
    local shifted, size = {}, #prefix
    for index, line in ipairs(lines) do shifted[index] = prefix .. line end
    local out = {}
    for _, item in ipairs(marks or {}) do
        out[#out + 1] = { row = item.row, col = (item.col or 0) + size, end_col = (item.end_col or 0) + size,
            group = item.group }
    end
    return shifted, out
end

--- 把超宽行折成多行，并把样式片段拆到各段自己的列上。
local function fold_rows(lines, marks, limit)
    local out, pieces_of_row, index = {}, {}, 0
    for row, line in ipairs(lines) do
        local pieces = fold_line(line, limit)
        pieces_of_row[row] = pieces
        for _, piece in ipairs(pieces) do
            piece.row = index
            index = index + 1
            out[#out + 1] = piece.text
        end
    end
    local folded = {}
    for _, item in ipairs(marks or {}) do
        for _, piece in ipairs(pieces_of_row[(item.row or 0) + 1] or {}) do
            local from = math.max(item.col or 0, piece.from - 1)
            local to = math.min(item.end_col or 0, piece.to - 1)
            if to > from then
                folded[#folded + 1] = { row = piece.row, col = from - (piece.from - 1),
                    end_col = to - (piece.from - 1), group = item.group }
            end
        end
    end
    return out, folded
end

--- 条目上方的留白：轮次之间两行，同一轮内一行，折叠摘要紧接助手回复。
local function gap_rows(kind, previous)
    if kind == "user" then return GAP_RUN end
    if kind == "assistant" and previous == "process" then return 0 end
    return GAP_PART
end

local function blank_row()
    return { { "", "PiBorder" } }
end

local function plain_rule(width, style, group)
    local edge = EDGE[style] or EDGE.rails
    local inner = math.max(1, width - 2)
    return { { edge.top, group }, { string.rep("─", inner), group }, { edge.top_right, group } }
end

local function bottom_rule(width, style, group)
    local edge = EDGE[style] or EDGE.rails
    local inner = math.max(1, width - 2)
    return { { edge.bottom, group }, { string.rep("─", inner), group }, { edge.bottom_right, group } }
end

--- 按显示列数截断标题片段，超出时末尾补省略号。
local function clip_segments(segments, limit)
    local out, used = {}, 0
    for _, item in ipairs(segments) do
        local text = ""
        for index = 1, vim.fn.strchars(item.text) do
            local char = vim.fn.strcharpart(item.text, index - 1, 1)
            local cells = markdown.width(char)
            if used + cells > limit - 1 then break end
            text = text .. char
            used = used + cells
        end
        if text ~= "" then out[#out + 1] = { text = text, group = item.group } end
        if used >= limit - 1 then break end
    end
    if #out == 0 then return {} end
    out[#out + 1] = { text = "…", group = out[#out].group }
    return out
end

--- 带标题的上边线：`╭─ 你 13:09 ─────╮`；标题放不下时截断标题，仍放不下才退回纯横线。
local function titled_rule(width, style, group, segments)
    local edge = EDGE[style] or EDGE.rails
    local cells = 0
    for _, item in ipairs(segments) do cells = cells + markdown.width(item.text) end
    local inner = math.max(2, width - 2)
    local rest = inner - 3 - cells
    if rest < 1 then
        segments = clip_segments(segments, inner - 4)
        cells = 0
        for _, item in ipairs(segments) do cells = cells + markdown.width(item.text) end
        rest = inner - 3 - cells
    end
    if rest < 1 then return plain_rule(width, style, group) end
    local line = { { edge.top, group }, { "─ ", group } }
    for _, item in ipairs(segments) do line[#line + 1] = { item.text, item.group or group } end
    line[#line + 1] = { " " .. string.rep("─", rest) .. edge.top_right, group }
    return line
end

local function title_segments(title)
    local segments = {}
    if title.icon ~= "" then segments[#segments + 1] = { text = title.icon .. " ", group = title.group } end
    segments[#segments + 1] = { text = title.name, group = title.group }
    if title.time ~= "" then segments[#segments + 1] = { text = " " .. title.time, group = "PiMuted" } end
    return segments
end

--- 一条条目的上下装饰行；正文本身不带装饰。
---@return table[] above
---@return table[] below
local function decorations(entry, width, first, previous)
    local style = config.get().style
    local group = FRAME[entry.kind]
    local above, below = {}, {}
    local gap = first and 0 or gap_rows(entry.kind, previous)
    for _ = 1, gap do above[#above + 1] = blank_row() end
    if not group then return above, below end
    local heading = title(entry)
    local segments = heading and title_segments(heading) or {}
    if #segments == 0 and SEVERITY[entry.kind] then
        local glyph = config.icon(SEVERITY[entry.kind])
        if glyph ~= "" then segments = { { text = glyph, group = group } } end
    end
    above[#above + 1] = #segments > 0 and titled_rule(width, style, group, segments) or plain_rule(width, style, group)
    -- 回复的边框内部上下各留一行，与 pi-tidy 的收尾回复一致
    if entry.kind == "assistant" then
        above[#above + 1] = blank_row()
        below[#below + 1] = blank_row()
    end
    below[#below + 1] = bottom_rule(width, style, group)
    return above, below
end

--- 条目正文：助手回复走 Markdown，其余保留原文；装饰不进入正文。
--- 圆角竖边占掉的列从正文宽度里扣掉，超宽的行在这里折行，正文才不会软折到竖边上。
---@param entry table
---@param width integer
---@param prefix string|nil 每行行首的类型标记，折行时参与宽度计算
---@param runtime table|nil 渲染期取值（tabstop），取自输出缓冲区
---@return string[] lines
---@return table[] marks
function M.rows(entry, width, prefix, runtime)
    local limit, folder = width, false
    -- 竖边占掉的列不给正文，按剩余宽度排版，长行才压不到竖边
    if type(width) == "number" and M.rails(entry, width) then
        limit = width - RAIL_CELLS
        folder = true
    end
    -- 助手回复走 Markdown，其余保留原文；两者都带上渲染期取值（制表位）
    local ok, result
    if entry.kind == "assistant" then
        ok, result = pcall(markdown.render, entry.text or "", limit, runtime)
    else
        ok, result = pcall(markdown.plain, entry.text or "", runtime)
    end
    if not ok or type(result) ~= "table" or type(result.lines) ~= "table" then
        result = markdown.plain(entry.text or "", runtime) -- 渲染不可用时降级成可读正文
    end
    entry.open = result.open
    local lines, marks = prefix_rows(result.lines, result.marks, prefix)
    if not folder then return lines, marks end
    return fold_rows(lines, marks, limit)
end

-- 非正文条目的整行主题组：错误与警告带颜色，日志与普通通知保持次要
local NOTICE_GROUP = {
    banner = "PiMuted",
    notice = "PiMuted",
    model = "PiMuted",
    session = "PiMuted",
    thinking = "PiMuted",
    extinfo = "PiMuted",
    stderr = "PiMuted",
    extwarn = "PiWarning",
    error = "PiError",
    exterror = "PiError",
    exit = "PiError",
    tool = "PiTool",
}

local function mark(buf, row, from, to, group, priority)
    if row < 0 or to <= from then return end
    pcall(api.nvim_buf_set_extmark, buf, namespace, row, from, {
        end_col = to, hl_group = group, priority = priority or 20, right_gravity = false,
    })
end

--- 过程行按类型取主题组：思考段、工具行、差异增删与次要细节分开。
local function process_group(header, line, current)
    if header then
        if header.kind == "thinking" then return "PiThinking" end
        return "PiTool"
    end
    local sign = line:match("^%s+([%+%-])")
    if sign then return sign == "+" and "PiDiffAdd" or "PiDiffDelete" end
    if line:find("^%s*失败") then return "PiError" end
    if current == "thinking" then return "PiThinking" end
    return "PiMuted"
end

--- 是否给这条条目补左右竖边：只有圆角风格的带框条目，且窗口够宽。
---@param entry table
---@param width integer|nil
---@return boolean
function M.rails(entry, width)
    if FRAME[entry.kind] == nil then return false end
    if config.get().style ~= "rounded" then return false end
    return width == nil or width >= MIN_RAIL_WIDTH
end

local function paint_entry(buf, entry)
    local lines = entry.lines or {}
    local notice = NOTICE_GROUP[entry.kind]
    if notice then
        for index, line in ipairs(lines) do
            mark(buf, entry.start + index - 2, 0, #line, notice)
        end
        return
    end
    if entry.kind ~= "process" then return end
    local header, current = {}, nil
    for _, item in ipairs(entry.rowmap or {}) do header[item.row] = item end
    for index = 0, #lines - 1 do
        local line = lines[index + 1] or ""
        local item = header[index]
        if item then current = item.kind end
        if line ~= "" then mark(buf, entry.start + index - 1, 0, #line, process_group(item, line, current)) end
    end
end

--- 左竖边插在行首、右竖边贴窗口右边，两者都不改动正文。
--- 折行时右竖边跟着每一屏重复，左竖边只在行首出现。
local function paint_rails(buf, entry)
    for index = 1, #(entry.lines or {}) do
        local row = entry.start + index - 2
        pcall(api.nvim_buf_set_extmark, buf, namespace, row, 0, {
            virt_text = { { RAIL_LEFT, "PiBorder" } }, virt_text_pos = "inline",
            virt_text_repeat_linebreak = true, priority = 40, right_gravity = false,
        })
        pcall(api.nvim_buf_set_extmark, buf, namespace, row, 0, {
            virt_text = { { RAIL_RIGHT, "PiBorder" } }, virt_text_pos = "right_align",
            virt_text_repeat_linebreak = true, priority = 40, right_gravity = false,
        })
    end
end

--- 清空一段行（1 起，末行含在内）的装饰与高亮。
function M.clear_range(buf, first, last)
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    api.nvim_buf_clear_namespace(buf, namespace, math.max(0, first - 1), last)
end

--- 整篇清空装饰；重绘、切会话或重建缓冲区时用。
function M.clear(buf)
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
end

--- 给一条条目挂上高亮与上下装饰；正文行号保持不变。
---@param buf integer
---@param entry table 需要有 start 与 lines
---@param width integer 输出区可用列数
---@param first boolean 是否是缓冲区第一条，首条不加轮次留白
---@param previous string|nil 上一条条目的类型，决定摘要与回复之间的留白
function M.attach(buf, entry, width, first, previous)
    if not buf or not api.nvim_buf_is_valid(buf) or not entry.start then return end
    local count = math.max(1, #(entry.lines or {}))
    -- 按位置清空整段（末行含在内）：多清一行会抹掉下一条的装饰
    M.clear_range(buf, entry.start, entry.start + count - 1)
    paint_entry(buf, entry)
    if M.rails(entry, width) then paint_rails(buf, entry) end
    local above, below = decorations(entry, width, first, previous)
    local last = entry.start + count - 1
    if #above > 0 then
        api.nvim_buf_set_extmark(buf, namespace, entry.start - 1, 0, {
            virt_lines = above, virt_lines_above = true, priority = 50, right_gravity = false,
        })
    end
    if #below > 0 then
        api.nvim_buf_set_extmark(buf, namespace, last - 1, 0, {
            virt_lines = below, priority = 50, right_gravity = false,
        })
    end
end

return M
