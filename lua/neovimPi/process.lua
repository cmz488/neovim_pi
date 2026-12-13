-- 一轮执行过程：思考、工具调用与状态，供输出区折叠展示
local markdown = require("neovimPi.markdown")
local M = {}

-- 工具分类：摘要按类别计数，未知工具用原名
local CATEGORY = {
    read = "读取", glob = "读取", grep = "读取", ls = "读取", find = "读取", fetch = "读取",
    write = "写入", edit = "写入", patch = "写入",
    bash = "命令", shell = "命令",
    web_search = "搜索", web_fetch = "读取",
}

--- 新建一轮过程。
---@return table
function M.new()
    return {
        calls = {}, seen = {}, thinking = {}, groups = {}, state = "running",
        failed = false, open = true, seq = 0,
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

--- 登记消息里声明的工具调用：只占位，是否执行完毕由 tool_execution_end 决定。
---@param turn table
---@param id string|nil
---@param name string|nil
function M.announce_call(turn, id, name)
    M.start_call(turn, id, name)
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
---@param turn table
---@param text string|nil
function M.add_thinking(turn, text)
    if type(text) ~= "string" or text == "" then return end
    for _, block in ipairs(turn.thinking) do
        if block.text == text then return end
    end
    turn.thinking[#turn.thinking + 1] = { text = text, expanded = false, seq = next_seq(turn) }
end

--- 只合并序号连续的同名工具：中间夹了思考或别的调用就另起一组。
---@param turn table
---@return table[]
function M.tool_groups(turn)
    local groups = {}
    for _, call in ipairs(turn.calls) do
        local last = groups[#groups]
        local previous = last and last.calls[#last.calls]
        local contiguous = previous and previous.seq and call.seq and call.seq == previous.seq + 1
        if last and last.name == call.name and contiguous then
            last.calls[#last.calls + 1] = call
            if call.duration then last.duration = (last.duration or 0) + call.duration end
            if call.failed then last.failed = true end
        else
            groups[#groups + 1] = {
                name = call.name, category = call.category, calls = { call },
                duration = call.duration, expanded = false, failed = call.failed,
            }
        end
    end
    return groups
end

--- 展开层级：0 收起，1 预览，2 全部内容。
---@param call table
---@return integer
function M.call_view(call)
    return call.view or 0
end

--- 循环切换展开层级：收起 → 预览 → 全部 → 收起。
---@param call table
function M.cycle_call(call)
    call.view = ((call.view or 0) + 1) % 3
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

local function seconds(value)
    if not value or value <= 0 then return nil end
    return ("%.1fs"):format(value / 1000)
end

-- 窄窗截断：按显示宽度裁剪，长词逐字切开，保留行首内容
local function clip(text, width)
    if not width or width <= 0 then return text end
    if vim.fn.strdisplaywidth(text) <= width then return text end
    local keep, used = {}, 0
    for _, piece in ipairs(markdown.split_words(text)) do
        local size = vim.fn.strdisplaywidth(piece)
        if used + size <= width - 1 then
            keep[#keep + 1] = piece
            used = used + size
        else
            -- 剩余空间按字符填满，避免超宽单词整段丢失
            for index = 1, vim.fn.strchars(piece) do
                local char = vim.fn.strcharpart(piece, index - 1, 1)
                local char_width = vim.fn.strdisplaywidth(char)
                if used + char_width > width - 1 then break end
                keep[#keep + 1] = char
                used = used + char_width
            end
            break
        end
    end
    return table.concat(keep) .. "…"
end

--- 参数摘要：一行、截断、按需带出关键字段。
---@param args any
---@param width integer|nil
---@return string|nil
local function args_line(args, width)
    if args == nil then return nil end
    local text
    if type(args) == "string" then
        text = args
    else
        local ok, encoded = pcall(vim.json.encode, args)
        text = ok and encoded or tostring(args)
    end
    -- 只把换行压平，保留参数里的实际空白
    text = text:gsub("[\r\n]+", " ")
    if text == "" or text == "{}" then return nil end
    return clip(text, width)
end

--- 差异按增删分行；其他行按上下文处理。
---@param diff string
---@return table[] rows { sign = "+"|"-"|" ", text = string }
local function diff_rows(diff)
    local rows = {}
    for _, line in ipairs(vim.split(diff, "\n", { plain = true })) do
        local sign = line:sub(1, 1)
        if sign == "+" or sign == "-" then
            rows[#rows + 1] = { sign = sign, text = line:sub(2) }
        else
            rows[#rows + 1] = { sign = " ", text = line }
        end
    end
    return rows
end

--- 摘要：只有确实有过程时才返回非空。
---@param turn table
---@param width integer|nil 可用列数，用于窄窗截断
---@return string[] lines
---@return table[] rowmap 每行的折叠目标
function M.render(turn, width)
    local groups = M.tool_groups(turn)
    local counts, order = {}, {}
    local total, count, failed = nil, 0, 0
    for _, group in ipairs(groups) do
        count = count + #group.calls
        if group.duration then total = (total or 0) + group.duration end
        failed = failed + (group.failed and 1 or 0)
        if not counts[group.category] then
            counts[group.category] = 0
            order[#order + 1] = group.category
        end
        counts[group.category] = counts[group.category] + #group.calls
    end
    local has_thinking = #turn.thinking > 0
    if count == 0 and not has_thinking then return {}, {} end

    local parts = {}
    if count > 0 then
        parts[#parts + 1] = ("%d 次工具"):format(count)
        local pieces = {}
        for _, category in ipairs(order) do
            pieces[#pieces + 1] = ("%s %d"):format(category, counts[category])
        end
        if #pieces > 0 then parts[#parts + 1] = table.concat(pieces, " ") end
        local spent = seconds(total)
        -- 并发调用的耗时是各次执行之和，明确写成工具累计时间
        if spent then parts[#parts + 1] = "工具累计 " .. spent end
        if failed > 0 then parts[#parts + 1] = ("%d 组失败"):format(failed) end
    end
    if has_thinking then parts[#parts + 1] = ("思考 %d 段"):format(#turn.thinking) end
    parts[#parts + 1] = M.state_text(turn)

    local mark = turn.expanded and "▾" or "▸"
    local lines = { ("%s 过程 · %s"):format(mark, table.concat(parts, " · ")) }
    local rowmap = { { row = 0, kind = "turn" } }
    if not turn.expanded then return lines, rowmap end

    -- 按到达顺序交错展示思考段与工具组，保持同一轮里的实际先后
    local items = {}
    for index, block in ipairs(turn.thinking) do
        items[#items + 1] = { seq = block.seq or 0, kind = "thinking", index = index, block = block }
    end
    for index, group in ipairs(groups) do
        items[#items + 1] = { seq = group.calls[1] and group.calls[1].seq or 0, kind = "group", index = index, group = group }
    end
    table.sort(items, function(left, right)
        if left.seq ~= right.seq then return left.seq < right.seq end
        return left.kind < right.kind
    end)
    for _, item in ipairs(items) do
        if item.kind == "thinking" then
            local block, index = item.block, item.index
            local marker = block.expanded and "▾" or "▸"
            lines[#lines + 1] = clip(("  %s 思考 %d · %d 字"):format(marker, index, vim.fn.strchars(block.text)), width)
            rowmap[#rowmap + 1] = { row = #lines - 1, kind = "thinking", index = index }
            if block.expanded then
                for _, line in ipairs(vim.split(block.text, "\n", { plain = true })) do
                    lines[#lines + 1] = "      " .. line
                end
            end
        else
            local group, index = item.group, item.index
            local opened = turn.group_expanded and turn.group_expanded[index]
            local marker = opened and "▾" or "▸"
            local spent = seconds(group.duration)
            local suffix = spent and (" · " .. spent) or ""
            if group.failed then suffix = suffix .. " · 失败" end
            lines[#lines + 1] = clip(("  %s %s × %d%s"):format(marker, group.category, #group.calls, suffix), width)
            rowmap[#rowmap + 1] = { row = #lines - 1, kind = "group", index = index }
            if opened then
                for call_index, call in ipairs(group.calls) do
                    local detail = seconds(call.duration) or (call.done and "无耗时" or "进行中")
                    if call.failed then detail = detail .. " · 失败" end
                    if call.diff then detail = detail .. " · 差异" end
                    local view = M.call_view(call)
                    local marker = view > 0 and "▾" or "▸"
                    lines[#lines + 1] = clip(("      %s %s · %s"):format(marker, call.name, detail), width)
                    rowmap[#rowmap + 1] = {
                        row = #lines - 1, kind = "call", index = index, call = call_index,
                    }
                    if view > 0 then
                        -- 预览按宽度截断，全部内容不截断，交给窗口软折行
                        local function put(text)
                            if view == 2 then
                                lines[#lines + 1] = text
                                return
                            end
                            lines[#lines + 1] = clip(text, width)
                        end
                        -- 参数先取未裁剪原文，预览时由 put 统一按宽度截断
                        local args = args_line(call.args, 0)
                        if args then put("        参数 " .. args) end
                        local body = call.output or call.partial
                        if body then
                            -- 失败时这一块内容是失败原因
                            local label = call.failed and "失败" or (call.done and "输出" or "执行中")
                            local written, total = 0, 0
                            local rows = vim.split(body, "\n", { plain = true })
                            total = #rows
                            for _, line in ipairs(rows) do
                                if view == 1 and written >= 8 then break end
                                put("        " .. label .. " " .. line)
                                written = written + 1
                            end
                            if written < total then
                                put(("        … 其余 %d 行 · 再展开查看全部"):format(total - written))
                            end
                        end
                        if call.failed and call.error and not body then
                            put("        失败 " .. call.error)
                        end
                        local diff = call.diff or call.partial_diff
                        if diff then
                            local rows = diff_rows(diff)
                            local written = 0
                            for _, row in ipairs(rows) do
                                if view == 1 and written >= 8 then break end
                                put("        " .. row.sign .. row.text)
                                written = written + 1
                            end
                            if written < #rows then
                                put(("        … 其余 %d 行差异 · 再展开查看全部"):format(#rows - written))
                            end
                        end
                    end
                end
            end
        end
    end
    return lines, rowmap
end

return M
