-- 工具调用：参数、执行中更新、最终输出、失败原因与编辑差异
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

-- 任何 Git 调用都算违规：功能与测试都不应触发版本库操作
local git_calls = {}
local real_system, real_jobstart = vim.fn.system, vim.fn.jobstart
vim.fn.system = function(command, ...)
    local text = type(command) == "table" and table.concat(command, " ") or tostring(command)
    if text:find("git", 1, true) then git_calls[#git_calls + 1] = text end
    return real_system(command, ...)
end
vim.fn.jobstart = function(command, opts)
    local text = type(command) == "table" and table.concat(command, " ") or tostring(command)
    if text:find("git", 1, true) then git_calls[#git_calls + 1] = text end
    return real_jobstart(command, opts)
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
local function settled() return record({ type = "agent_settled", aborted = false }) end
local function text_delta(text) return record({ type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = text } }) end
local function finish(text)
    return record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { { type = "text", text = text } }, stopReason = "stop" },
    })
end
local function tool_start(id, name, args)
    return record({ type = "tool_execution_start", toolCallId = id, toolName = name, args = args })
end
local function tool_update(id, name, text)
    return record({
        type = "tool_execution_update", toolCallId = id, toolName = name,
        partialResult = { content = { { type = "text", text = text } } },
    })
end
local function tool_end(id, name, text, opts)
    local payload = opts or {}
    return record({
        type = "tool_execution_end", toolCallId = id, toolName = name,
        durationMs = payload.duration, isError = payload.is_error or false,
        result = {
            content = text and { { type = "text", text = text } } or {},
            details = payload.diff and { diff = payload.diff } or nil,
        },
    })
end

local function row_of(pattern)
    local found
    for index, line in ipairs(lines()) do
        if line:find(pattern) then found = index end
    end
    return found
end

local function first_row_of(pattern)
    for index, line in ipairs(lines()) do
        if line:find(pattern) then return index end
    end
end

local function toggle(row)
    api.nvim_set_current_win(view_win())
    api.nvim_win_set_cursor(view_win(), { row, 0 })
    api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
    vim.wait(40)
end

-- 逐层展开到过程 → 工具组 → 单次调用
local function expand_all(group_pattern)
    toggle(row_of("过程 ·"))
    if group_pattern then toggle(row_of(group_pattern)) end
end


