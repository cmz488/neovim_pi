-- 会话历史：类型区分、分页与阅读位置、实时交错、重入与旧会话隔离
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

vim.fn.mkdir(PROJECT .. "/.git", "p")
local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local function record(value) return stub.record(value) end

local function output_buf()
    local found
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "pioutput" and api.nvim_buf_is_loaded(buf) then found = buf end
    end
    return found
end

local function output()
    local buf = output_buf()
    if not buf then return "" end
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function output_win() return vim.fn.bufwinid(output_buf()) end

-- 装饰只存在于 extmark 虚拟行：取出来才能验证标题与边线，正文不含它们
local function decorations()
    local buf = output_buf()
    local ns = api.nvim_get_namespaces()["neovimPiMessageView"]
    if not buf or not ns then return {} end
    local rows = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        for _, line in ipairs((mark[4] or {}).virt_lines or {}) do
            local chunks = {}
            for _, chunk in ipairs(line) do chunks[#chunks + 1] = chunk[1] or "" end
            rows[#rows + 1] = table.concat(chunks)
        end
    end
    return rows
end

--- 边框上的角色标题，按标题名索引。
local function titles()
    local found = {}
    for _, line in ipairs(decorations()) do
        for _, name in ipairs({ "你", "助手" }) do
            if line:find(name, 1, true) then found[name] = line end
        end
    end
    return found
end

local function visible_lines()
    local count = 0
    for _, line in ipairs(api.nvim_buf_get_lines(output_buf(), 0, -1, false)) do
        if line ~= "" then count = count + 1 end
    end
    return count
end

local function count_of(text, needle)
    local found = 0
    local start = 1
    while true do
        local at = text:find(needle, start, true)
        if not at then return found end
        found = found + 1
        start = at + #needle
    end
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function focus_prompt()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then
            api.nvim_set_current_win(win)
            return win
        end
    end
end

local function submit(text)
    local win = focus_prompt()
    assert(win, "没有提示输入框")
    local buf = api.nvim_win_get_buf(win)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    api.nvim_feedkeys(api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)
end

-- 每个用例换一个会话：先 PiQuit 再 PiChat，得到新的进程编号
local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    return #S.jobs
end

local function history_request(job)
    local list = stub.of_type(S, job, "get_entries")
    return list[#list]
end

local function respond(job, entries, success, leaf_id)
    local request = history_request(job)
    assert(request, "没有向 job " .. job .. " 请求历史")
    stub.stdout(S, job, record({
        id = request.id,
        type = "response",
        command = "get_entries",
        success = success ~= false,
        error = success == false and "会话文件损坏" or vim.NIL,
        data = success == false and vim.NIL or { entries = entries, leafId = leaf_id or "leaf" },
    }))
    vim.wait(50)
end

local id = 0
local function user(text)
    id = id + 1
    return { type = "message", id = "u" .. id, message = { role = "user", content = text, timestamp = id } }
end

local function assistant(blocks)
    id = id + 1
    return {
        type = "message",
        id = "a" .. id,
        message = { role = "assistant", content = blocks, stopReason = "stop", timestamp = id },
    }
end

local function text_block(text) return { type = "text", text = text } end
local function thinking_block(text) return { type = "thinking", thinking = text } end
local function tool_block(name) return { type = "toolCall", id = "c" .. name, name = name, arguments = {} } end

local function tool_result(name, text)
    id = id + 1
    return {
        type = "message",
        id = "t" .. id,
        message = {
            role = "toolResult",
            toolCallId = "c" .. name,
            toolName = name,
            content = { text_block(text) },
            isError = false,
            timestamp = id,
        },
    }
end

-- 空历史：只留连接行，不写多余内容
local function check_empty()
    local job = reset()
    respond(job, {})
    check(count_of(output(), "pi 已连接") == 1, "空历史只写一条连接行")
    check(visible_lines() == 1, "空历史不多写空行")
end

-- 类型区分：用户、正文、思考、工具调用与工具结果
local function check_kinds()
    local job = reset()
    respond(job, {
        { type = "message", id = "s1", message = { role = "system", content = "系统提示不出现", timestamp = 0 } },
        user("用户问一句"),
        assistant({ thinking_block("需要先读文件"), text_block("我来看看"), tool_block("read") }),
        tool_result("read", "文件内容"),
    })
    local text = output()
    check(text:find("用户问一句", 1, true) ~= nil, "用户消息正文可见")
    check(titles()["你"] ~= nil, "用户标题带你")
    check(text:find("我来看看", 1, true) ~= nil, "回复正文原样显示")
    check(text:find("思考 1 段", 1, true) ~= nil, "思考由过程摘要承载")
    check(text:find("读取 1", 1, true) ~= nil, "工具调用计入过程摘要")
    check(text:find("需要先读文件", 1, true) == nil, "思考内容默认不展开")
    -- 已按 toolCallId 回填的结果不再单独成行：收起零次、展开一次
    check(text:find("文件内容", 1, true) == nil, "收起时看不到工具结果")
    check(text:find("[结果] read", 1, true) == nil, "关联后的结果不额外插入条目")
    check(text:find("系统提示不出现", 1, true) == nil, "系统消息不写进输出区")
    check(text:find("过程", 1, true) < text:find("我来看看", 1, true), "过程摘要排在正文之前")
    check(titles()["助手"] ~= nil, "助手标题默认写助手")
    check(not text:find("╭", 1, true) and not text:find("─", 1, true), "边线不进入正文")

    local win = output_win()
    api.nvim_set_current_win(win)
    api.nvim_win_set_width(win, 90)
    vim.wait(40)
    local function toggle(row)
        api.nvim_win_set_cursor(win, { row, 0 })
        api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
        vim.wait(40)
    end
    local function row_of(pattern)
        for index, line in ipairs(api.nvim_buf_get_lines(output_buf(), 0, -1, false)) do
            if line:find(pattern) then return index end
        end
    end
    toggle(row_of("过程 ·"))
    toggle(row_of("读取 × 1"))
    toggle(row_of("▸ read"))
    local expanded = output()
    check(count_of(expanded, "文件内容") == 1, "展开后工具结果只出现一次")
    check(expanded:find("参数", 1, true) ~= nil, "历史调用保留参数")
    toggle(row_of("▾ read"))
    toggle(row_of("▾ read"))
    check(output():find("文件内容", 1, true) == nil, "重新收起后不再泄露结果")
end

-- 无过程错误：保留错误提示，不插空摘要、不崩
local function check_error_without_process()
    local job = reset()
    respond(job, {
        { type = "message", id = "u9", parentId = nil, message = { role = "user", content = "问一句", timestamp = 8 } },
        { type = "message", id = "a9", parentId = "u9", message = {
            role = "assistant", timestamp = 9, stopReason = "error", content = {}, errorMessage = "oops",
        } },
    }, true, "a9")
    local text = output()
    check(text:find("oops", 1, true) ~= nil, "错误信息保留")
    check(count_of(text, "oops") == 1, "错误提示只出现一次")
    check(text:find("过程 ·", 1, true) == nil, "无过程时不插空摘要")
    check(text:find("问一句", 1, true) ~= nil, "用户消息仍在")
end

-- 乱序历史：toolResult 先于调用到达时按 toolCallId 回填，未关联时兜底单列
local function check_tool_result_order()
    local job = reset()
    respond(job, {
        { type = "message", id = "u1", parentId = nil, message = { role = "user", content = "读一下", timestamp = 1 } },
        { type = "message", id = "a1", parentId = "u1", message = { role = "assistant", timestamp = 2, stopReason = "toolUse", content = {
            { type = "toolCall", id = "c1", name = "read", arguments = { path = "A  B" } } } } },
        { type = "message", id = "t1", parentId = "a1", message = { role = "toolResult", toolCallId = "c1", toolName = "read",
            isError = false, content = { { type = "text", text = "RESULT_X" } }, timestamp = 3 } },
    }, true, "t1")
    check(output():find("RESULT_X", 1, true) == nil, "关联结果在收起时不显示")

    local win = output_win()
    api.nvim_set_current_win(win)
    api.nvim_win_set_width(win, 100)
    vim.wait(40)
    local function toggle(row)
        api.nvim_win_set_cursor(win, { row, 0 })
        api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
        vim.wait(40)
    end
    local function row_of(pattern)
        for index, line in ipairs(api.nvim_buf_get_lines(output_buf(), 0, -1, false)) do
            if line:find(pattern) then return index end
        end
    end
    toggle(row_of("过程 ·"))
    toggle(row_of("读取 × 1"))
    toggle(row_of("▸ read"))
    toggle(row_of("▾ read"))
    local text = output()
    check(count_of(text, "RESULT_X") == 1, "全览时结果只出现一次")
    check(text:find('"path":"A  B"', 1, true) ~= nil, "历史参数保留原始空白")
    check(text:find("读取 1", 1, true) ~= nil, "摘要计数仍正确")
end

-- 多页历史：默认只放最近一页，翻页保留阅读位置且不重复
local function build_history(pairs)
    local entries = {}
    for index = 1, pairs do
        entries[#entries + 1] = user(("历史问题 %d"):format(index))
        entries[#entries + 1] = assistant({ text_block(("历史回复 %d"):format(index)) })
    end
    return entries
end

local function check_pages()
    local job = reset()
    respond(job, build_history(23)) -- 46 条，一页 20 条
    check(output():find("历史回复 23", 1, true) ~= nil, "第一屏显示最近的历史")
    check(output():find("历史回复 13", 1, true) == nil, "第一屏不显示更早的历史")
    check(count_of(output(), "历史回复 23") == 1, "历史不重复")

    local win = output_win()
    api.nvim_set_current_win(win)
    vim.fn.winrestview({ topline = 6, lnum = 6 })
    local buf = output_buf()
    local before_top = vim.fn.line("w0", win)
    local before_text = api.nvim_buf_get_lines(buf, before_top - 1, before_top, false)[1]

    vim.cmd("PiOlder")
    local after_top = vim.fn.line("w0", win)
    local after_text = api.nvim_buf_get_lines(buf, after_top - 1, after_top, false)[1]
    check(output():find("历史回复 4", 1, true) ~= nil, "翻页后能读到更早的历史")
    check(output():find("历史回复 3", 1, true) == nil, "翻页只多加载一页")
    check(after_text == before_text, "翻页后阅读位置保持")
    check(after_top > before_top, "翻页后顶部行号下移")
    check(count_of(output(), "历史回复 4") == 1, "翻页后历史不重复")

    vim.cmd("PiOlder")
    check(output():find("历史回复 1", 1, true) ~= nil, "再翻一页读到最早的历史")
    local total = output()
    vim.cmd("PiOlder")
    check(vim.fn.execute("messages"):find("已经是最早的历史", 1, true) ~= nil, "到顶后提示没有更早的历史")
    check(output() == total, "到顶后再翻页不改变内容")
end

-- 回包交错：历史载入期间到达的实时记录排在历史之后，且不重复
local function check_interleave()
    local job = reset()
    submit("实时提问")
    check(#stub.of_type(S, job, "prompt") == 1, "历史未到时也能发送提示")
    stub.stdout(S, job, record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    }))
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "实时回复" },
    }))
    stub.stdout(S, job, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { text_block("实时回复") }, stopReason = "stop" },
    }))
    stub.stdout(S, job, record({ id = stub.last_prompt_id(S, job), type = "response", command = "prompt", success = true }))
    check(output():find("实时回复", 1, true) == nil, "历史未到时实时内容先排队")
    respond(job, { user("历史问题"), assistant({ text_block("历史回复") }) })
    local text = output()
    check(text:find("历史回复", 1, true) ~= nil and text:find("实时回复", 1, true) ~= nil, "历史与实时正文都在")
    check(text:find("历史回复", 1, true) < text:find("实时回复", 1, true), "历史排在实时之前")
    check(count_of(text, "实时回复") == 1 and count_of(text, "历史回复") == 1, "交错后不重复")
    check(text:find("实时提问", 1, true) > text:find("历史回复", 1, true), "实时提问排在历史之后")
