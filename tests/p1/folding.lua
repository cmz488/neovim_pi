-- 执行过程折叠：摘要、连续分组、默认可见性、层级展开、两种风格与阅读位置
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

-- 配置由 config 模块提供：用例按需切换风格与图标集，结束时复位
local config = require("neovimPi.config")
local process = require("neovimPi.process")
local view = require("neovimPi.processView")
local markdown = require("neovimPi.markdown")

local function configure(changes)
    config.setup(changes)
end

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
    assert(row, "找不到可折叠的行")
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
    check(row_of("▸ 读取 × 2") ~= nil and row_of("▸ 命令 × 1") ~= nil, "连续同名合成一组，换工具另起一组")
    toggle(row_of("▸ 读取 × 2"))
    check(output():find("read · 0.1s", 1, true) ~= nil, "工具组展开到单次调用")
    check(output():find("bash · 0.9s", 1, true) == nil, "另一组的调用不会混进来")
    toggle(row_of("▾ 读取 × 2"))
    check(output():find("read · 0.1s", 1, true) == nil, "工具组可以再收起")
    toggle(row_of("▸ 命令 × 1"))
    check(output():find("bash · 0.9s", 1, true) ~= nil, "组内保留每次调用的耗时")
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
    toggle(row_of("过程"))
    check(row_of("▸ 读取 × 1") ~= nil and row_of("▸ 命令 × 1") ~= nil, "不同工具各自成组且不重复")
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
    check(text:find("1 次失败", 1, true) ~= nil, "摘要统计失败次数")
    check(text:find("模型调用失败", 1, true) ~= nil, "无正文失败仍有错误提示")
end

