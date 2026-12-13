-- 执行过程折叠：摘要、计数去重、层级展开、失败与阅读位置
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

local function view_buf()
    local found
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "pioutput" and api.nvim_buf_is_loaded(buf) then found = buf end
    end
    return found
end

local function view_win()
    local buf = view_buf()
    return buf and vim.fn.bufwinid(buf) or 0
end

local function lines()
    local buf = view_buf()
    if not buf then return {} end
    return api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function output() return table.concat(lines(), "\n") end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function count_of(text, needle)
    local found, start = 0, 1
    while true do
        local at = text:find(needle, start, true)
        if not at then return found end
        found = found + 1
        start = at + #needle
    end
end

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    return job
end

local function start() return record({ type = "message_start", message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" } }) end
local function delta(text) return record({ type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = text } }) end
local function finish(text, extra)
    local message = { role = "assistant", timestamp = 1, content = { { type = "text", text = text } }, stopReason = "stop" }
    for key, value in pairs(extra or {}) do message[key] = value end
    return record({ type = "message_end", message = message })
end
local function tool_start(id, name) return record({ type = "tool_execution_start", toolCallId = id, toolName = name }) end
local function tool_end(id, name, duration, is_error)
    return record({ type = "tool_execution_end", toolCallId = id, toolName = name, durationMs = duration, isError = is_error or false })
end
local function settled() return record({ type = "agent_settled", aborted = false }) end

local function row_of(pattern)
    local found
    for index, line in ipairs(lines()) do
        if line:find(pattern) then found = index end
    end
    return found
end

local function toggle(row)
    api.nvim_set_current_win(view_win())
    api.nvim_win_set_cursor(view_win(), { row, 0 })
    api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
    vim.wait(40)
end

-- 无工具：不显示过程摘要，正文照常
local function check_no_tools()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, delta("只有正文的回复"))
    stub.stdout(S, job, finish("只有正文的回复"))
    stub.stdout(S, job, settled())
    vim.wait(60)
    check(not output():find("过程", 1, true), "无过程时不显示摘要")
    check(output():find("只有正文的回复", 1, true) ~= nil, "正文始终可读")
end

-- 多组工具：分类计数、耗时、层展开
local function check_groups()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("c1", "read"))
    stub.stdout(S, job, tool_end("c1", "read", 120, false))
    stub.stdout(S, job, tool_start("c2", "read"))
    stub.stdout(S, job, tool_end("c2", "read", 80, false))
    stub.stdout(S, job, tool_start("c3", "bash"))
    stub.stdout(S, job, tool_end("c3", "bash", 900, false))
    stub.stdout(S, job, delta("多组回复"))
    stub.stdout(S, job, finish("多组回复"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local summary = output()
    check(summary:find("3 次工具", 1, true) ~= nil, "摘要统计工具次数")
    check(summary:find("读取 2", 1, true) ~= nil and summary:find("命令 1", 1, true) ~= nil, "摘要按工具分类计数")
    check(summary:find("1.1s", 1, true) ~= nil, "摘要使用 pi 给出的实际耗时")
    check(summary:find("等待输入", 1, true) ~= nil, "结束后标记等待输入")
    check(row_of("过程") < row_of("多组回复"), "摘要排在正文之前")

    toggle(row_of("过程"))
    check(output():find("思考", 1, true) == nil, "没有思考时不显示思考层")
    toggle(row_of("读取 × 2"))
    check(output():find("read · 0.1s", 1, true) ~= nil, "工具组展开到单次调用")
    toggle(row_of("读取 × 2"))
    check(output():find("read · 0.1s", 1, true) == nil, "工具组可以再收起")
    toggle(row_of("过程"))
    check(output():find("读取 × 2", 1, true) == nil, "整轮过程可以收起")
end

-- 并发与重试：同一 toolCallId 只计一次
local function check_concurrent()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("p1", "read"))
    stub.stdout(S, job, tool_start("p2", "bash"))
    stub.stdout(S, job, tool_end("p1", "read", 60, false))
    stub.stdout(S, job, tool_end("p2", "bash", 40, false))
    -- 重试：同一 id 再次到达
    stub.stdout(S, job, tool_start("p1", "read"))
    stub.stdout(S, job, tool_end("p1", "read", 60, false))
    stub.stdout(S, job, delta("并发回复"))
    stub.stdout(S, job, finish("并发回复"))
    vim.wait(80)
    local summary = output()
    check(summary:find("2 次工具", 1, true) ~= nil and summary:find("3 次工具", 1, true) == nil, "并发与重试不重复计数")
    check(summary:find("读取 1", 1, true) ~= nil and summary:find("读取 2", 1, true) == nil
        and summary:find("命令 1", 1, true) ~= nil, "重试的同一次调用只计一次\n" .. summary)
end

-- 失败：无正文时仍有错误提示，摘要标失败
local function check_failure()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("f1", "bash"))
    stub.stdout(S, job, tool_end("f1", "bash", 200, true))
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 1, content = {}, stopReason = "error",
            errorMessage = "模型调用失败",
        },
    }))
    vim.wait(80)
    local text = output()
    check(text:find("过程", 1, true) ~= nil and text:find("失败", 1, true) ~= nil, "失败时摘要标出失败")
    check(text:find("模型调用失败", 1, true) ~= nil, "无正文失败仍有错误提示")
