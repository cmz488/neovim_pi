-- 面板状态：只记录 pi 实际返回的模型、思考级别、上下文与运行状态
local config = require("neovimPi.config")
local M = {}

-- JSON null 解码为 vim.NIL，一律当作缺失
local function known(value)
    if value == nil or value == vim.NIL then return nil end
    return value
end

local STATE_TEXT = {
    loading = "读取状态",
    idle = "空闲",
    running = "生成中",
    waiting = "等待输入",
    exited = "异常退出",
}

-- 状态前的小字形；退出用配置里的错误图标，其余是固定的运行指示
local STATE_GLYPH = {
    loading = "◌",
    idle = "○",
    running = "◉",
    waiting = "●",
}

-- 状态对应的主题组：生成中用面板强调色，异常退出用错误色
local STATE_GROUP = {
    loading = "PiMuted",
    idle = "PiMuted",
    running = "PiPrompt",
    waiting = "PiAssistant",
    exited = "PiError",
}

--- 新建状态；未取到数据前保持未知。
---@return table
function M.new()
    return { state = "loading" }
end

--- 运行状态文案；异常退出带状态码。
---@param status table
---@return string
function M.state_text(status)
    local text = STATE_TEXT[status.state] or STATE_TEXT.loading
    if status.state == "exited" and status.code ~= nil then
        return ("%s %s"):format(text, tostring(status.code))
    end
    return text
end

--- 切换运行状态；进入空闲或退出时清掉上一阶段的失效信息。
---@param status table
---@param state string
---@param code integer|nil
function M.set_state(status, state, code)
    status.state = state
    status.code = code
    if state == "exited" then
        -- 进程已退出：模型、思考与上下文都不再可信
        status.model = nil
        status.thinking = nil
        status.context = nil
    end
end

--- 用 get_state 的响应更新状态；缺失字段保持未知，不推算。
--- 尚未收到任何更新事件时才听 isStreaming，之后只由事件与命令结果驱动。
---@param status table
---@param data table|nil
---@param opts table|nil { trust_streaming = boolean }
function M.apply_state(status, data, opts)
    if type(data) ~= "table" then return end
    local model = known(data.model)
    if type(model) == "table" then
        status.model = known(model.name) or known(model.id)
        local provider, id = known(model.provider), known(model.id)
        status.model_key = (provider ~= nil and id ~= nil)
            and (tostring(provider) .. "/" .. tostring(id)) or nil
    else
        status.model = nil
        status.model_key = nil
    end
    -- thinking=false 表示事件已经给出更新的级别，快照不要覆盖它
    if not (type(opts) == "table" and opts.thinking == false) then
        local thinking = known(data.thinkingLevel)
        status.thinking = thinking ~= nil and tostring(thinking) or nil
    end
    -- 还没有运行事件时，isStreaming 就是 pi 的真实状态；有事件后不再回写，
    -- 避免迟到的 isStreaming=false 把生成中倒退成空闲。思考事件不算运行事件。
    if status.state == "loading" and type(opts) == "table" and opts.trust_streaming then
        local streaming = known(data.isStreaming)
        if streaming == true then
            status.state = "running"
            return
        end
    end
    if status.state == "loading" then
        local count = known(data.messageCount)
        status.state = (type(count) == "number" and count > 0) and "waiting" or "idle"
    end
end

--- 上下文占用文案；只有 pi 给出具体数值时才写。
---@param context table|nil
---@return string|nil
function M.context_text(context)
    if type(context) ~= "table" then return nil end
    local percent = known(context.percent)
    local tokens = known(context.tokens)
    local window = known(context.window)
    if type(percent) == "number" then
        return ("上下文 %d%%"):format(math.floor(percent))
    end
    if type(tokens) == "number" and type(window) == "number" and window > 0 then
        return ("上下文 %d/%d"):format(math.floor(tokens), math.floor(window))
    end
    return nil