-- 独立思考：只有 pi 给出的思考才显示，默认折叠后可单独展开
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
    check(output():find("先要读配置", 1, true) == nil, "思考默认折叠")
    toggle(row_of("过程"))
    check(output():find("▸ " .. config.icon("thinking") .. " 思考 1 · ", 1, true) ~= nil, "展开后出现思考层")
    check(output():find("先要读配置", 1, true) == nil, "思考层默认不展开正文")
    toggle(row_of("▸ " .. config.icon("thinking") .. " 思考 1"))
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
    check(output():find("思考 1 · 4 字", 1, true) ~= nil, "思考按字符数而不是字节数计数")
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

    -- 换工具再换回来：read→bash→read 是三组
    local job3 = reset()
    stub.stdout(S, job3, start())
    stub.stdout(S, job3, tool_start("m1", "read"))
    stub.stdout(S, job3, tool_end("m1", "read", 40, false))
    stub.stdout(S, job3, tool_start("m2", "bash"))
    stub.stdout(S, job3, tool_end("m2", "bash", 50, false))
    stub.stdout(S, job3, tool_start("m3", "read"))
    stub.stdout(S, job3, tool_end("m3", "read", 60, false))
    stub.stdout(S, job3, delta("交错回复"))
    stub.stdout(S, job3, finish("交错回复"))
    stub.stdout(S, job3, settled())
    vim.wait(80)
    toggle(row_of("过程"))
    local order = {}
    for _, line in ipairs(lines()) do
        for _, category in ipairs({ "读取", "命令", "写入" }) do
            if line:find(category .. " × ", 1, true) then order[#order + 1] = category end
        end
    end
    check(table.concat(order, ",") == "读取,命令,读取", "read→bash→read 是三组：" .. table.concat(order, ","))
    check(count_of(output(), "读取 × 1") == 2, "两段读取各自成组")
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

-- 直接渲染一轮过程：摘要、行映射与默认可见性
local function sample_turn()
    local turn = process.new()
    process.add_thinking(turn, "先看配置")
    process.start_call(turn, "r1", "read", { path = "a.lua" })
    process.end_call(turn, "r1", "read", 120, false, { content = { { type = "text", text = "内容" } } })
    local diff = { "+新增一行非常非常非常非常长的内容用于验证全览", "-旧行" }
    for index = 1, 10 do diff[#diff + 1] = (" 上下文 %d"):format(index) end
    process.start_call(turn, "w1", "write", { path = "b.lua" })
    process.end_call(turn, "w1", "write", 30, false, {
        content = { { type = "text", text = "已写入" } },
        details = { diff = table.concat(diff, "\n") },
    })
    process.start_call(turn, "g1", "bash", { command = "cat 缺失.txt" })
    process.end_call(turn, "g1", "bash", 20, true, { content = { { type = "text", text = "打不开" } } })
    turn.state = "waiting"
    turn.closed = true
    return turn
end

local function header_of(rendered, needle)
    for _, line in ipairs(rendered) do
        if line:find(needle, 1, true) then return line end
    end
end

local function check_render_contract()
    local turn = sample_turn()
    configure({ style = "rails", icons = "unicode" })
    local folded, folded_map = view.render(turn, 100)
    check(folded[1]:sub(1, #"▸ 过程 · ") == "▸ 过程 · ", "折叠时摘要以记号开头")
    check(folded[1]:find("3 次工具", 1, true) ~= nil, "摘要统计工具次数")
    check(folded[1]:find("读取 1 写入 1 命令 1", 1, true) ~= nil, "摘要按类别计数")
    check(folded[1]:find("工具累计 0.2s", 1, true) ~= nil, "摘要累加工具耗时")
    check(folded[1]:find("1 次失败", 1, true) ~= nil, "摘要统计失败次数")
    check(folded[1]:find("思考 1 段", 1, true) ~= nil, "摘要统计思考段数")
    check(count_of(folded[1], "失败") == 2, "摘要写明失败次数与轮次状态")

    -- 整轮收起：摘要下只挂写入差异与失败原因，普通工具与思考收起
    local folded_text = table.concat(folded, "\n")
    check(folded_text:find("+新增一行", 1, true) ~= nil, "收起时写入差异可见")
    check(folded_text:find("打不开", 1, true) ~= nil, "收起时失败原因可见")
    check(folded_text:find("▾ write · ", 1, true) ~= nil, "收起时写入调用行可见")
    check(folded_text:find("▾ bash · ", 1, true) ~= nil, "收起时失败调用行可见")
    check(folded_text:find("read · ", 1, true) == nil, "收起时普通调用不可见")
    check(folded_text:find("先看配置", 1, true) == nil, "收起时思考内容不可见")
    check(folded_text:find("读取 × 1", 1, true) == nil, "收起时不画工具组头")
    local folded_kinds = {}
    for index, item in ipairs(folded_map) do
        folded_kinds[index] = item.kind
        if index > 1 and item.row <= folded_map[index - 1].row then
            check(false, "收起时行映射按行号递增")
        end
    end
    check(table.concat(folded_kinds, ",") == "turn,call,call", "收起时行映射为整轮加两个关键调用")

    turn.expanded = true
    local open, rowmap = view.render(turn, 100)
    check(open[1]:sub(1, #"─ ▾ 过程 · ") == "─ ▾ 过程 · ", "rails 把标题嵌进横线")
    check(open[#open] == string.rep("─", 100), "rails 以横线收尾")
    local joined = table.concat(open, "\n")
    check(joined:find("╭", 1, true) == nil, "rails 不画圆角框")
    check(joined:find("先看配置", 1, true) == nil, "思考内容默认折叠")
    check(joined:find("▸ 读取 × 1", 1, true) ~= nil, "读取单独成组")
    check(joined:find("▸ 写入 × 1", 1, true) ~= nil, "写入单独成组")
    check(joined:find("▸ 命令 × 1", 1, true) ~= nil, "失败的命令单独成组")
    check(joined:find("read · ", 1, true) == nil, "普通调用在组折叠时只计入组头")
    check(joined:find("+新增一行", 1, true) ~= nil, "写入差异在组折叠时可见")
    check(joined:find("打不开", 1, true) ~= nil, "失败原因在组折叠时可见")
    check(count_of(joined, "+新增一行") == 1, "展开后写入差异只出现一次")
    check(count_of(joined, "打不开") == 1, "展开后失败原因只出现一次")
    check(joined:find("… 其余", 1, true) ~= nil, "超长差异按预览截断")

    local kinds, sorted = {}, true
    for index, item in ipairs(rowmap) do
        kinds[index] = item.kind
        if index > 1 and item.row <= rowmap[index - 1].row then sorted = false end
    end
    check(sorted, "行映射按行号递增")
    check(table.concat(kinds, ",") == "turn,thinking,group,group,call,group,call",
        "行映射依次为整轮、思考、三个组与关键调用")
    local calls = {}
    for _, item in ipairs(rowmap) do
        if item.kind == "call" then calls[#calls + 1] = tostring(item.index) .. ":" .. tostring(item.call) end
    end
    check(table.concat(calls, ",") == "2:1,3:1", "行映射指向各自的组与调用")

    -- 打开写入组：差异仍在，位置回到组内
    turn.group_expanded = { [1] = true, [2] = true }
    local opened = table.concat(view.render(turn, 100), "\n")
    check(opened:find("▸ read · 0.1s", 1, true) ~= nil, "打开读取组出现普通调用行")
    check(opened:find("+新增一行", 1, true) ~= nil, "打开工具组不影响写入差异")
    check(count_of(opened, "+新增一行") == 1, "写入差异只出现一次")

    -- 手动折叠写入调用：预览 → 全部 → 收起
    local write = process.tool_groups(turn)[2].calls[1]
    check(process.call_view(write) == 1, "写入调用默认给预览")
    process.cycle_call(write)
    check(process.call_view(write) == 2, "再次切换进入全部")
    process.cycle_call(write)
    local collapsed = table.concat(view.render(turn, 100), "\n")
    check(collapsed:find("+新增一行", 1, true) == nil, "收起写入调用后差异隐藏")
    check(collapsed:find("▸ write · ", 1, true) ~= nil, "收起后写入调用行仍在")
    process.cycle_call(write)
    check(process.call_view(write) == 1, "第三次切换回到预览")
end

-- 两种风格：rails 只有横线，rounded 用圆角框
local function check_styles()
    local turn = sample_turn()
    turn.expanded = true
    configure({ style = "rails" })
    local rails = view.render(turn, 100)
    check(rails[1]:find("─ ▾ 过程 ·", 1, true) == 1, "rails 开头是嵌了标题的横线")
    check(rails[#rails] == string.rep("─", 100), "rails 结尾是横线")
    configure({ style = "rounded" })
    local rounded = view.render(turn, 100)
    check(rounded[1]:find("╭─ ▾ 过程 ·", 1, true) == 1, "rounded 开头是圆角框")
    check(rounded[#rounded] == "╰" .. string.rep("─", 98) .. "╯", "rounded 结尾是圆角框")
    local sided = true
    for index = 2, #rounded - 1 do
        if rounded[index]:sub(1, #"│ ") ~= "│ " then sided = false end
    end
    check(sided, "rounded 的内容行挂在竖线上")
    check(markdown.width(rounded[1]) == 100, "rounded 顶部刚好铺满宽度")
end

-- 窄窗：标题移到单独一行，横线铺满宽度，内容按宽度截断
local function check_narrow_render()
    local turn = sample_turn()
    turn.expanded = true
    configure({ style = "rails" })
    local narrow = view.render(turn, 24)
    check(narrow[1]:find("…", 1, true) ~= nil, "窄窗把标题截断")
    check(narrow[2] == string.rep("─", 24), "标题移出后横线铺满宽度")
    local widest = 0
    for _, line in ipairs(narrow) do
        widest = math.max(widest, vim.fn.strdisplaywidth(line))
    end
    check(widest <= 24, "窄窗下预览行都不超过可用宽度")

    configure({ style = "rounded" })
    local rounded = view.render(turn, 24)
    check(rounded[1]:find("…", 1, true) ~= nil and rounded[2] == "╭" .. string.rep("─", 22) .. "╮", "rounded 窄窗同样把标题移到单独一行")
    check(vim.fn.strdisplaywidth(rounded[2]) == 24, "rounded 窄窗横线刚好铺满宽度")

    -- 全部展开的内容不截断，交给窗口软折行
    local write = process.tool_groups(turn)[2].calls[1]
    write.view = 2
    local full = view.render(turn, 24)
    local wide
    for _, line in ipairs(full) do
        if line:find("+新增一行", 1, true) and vim.fn.strdisplaywidth(line) > 24 then wide = line end
    end
    check(wide ~= nil, "全览内容不按宽度截断")
end

-- 长文本切分：预览只取前几行，但省略行数仍是全文的准确行数
local function check_preview_count()
    configure({ style = "rails", icons = "unicode" })
    local body = {}
    for index = 1, 20 do body[#body + 1] = ("第 %d 行"):format(index) end
    local turn = process.new()
    process.start_call(turn, "c1", "bash", { command = "seq 20" })
    process.end_call(turn, "c1", "bash", 30, false, { content = { { type = "text", text = table.concat(body, "\n") } } })
    turn.state = "waiting"
    turn.expanded = true
    turn.group_expanded = { [1] = true }
    local call = process.tool_groups(turn)[1].calls[1]
    call.view = 1
    local preview = table.concat(view.render(turn, 90), "\n")
    check(count_of(preview, "输出 第") == 8, "预览只切出前 8 行正文")
    check(preview:find("其余 12 行", 1, true) ~= nil, "省略行数按全文行数计算")
    check(preview:find("第 20 行", 1, true) == nil, "预览不含超出行")
    call.view = 2
    local full = table.concat(view.render(turn, 90), "\n")
    check(count_of(full, "输出 第") == 20 and full:find("其余", 1, true) == nil, "全览切出全部 20 行")

    -- 差异按同样规则：8 行预览 + 准确剩余行数
    local diff = {}
    for index = 1, 30 do diff[#diff + 1] = ("+新增 %d"):format(index) end
    local diff_turn = process.new()
    process.start_call(diff_turn, "w1", "write", { path = "a.lua" })
    process.end_call(diff_turn, "w1", "write", 20, false, { content = {}, details = { diff = table.concat(diff, "\n") } })
    diff_turn.state = "waiting"
    local diff_preview = table.concat(view.render(diff_turn, 90), "\n")
    check(count_of(diff_preview, "+新增") == 8, "差异预览只切出前 8 行")
    check(diff_preview:find("其余 22 行差异", 1, true) ~= nil, "差异省略行数按全文行数计算")
end

-- 结尾换行不是额外一行：工具输出常以换行结束，预览与全览都不因此多算一行
local function check_preview_trailing_break()
    configure({ style = "rails", icons = "unicode" })
    local body = {}
    for index = 1, 20 do body[#body + 1] = ("第 %d 行"):format(index) end
    local text = table.concat(body, "\n") .. "\n"

    local turn = process.new()
    process.start_call(turn, "c1", "bash", { command = "seq 20" })
    process.end_call(turn, "c1", "bash", 30, false, { content = { { type = "text", text = text } } })
    turn.state = "waiting"
    turn.expanded = true
    turn.group_expanded = { [1] = true }
    local call = process.tool_groups(turn)[1].calls[1]
    call.view = 1
    local preview = table.concat(view.render(turn, 90), "\n")
    check(preview:find("其余 12 行", 1, true) ~= nil, "结尾换行不多算一行：" .. preview)
    call.view = 2
    local shown, blank = 0, 0
    for _, line in ipairs(view.render(turn, 90)) do
        if line:find("输出 第", 1, true) then shown = shown + 1 end
        if line:match("^ +输出 ?$") then blank = blank + 1 end
    end
    check(shown == 20, "全览给出 20 行正文：got " .. shown)
    check(blank == 0, "全览没有多余的空输出行：got " .. blank)

    -- 短输出同理：一行加结尾换行不该提示还有剩余行
    local short = process.new()
    process.start_call(short, "c2", "bash", { command = "echo hi" })
    process.end_call(short, "c2", "bash", 5, false, { content = { { type = "text", text = "只有一行\n" } } })
    short.state = "waiting"
    short.expanded = true
    short.group_expanded = { [1] = true }
    process.tool_groups(short)[1].calls[1].view = 1
    local short_text = table.concat(view.render(short, 90), "\n")
    check(short_text:find("其余", 1, true) == nil, "短输出以换行结束时没有剩余行提示：" .. short_text)
end

-- 制表符：按所在显示列与缓冲区制表位展开，预览截断不再超出窗口
local function check_tab_preview()
    configure({ style = "rails", icons = "unicode" })
    local win = view_win()
    local saved_width = api.nvim_win_get_width(win)
    local saved_step = vim.o.tabstop

    -- 面板每次重开都会换窗口，宽度按新窗口设
    local function preview_at(width, step)
        vim.o.tabstop = step
        local job = reset()
        api.nvim_win_set_width(view_win(), width)
        vim.wait(60)
        local text = "前\tX\t" .. string.rep("x", 60)
        stub.stdout(S, job, start())
        stub.stdout(S, job, tool_start("c1", "bash", { command = "make" }))
        stub.stdout(S, job, record({
            type = "tool_execution_end", toolCallId = "c1", toolName = "bash", durationMs = 5, isError = false,
            result = { content = { { type = "text", text = text } } },
        }))
        stub.stdout(S, job, delta("正文"))
        stub.stdout(S, job, finish("正文"))
        stub.stdout(S, job, settled())
        vim.wait(80)
        toggle(row_of("过程"))
        toggle(row_of("命令 × 1"))
        toggle(row_of("bash ·"))
        for _, line in ipairs(lines()) do
            if line:find("输出 前", 1, true) then return line, api.nvim_win_get_width(view_win()) end
        end
    end

    local narrow, width8 = preview_at(40, 8)
    assert(narrow, "找不到带制表符的预览行")
    check(vim.fn.strdisplaywidth(narrow) <= width8, "预览按制表位展开后不越宽：" .. narrow)
    check(narrow:find("…$") ~= nil, "超长输出仍带省略号")
    check(vim.fn.strdisplaywidth(narrow:match("^(.-)X")) % 8 == 0, "标签后的 X 对齐制表位")
    check(vim.fn.strdisplaywidth(narrow:match("^(.-)x")) % 8 == 0, "连续制表符按 8 列对齐")

    -- 制表位改成 4：同一行展开后的空格随缓冲区设置变化
    local tight, width4 = preview_at(40, 4)
    assert(tight, "制表位 4 时找不到预览行")
    check(vim.fn.strdisplaywidth(tight:match("^(.-)X")) % 4 == 0, "标签后的 X 对齐制表位")
    check(vim.fn.strdisplaywidth(tight:match("^(.-)x")) % 4 == 0, "连续制表符按 4 列对齐")
    check(vim.fn.strdisplaywidth(tight) <= width4, "制表位 4 时预览也不越宽：" .. tight)

    -- 宽窗恢复：预览仍然完整可读
    local wide, width_wide = preview_at(120, 8)
    assert(wide, "宽窗里找不到预览行")
    check(vim.fn.strdisplaywidth(wide) <= width_wide, "宽窗预览不越宽")
    check(wide:find("xxxx", 1, true) ~= nil, "宽窗里仍能看到正文")

    vim.o.tabstop = saved_step
    api.nvim_win_set_width(view_win(), saved_width)
    vim.wait(60)
end

-- 渲染成本：长参数与长正文只在内容变化时扫描一次，重复重绘不随长度增长
local function average_ms(fn, times)
    collectgarbage()
    local started = vim.uv.hrtime()
    for _ = 1, times do fn() end
    return (vim.uv.hrtime() - started) / 1e6 / times
end

local function check_render_cost()
    configure({ style = "rails", icons = "unicode" })
    local body = {}
    for index = 1, 8000 do body[#body + 1] = ("第 %d 行 a/b/c.lua 内容片段"):format(index) end
    local text = table.concat(body, "\n")
    check(#text > 200000, "样本正文超过 200KB：" .. #text)

    -- 写入调用的大参数与长差异：收起时也要能逐帧重绘
    local turn = process.new()
    process.start_call(turn, "w1", "write", { path = "b.lua", content = text })
    process.end_call(turn, "w1", "write", 50, false, {
        content = { { type = "text", text = text } }, details = { diff = text },
    })
    turn.state = "waiting"
    local folded = average_ms(function() view.render(turn, 90) end, 5)
    check(folded < 4, ("大参数写入单次渲染 %.2f ms < 4 ms"):format(folded))
    local rendered = table.concat(view.render(turn, 90), "\n")
    check(rendered:find("参数 {", 1, true) ~= nil, "收起时仍给出参数")
    check(rendered:find("其余", 1, true) ~= nil, "长参数按预览截断")
    check(rendered:find("其余 7992 行", 1, true) ~= nil, "长参数省略行数准确")

    -- 长输出的预览帧：重复 20 帧的总成本远低于整份切分
    local long = process.new()
    process.start_call(long, "r1", "read", { path = "long.log" })
    process.end_call(long, "r1", "read", 20, false, { content = { { type = "text", text = text } } })
    long.state = "waiting"
    long.expanded = true
    long.group_expanded = { [1] = true }
    process.tool_groups(long)[1].calls[1].view = 1
    local frames = average_ms(function() view.render(long, 90) end, 20)
    check(frames < 0.5, ("长输出预览帧 %.3f ms < 0.5 ms"):format(frames))

    -- 超长单行：裁剪只看够用的前缀
    local one_line = string.rep("中文片段 路径/文件.lua ", 12000)
    local narrow = process.new()
    process.start_call(narrow, "b1", "bash", { command = "cat huge.json" })
    process.end_call(narrow, "b1", "bash", 20, true, { content = { { type = "text", text = one_line } } })
    narrow.state = "waiting"
    local narrow_ms = average_ms(function() view.render(narrow, 90) end, 5)
    check(narrow_ms < 1, ("超长单行失败调用单次渲染 %.3f ms < 1 ms"):format(narrow_ms))
    -- 用与 markdown.width 一致的单元格数衡量：strdisplaywidth 会给奇数起始列的宽字符多算一格
    local rendered_wide = view.render(narrow, 90)
    local too_wide
    for _, line in ipairs(rendered_wide) do
        if vim.api.nvim_strwidth(line) > 90 then too_wide = line end
    end
    check(too_wide == nil, "超长单行仍按宽度截断 " .. tostring(too_wide))
    check(table.concat(rendered_wide, "\n"):find("…", 1, true) ~= nil, "超长单行带省略号")

end

-- 图标：Nerd 模式给类别图标，Unicode 模式只留文字
local function check_icon_modes()
    local turn = sample_turn()
    turn.expanded = true
    configure({ icons = "unicode" })
    local plain = header_of(view.render(turn, 100), "读取 × 1")
    configure({ icons = "nerd" })
    local nerd = header_of(view.render(turn, 100), "读取 × 1")
    check(plain ~= nerd, "两种图标模式的组头不同")
    check(plain:find("读取 × 1", 1, true) ~= nil and nerd:find("读取 × 1", 1, true) ~= nil, "两种模式都保留分类计数")
    check(markdown.width(nerd) > markdown.width(plain), "Nerd 模式组头带类别图标")
end

-- 配置取值非法：写入时归一化，仍按默认 rails + Unicode 渲染
local function check_config_absent()
    config.setup({ style = "斜线", icons = "emoji", renderLatex = "也许" })
    local turn = sample_turn()
    turn.expanded = true
    local rendered = view.render(turn, 100)
    check(rendered[1]:find("─ ▾ 过程 ·", 1, true) == 1, "非法样式归一化后使用 rails")
    check(table.concat(rendered, "\n"):find("写入", 1, true) ~= nil, "非法配置时仍有过程内容")
    configure({ style = "rails", icons = "unicode" })
end

-- 只有思考的一轮：摘要不写 0 次工具，内容仍可展开
local function check_thinking_only()
    local turn = process.new()
    process.add_thinking(turn, "只想不做")
    turn.state = "waiting"
    turn.closed = true
    configure({ style = "rails", icons = "unicode" })
    local rendered = view.render(turn, 100)
    local text = table.concat(rendered, "\n")
    check(#rendered == 1, "只有思考时收起只剩摘要")
    check(text:find("0 次工具", 1, true) == nil, "只有思考时不写 0 次工具")
    check(rendered[1]:find("思考 1 段", 1, true) ~= nil, "只有思考时摘要统计思考段数")
    check(text:find("只想不做", 1, true) == nil, "只有思考时正文仍默认折叠")
    turn.expanded = true
    local opened = table.concat(view.render(turn, 100), "\n")
    check(opened:find("思考 1 · ", 1, true) ~= nil, "展开后出现思考层")
    check(opened:find("只想不做", 1, true) == nil, "思考内容仍默认折叠")
end

-- 依赖方向：状态与视图各自可直接加载，两种顺序都无需中间转发
local function check_load_order()
    local names = { "neovimPi.process", "neovimPi.processView" }
    local saved = {}
    for _, name in ipairs(names) do
        saved[name] = package.loaded[name]
        package.loaded[name] = nil
    end
    local state = require("neovimPi.process")
    check(state.render == nil, "状态模块不再提供渲染入口")
    check(package.loaded["neovimPi.processView"] == nil, "加载状态不会带出过程视图")
    local fresh = require("neovimPi.processView")
    check(#fresh.render(sample_turn(), 100) > 0, "先状态后视图仍渲染整轮")

    package.loaded["neovimPi.process"] = nil
    package.loaded["neovimPi.processView"] = nil
    fresh = require("neovimPi.processView")
    check(#fresh.render(sample_turn(), 100) > 0, "先视图后状态仍渲染整轮")
    state = require("neovimPi.process")
    check(state.render == nil, "视图先加载时状态也不转发渲染")
    check(#state.tool_groups(sample_turn()) == 3, "视图先加载时状态照常分组")

    for _, name in ipairs(names) do package.loaded[name] = saved[name] end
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
    check_render_contract()
    check_preview_count()
    check_preview_trailing_break()
    check_tab_preview()
    check_render_cost()
    check_styles()
    check_narrow_render()
    check_icon_modes()
    check_config_absent()
    check_thinking_only()
    check_load_order()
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