end

-- 独立思考：只有 pi 给出的思考才显示，可单独展开
local function check_thinking()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "thinking_end", contentIndex = 0, content = "先要读配置" },
    }))
    stub.stdout(S, job, delta("思考后的正文"))
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 1, stopReason = "stop",
            content = {
                { type = "thinking", thinking = "先要读配置" },
                { type = "text", text = "思考后的正文" },
            },
        },
    }))
    vim.wait(80)
    check(output():find("思考 1 段", 1, true) ~= nil, "摘要标出思考段数")
    toggle(row_of("过程"))
    check(output():find("思考 1 · ", 1, true) ~= nil, "展开后出现思考层")
    check(output():find("先要读配置", 1, true) == nil, "思考层默认不展开正文")
    toggle(row_of("▸ 思考 1"))
    check(output():find("先要读配置", 1, true) ~= nil, "思考内容可以单独展开")
    check(count_of(output(), "先要读配置") == 1, "思考内容只出现一次")
end

-- 真实时序：一条提示跨多次工具轮次，只应有一个摘要，中途仍在运行
local function check_single_turn()
    local job = reset()
    local function message_end_tool(id, name, text)
        return record({
            type = "message_end",
            message = {
                role = "assistant", timestamp = 10, stopReason = "toolUse",
                content = {
                    { type = "text", text = text or "" },
                    { type = "toolCall", id = id, name = name, arguments = {} },
                },
            },
        })
    end
    stub.stdout(S, job, start())
    stub.stdout(S, job, message_end_tool("c1", "read", "先读一下"))
    stub.stdout(S, job, tool_start("c1", "read"))
    stub.stdout(S, job, tool_end("c1", "read", 100, false))
    vim.wait(40)
    check(count_of(output(), "过程 ·") == 1, "第一条工具消息后只有一个摘要")
    check(output():find("运行中", 1, true) ~= nil, "工具执行完但未 settled 时仍显示运行中")

    stub.stdout(S, job, start())
    stub.stdout(S, job, message_end_tool("c2", "bash", "再执行一下"))
    stub.stdout(S, job, tool_start("c2", "bash"))
    stub.stdout(S, job, tool_end("c2", "bash", 300, false))
    vim.wait(40)
    check(count_of(output(), "过程 ·") == 1, "跨第二条工具消息仍只有一个摘要")
    check(output():find("运行中", 1, true) ~= nil, "第二条工具执行后仍未结束")

    stub.stdout(S, job, start())
    stub.stdout(S, job, delta("最终正文"))
    stub.stdout(S, job, finish("最终正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local text = output()
    check(count_of(text, "过程 ·") == 1, "整轮结束只有一个摘要")
    check(text:find("2 次工具", 1, true) ~= nil, "同轮两次工具合并计数")
    check(text:find("读取 1", 1, true) ~= nil and text:find("命令 1", 1, true) ~= nil, "分类计数跨消息合并")
    check(text:find("工具累计 0.4s", 1, true) ~= nil, "累计耗时标注为工具累计")
    check(text:find("等待输入", 1, true) ~= nil, "settled 后标记等待输入")
    check(text:find("失败", 1, true) == nil, "成功轮不标失败")

    -- 下一轮隔离
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("d1", "read"))
    stub.stdout(S, job, tool_end("d1", "read", 50, false))
    stub.stdout(S, job, delta("第二轮正文"))
    stub.stdout(S, job, finish("第二轮正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local rounds = output()
    check(count_of(rounds, "过程 ·") == 2, "下一轮出现新的摘要")
    check(count_of(rounds, "1 次工具") == 1, "新一轮工具次数独立计数")
end

-- 重试与续写：同 id 跨消息只计一次，思考按字符计数
local function check_retry_and_counts()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 11, stopReason = "toolUse",
            content = { { type = "toolCall", id = "r1", name = "read", arguments = {} } },
        },
    }))
    stub.stdout(S, job, tool_start("r1", "read"))
    stub.stdout(S, job, tool_end("r1", "read", 100, false))
    -- 续写：同一条消息、同一个 id 再来一次
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 12, stopReason = "toolUse",
            content = { { type = "toolCall", id = "r1", name = "read", arguments = {} } },
        },
    }))
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "thinking_end", contentIndex = 0, content = "中文思考" },
    }))
    stub.stdout(S, job, delta("续写后的正文"))
    stub.stdout(S, job, finish("续写后的正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local text = output()
    check(text:find("1 次工具", 1, true) ~= nil and text:find("2 次工具", 1, true) == nil, "同 id 重试与续写只计一次")
    check(text:find("工具累计 0.1s", 1, true) ~= nil, "重试不重复累加耗时")
    toggle(row_of("过程"))
    check(text:find("思考 1 · 4 字", 1, true) ~= nil or output():find("思考 1 · 4 字", 1, true) ~= nil,
        "思考按字符数而不是字节数计数")
end

-- 缺 durationMs 不写 0s
local function check_no_duration()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("n1", "read"))
    stub.stdout(S, job, tool_end("n1", "read", nil, false))
    stub.stdout(S, job, delta("没有耗时的正文"))
    stub.stdout(S, job, finish("没有耗时的正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local text = output()
    check(text:find("工具累计", 1, true) == nil, "没有耗时数据时不写累计耗时")
    check(text:find("1 次工具", 1, true) ~= nil, "次数照常统计")
    toggle(row_of("过程"))
    toggle(row_of("读取 × 1"))
    local expanded = output()
    check(expanded:find("0s", 1, true) == nil, "缺 durationMs 时不写 0s")
    check(expanded:find("read · 无耗时", 1, true) ~= nil, "缺 durationMs 时标无耗时")
end

-- 无正文失败：仍给错误提示，摘要标失败
local function check_failure_no_body()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("x1", "bash"))
    stub.stdout(S, job, tool_end("x1", "bash", 100, true))
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 20, content = {}, stopReason = "error",
            errorMessage = "模型调用失败",
        },
    }))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local text = output()
    check(text:find("过程 ·", 1, true) ~= nil, "失败轮仍有摘要")
    check(text:find("失败", 1, true) ~= nil, "摘要标记失败")
    check(text:find("模型调用失败", 1, true) ~= nil, "无正文失败仍有错误提示")
    -- 只应有一处失败错误行，不同时重复
    check(count_of(text, "模型调用失败") == 1, "失败提示不重复")
