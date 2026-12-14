local api = vim.api
local rpc = require("neovimPi.rpc")
local transcript = require("neovimPi.transcript")
local history = require("neovimPi.history")
local process = require("neovimPi.process")
local status_model = require("neovimPi.status")
local commands = require("neovimPi.commands")
local draft = require("neovimPi.draft")
local dialog = require("neovimPi.dialog")
local ui = require("neovimPi.ui")
local M = {}

local UNKNOWN = "未知错误"

-- 前向声明：事件表在定义之前就要引用它们
local refresh_status, set_state

--- 计时器工厂；测试可换成手动触发，默认交给 vim.defer_fn。
M.defer = vim.defer_fn

-- 等待 prompt 确认的默认上限；测试用 g:pi_ack_timeout_ms 缩短
local ACK_TIMEOUT_MS = 10000

local function timeout_ms()
    local value = tonumber(vim.g.pi_ack_timeout_ms)
    if value and value > 0 then return value end
    return ACK_TIMEOUT_MS
end

--- 丢弃当前待确认请求：停掉确认计时器并放开下一次发送。
--- 计时器在发布 session.pending 之前登记，这里必定存在；已发出的 RPC 请求不在这里注销，迟到回包由自己的回调按身份忽略。
local function clear_pending(session)
    local request = session.pending
    if not request then return end
    session.pending = nil
    local timer = request.timer
    request.timer = nil
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
end

local function fail(session, response, entry)
    local message = response.error or UNKNOWN
    transcript.retract(session, entry)
    transcript.add_error(session, ("命令 %s 失败：%s"):format(response.command or "?", message))
    vim.notify("pi: " .. message, vim.log.levels.WARN)
end

--- 超时只收尾仍在等待的这一次请求；旧的迟到响应不再影响后一次重试。
local function ack_timed_out(session, request)
    if session.pending ~= request then return end
    rpc.cancel(request.process.rpc, request.id)
    clear_pending(session)
    transcript.add_error(session, ("命令 prompt 未确认（超时 %s 秒）：草稿保留，可重试")
        :format(tostring(timeout_ms() / 1000)))
    vim.notify("pi: 等待 prompt 确认超时", vim.log.levels.WARN)
end

-- 会话事件分发表，未列出的类型直接忽略
local EVENTS = {}

--- 取本轮过程；上一轮已 settled 时另起一轮，同一轮跨多条消息共用。
---@param session table
---@return table turn
local function current_turn(session)
    local turn = session.turn
    if not turn or turn.closed then
        turn = process.new()
        session.turn = turn
        session.process_entry = nil
    end
    return turn
end

-- 一条助手消息一个编号，思考段按到达顺序在各消息内编号：
-- 流式草稿与 message_end 的终态内容按 “消息 + 第几段思考” 对齐，与正文在前的顺序无关。
--- 当前正在流式接收的助手消息；没有就另起一条，思考段计数随之归零。
local function current_message(turn)
    if not turn.streaming_message then
        turn.message_count = (turn.message_count or 0) + 1
        turn.streaming_message = turn.message_count
        turn.thinking_count = 0
        turn.thinking_index = {}
    end
    return turn.streaming_message
end

--- 本条消息里的思考段号：明确给了 contentIndex 时同索引复用同一段，没有时按到达顺序。
---@return integer message, integer ordinal
local function thinking_ordinal(turn, index)
    local message = current_message(turn)
    if index == nil then
        turn.thinking_count = (turn.thinking_count or 0) + 1
        return message, turn.thinking_count
    end
    turn.thinking_index = turn.thinking_index or {}
    local known = turn.thinking_index[index]
    if known then return message, known end
    turn.thinking_count = (turn.thinking_count or 0) + 1
    turn.thinking_index[index] = turn.thinking_count
    return message, turn.thinking_count
end

--- 当前消息收尾：返回编号并清掉流式标记、段号与草稿，下一条消息另起编号。
local function finish_message(turn)
    local message = current_message(turn)
    turn.streaming_message = nil
    turn.thinking_count = nil
    turn.thinking_index = nil
    turn.thinking_draft = nil
    return message
end

EVENTS.message_start = function(session, record)
    local message = record.message
    -- 用户提示在发送时已本地插入，这里只跟踪助手回复
    if type(message) ~= "table" or message.role ~= "assistant" then return end
    -- 增量先于 message_start 时这条记录属于同一条消息，编号不换
    current_message(current_turn(session))
    set_state(session, "running")
end

EVENTS.agent_start = function(session)
    set_state(session, "running")
