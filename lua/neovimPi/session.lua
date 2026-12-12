local api = vim.api
local rpc = require("neovimPi.rpc")
local transcript = require("neovimPi.transcript")
local M = {}

local UNKNOWN = "未知错误"

local function fail(session, response)
    local message = response.error or UNKNOWN
    transcript.add_error(session, ("命令 %s 失败：%s"):format(response.command or "?", message))
    vim.notify("pi: " .. message, vim.log.levels.WARN)
end

-- 会话事件分发表，未列出的类型直接忽略
local EVENTS = {}

EVENTS.message_start = function(session, record)
    local message = record.message
    -- 用户提示在发送时已本地插入，这里只跟踪助手回复
    if type(message) ~= "table" or message.role ~= "assistant" then return end
    transcript.start_assistant(session)
end

EVENTS.message_update = function(session, record)
    local update = record.assistantMessageEvent
    if type(update) ~= "table" then return end
    transcript.apply_update(session, update)
end

EVENTS.message_end = function(session, record)
    local message = record.message
    if type(message) ~= "table" or message.role ~= "assistant" then return end
    transcript.finish_assistant(session, message)
    if message.stopReason == "error" and message.errorMessage then
        transcript.add_error(session, message.errorMessage)
    end
end

EVENTS.extension_error = function(session, record)
    transcript.add_error(session, ("扩展 %s 出错：%s"):format(
        record.extensionPath or "?", record.error or UNKNOWN))
end

local function route_event(session, process, record)
    if session.process ~= process then return end
    local handler = EVENTS[record.type]
    if handler then handler(session, record) end
end

local function exited(session, process, code)
    if session.process ~= process then return end
    session.process = nil
    session.sending = false
    rpc.close(process.rpc)
    transcript.add_exit(session, code)
    local level = code == 0 and vim.log.levels.INFO or vim.log.levels.WARN
    vim.notify("pi 已退出，状态码 " .. tostring(code) .. "。使用 :PiChat 重启", level)
end

local function write(session, process, line)
    if not process.job then return end
    local ok, count = pcall(vim.fn.chansend, process.job, line)
    if ok and count and count > 0 then return end
    transcript.add_error(session, "无法写入 pi，进程已退出")
    session.sending = false
end

--- 新建一个项目的会话状态。
---@param root string
function M.new(root)
    return { root = root, entries = {}, sending = false, stderr = "" }
end

--- 在项目目录启动 pi RPC 进程，并订阅 stdout、stderr 与退出。
function M.start(session)
    local process = {}
    session.stderr = ""
    local handlers = {
        send = function(line) write(session, process, line) end,
        on_event = function(record) route_event(session, process, record) end,
        on_protocol_error = function(message)
            transcript.add_error(session, "协议记录无法解析：" .. message)
        end,
    }
    process.rpc = rpc.new(handlers)
    local job = vim.fn.jobstart({ "pi", "--mode", "rpc" }, {
        cwd = session.root,
        on_stdout = function(_, data)
            rpc.feed(process.rpc, table.concat(data, "\n"))
        end,
        on_stderr = function(_, data)
            session.stderr = rpc.split(session.stderr, table.concat(data, "\n"), function(line)
                transcript.add_stderr(session, line)
            end)
        end,
        on_exit = function(_, code) exited(session, process, code) end,
    })
    if job <= 0 then
        return transcript.add_error(session, "无法启动 pi，状态 " .. tostring(job))
    end
    process.job = job
    session.process = process
    transcript.banner(session, session.root)
end

--- 发送一条提示；命令被接受后清空未再编辑的草稿。
function M.send(session, text)
    local process = session.process
    if not process then
        return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试")
    end
    if not text:find("%S") or session.sending then return end
    local buf = session.prompt
    local tick = buf and api.nvim_buf_is_valid(buf) and api.nvim_buf_get_changedtick(buf)
    session.sending = true
    transcript.add_user(session, text)
    rpc.command(process.rpc, { type = "prompt", message = text }, function(response)
        if session.process ~= process then return end
        session.sending = false
        if not response.success then return fail(session, response) end
        if buf and api.nvim_buf_is_valid(buf) and api.nvim_buf_get_changedtick(buf) == tick then
            api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
        end
    end)
end

--- 结束进程并丢弃未完成的请求。
function M.stop(session)
    local process = session.process
    if not process then return end
    session.process = nil
    session.sending = false
    rpc.close(process.rpc)
    if process.job then pcall(vim.fn.jobstop, process.job) end
end

return M
