local M = {}

--- 按 LF 切分字节流，CRLF 去掉 CR，空行跳过。
--- Unicode 的行分隔符不是记录边界，跨分片的半个码点会留到下次拼接。
---@param partial string|nil 上次未拼完的字节
---@param chunk string 本次读到的字节
---@param on_line fun(line: string) 每条完整记录的原文
---@return string partial 仍未结束的字节
function M.split(partial, chunk, on_line)
    local buffer = (partial or "") .. (chunk or "")
    local start = 1
    while true do
        local newline = buffer:find("\n", start, true)
        if not newline then break end
        local line = buffer:sub(start, newline - 1)
        start = newline + 1
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        if line ~= "" then on_line(line) end
    end
    return buffer:sub(start)
end

--- 建立一条连接的协议状态。
---@param handlers { send: fun(line: string): boolean?, on_event: fun(record: table), on_protocol_error: fun(message: string) }
---@return table rpc
function M.new(handlers)
    return { handlers = handlers, calls = {}, partial = "", sequence = 0 }
end

--- 发送命令，响应按自动生成的 id 回到 callback。
---@param rpc table
---@param command table
---@param callback fun(response: table)
---@return string id
function M.command(rpc, command, callback)
    rpc.sequence = rpc.sequence + 1
    command.id = "nvim-pi-" .. rpc.sequence
    rpc.calls[command.id] = callback
    local sent = rpc.handlers.send(vim.json.encode(command) .. "\n")
    if sent == false then
        -- 与正常响应一样，等调用方记下请求编号后再处理失败。关闭或取消仍可作废它。
        local id = command.id
        vim.schedule(function()
            if rpc.calls[id] ~= callback then return end
            rpc.calls[id] = nil
            callback({ id = id, type = "response", command = command.type,
                success = false, error = "无法写入 pi" })
        end)
    end
    return command.id
end

--- 丢弃一个未完成的请求，它的迟到响应不再回到回调。
---@param rpc table
---@param id string|nil
function M.cancel(rpc, id)
    if id then rpc.calls[id] = nil end
end

--- 按记录类型分流：命令响应回到对应请求，其余作为会话事件。
local function handle_record(rpc, line)
    local ok, record = pcall(vim.json.decode, line)
    if not ok or type(record) ~= "table" then
        return rpc.handlers.on_protocol_error(line)
    end
    if record.type ~= "response" then
        return rpc.handlers.on_event(record)
    end
    local callback = record.id and rpc.calls[record.id]
    if callback then
        rpc.calls[record.id] = nil
        return callback(record)
    end
    -- 没有 id 的失败响应是 pi 的解析错误，其余是别的请求或过期回包。
    if record.id == nil and record.success == false then
        rpc.handlers.on_protocol_error(("%s：%s"):format(record.command or "协议", record.error or "未知错误"))
    end
end

--- 处理任意字节分片，可包含多条记录或不完整记录。
---@param rpc table
---@param chunk string
function M.feed(rpc, chunk)
    rpc.partial = M.split(rpc.partial, chunk, function(line)
        handle_record(rpc, line)
    end)
end

--- 向 pi 写一条记录（扩展 UI 答复等）。
---@param rpc table
---@param record table
function M.write(rpc, record)
    return rpc.handlers.send(vim.json.encode(record) .. "\n") ~= false
end

--- 丢弃未完成的请求，进程退出或更换会话后不再应用旧回包。
---@param rpc table
function M.close(rpc)
    rpc.calls = {}
    rpc.partial = ""
end

return M