end

EVENTS.thinking_level_changed = function(session, record)
    local level = record.level
    session.thinking_seq = (session.thinking_seq or 0) + 1
    session.status.thinking = level ~= nil and tostring(level) or nil
    if session.on_status then session.on_status(session) end
end

--- 收下 pi 送来的思考增量；只有 content 非空才记录。
local function thinking_delta(session, update)
    local turn = session.turn
    if not turn then return end
    local index = tonumber(update.contentIndex) or 0
    if update.type == "thinking_start" then
        turn.thinking_draft = turn.thinking_draft or {}
        turn.thinking_draft[index] = ""
        return
    end
    if update.type == "thinking_delta" then
        turn.thinking_draft = turn.thinking_draft or {}
        turn.thinking_draft[index] = (turn.thinking_draft[index] or "") .. (update.delta or "")
        return
    end
    if update.type == "thinking_end" then
        local text = update.content
        if type(text) ~= "string" or text == "" then
            turn.thinking_draft = turn.thinking_draft or {}
            text = turn.thinking_draft[index] or ""
        end
        -- 只清这一段自己的草稿：同一消息里其它块可能还在增量中
        if turn.thinking_draft then turn.thinking_draft[index] = nil end
        if text ~= "" then
            local message, ordinal = thinking_ordinal(turn, tonumber(update.contentIndex))
            process.add_thinking(turn, text, { message = message, index = ordinal })
        end
    end
end

EVENTS.message_update = function(session, record)
    local update = record.assistantMessageEvent
    if type(update) ~= "table" then return end
    local kind = update.type or ""
    if kind:match("^thinking_") then
        thinking_delta(session, update)
        transcript.refresh_process(session)
        return
    end
    if kind:match("^toolcall_") then
        return -- 工具调用以 tool_execution_* 为准，避免重复计数
    end
    transcript.apply_update(session, update)
end

EVENTS.message_end = function(session, record)
    local message = record.message
    if type(message) ~= "table" or message.role ~= "assistant" then return end
    local turn = current_turn(session)
    -- 以最终消息里的思考块为准，流式草稿不再重复记录
    local ordinal, thinking = finish_message(turn), 0
    if type(message.content) == "table" then
        for _, block in ipairs(message.content) do
            if type(block) == "table" and block.type == "thinking" then
                -- 同一条消息的同一段覆盖流式草稿，换消息或换段号就另算一段
                if type(block.thinking) == "string" and block.thinking ~= "" then
                    thinking = thinking + 1
                    process.add_thinking(turn, block.thinking, { message = ordinal, index = thinking })
                end
            elseif type(block) == "table" and block.type == "toolCall" then
                -- 只登记调用，是否执行完毕看 tool_execution_end
                process.start_call(turn, block.id, block.name)
            end
        end
        -- 终态带了思考块时以它为准，重投或多余的流式草稿在这里收掉；
        -- 终态根本不带思考块时保留流式内容，不把已经看到的段删掉
        if thinking > 0 then process.settle_thinking(turn, ordinal, thinking) end
    end
    transcript.finish_assistant(session, message)
    -- 一轮可能还有后续工具与消息，这里不改状态，等 agent_settled
    if message.stopReason == "error" then
        turn.failed = true
        transcript.refresh_process(session)
        if message.errorMessage then transcript.add_error(session, message.errorMessage) end
        return
    end
    transcript.refresh_process(session)
end

EVENTS.tool_execution_start = function(session, record)
    local turn = current_turn(session)
    process.start_call(turn, record.toolCallId, record.toolName, record.args)
    transcript.refresh_process(session)
end

--- 执行中的分片结果：按 toolCallId 归到对应调用，替换上一次分片。
EVENTS.tool_execution_update = function(session, record)
    local turn = current_turn(session)
    process.update_call(turn, record.toolCallId, record.toolName, record.partialResult)
    transcript.refresh_process(session)
end

EVENTS.tool_execution_end = function(session, record)
    local turn = current_turn(session)
    process.end_call(turn, record.toolCallId, record.toolName, record.durationMs, record.isError,
        record.result)
    transcript.refresh_process(session)
end

--- 一轮自动工作到此结束：标记状态并关闭本轮，下一条消息再开新轮。
EVENTS.agent_settled = function(session, record)
    local turn = session.turn
    if turn then
        turn.open = false
        turn.closed = true
        turn.state = record.aborted and "done" or "waiting"
        transcript.refresh_process(session)
    end
    set_state(session, "waiting")
    refresh_status(session)