end

-- 重入：重开面板不重复订阅、不重复插入
local function check_reentry()
    local job = reset()
    respond(job, { user("一次历史"), assistant({ text_block("一次回复") }) })
    local before = output()
    vim.cmd("PiChat")
    vim.cmd("PiChat")
    vim.cmd("PiHide")
    vim.cmd("PiChat")
    check(#stub.of_type(S, job, "get_entries") == 1, "重开面板不重复请求历史")
    check(output() == before, "重开面板不重复插入历史")
    check(count_of(output(), "一次回复") == 1, "重开后历史只有一份")
end

-- 旧会话隔离：重启后不再订阅，旧进程的迟到历史不混入
local function check_stale_session()
    local job = reset()
    respond(job, { user("旧历史问题"), assistant({ text_block("旧历史回复") }) })
    local request = history_request(job)
    stub.exit(S, job, 3)
    vim.wait(50)
    vim.cmd("PiChat")
    local next_job = #S.jobs
    check(#stub.of_type(S, next_job, "get_entries") == 0, "同一会话重启后不再订阅历史")
    stub.stdout(S, job, record({
        id = request.id,
        type = "response",
        command = "get_entries",
        success = true,
        data = { entries = { user("旧会话混入"), assistant({ text_block("旧会话正文") }) }, leafId = request.id },
    }))
    vim.wait(50)
    check(output():find("旧会话混入", 1, true) == nil, "旧进程的历史响应不混入当前会话")
    check(count_of(output(), "旧历史回复") == 1, "旧会话内容保持一份")
end

-- 历史读取失败：记一行错误，排队等待的实时消息照常补放
local function check_history_failure()
    local job = reset()
    stub.stdout(S, job, record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    }))
    stub.stdout(S, job, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { text_block("失败后的实时回复") }, stopReason = "stop" },
    }))
    respond(job, nil, false)
    check(output():find("会话历史读取失败：会话文件损坏", 1, true) ~= nil, "历史读取失败记一行错误")
    check(output():find("失败后的实时回复", 1, true) ~= nil, "失败后排队中的实时消息照常补放")
