-- 一轮执行过程：工具调用、思考与折叠状态；排版由 processView 单向读取，本模块不反向依赖视图
local M = {}

-- 工具分类：摘要按类别计数，未知工具用原名
local CATEGORY = {
    read = "读取", glob = "读取", grep = "读取", ls = "读取", find = "读取", fetch = "读取",
    write = "写入", edit = "写入", patch = "写入",
    bash = "命令", shell = "命令",
    web_search = "搜索", web_fetch = "读取",
}

-- 写入类调用：差异本身就是内容，组折叠时也保持展开
local WRITE = "写入"

--- 新建一轮过程。
---@return table
function M.new()
    return {
        calls = {}, seen = {}, thinking = {}, state = "running",
        failed = false, open = true, seq = 0, expanded = false, group_expanded = {},
    }
end

--- 取下一个顺序号，用来保持思考与工具在实际到达顺序上的位置。
local function next_seq(turn)
    turn.seq = (turn.seq or 0) + 1
    return turn.seq
end

--- 工具分类名。
---@param name string|nil
---@return string
function M.category(name)
    return CATEGORY[name or ""] or (name or "工具")
end

--- 记录一次工具开始；同一 toolCallId 重复到达只更新，不重复计数。
---@param turn table
---@param id string|nil
---@param name string|nil
---@return table|nil call
function M.start_call(turn, id, name, args)
    if not id then return end
    local call = turn.seen[id]
    if call then
        call.name = call.name or name
        if args ~= nil then call.args = args end
        return call
    end
    call = {
        id = id, name = name or "工具", category = M.category(name),
        done = false, seq = next_seq(turn), args = args,
    }
    turn.seen[id] = call
    turn.calls[#turn.calls + 1] = call
    return call
end

--- 执行中的分片结果：pi 给的是最新分片，直接替换上一次。
---@param turn table
---@param id string|nil
---@param name string|nil
---@param partial table|nil
function M.update_call(turn, id, name, partial)
    local call = M.start_call(turn, id, name)
    if not call then return end
    -- 结束之后到达的分片属于乱序回包，不能再改写终态
    if call.done then return end
    call.partial = M.result_text(partial) or call.partial
    call.partial_diff = M.result_diff(partial) or call.partial_diff
end

--- 从工具结果里取正文；result 可能是 content 数组或 {content=...}。
---@param result table|nil
---@return string|nil
function M.result_text(result)
    local content = result
    if type(result) == "table" and result.content ~= nil then content = result.content end
    if type(content) == "string" then return content end
    if type(content) ~= "table" then return nil end
    local parts = {}
    for _, block in ipairs(content) do
        if type(block) == "table" and block.type == "text" and type(block.text) == "string" then
            parts[#parts + 1] = block.text
        elseif type(block) == "table" and block.type == "image" then
            parts[#parts + 1] = "[图片]"
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, "\n")
end

--- 从工具结果里取 pi 提供的差异；没有就返回 nil，不自行计算。
---@param result table|nil
---@return string|nil
function M.result_diff(result)
    if type(result) ~= "table" then return nil end
    local details = result.details
    if type(details) == "table" and type(details.diff) == "string" and details.diff ~= "" then
        return details.diff
    end
    return nil
end

--- 记录一次工具结束；耗时以 pi 的 durationMs 为准。
---@param turn table
---@param id string|nil
---@param name string|nil
---@param duration_ms number|nil
---@param is_error boolean|nil
function M.end_call(turn, id, name, duration_ms, is_error, result)
    local call = M.start_call(turn, id, name)
    if not call then return end
    call.done = true
    call.duration = tonumber(duration_ms) or call.duration
    call.is_error = is_error and true or call.is_error
    -- 结束后用最终结果替换执行中的分片，避免增量与终态重复
    call.partial = nil
    call.partial_diff = nil
    call.output = M.result_text(result) or call.output
    call.diff = M.result_diff(result) or call.diff
    if call.is_error then
        call.failed = true
        turn.failed = true
        call.error = call.output
    end
end

--- 追加一段独立思考；空的思考不记录。
--- 给了 slot 时按 “消息编号 + 第几段思考” 对齐：同一条消息的同一段只占一段，
--- 流式草稿被终态的权威文本替换；不同消息或不同段即使文本相同也各算一段。
---@param turn table
---@param text string|nil
---@param slot { message: integer, index: integer }|nil
---@return table|nil block
function M.add_thinking(turn, text, slot)
    if type(text) ~= "string" or text == "" then return end
    local key
    if type(slot) == "table" and slot.message ~= nil and slot.index ~= nil then
        key = slot.message .. ":" .. slot.index
        turn.thinking_slots = turn.thinking_slots or {}
        local known = turn.thinking_slots[key]
        if known then
            known.text = text
            return known
        end
    end
    local block = { text = text, expanded = false, seq = next_seq(turn) }
    turn.thinking[#turn.thinking + 1] = block
    if key then turn.thinking_slots[key] = block end
    return block
end

--- 终态收尾：这条消息里多出来的流式草稿撤掉，段数只算终态实际给出的。
---@param turn table
---@param message integer
---@param count integer 终态里保留的段数
function M.settle_thinking(turn, message, count)
    local slots = turn.thinking_slots
    if not slots then return end
    local prefix = message .. ":"
    local dropped = {}
    for key, block in pairs(slots) do
        local ordinal = key:sub(1, #prefix) == prefix and tonumber(key:sub(#prefix + 1))
        if ordinal and ordinal > count then
            dropped[block] = true
            slots[key] = nil
        end
    end
    if next(dropped) == nil then return end
    local kept = {}
    for _, block in ipairs(turn.thinking) do
        if not dropped[block] then kept[#kept + 1] = block end
    end
    turn.thinking = kept
end

--- 组的分类计数与失败次数，供组头与摘要复用。
---@param group table
---@return table group
local function aggregate(group)
    local counts, order = {}, {}
    local failed = 0
    for _, call in ipairs(group.calls) do
        local category = call.category
        if not counts[category] then
            counts[category] = 0
            order[#order + 1] = category
        end
        counts[category] = counts[category] + 1
        if call.failed then failed = failed + 1 end
    end
    local breakdown = {}
    for _, category in ipairs(order) do
        breakdown[#breakdown + 1] = { category = category, count = counts[category] }
    end
    group.count = #group.calls
    group.failed_count = failed
    group.failed = failed > 0
    group.breakdown = breakdown
    return group
end

--- 只有连续的同名调用合成一组；换了工具或中间夹了思考就另起一组。
---@param turn table
---@return table[]
function M.tool_groups(turn)
    local groups, previous = {}, nil
    for _, call in ipairs(turn.calls) do
        local last = groups[#groups]
        local contiguous = last and previous and call.seq and previous.seq
            and call.seq == previous.seq + 1 and last.name == call.name
        local group = contiguous and last or {
            calls = {}, name = call.name, category = call.category, duration = nil,
        }
        if not contiguous then groups[#groups + 1] = group end
        group.calls[#group.calls + 1] = call
        if call.duration then group.duration = (group.duration or 0) + call.duration end
        previous = call
    end
    for _, group in ipairs(groups) do aggregate(group) end
    return groups
end

--- 写入类调用：差异本身就是内容，组折叠时也保持展开。
---@param call table|nil
---@return boolean
function M.pinned(call)
    return call ~= nil and call.category == WRITE
end

--- 组折叠时仍然露出的调用：写入类、失败与进行中的调用。
---@param call table
---@param group_open boolean
---@return boolean
function M.call_visible(call, group_open)
    if group_open then return true end
    if M.pinned(call) or call.failed or not call.done then return true end
    return false
end

--- 展开层级：0 收起，1 预览，2 全部内容。写入、失败与进行中的调用默认给预览。
---@param call table
---@return integer
function M.call_view(call)
    if call.view ~= nil then return call.view end
    if call.failed or M.pinned(call) or not call.done then return 1 end
    return 0
end

--- 循环切换展开层级：收起 → 预览 → 全部 → 收起，从当前层级的下一个开始。
---@param call table
function M.cycle_call(call)
    call.view = (M.call_view(call) + 1) % 3
end

--- 状态文案。
---@param turn table
---@return string
function M.state_text(turn)
    if turn.failed then return "失败" end
    if turn.state == "waiting" then return "等待输入" end
    if turn.state == "done" then return "完成" end
    return "运行中"
end

return M