end

EVENTS.extension_error = function(session, record)
    transcript.add_error(session, ("扩展 %s 出错：%s"):format(
        record.extensionPath or "?", record.error or UNKNOWN))
end

--- 保存 pi 返回的会话标识；缺字段或 null 表示旧值作废，不能残留。
---@param session table
---@param data table|nil
local function sync_identity(session, data)
    data = data or {}
    local function text(value)
        if value == nil or value == vim.NIL then return nil end
        return tostring(value)
    end
    session.session_id = text(data.sessionId)
    session.session_file = text(data.sessionFile)
    local buf = session.prompt
    if buf and api.nvim_buf_is_valid(buf) then
        vim.b[buf].piSessionId = session.session_id
        vim.b[buf].piSessionFile = session.session_file
    end
end

--- 后台与菜单共用同一请求顺序。旧快照可供原菜单继续操作，但不覆盖较新的状态。
function M.request_state(session, callback)
    local process = session.process
    if not process then return end
    local epoch = session.epoch
    local thinkingSeq = session.thinking_seq
    session.state_token = (session.state_token or 0) + 1
    local token = session.state_token
    rpc.command(process.rpc, { type = "get_state" }, function(response)
        if session.process ~= process or session.epoch ~= epoch then return end
        if token == session.state_token and response.success and type(response.data) == "table" then
            status_model.apply_state(session.status, response.data, {
                trust_streaming = not session.run_touched,
                thinking = thinkingSeq == session.thinking_seq,
            })
            sync_identity(session, response.data)
            if session.on_status then session.on_status(session) end
        end
        if callback then callback(response) end
    end)
end

refresh_status = function(session)
    local process = session.process
    if not process then return end
    local epoch = session.epoch or 0
    M.request_state(session)
    session.stats_token = (session.stats_token or 0) + 1
    local stats_token = session.stats_token
    rpc.command(process.rpc, { type = "get_session_stats" }, function(response)
        if session.process ~= process or not response.success then return end
        if (session.epoch or 0) ~= epoch then return end
        if stats_token ~= session.stats_token then return end
        status_model.apply_stats(session.status, response.data)
        if session.on_status then session.on_status(session) end
    end)
end

set_state = function(session, state, code)
    session.state_seq = (session.state_seq or 0) + 1
    session.run_touched = true
    status_model.set_state(session.status, state, code)
    if session.on_status then session.on_status(session) end
end

local function clear_history_timer(session)
    local timer = session.history_timer
    if not timer then return end
    session.history_timer = nil
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
end

--- 停掉历史读取与待确认请求的计时器：收尾、切换与重启都先放开这两个等待。
local function discard_waiting(session)
    clear_history_timer(session)
    clear_pending(session)
end

--- 丢弃历史读取、事件队列与去重状态：迟到的历史回包不再写进当前会话。
local function drop_stream(session)
    session.history_request = nil
    session.loading = nil
    session.queue = nil
    session.seen = nil
    session.skipping = nil
end

--- 会话级界面状态：扩展弹窗、状态与组件、模型菜单、会话菜单都随连接失效。
---@param session table
---@param process table|nil 只撤销这个进程的弹窗；省略时全部撤销
local function reset_surfaces(session, process)
    dialog.reset(session, process)
    ui.reset(session)
    require("neovimPi.picker").reset(session)
    require("neovimPi.sessions").reset(session)
end

--- 消息身份：角色加时间戳，用来识别排队事件与历史里的同一条消息。
local function message_key(message)
    if type(message) ~= "table" or message.role == nil or message.timestamp == nil then return end
    return message.role .. ":" .. tostring(message.timestamp)
end

-- 历史里已有的消息：从它的 message_start 丢弃到 message_end，跨回包也有效
local function skip_record(session, record)
    local key = message_key(record.message)
    if session.skipping then
        local same = key == nil or key == session.skipping
        if record.type == "message_end" then
            session.skipping = nil
            return same
        end
        if record.type == "message_start" and not same then
            session.skipping = nil -- 换到下一条消息，放行
        else
            return true
        end
    end
    if key == nil or not session.seen or session.seen[key] ~= true then return false end
    if record.type == "message_start" then
        session.skipping = key
        return true
    end
    return record.type == "message_update" or record.type == "message_end"
end

-- 历史载入期间先排队，载入后按到达顺序补放；历史已有的消息不再重放
local function flush_queue(session, skip)
    local queue = session.queue or {}
    session.queue = nil
    session.loading = nil
    session.seen = skip
    for _, record in ipairs(queue) do
        if not skip_record(session, record) then
            local handler = EVENTS[record.type]
            if handler then handler(session, record) end
        end
    end
