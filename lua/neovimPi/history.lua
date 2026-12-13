-- 把 pi 的会话条目转成输出区条目；会话数据仍由 pi 保存，插件不留副本
local transcript = require("neovimPi.transcript")
local process = require("neovimPi.process")
local M = {}

--- 取消息里的文本内容；字符串内容原样返回，块数组只取文本与图片。
---@param content string|table|nil
---@return string
local function text_of(content)
    if type(content) == "string" then return content end
    if type(content) ~= "table" then return "" end
    local parts = {}
    for _, block in ipairs(content) do
        if type(block) == "table" and block.type == "text" and type(block.text) == "string" then
            parts[#parts + 1] = block.text
        elseif type(block) == "table" and block.type == "image" then
            parts[#parts + 1] = "[图片]"
        end
    end
    return table.concat(parts, "\n")
end

local function blocks_of(content)
    local blocks = {}
    for index, block in ipairs(type(content) == "table" and content or {}) do
        blocks[index - 1] = block
    end
    return blocks
end

--- 这条消息是否带过程内容。
---@param blocks table
---@return boolean
local function has_process(blocks)
    for index = 0, #blocks do
        local block = blocks[index]
        if type(block) == "table" and (block.type == "thinking" or block.type == "toolCall") then
            return true
        end
    end
    return false
end

--- 把一条助手消息里的思考与工具调用并入本轮过程，返回是否有过程内容。
---@param turn table
---@param blocks table
---@return boolean has
local function add_process(turn, blocks)
    local has = false
    -- blocks 以 0 起的内容序号为键
    for index = 0, #blocks do
        local block = blocks[index]
        if type(block) == "table" and block.type == "thinking" then
            process.add_thinking(turn, block.thinking)
            has = true
        elseif type(block) == "table" and block.type == "toolCall" then
            process.start_call(turn, block.id, block.name, block.arguments)
            has = true
        end
    end
    return has
end

--- 一条 AgentMessage 对应的输出区条目；系统消息与未知角色返回 nil。
---@param message table
---@return table|nil
local function from_message(message)
    if type(message) ~= "table" then return end
    local base = { role = message.role, at = message.timestamp }
    local role = message.role
    if role == "user" then
        local text = text_of(message.content)
        if text == "" then return end
        return { kind = "user", text = text, role = role, at = base.at }
    end
    if role == "assistant" then
        local blocks = blocks_of(message.content)
        -- 标题用 pi 实际记录的模型名，缺失时由 messageView 退回「助手」
        local model = type(message.model) == "string" and message.model or nil
        return { kind = "assistant", text = transcript.summary(blocks), blocks = blocks,
            role = role, at = base.at, model = model }
    end
    if role == "toolResult" then
        local text = text_of(message.content)
        if text == "" then text = "(无输出)" end
        return { kind = "tool", text = (message.toolName or "?") .. "\n" .. text, role = role, at = base.at }
    end
end

--- 按 leafId 沿 parentId 回溯当前分支，返回按时间顺序的条目。
--- 没有可用 leafId 时退回追加顺序。
---@param entries table[]
---@param leafId string|nil
---@return table[]
function M.chain(entries, leafId)
    local list = type(entries) == "table" and entries or {}
    local by_id = {}
    for _, entry in ipairs(list) do
        if type(entry) == "table" and type(entry.id) == "string" then by_id[entry.id] = entry end
    end
    local leaf = type(leafId) == "string" and by_id[leafId] or nil
    if not leaf then return list end
    local chain, seen = {}, {}
    local current = leaf
    while current and not seen[current.id] do
        seen[current.id] = true
        table.insert(chain, 1, current)
        current = type(current.parentId) == "string" and by_id[current.parentId] or nil
    end
    return chain
end

--- 当前分支上的可显示条目，按会话顺序展开。
---@param entries table[]
---@param leafId string|nil
---@return table[]
function M.items(entries, leafId)
    local out = {}
    local turn, turn_at, error_shown
    local function flush()
        if not turn then return end
        table.insert(out, turn_at, { kind = "process", turn = turn })
        turn, turn_at = nil, nil
    end
    for _, entry in ipairs(M.chain(entries, leafId)) do
        if type(entry) == "table" and entry.type == "message" then
            local message = entry.message
            local item = from_message(message)
            local role = type(message) == "table" and message.role or nil
            if role == "user" then
                -- 用户轮次是边界：上一轮过程先收口
                flush()
                if item then out[#out + 1] = item end
            elseif role == "assistant" then
                local blocks = blocks_of(type(message) == "table" and message.content or {})
                -- 只有真正有过程内容时才建过程条目
                if has_process(blocks) then
                    if not turn then
                        turn = process.new()
                        turn_at = #out + 1
                    end
                    -- 直接并入本轮，保留参数与原始块顺序
                    add_process(turn, blocks)
                end
                if item and item.text ~= "" then out[#out + 1] = item end
                if type(message) == "table" and message.stopReason == "error" then
                    -- 已有的过程条目要标失败；没有过程时只留错误行，不插空摘要
                    if turn then
                        turn.failed = true
                    else
                        out[#out + 1] = { kind = "error", text = message.errorMessage or "回复失败" }
                        if message.errorMessage then error_shown = true end
                    end
                end
                if type(message) == "table" and message.errorMessage and not error_shown then
                    out[#out + 1] = { kind = "error", text = message.errorMessage }
                end
                error_shown = false
            elseif role == "toolResult" then
                -- 历史里的工具结果按 toolCallId 回填到对应调用
                local known = turn and message.toolCallId and turn.seen[message.toolCallId]
                if known then
                    process.end_call(turn, message.toolCallId, message.toolName, nil, message.isError, {
                        content = message.content,
                        details = message.details,
                    })
                elseif item then
                    -- 没有对应调用时才单独展示，避免展开重复、收起泄露结果
                    out[#out + 1] = item
                end
            elseif item then
                out[#out + 1] = item
            end
        end
    end
    flush()
    for _, item in ipairs(out) do
        if item.kind == "process" then item.turn.state = "done" end
    end
    return out
end

--- 历史条目的消息身份，用来丢弃排队中同一消息的实时事件。
---@param items table[]
---@return table<string, boolean>
function M.keys(items)
    local keys = {}
    for _, item in ipairs(type(items) == "table" and items or {}) do
        if item.at ~= nil and item.role then
            keys[item.role .. ":" .. tostring(item.at)] = true
        end
    end
    return keys
end

return M
