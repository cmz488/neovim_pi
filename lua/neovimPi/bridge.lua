local api = vim.api
local M = {}

local function finish(session, pending, result)
    if session.pending ~= pending then return end
    session.pending = nil
    if pending.channel then pcall(vim.fn.chanclose, pending.channel) end
    if result == "ok" then
        local prompt = pending.prompt
        if api.nvim_buf_is_valid(prompt) and api.nvim_buf_get_changedtick(prompt) == pending.tick then
            api.nvim_buf_set_lines(prompt, 0, -1, false, {""})
        end
        return
    end
    vim.notify("pi: " .. result .. "，已保留草稿", vim.log.levels.WARN)
end

local function receive(session, pending, data)
    pending.reply = pending.reply .. table.concat(data, "\n")
    local result = pending.reply:match("^([^\n]+)\n")
    if not result then return end
    if result == "busy" then result = "请先关闭 pi 菜单或检查编辑器扩展冲突" end
    if result == "error" then result = "pi 拒绝了输入" end
    finish(session, pending, result)
end

function M.send(session)
    if session.pending then return end
    local text = table.concat(api.nvim_buf_get_lines(session.prompt, 0, -1, false), "\n")
    if not text:find("%S") then return end
    local pending = { prompt = session.prompt, tick = api.nvim_buf_get_changedtick(session.prompt), reply = "" }
    session.pending = pending
    local ok, channel = pcall(vim.fn.sockconnect, "pipe", session.socket, {
        on_data = function(_, data) receive(session, pending, data) end,
    })
    if not ok or channel <= 0 then
        return finish(session, pending, "输入桥接尚未就绪，请检查上方面板")
    end
    pending.channel = channel
    vim.defer_fn(function() finish(session, pending, "未收到确认，请检查发送结果") end, 5000)
    local sent, count = pcall(vim.fn.chansend, channel, vim.json.encode(text) .. "\n")
    if not sent or count == 0 then finish(session, pending, "桥接连接已断开") end
end

return M