end

-- 连续分组：读取→思考→读取 必须是两组，连续读取才合成一组
local function check_contiguous_groups()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("g1", "read"))
    stub.stdout(S, job, tool_end("g1", "read", 100, false))
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "thinking_end", contentIndex = 0, content = "分析一下" },
    }))
    stub.stdout(S, job, tool_start("g2", "read"))
    stub.stdout(S, job, tool_end("g2", "read", 60, false))
    stub.stdout(S, job, delta("分组回复"))
    stub.stdout(S, job, finish("分组回复"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    toggle(row_of("过程"))
    local expanded = output()
    check(count_of(expanded, "读取 × 1") == 2, "读取→思考→读取 分成两组")
    check(count_of(expanded, "读取 × 2") == 0, "中间夹思考时不合并")
    check(row_of("分析一下") == nil, "思考层默认不展开")
    local first, second, thinking_row
    for index, line in ipairs(lines()) do
        if line:find("思考 1", 1, true) then thinking_row = index end
        if line:find("读取 × 1", 1, true) then
            if not first then first = index else second = index end
        end
    end
    check(first and thinking_row and first < thinking_row, "第一组读取排在思考之前")
    check(second and thinking_row and second > thinking_row, "第二组读取排在思考之后")

    -- 连续读取仍合成一组
    local job2 = reset()
    stub.stdout(S, job2, start())
    stub.stdout(S, job2, tool_start("h1", "read"))
    stub.stdout(S, job2, tool_end("h1", "read", 50, false))
    stub.stdout(S, job2, tool_start("h2", "read"))
    stub.stdout(S, job2, tool_end("h2", "read", 50, false))
    stub.stdout(S, job2, delta("连续回复"))
    stub.stdout(S, job2, finish("连续回复"))
    stub.stdout(S, job2, settled())
    vim.wait(80)
    toggle(row_of("过程"))
    check(output():find("读取 × 2", 1, true) ~= nil, "连续读取合并成一组")
end

-- 崩溃重启：未收到 settled 时旧轮收口，新轮计数独立
local function check_crash_new_turn()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("k1", "read"))
    stub.stdout(S, job, tool_end("k1", "read", 100, false))
    vim.wait(60)
    check(output():find("1 次工具", 1, true) ~= nil, "崩溃前有 1 次工具")
    stub.exit(S, job, 3)
    vim.wait(80)
    check(output():find("[退出] pi 退出，状态码 3", 1, true) ~= nil, "记录崩溃退出")
    local before = count_of(output(), "过程 ·")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(60)
    stub.stdout(S, next_job, start())
    stub.stdout(S, next_job, tool_start("k2", "bash"))
    stub.stdout(S, next_job, tool_end("k2", "bash", 200, false))
    stub.stdout(S, next_job, delta("重启后的正文"))
    stub.stdout(S, next_job, finish("重启后的正文"))
    stub.stdout(S, next_job, settled())
    vim.wait(80)
    local text = output()
    check(count_of(text, "过程 ·") == before + 1, "重启后另起一轮摘要")
    check(text:find("pi 已连接", 1, true) ~= nil, "重启后写新的连接行")
    check(text:find("2 次工具", 1, true) == nil, "新轮不沿用旧轮工具计数")
    check(text:find("命令 1", 1, true) ~= nil, "新轮独立计数")
    check(text:find("读取 1", 1, true) ~= nil, "旧轮摘要内容仍保留")
end

-- 向上阅读：新输出不抢阅读位置
local function check_reading_position()
    local job = reset()
    for index = 1, 30 do
        stub.stdout(S, job, start())
        stub.stdout(S, job, delta(("历史正文 %d"):format(index)))
        stub.stdout(S, job, finish(("历史正文 %d"):format(index)))
        vim.wait(12)
    end
    local win = view_win()
    api.nvim_set_current_win(win)
    vim.fn.winrestview({ topline = 4, lnum = 4 })
    local before = vim.fn.line("w0", win)
    stub.stdout(S, job, start())
    stub.stdout(S, job, delta("新增的一行输出"))
    stub.stdout(S, job, finish("新增的一行输出"))
    vim.wait(80)
    local after = vim.fn.line("w0", win)
    check(before == after, "向上阅读时新输出不改顶部行")
    check(output():find("新增的一行输出", 1, true) ~= nil, "新输出仍然写入")
end

local function run()
    check_no_tools()
    check_groups()
    check_concurrent()
    check_failure()
    check_thinking()
    check_single_turn()
    check_retry_and_counts()
    check_no_duration()
    check_failure_no_body()
    check_contiguous_groups()
    check_crash_new_turn()
    check_reading_position()
end

local ok, err = xpcall(run, debug.traceback)
local messages = vim.fn.execute("messages")
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