end

-- 历史超时：把计时器换成手动触发，同步验证错误记录与队列补放
local function check_history_timeout_manual()
    local session = require("neovimPi.session")
    local real_defer = session.defer
    local captured, waited
    session.defer = function(callback, ms)
        captured, waited = callback, ms
        return { stop = function() end, close = function() end }
    end
    vim.g.pi_ack_timeout_ms = 200
    local job = reset()
    check(captured ~= nil, "启动时登记历史超时回调")
    check(waited == 200, "历史超时使用配置的等待时间")
    stub.stdout(S, job, record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    }))
    stub.stdout(S, job, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { text_block("手动触发后的回复") }, stopReason = "stop" },
    }))
    check(output():find("手动触发后的回复", 1, true) == nil, "超时触发前实时内容仍在排队")
    captured()
    session.defer = real_defer
    check(output():find("会话历史读取超时", 1, true) ~= nil, "手动触发超时记录一行错误")
    check(output():find("手动触发后的回复", 1, true) ~= nil, "手动触发后排队消息立即补放")
    local released = output()
    respond(job, { user("迟到历史"), assistant({ text_block("迟到历史回复") }) })
    check(output():find("迟到历史回复", 1, true) == nil, "超时后不再插入迟到的历史")
    check(output() == released, "超时后迟到的响应不改变已放行的输出")
    vim.g.pi_ack_timeout_ms = 60000