-- 读文件：参数、执行中更新、最终输出只出现一次
local function check_read()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("c1", "read", { path = "lua/neovimPi/process.lua" }))
    stub.stdout(S, job, tool_update("c1", "read", "执行中的分片"))
    vim.wait(60)
    expand_all("读取 × 1")
    toggle(row_of("▸ read"))
    check(output():find("执行中 执行中的分片", 1, true) ~= nil, "执行中更新可见")
    check(output():find("参数", 1, true) ~= nil, "展开后显示实际参数")
    check(output():find("neovimPi/process.lua", 1, true) ~= nil, "参数里带实际路径")

    stub.stdout(S, job, tool_end("c1", "read", "最终输出第一行\n最终输出第二行", { duration = 120 }))
    stub.stdout(S, job, text_delta("读完了"))
    stub.stdout(S, job, finish("读完了"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    local text = output()
    check(text:find("最终输出第一行", 1, true) ~= nil, "结束后显示最终输出")
    check(text:find("执行中的分片", 1, true) == nil, "结束后不再显示增量分片")
    check(count_of(text, "最终输出第一行") == 1, "最终输出不重复")
end

-- 结束时不带结果：不残留执行中的分片
local function check_stale_partial()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("s1", "read", { path = "x.lua" }))
    stub.stdout(S, job, tool_update("s1", "read", "过期的分片"))
    stub.stdout(S, job, record({
        type = "tool_execution_end", toolCallId = "s1", toolName = "read", durationMs = 10, isError = false,
        result = { content = {} },
    }))
    stub.stdout(S, job, text_delta("结束"))
    stub.stdout(S, job, finish("结束"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("读取 × 1")
    toggle(row_of("▸ read"))
    check(output():find("过期的分片", 1, true) == nil, "结束无结果时不残留过期分片")
end

-- 结束后到达的迟到分片不得写回终态
local function check_late_update()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("l1", "edit", { path = "a.lua" }))
    stub.stdout(S, job, tool_end("l1", "edit", "最终结果", {
        duration = 40, diff = "+1 新行",
    }))
    -- 乱序：结束之后又收到这条调用的分片
    stub.stdout(S, job, tool_update("l1", "edit", "迟到的分片"))
    stub.stdout(S, job, record({
        type = "tool_execution_update", toolCallId = "l1", toolName = "edit",
        partialResult = { content = { { type = "text", text = "迟到正文" } }, details = { diff = "+9 迟到差异" } },
    }))
    stub.stdout(S, job, text_delta("结束"))
    stub.stdout(S, job, finish("结束"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("写入 × 1")
    toggle(row_of("▸ edit · "))
    local text = output()
    check(text:find("迟到分片", 1, true) == nil and text:find("迟到正文", 1, true) == nil, "结束后不接受迟到分片")
    check(text:find("迟到差异", 1, true) == nil, "迟到分片不污染终态差异")
    check(text:find("最终结果", 1, true) ~= nil and text:find("+1 新行", 1, true) ~= nil, "终态结果与差异保留")
end

-- 长输出：截断并提示省略
local function check_long_output()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    local body = {}
    for index = 1, 20 do body[#body + 1] = ("输出行 %d"):format(index) end
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("c2", "bash", { command = "seq 20" }))
    stub.stdout(S, job, tool_end("c2", "bash", table.concat(body, "\n"), { duration = 300 }))
    stub.stdout(S, job, text_delta("长输出"))
    stub.stdout(S, job, finish("长输出"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("命令 × 1")
    toggle(row_of("▸ bash"))
    local text = output()
    check(text:find("输出行 1", 1, true) ~= nil, "长输出显示开头")
    check(text:find("输出行 20", 1, true) == nil, "长输出按上限截断")
    check(text:find("其余", 1, true) ~= nil and text:find("查看全部", 1, true) ~= nil, "截断处给出可展开提示")

    -- 再次展开到全部：第 20 行可见
    toggle(row_of("▾ bash"))
    local full = output()
    check(full:find("输出行 20", 1, true) ~= nil, "展开后能看到第 20 行")
    check(full:find("查看全部", 1, true) == nil, "全部展开后不再提示省略")
    -- 再按一次回到收起
    toggle(row_of("▾ bash"))
    check(output():find("输出行 1", 1, true) == nil, "第三次切换回到收起")
end

-- 失败：显示失败原因
local function check_failure()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("c3", "bash", { command = "cat 缺失.txt" }))
    stub.stdout(S, job, tool_end("c3", "bash", "No such file or directory", { duration = 30, is_error = true }))
    stub.stdout(S, job, text_delta("失败后继续"))
    stub.stdout(S, job, finish("失败后继续"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("命令 × 1")
    toggle(row_of("▸ bash"))
    local text = output()
    check(text:find("失败", 1, true) ~= nil, "调用行标记失败")
    check(text:find("No such file or directory", 1, true) ~= nil, "展开后显示失败原因")
    check(text:find("失败后继续", 1, true) ~= nil, "失败不影响正文")
end

-- 并行乱序：结果归到各自调用
local function check_parallel()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("p1", "read", { path = "甲.lua" }))
    stub.stdout(S, job, tool_start("p2", "bash", { command = "grep 乙" }))
    -- 结束乱序：后开始的先结束
    stub.stdout(S, job, tool_end("p2", "bash", "乙的结果", { duration = 40 }))
    stub.stdout(S, job, tool_end("p1", "read", "甲的结果", { duration = 60 }))
    stub.stdout(S, job, text_delta("并行结束"))
    stub.stdout(S, job, finish("并行结束"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    toggle(row_of("过程 ·"))
    check(row_of("读取 × 1") ~= nil and row_of("命令 × 1") ~= nil, "并行调用归到各自分组")
    toggle(row_of("读取 × 1"))
    toggle(row_of("▸ read"))
    local read_line = row_of("输出 甲的结果")
    check(read_line ~= nil, "读文件调用显示自己的结果")
    local grep_result = row_of("乙的结果")
    check(grep_result == nil, "乱序结束的另一条结果不混入本调用")
end

-- 编辑：只有 pi 给出差异时才展示增删
local function check_edit_diff()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("e1", "edit", { path = "a.lua", oldText = "旧", newText = "新" }))
    stub.stdout(S, job, tool_end("e1", "edit", "已替换 1 块", {
        duration = 70, diff = "+12 新增一行\n-11 删除一行\n 10 上下文",
    }))
    stub.stdout(S, job, tool_start("e2", "edit", { path = "b.lua" }))
    stub.stdout(S, job, tool_end("e2", "edit", "已替换 2 块", { duration = 50 }))
    stub.stdout(S, job, text_delta("编辑完成"))
    stub.stdout(S, job, finish("编辑完成"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("写入 × 2")
    toggle(first_row_of("▸ edit · "))
    local text = output()
    check(text:find("+12 新增一行", 1, true) ~= nil, "差异显示新增行")
    check(text:find("-11 删除一行", 1, true) ~= nil, "差异显示删除行")
    check(text:find(" 10 上下文", 1, true) ~= nil, "差异显示上下文行")

    -- 第二个没有差异的编辑只展示实际结果
    local rows = lines()
    local second
    for index, line in ipairs(rows) do
        if line:find("▸ edit · ", 1, true) then second = index end
    end
    toggle(second)
    local after = output()
    check(after:find("已替换 2 块", 1, true) ~= nil, "无差异时展示实际结果")
    check(count_of(after, "+12 新增一行") == 1, "无差异的编辑不显示增删行")
end

-- 窄窗：层级行按宽度截断，正文位置不变
local function check_narrow()
    local job = reset()
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("n1", "read", { path = "一个非常非常长的路径/用来验证窄窗截断/a.lua" }))
    stub.stdout(S, job, tool_end("n1", "read", "内容", { duration = 30 }))
    stub.stdout(S, job, text_delta("窄窗正文"))
    stub.stdout(S, job, finish("窄窗正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("读取 × 1")
    toggle(row_of("▸ read"))
    local win = view_win()
    api.nvim_win_set_width(win, 30)
    -- 无 UI 的嵌入式环境不派发 WinResized，切走再切回让面板按当前宽度重排
    local prompt_win
    for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "piprompt" then prompt_win = candidate end
    end
    api.nvim_set_current_win(prompt_win)
    vim.wait(40)
    api.nvim_set_current_win(win)
    vim.wait(60)
    -- 摘要行交给 wrap，检查展开后的参数与输出行是否按宽度截断
    local too_wide
    for _, line in ipairs(lines()) do
        if (line:find("参数", 1, true) or line:find("输出", 1, true))
            and vim.fn.strdisplaywidth(line) > 30 then too_wide = line end
    end
    check(too_wide == nil, "窄窗下调用细节行不超宽 " .. tostring(too_wide))
    check(output():find("…", 1, true) ~= nil, "窄窗下过长的细节被截断")

    -- 展开到全部：不再截断，靠 window 的 wrap 折行显示长行末尾
    toggle(row_of("▾ read"))
    check(vim.wo[win].wrap == true, "输出区开启软折行")
    local full = lines()
    local tail
    for index, line in ipairs(full) do
        if line:find("a.lua", 1, true) then tail = index end
    end
    check(tail ~= nil, "全部展开后长行末尾仍可见")
    check(vim.fn.strdisplaywidth(full[tail]) > 30, "长行靠软折行显示而不是被截断")
    check(row_of("过程 ·") < row_of("窄窗正文"), "摘要仍排在正文之前")
end

-- 折叠状态：重新收起后细节隐藏，正文位置不变
local function check_collapse()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("f1", "read", { path = "x.lua" }))
    stub.stdout(S, job, tool_end("f1", "read", "折叠测试输出", { duration = 20 }))
    stub.stdout(S, job, text_delta("折叠正文"))
    stub.stdout(S, job, finish("折叠正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    expand_all("读取 × 1")
    toggle(row_of("▸ read"))
    check(output():find("折叠测试输出", 1, true) ~= nil, "展开后能看到输出")
    local body_row = row_of("折叠正文")
    local win = view_win()
    vim.fn.winrestview({ topline = 1, lnum = body_row })
    local top_before = vim.fn.line("w0", win)
    -- 三层循环：预览 → 全部 → 收起
    toggle(row_of("▾ read"))
    toggle(row_of("▾ read"))
    check(output():find("折叠测试输出", 1, true) == nil, "第三次切换后细节隐藏")
    check(vim.fn.line("w0", win) == top_before, "收起后阅读位置（顶部行）不变")
    check(row_of("折叠正文") >= body_row - 2, "收起后正文仍在摘要下方")
    check(row_of("过程 ·") < row_of("折叠正文"), "正文始终排在摘要之后")
    toggle(row_of("▾ 读取 × 1"))
    check(row_of("▸ read") == nil, "收起工具组后调用行隐藏")
    check(output():find("读取 × 1", 1, true) ~= nil, "工具组摘要仍在")
end

local function run()
    check_read()
    check_stale_partial()
    check_late_update()
    check_long_output()
    check_failure()
    check_parallel()
    check_edit_diff()
    check_narrow()
    check_collapse()
    check(#git_calls == 0, "全程没有触发 Git 操作")
end

local ok, err = xpcall(run, debug.traceback)
local messages = vim.fn.execute("messages")
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    print("=== git calls ===")
    print(vim.inspect(git_calls))
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
