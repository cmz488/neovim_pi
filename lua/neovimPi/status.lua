-- 面板状态：只记录 pi 实际返回的模型、思考级别、上下文与运行状态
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

--- 状态栏文本；窄窗时按优先级丢弃低价值片段。
---@param status table
---@param width integer|nil 可用列数
---@param extra { text: string, priority: number }[]|nil 扩展设置的状态
---@return string
function M.format(status, width, extra)
    local parts = {
        { text = M.state_text(status), priority = 1 },
        { text = status.model, priority = 2 },
        { text = status.thinking and ("思考 " .. status.thinking) or nil, priority = 3 },
        { text = M.context_text(status.context), priority = 4 },
    }
    for _, part in ipairs(extra or {}) do
        parts[#parts + 1] = { text = part.text, priority = part.priority or 5 }
    end
    local limit = tonumber(width)
    local function compose(list)
        local pieces = {}
        for _, part in ipairs(list) do pieces[#pieces + 1] = part.text end
        return " " .. table.concat(pieces, " · ") .. " "
    end
    local kept = {}
    for _, part in ipairs(parts) do
        if part.text and part.text ~= "" then kept[#kept + 1] = part end
    end
    local text = compose(kept)
    if not limit then return text end
    while #kept > 1 and vim.fn.strdisplaywidth(text) > limit do
        -- 丢掉当前优先级最低的一项
        local drop, index = -1, 1
        for position, part in ipairs(kept) do
            if part.priority > drop then drop, index = part.priority, position end
        end
        table.remove(kept, index)
        text = compose(kept)
    end
    if vim.fn.strdisplaywidth(text) > limit and limit > 4 then
        -- 只剩状态也要压到窗口宽度内
        local keep, used = {}, 0
        for index = 1, vim.fn.strchars(text) do
            local char = vim.fn.strcharpart(text, index - 1, 1)
            local size = vim.fn.strdisplaywidth(char)
            if used + size > limit - 1 then break end
            keep[#keep + 1] = char
            used = used + size
        end
        text = table.concat(keep) .. "…"
    end
    return text
end

return M