end

local function route_event(session, process, record)
    if session.process ~= process then return end
    -- 扩展弹窗独立于历史队列与历史去重：收到就计时、去重、排队显示
    if record.type == "extension_ui_request" then
        dialog.request(session, process, record)
        return
    end
    if session.loading then
        session.queue[#session.queue + 1] = record
        return
    end
    if skip_record(session, record) then return end
    local handler = EVENTS[record.type]
    if handler then handler(session, record) end
end

--- 历史迟迟不回时也放行实时内容，界面不会一直空着；迟到的响应不再处理。
local function history_timed_out(session, process)
    if session.process ~= process or not session.loading then return end
    clear_history_timer(session)
    rpc.cancel(process.rpc, session.history_request)
    session.history_request = nil
    transcript.add_error(session, "会话历史读取超时，先显示实时内容")
    flush_queue(session)
end

local function history_done(session, process, response)
    if session.process ~= process or session.history_request == nil then return end
    session.history_request = nil
    clear_history_timer(session)
    local data = type(response.data) == "table" and response.data or {}
    if response.success and type(data.entries) == "table" then
        session.history_loaded = true
        local items = history.items(data.entries, data.leafId)
        transcript.set_history(session, items)
        flush_queue(session, history.keys(items))
    else
        transcript.add_error(session, ("会话历史读取失败：%s"):format(response.error or UNKNOWN))
        flush_queue(session)
    end
end

--- 每个会话只读取一次历史；重开面板和重启进程都不会重复请求。
local function load_history(session, process)
    session.loading = true
    session.queue = {}
    session.history_request = rpc.command(process.rpc, { type = "get_entries" }, function(response)
        history_done(session, process, response)
    end)
    session.history_timer = M.defer(function() history_timed_out(session, process) end, timeout_ms())
end

--- 结束当前这一轮：崩溃时可能收不到 agent_settled，旧轮不能带给新进程。
---@param session table
local function close_turn(session)
    local turn = session.turn
    if turn and not turn.closed then
        turn.closed = true
        turn.open = false
        if turn.failed or turn.state == "running" then turn.state = "done" end
        transcript.refresh_process(session)
    end
    session.turn = nil
    session.process_entry = nil
end

local function exited(session, process, code)
    if session.process ~= process then return end
    session.process = nil
    close_turn(session)
    session.streaming = nil
    drop_stream(session)
    sync_identity(session)
    discard_waiting(session)
    reset_surfaces(session, process)
    rpc.close(process.rpc)
    status_model.set_state(session.status, code == 0 and "idle" or "exited", code)
    if session.on_status then session.on_status(session) end
    transcript.add_exit(session, code)
    local level = code == 0 and vim.log.levels.INFO or vim.log.levels.WARN
    vim.notify("pi 已退出，状态码 " .. tostring(code) .. "。使用 :PiChat 重启", level)
end

local function write(process, line)
    local ok, count = pcall(vim.fn.chansend, process.job, line)
    return ok and type(count) == "number" and count > 0
end

--- 新建一个项目的会话状态。
---@param root string
function M.new(root)
    return { root = root, entries = {}, status = status_model.new() }
end

--- 在项目目录启动 pi RPC 进程，并订阅 stdout、stderr 与退出。
function M.start(session)
    -- stderr 的未完成行跟随进程，旧进程收尾时不会写进新会话
    local process = { stderr = "" }
    close_turn(session)
    session.streaming = nil
    session.history_request = nil
    session.seen = nil
    session.skipping = nil
    -- 新进程从未知状态重新取，旧进程的数据与会话标识不能残留
    sync_identity(session)
    session.status = status_model.new()
    -- 命令属于会话：换会话/重启后旧列表不再可信；序号继续递增，旧请求随之失效
    session.commands = nil
    session.state_seq = 0
    session.state_token = 0
    session.stats_token = 0
    session.thinking_seq = 0
    session.run_touched = false
    discard_waiting(session)
    local handlers = {
        send = function(line) return write(process, line) end,
        on_event = function(record) route_event(session, process, record) end,
        on_protocol_error = function(message)
            if session.process ~= process then return end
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
            if session.process ~= process then return end
            process.stderr = rpc.split(process.stderr, table.concat(data, "\n"), function(line)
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
    if session.on_status then session.on_status(session) end
    refresh_status(session)
    commands.load(session, process, rpc)
    if not session.history_loaded then load_history(session, process) end
end

--- 发送一条提示；命令被接受后清空未再编辑的草稿。
function M.send(session, text)
    local process = session.process
    if not process then
        return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试")
    end
    if not text:find("%S") or session.pending then return end
    -- 内置操作需要 RPC 映射；直接发送给 pi 不会执行，也不该当作聊天内容
    local builtin = commands.builtin_of(text)
    if builtin then
        local picker = require("neovimPi.picker")
        if picker.supports(builtin) then
            -- 命令本身不发给模型；草稿原文与光标交给菜单保护
            picker.open(session, builtin, draft.snapshot(session))
            return
        end
        local sessions = require("neovimPi.sessions")
        if sessions.supports(builtin) then
            sessions.open(session, builtin, draft.snapshot(session), text)
            return
        end
        transcript.add_error(session, ("/%s 是内置操作，需要在 pi 界面里执行，未发送"):format(builtin))
        return
    end
    local buf = session.prompt
    local tick = buf and api.nvim_buf_is_valid(buf) and api.nvim_buf_get_changedtick(buf)
    -- 记住提交时的状态序号：期间若有事件（如 agent_start→agent_settled），
    -- 迟到的 prompt 成功响应只处理草稿，不能把状态倒退回生成中。
    local request = {
        process = process, entry = transcript.add_user(session, text),
        state_seq = session.state_seq or 0,
    }
    -- 计时器先登记再发布 pending：chansend 可能同步带回包，收尾时必须已有计时器
    request.timer = M.defer(function() ack_timed_out(session, request) end, timeout_ms())
    session.pending = request
    request.id = rpc.command(process.rpc, { type = "prompt", message = text }, function(response)
        -- 只有仍在等待的这一次请求能清草稿、放开锁；超时后的迟到响应一律忽略
        if session.pending ~= request then return end
        clear_pending(session)
        if not response.success then return fail(session, response, request.entry) end
        -- handled 表示被扩展接管，没有 run，保持原来的状态，不显示生成中；
        -- 期间已有更新事件时说明这一轮已推进，迟到确认不再退回生成中
        local untouched = (session.state_seq or 0) == request.state_seq
        if untouched and status_model.disposition_starts_run(response) then
            set_state(session, "running")
        end
        if buf and api.nvim_buf_is_valid(buf) and api.nvim_buf_get_changedtick(buf) == tick then
            api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
        end
    end)
end

--- 中断当前任务；pi 未确认时只记一行错误。
function M.abort(session)
    local process = session.process
    if not process then
        return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试")
    end
    local epoch = session.epoch or 0
    rpc.command(process.rpc, { type = "abort" }, function(response)
        -- 切会话或重读后旧的 abort 回包不再属于当前会话
        if session.process ~= process or (session.epoch or 0) ~= epoch then return end
        if not response.success then
            return transcript.add_error(session, ("命令 abort 失败：%s"):format(response.error or UNKNOWN))
        end
        transcript.add_notice(session, "已中断当前任务")
    end)
end

--- 新建、切换或压缩之后重读会话：清空可见内容，重新取状态、命令与历史。
---@param session table
function M.reload(session)
    local process = session.process
    if not process then return end
    -- 旧会话在途的请求全部作废，迟到回包不能落到新会话上
    session.epoch = (session.epoch or 0) + 1
    sync_identity(session)
    discard_waiting(session)
    rpc.cancel(process.rpc, session.history_request)
    drop_stream(session)
    -- 只有重读会话会重新请求历史与命令，两者都要重新取
    session.history_loaded = nil
    session.commands = nil
    close_turn(session)
    transcript.clear(session)
    -- 切会话时旧弹窗、扩展状态与文本组件都不属于新会话
    reset_surfaces(session, process)
    session.status = status_model.new()
    session.thinking_seq = 0
    session.run_touched = false
    if session.on_status then session.on_status(session) end
    refresh_status(session)
    commands.load(session, process, rpc)
    load_history(session, process)
end

--- 加载更早的一页历史；返回 ok 与提示。
function M.older(session)
    return transcript.older(session)
end

--- 结束进程并丢弃未完成的请求。
function M.stop(session)
    local process = session.process
    if not process then return end
    session.process = nil
    sync_identity(session)
    discard_waiting(session)
    reset_surfaces(session, process)
    rpc.close(process.rpc)
    -- session.process 只在 process.job 登记之后才设置，这里必定有 job
    pcall(vim.fn.jobstop, process.job)
end

return M