end

-- 真实计时器：历史迟迟不回，同样记一行错误并补放排队的实时消息
local function check_history_timeout()
    vim.g.pi_ack_timeout_ms = 200
    local job = reset()
    stub.stdout(S, job, record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    }))
    stub.stdout(S, job, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { text_block("超时后仍显示") }, stopReason = "stop" },
    }))
    vim.wait(5000, function() return output():find("读取超时", 1, true) ~= nil end)
    check(output():find("会话历史读取超时", 1, true) ~= nil, "真实计时器超时后记一行错误")
    check(output():find("超时后仍显示", 1, true) ~= nil, "真实计时器超时后排队消息照常补放")
    vim.g.pi_ack_timeout_ms = 60000
end

-- 分支：按 leafId 回溯当前链，废弃分支不串入，非消息节点不影响回溯
local function check_branch()
    local job = reset()
    respond(job, {
        { type = "message", id = "m0", parentId = nil, message = { role = "system", content = "系统", timestamp = 0 } },
        { type = "model_change", id = "c1", parentId = "m0", model = "某模型" },
        { type = "message", id = "u1", parentId = "c1", message = { role = "user", content = "主线问题", timestamp = 10 } },
        { type = "message", id = "a1", parentId = "u1", message = { role = "assistant", content = { text_block("主线回复") }, stopReason = "stop", timestamp = 20 } },
        { type = "message", id = "u2", parentId = "a1", message = { role = "user", content = "废弃分支问题", timestamp = 30 } },
        { type = "message", id = "a2", parentId = "u2", message = { role = "assistant", content = { text_block("废弃分支回复") }, stopReason = "stop", timestamp = 40 } },
        { type = "message", id = "u3", parentId = "a1", message = { role = "user", content = "当前分支问题", timestamp = 50 } },
        { type = "message", id = "a3", parentId = "u3", message = { role = "assistant", content = { text_block("当前分支回复") }, stopReason = "stop", timestamp = 60 } },
    }, true, "a3")
    local text = output()
    check(text:find("主线回复", 1, true) ~= nil and text:find("当前分支回复", 1, true) ~= nil, "沿 leafId 回溯出完整当前链")
    check(text:find("废弃分支", 1, true) == nil, "废弃分支的消息不串入")
    check(count_of(text, "主线问题") == 1, "回溯经过非消息节点仍连续")