end

--- 用 get_session_stats 的响应更新上下文；缺失或为 null 就当作未知。
---@param status table
---@param data table|nil
function M.apply_stats(status, data)
    if type(data) ~= "table" then return end
    local usage = known(data.contextUsage)
    if type(usage) ~= "table" then
        status.context = nil
        return
    end
    local tokens, percent = known(usage.tokens), known(usage.percent)
    if tokens == nil and percent == nil then
        status.context = nil
        return
    end
    status.context = { tokens = tokens, window = known(usage.contextWindow), percent = percent }
end

--- prompt 命令的响应是否真的启动了生成；handled 表示被扩展接管，没有 run。
---@param response table|nil
---@return boolean started
function M.disposition_starts_run(response)
    if type(response) ~= "table" or not response.success then return false end
    local data = known(response.data)
    if type(data) ~= "table" then return false end
    local disposition = known(data.disposition)
    return disposition == "started" or disposition == "queued"
end

--- 状态前的小字形；配置里的错误图标用于异常退出。
---@param state string
---@return string
function M.state_glyph(state)
    if state == "exited" then return config.icon("error") end
    return STATE_GLYPH[state] or STATE_GLYPH.loading
end

--- 带高亮组的状态片段：状态、模型、思考、上下文与扩展状态。
---@param status table
---@param extra { text: string, priority: number }[]|nil 扩展设置的状态
---@return { text: string, glyph: string|nil, group: string, priority: number }[]
function M.parts(status, extra)
    local parts = {
        { text = M.state_text(status), glyph = M.state_glyph(status.state), group = STATE_GROUP[status.state] or "PiMuted", priority = 1 },
        { text = status.model, group = "PiMuted", priority = 2 },
        { text = status.thinking and ("思考 " .. status.thinking) or nil, group = "PiThinking", priority = 3 },
        { text = M.context_text(status.context), group = "PiMuted", priority = 4 },
    }
    for _, part in ipairs(extra or {}) do
        parts[#parts + 1] = { text = part.text, group = "PiMuted", priority = part.priority or 5 }
    end
    local kept = {}
    for _, part in ipairs(parts) do
        if part.text and part.text ~= "" then kept[#kept + 1] = part end
    end
    return kept
end

-- 排版档位：依次去掉状态字形、片段空格与分隔符空格，实在放不下才丢真实字段
local LEVELS = {
    { glyph = true, padding = true, separator = "·" },
    { glyph = false, padding = true, separator = "·" },
    { glyph = false, padding = "edges", separator = " · " },
    { glyph = false, padding = false, separator = " · " },
}

--- 按当前档位给每个片段加图标与空格；量宽与渲染共用这一份规则。
---@param list { text: string, glyph: string|nil }[]
---@param level table
---@return { text: string, group: string }[]
local function pieces_of(list, level)
    local pieces = {}
    for _, part in ipairs(list) do
        local text = part.text
        if level.glyph and part.glyph and part.glyph ~= "" then text = part.glyph .. " " .. text end
        if level.padding == true then text = " " .. text .. " " end
        pieces[#pieces + 1] = { text = text, group = part.group }
    end
    -- 只在首尾留空格时，与边线相接的那一格由首尾片段提供
    if level.padding == "edges" and #pieces > 0 then
        pieces[1].text = " " .. pieces[1].text
        pieces[#pieces].text = pieces[#pieces].text .. " "
    end
    return pieces
end

--- 用当前档位拼成一行纯文本。
---@param list table
---@param level table
---@return string
local function compose(list, level)
    local texts = {}
    for _, piece in ipairs(pieces_of(list, level)) do texts[#texts + 1] = piece.text end
    return table.concat(texts, level.separator)
end

--- 最紧凑档位下仍超宽时的字符裁剪。
---@param text string
---@param limit integer
---@return string
local function clip(text, limit)
    local keep, used = {}, 0
    for index = 1, vim.fn.strchars(text) do
        local char = vim.fn.strcharpart(text, index - 1, 1)
        local size = vim.fn.strdisplaywidth(char)
        if used + size > limit - 1 then break end
        keep[#keep + 1] = char
        used = used + size
    end
    return table.concat(keep) .. "…"
end

--- 选择放得下的档位；都放不下时返回 nil。
---@param list table
---@param limit integer
---@return string|nil text
---@return table|nil level
local function fitting(list, limit)
    for _, level in ipairs(LEVELS) do
        local text = compose(list, level)
        if vim.fn.strdisplaywidth(text) <= limit then return text, level end
    end
end

--- 按宽度裁剪：先缩装饰与空格，再丢优先级最低的片段。
---@param kept { text: string, glyph: string|nil, group: string, priority: number }[]
---@param width integer|nil 可用列数
---@return table[] parts 保留的片段
---@return string text 与状态栏完全一致的纯文本
---@return table level 生效的排版档位
local function layout(kept, width)
    local limit = tonumber(width)
    if not limit then return kept, compose(kept, LEVELS[1]), LEVELS[1] end
    local text, level = fitting(kept, limit)
    while not text and #kept > 1 do
        -- 丢掉当前优先级最低的一项
        local drop, index = -1, 1
        for position, part in ipairs(kept) do
            if part.priority > drop then drop, index = part.priority, position end
        end
        table.remove(kept, index)
        text, level = fitting(kept, limit)
    end
    local smallest = LEVELS[#LEVELS]
    if text then return kept, text, level end
    -- 只剩状态也压到窗口宽度内，裁剪后只保留首片段
    local clipped = limit > 4 and clip(compose(kept, smallest), limit) or ""
    local first = kept[1]
    return { { text = vim.trim(clipped), group = first and first.group or "PiMuted", priority = 1 } }, clipped, smallest
end

--- 状态栏文本；窄窗时先缩装饰，再按优先级丢弃低价值片段。
---@param status table
---@param width integer|nil 可用列数
---@param extra { text: string, priority: number }[]|nil 扩展设置的状态
---@return string
function M.format(status, width, extra)
    return (select(2, layout(M.parts(status, extra), width)))
end

--- 该宽度下还能留下的字段数：与 segments 共用同一份排版规则。
---@param status table
---@param width integer|nil 可用列数
---@param extra { text: string, priority: number }[]|nil 扩展设置的状态
---@return integer
function M.field_count(status, width, extra)
    return #(layout(M.parts(status, extra), width))
end

--- 标签与状态共用一行时给状态留的列数：标签只在不会挤掉真实字段时并排。
---@param inside integer 边线之外可用的列数
---@param label_width integer 标签连同两侧空格的列数
---@param gap integer 标签与状态之间的分隔列数
---@param fields fun(limit: integer): integer 给定列数时能留下的字段数
---@return integer limit 状态可用的列数
---@return boolean keep_label 是否保留标签
function M.shared_width(inside, label_width, gap, fields)
    local total = math.max(0, math.floor(inside))
    local beside = total - math.max(0, label_width) - math.max(0, gap)
    if beside > 0 and fields(beside) >= fields(total) then return beside, true end
    return total, false
end

--- 状态栏片段：已含图标、空格与分隔符，面板直接拼进状态栏；宽度与 format 一致。
---@param status table
---@param width integer|nil 可用列数
---@param extra { text: string, priority: number }[]|nil 扩展设置的状态
---@return { text: string, group: string }[] pieces
---@return string text
function M.segments(status, width, extra)
    local parts, text, level = layout(M.parts(status, extra), width)
    local out = {}
    for index, piece in ipairs(pieces_of(parts, level)) do
        if index > 1 then out[#out + 1] = { text = level.separator, group = "PiBorder" } end
        out[#out + 1] = piece
    end
    return out, text
end

return M