end

local function start_of(timestamp)
    return record({
        type = "message_start",
        message = { role = "assistant", timestamp = timestamp, content = {}, stopReason = "pending" },
    })
end

local function delta_of(text)
    return record({
        type = "message_update",
        assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = text },
    })
end

local function end_of(timestamp, text)
    return record({
        type = "message_end",
        message = { role = "assistant", timestamp = timestamp, content = { text_block(text) }, stopReason = "stop" },
    })
end

-- 重叠（整条在回包前到达）：历史里已有的消息不再从排队事件重放
local function check_overlap()
    local job = reset()
    stub.stdout(S, job, start_of(200))
    stub.stdout(S, job, delta_of("重叠回复"))
    stub.stdout(S, job, end_of(200, "重叠回复"))
    respond(job, {
        { type = "message", id = "d1", parentId = nil, message = { role = "user", content = "重复的话", timestamp = 101 } },
        { type = "message", id = "d2", parentId = "d1", message = { role = "assistant", content = { text_block("第一次回复") }, stopReason = "stop", timestamp = 102 } },
        { type = "message", id = "d3", parentId = "d2", message = { role = "user", content = "重复的话", timestamp = 103 } },
        { type = "message", id = "d4", parentId = "d3", message = { role = "assistant", content = { text_block("重叠回复") }, stopReason = "stop", timestamp = 200 } },
    }, true, "d4")
    local text = output()
    check(count_of(text, "重叠回复") == 1, "历史里已有的消息不再从排队事件重放")
    check(count_of(text, "重复的话") == 2, "同文但不同消息各自保留")
    check(count_of(text, "第一次回复") == 1, "历史其它消息照常显示")
end

-- 重叠（跨回包）：start 在回包前、update/end 在回包后，同一条消息不能再渲染一次
local function check_overlap_across_ack()
    local job = reset()
    stub.stdout(S, job, start_of(300))
    respond(job, {
        { type = "message", id = "e1", parentId = nil, message = { role = "user", content = "跨回包问题", timestamp = 299 } },
        { type = "message", id = "e2", parentId = "e1", message = { role = "assistant", content = { text_block("跨回包回复") }, stopReason = "stop", timestamp = 300 } },
    }, true, "e2")
    stub.stdout(S, job, delta_of("跨回包回复"))
    stub.stdout(S, job, end_of(300, "跨回包回复"))
    check(count_of(output(), "跨回包回复") == 1, "跨回包的重复消息不再渲染第二次")

    stub.stdout(S, job, start_of(400))
    stub.stdout(S, job, delta_of("下一条正常"))
    stub.stdout(S, job, end_of(400, "下一条正常"))
    check(count_of(output(), "下一条正常") == 1, "丢弃重复消息后下一条正常消息不被吞")
    check(count_of(output(), "跨回包回复") == 1, "下一条消息不影响已渲染的回复")
end

local function run()
    check_empty()
    check_kinds()
    check_error_without_process()
    check_tool_result_order()
    check_branch()
    check_pages()
    check_interleave()
    check_overlap()
    check_overlap_across_ack()
    check_reentry()
    check_stale_session()
    check_history_failure()
    check_history_timeout_manual()
    check_history_timeout()
end

local ok, err = xpcall(run, debug.traceback)
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== 输出区 ===")
    print(output())
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
