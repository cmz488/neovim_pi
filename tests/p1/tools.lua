-- 工具调用：参数、执行中更新、最终输出、失败原因、编辑差异与默认折叠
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
local function configure(changes)
    config.setup(changes)
end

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

local function rows_of(pattern)
    local found = {}
    for index, line in ipairs(lines()) do
        if line:find(pattern) then found[#found + 1] = index end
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

-- 面板重排按窗口宽度进行；无 UI 的嵌入式环境不派发 WinResized，切走再切回触发
local function reflow(width)
    local win = view_win()
    api.nvim_win_set_width(win, width)
    local prompt_win
    for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "piprompt" then prompt_win = candidate end
    end
    api.nvim_set_current_win(prompt_win)
    vim.wait(40)
    api.nvim_set_current_win(win)
    vim.wait(60)
end

-- 读文件：折叠摘要不提前泄露内容，进行中的调用露出分片，结束后由组与调用分层展开
local function check_read()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("c1", "read", { path = "lua/neovimPi/process.lua" }))
    stub.stdout(S, job, tool_update("c1", "read", "执行中的分片"))
    vim.wait(60)
    check(output():find("执行中的分片", 1, true) == nil, "摘要折叠时不显示执行中的分片")
    toggle(row_of("过程 ·"))
    local running = output()
    check(running:find("▾ read", 1, true) ~= nil, "进行中的调用直接露出调用行")
    check(running:find("执行中 执行中的分片", 1, true) ~= nil, "进行中的调用显示分片预览")
    check(running:find("参数", 1, true) ~= nil, "进行中的调用带出参数")
    check(running:find("neovimPi/process.lua", 1, true) ~= nil, "参数里带实际路径")

    stub.stdout(S, job, tool_end("c1", "read", "最终输出第一行\n最终输出第二行", { duration = 120 }))
    stub.stdout(S, job, text_delta("读完了"))
    stub.stdout(S, job, finish("读完了"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    check(output():find("最终输出第一行", 1, true) == nil, "普通调用结束后折叠在组里")
    toggle(row_of("读取 × 1"))
    check(output():find("▸ read", 1, true) ~= nil, "打开工具组后出现调用行")
    check(output():find("最终输出第一行", 1, true) == nil, "调用行本身不带输出")
    toggle(row_of("▸ read"))
    local text = output()
    check(text:find("输出 最终输出第一行", 1, true) ~= nil, "展开调用显示最终输出")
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
    toggle(row_of("过程 ·"))
    toggle(row_of("读取 × 1"))
    toggle(row_of("▸ read"))
    check(output():find("过期的分片", 1, true) == nil, "结束无结果时不残留过期分片")
end

-- 结束后到达的迟到分片不得写回终态；编辑差异默认可见，不依赖展开工具组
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
    local folded = output()
    check(folded:find("+1 新行", 1, true) ~= nil, "整轮收起时编辑差异直接可见")
    check(folded:find("最终结果", 1, true) ~= nil, "整轮收起时编辑结果直接可见")
    check(folded:find("迟到分片", 1, true) == nil and folded:find("迟到正文", 1, true) == nil, "结束后不接受迟到分片")
    check(folded:find("迟到差异", 1, true) == nil, "迟到分片不污染终态差异")
    toggle(row_of("过程 ·"))
    local text = output()
    check(row_of("▸ 写入 × 1") ~= nil, "展开后编辑回到自己的工具组")
    check(count_of(text, "+1 新行") == 1, "展开后差异不重复")
    check(count_of(text, "最终结果") == 1, "展开后结果不重复")
end

-- 长输出：预览按行数截断并提示省略，再展开看全部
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
    check(output():find("输出行 1", 1, true) == nil, "整轮收起时普通工具输出不可见")
    toggle(row_of("过程 ·"))
    check(output():find("输出行 1", 1, true) == nil, "展开后普通调用仍在组内折叠")
    toggle(row_of("命令 × 1"))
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

-- 失败：失败调用默认露出失败原因，可以手动折叠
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
    local folded = output()
    check(folded:find("失败", 1, true) ~= nil, "摘要标记失败")
    check(folded:find("No such file or directory", 1, true) ~= nil, "整轮收起时失败原因直接可见")
    check(count_of(folded, "No such file or directory") == 1, "收起时失败原因只出现一次")
    check(row_of("命令 × 1") == nil, "收起时不画工具组头")
    check(folded:find("失败后继续", 1, true) ~= nil, "失败不影响正文")

    toggle(row_of("过程 ·"))
    local text = output()
    check(row_of("▸ 命令 × 1") ~= nil, "展开后出现工具组头")
    check(count_of(text, "No such file or directory") == 1, "展开后失败原因不重复")

    -- 手动折叠：预览 → 全部 → 收起
    toggle(row_of("▾ bash"))
    toggle(row_of("▾ bash"))
    check(output():find("No such file or directory", 1, true) == nil, "失败调用可以手动折叠")
    toggle(row_of("▸ bash"))
    check(output():find("No such file or directory", 1, true) ~= nil, "再展开后失败原因继续可见")
end

-- 并行乱序：连续调用同一组，结果归到各自调用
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
    check(row_of("读取 × 1") == nil, "收起时不画工具组头")
    toggle(row_of("过程 ·"))
    check(row_of("▸ 读取 × 1") ~= nil and row_of("▸ 命令 × 1") ~= nil, "不同工具各成一组")
    check(row_of("读取 × 1 命令 × 1") == nil, "不同工具不合并成一组")
    toggle(row_of("▸ 读取 × 1"))
    toggle(row_of("▸ read"))
    check(row_of("输出 甲的结果") ~= nil, "读文件调用显示自己的结果")
    check(row_of("乙的结果") == nil, "乱序结束的另一条结果不混入本调用")
    toggle(row_of("▸ 命令 × 1"))
    check(row_of("▸ bash") ~= nil, "另一个组的调用行独立出现")
end

-- 编辑：差异与实际结果默认可见，普通调用仍折叠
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
    local folded = output()
    check(row_of("写入 × 2") == nil, "收起时不画工具组头")
    check(folded:find("+12 新增一行", 1, true) ~= nil, "整轮收起时差异显示新增行")
    check(folded:find("-11 删除一行", 1, true) ~= nil, "整轮收起时差异显示删除行")
    check(folded:find(" 10 上下文", 1, true) ~= nil, "整轮收起时差异显示上下文行")
    check(folded:find("已替换 1 块", 1, true) ~= nil, "整轮收起时编辑结果可见")
    check(folded:find("已替换 2 块", 1, true) ~= nil, "无差异的编辑展示实际结果")
    check(count_of(folded, "+12 新增一行") == 1, "无差异的编辑不显示增删行")

    toggle(row_of("过程 ·"))
    local text = output()
    check(row_of("▸ 写入 × 2") ~= nil, "两个连续同名编辑合成一组")
    check(row_of("写入 × 1") == nil, "同名连续调用不拆组")
    check(count_of(text, "+12 新增一行") == 1, "展开后差异不重复")

    -- 手动折叠第二个编辑：预览 → 全部 → 收起
    local edits = rows_of("▾ edit · ")
    check(#edits == 2, "两个编辑各占一行")
    toggle(edits[2])
    toggle(rows_of("▾ edit · ")[2])
    check(output():find("已替换 2 块", 1, true) == nil, "编辑结果可以手动折叠")
    check(output():find("+12 新增一行", 1, true) ~= nil, "折叠另一个编辑不影响本编辑差异")
end

-- 整轮收起：失败原因与写入差异直接可见，普通工具与思考保持收起，展开后不重复
local function check_folded_visibility()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "thinking_end", contentIndex = 0, content = "内部推理" },
    }))
    stub.stdout(S, job, tool_start("v1", "read", { path = "a.lua" }))
    stub.stdout(S, job, tool_end("v1", "read", "读到的正文", { duration = 60 }))
    stub.stdout(S, job, tool_start("v2", "edit", { path = "a.lua" }))
    stub.stdout(S, job, tool_end("v2", "edit", "已替换 1 块", { duration = 40, diff = "+12 新增一行\n-11 删除一行" }))
    stub.stdout(S, job, tool_start("v3", "bash", { command = "cat 缺失.txt" }))
    stub.stdout(S, job, tool_end("v3", "bash", "No such file or directory", { duration = 30, is_error = true }))
    stub.stdout(S, job, text_delta("收起可见性"))
    stub.stdout(S, job, finish("收起可见性"))
    stub.stdout(S, job, settled())
    vim.wait(80)

    local text = output()
    check(row_of("过程 ·") ~= nil, "收起时摘要可见")
    check(text:find("1 次失败", 1, true) ~= nil, "摘要统计失败次数")
    check(text:find("No such file or directory", 1, true) ~= nil, "收起时失败原因直接可见")
    check(text:find("+12 新增一行", 1, true) ~= nil, "收起时编辑差异直接可见")
    check(text:find("已替换 1 块", 1, true) ~= nil, "收起时编辑结果直接可见")
    check(text:find("内部推理", 1, true) == nil, "收起时思考内容不可见")
    check(text:find("读到的正文", 1, true) == nil, "收起时普通工具输出不可见")
    check(row_of("读取 × 1") == nil and row_of("写入 × 1") == nil, "收起时不画工具组头")

    -- 窄窗下收起的关键调用仍按宽度截断
    reflow(30)
    local wide
    for _, line in ipairs(lines()) do
        local detail
        if line:match("^%s") then
            detail = line:find("参数", 1, true) or line:find("输出", 1, true)
                or line:find("失败", 1, true) or line:match("^%s+[%+%-]")
        end
        if detail and vim.fn.strdisplaywidth(line) > 30 then wide = line end
    end
    check(wide == nil, "收起状态的关键调用按窄窗截断 " .. tostring(wide))
    reflow(90)

    -- 单次调用仍可手动折叠：预览 → 全部 → 收起 → 预览
    toggle(row_of("▾ edit · "))
    toggle(row_of("▾ edit · "))
    check(output():find("+12 新增一行", 1, true) == nil, "收起状态下编辑可单次折叠")
    check(output():find("No such file or directory", 1, true) ~= nil, "折叠编辑不影响失败调用")
    toggle(row_of("▸ edit · "))
    check(output():find("+12 新增一行", 1, true) ~= nil, "再展开恢复差异")

    -- 展开整轮：关键调用归入各自的组，不重复
    toggle(row_of("过程 ·"))
    local expanded = output()
    check(row_of("▸ 读取 × 1") ~= nil and row_of("▸ 写入 × 1") ~= nil and row_of("▸ 命令 × 1") ~= nil,
        "展开后三类工具各自成组")
    check(row_of("▸ read") == nil, "展开后普通调用仍折叠在组里")
    check(count_of(expanded, "+12 新增一行") == 1, "展开后差异不重复")
    check(count_of(expanded, "No such file or directory") == 1, "展开后失败原因不重复")

    -- 写入组即使折叠，差异仍随调用露出
    toggle(row_of("▸ 写入 × 1"))
    check(output():find("+12 新增一行", 1, true) ~= nil, "写入组折叠后差异仍露出")
end

-- 窄窗：边线与细节行按宽度截断，正文位置不变
local function check_narrow()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("n1", "read", { path = "一个非常非常长的路径/用来验证窄窗截断/a.lua" }))
    stub.stdout(S, job, tool_end("n1", "read", "内容", { duration = 30 }))
    stub.stdout(S, job, text_delta("窄窗正文"))
    stub.stdout(S, job, finish("窄窗正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    toggle(row_of("过程 ·"))
    toggle(row_of("读取 × 1"))
    toggle(row_of("▸ read"))
    reflow(30)
    local too_wide
    for _, line in ipairs(lines()) do
        if (line:find("参数", 1, true) or line:find("输出", 1, true))
            and vim.fn.strdisplaywidth(line) > 30 then too_wide = line end
    end
    check(too_wide == nil, "窄窗下调用细节行不超宽 " .. tostring(too_wide))
    check(output():find("…", 1, true) ~= nil, "窄窗下过长的细节被截断")
    local rule_line = false
    for _, line in ipairs(lines()) do
        if line == string.rep("─", 30) then rule_line = true end
    end
    check(rule_line, "窄窗下横线刚好铺满可用宽度")

    -- 展开到全部：不再截断，靠窗口的 wrap 折行显示长行末尾
    toggle(row_of("▾ read"))
    local win = view_win()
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
    toggle(row_of("过程 ·"))
    toggle(row_of("读取 × 1"))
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

-- 思考：默认折叠，单独一层，可以手动展开与收起
local function check_thinking()
    configure({ style = "rails", icons = "unicode" })
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    stub.stdout(S, job, start())
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "thinking_end", contentIndex = 0, content = "先要读配置" },
    }))
    stub.stdout(S, job, text_delta("思考后的正文"))
    stub.stdout(S, job, finish("思考后的正文"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    check(output():find("思考 1 段", 1, true) ~= nil, "摘要标出思考段数")
    check(output():find("先要读配置", 1, true) == nil, "思考默认折叠")
    toggle(row_of("过程 ·"))
    local row = row_of("▸ " .. config.icon("thinking") .. " 思考 1 · ")
    check(row ~= nil, "展开过程后出现思考层")
    check(output():find("先要读配置", 1, true) == nil, "思考层默认不展开正文")
    toggle(row)
    check(output():find("先要读配置", 1, true) ~= nil, "思考内容可以单独展开")
    check(count_of(output(), "先要读配置") == 1, "思考内容只出现一次")
    toggle(row_of("▾ " .. config.icon("thinking") .. " 思考 1 · "))
    check(output():find("先要读配置", 1, true) == nil, "思考内容可以再收起")
end

-- 图标：config.get/icon 提供取值与字形，Nerd 模式的类别图标来自过程模块；同一轮改配置后重绘即生效
local function check_icons()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    configure({ style = "rails", renderLatex = true, icons = "unicode" })
    local unicode_thinking = config.icon("thinking")
    stub.stdout(S, job, start())
    stub.stdout(S, job, record({
        type = "message_update",
        assistantMessageEvent = { type = "thinking_end", contentIndex = 0, content = "想一想" },
    }))
    stub.stdout(S, job, tool_start("i1", "subagent", { prompt = "x" }))
    stub.stdout(S, job, tool_end("i1", "subagent", "完成", { duration = 20 }))
    stub.stdout(S, job, text_delta("图标"))
    stub.stdout(S, job, finish("图标"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    toggle(row_of("过程 ·"))
    local plain = output()
    check(plain:find("▸ subagent × 1", 1, true) ~= nil, "Unicode 模式组头不带类别图标")
    check(plain:find(unicode_thinking .. " 思考 1", 1, true) ~= nil, "思考行使用 config.icon(\"thinking\")")

    -- 不重建、不新增内容，只切图标集：同一轮重绘后字形与类别图标跟着换
    configure({ icons = "nerd" })
    toggle(row_of("过程 ·"))
    toggle(row_of("过程 ·"))
    local nerd = output()
    check(nerd:find(config.icon("tool") .. " subagent × 1", 1, true) ~= nil, "未知类别回退到 config.icon(\"tool\")")
    check(nerd:find(config.icon("thinking") .. " 思考 1", 1, true) ~= nil, "同一轮重绘后思考行换成 Nerd 字形")
    check(nerd ~= plain, "Nerd 模式改变过程排版")

    configure({ icons = "unicode" })
    toggle(row_of("过程 ·"))
    toggle(row_of("过程 ·"))
    local restored = output()
    check(restored:find(unicode_thinking .. " 思考 1", 1, true) ~= nil, "切回 Unicode 后思考行恢复原字形")
    check(restored:find(config.icon("tool") .. " subagent × 1", 1, true) == nil, "切回 Unicode 后组头不留类别图标")
    configure({ style = "rails", icons = "unicode" })
end

-- 异常配置：写入时归一化，过程摘要仍按默认 rails + Unicode 渲染，reset 回到零配置
local function check_config_absent()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    configure({ style = "斜线", renderLatex = "也许", icons = "emoji" })
    local sanitized = config.get()
    check(sanitized.style == "rails" and sanitized.icons == "unicode" and sanitized.renderLatex == false,
        "非法取值在 setup 写入时归一化")
    stub.stdout(S, job, start())
    stub.stdout(S, job, tool_start("a1", "read", { path = "a.lua" }))
    stub.stdout(S, job, tool_end("a1", "read", "内容", { duration = 20 }))
    stub.stdout(S, job, text_delta("没有配置"))
    stub.stdout(S, job, finish("没有配置"))
    stub.stdout(S, job, settled())
    vim.wait(80)
    toggle(row_of("过程 ·"))
    check(output():find("读取 × 1", 1, true) ~= nil, "异常配置下仍渲染工具组")
    check(output():find("─ ▾ 过程 ·", 1, true) ~= nil, "异常配置时使用 rails")
    config.reset()
    local defaults = config.get()
    check(defaults.style == "rails" and defaults.icons == "unicode" and defaults.renderLatex == true,
        "reset 回到零配置默认值")
    configure({ style = "rails", icons = "unicode" })
end

-- 大参数：写入调用带完整文件内容，参数只编码一次，后续刷新不随体积退化
local function check_large_args()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    local body = {}
    for index = 1, 8000 do body[#body + 1] = ("第 %d 行 写入内容 a/b/c.lua"):format(index) end
    local content = table.concat(body, "\n")
    check(#content > 200000, "样本参数超过 200KB：" .. #content)
    stub.stdout(S, job, start())
    -- 首帧要编码参数，允许一次性的编解码成本
    local started = vim.uv.hrtime()
    stub.stdout(S, job, tool_start("big1", "write", { path = "big.lua", content = content }))
    local first = (vim.uv.hrtime() - started) / 1e6
    check(first < 50, ("大参数首帧刷新 %.1f ms < 50 ms"):format(first))
    -- 之后同一份参数不再重复编码，刷新回到普通量级
    started = vim.uv.hrtime()
    stub.stdout(S, job, tool_update("big1", "write", "写入中"))
    stub.stdout(S, job, tool_end("big1", "write", "已写入 8000 行", { duration = 120 }))
    local rest = (vim.uv.hrtime() - started) / 1e6
    check(rest < 10, ("大参数后续两帧 %.2f ms < 10 ms"):format(rest))
    local arg_line
    local wide
    for _, line in ipairs(lines()) do
        if line:find("参数 ", 1, true) then
            arg_line = line
            -- 与 markdown.width 一致地按单元格数衡量
            if vim.api.nvim_strwidth(line) > 90 then wide = line end
        end
    end
    check(wide == nil, "大参数行按宽度截断 " .. tostring(wide))
    -- JSON 键序不固定，只断言参数行给出了内容且被截断
    check(arg_line ~= nil and arg_line:find("content", 1, true) ~= nil, "参数行带出写入内容")
    check(arg_line ~= nil and arg_line:find("…", 1, true) ~= nil, "大参数行按宽度截断并带省略号")
    check(arg_line ~= nil and arg_line:find("big.lua", 1, true) ~= nil, "参数行带出目标路径")
    check(output():find("已写入 8000 行", 1, true) ~= nil, "大参数不影响结果可见性")
    check(output():find("写入 × 1", 1, true) == nil, "收起时不画工具组头")
    -- 展开后参数仍只截一份预览，文本不重复
    toggle(row_of("过程 ·"))
    check(count_of(output(), "参数 ") == 1, "展开后参数行只出现一次")

    -- 键序不稳定：直接给协议记录，把 JSON 键序固定在用例这边
    local content_json = vim.json.encode(content)
    local function preview_of(id, args_json)
        local other = reset()
        api.nvim_win_set_width(view_win(), 90)
        vim.wait(40)
        stub.stdout(S, other, start())
        stub.stdout(S, other, ('{"type":"tool_execution_start","toolCallId":"%s","toolName":"write","args":%s}')
            :format(id, args_json) .. "\n")
        vim.wait(40)
        local found
        for _, line in ipairs(lines()) do
            if line:find("参数 ", 1, true) then found = line end
        end
        return found, other
    end

    local path_first = preview_of("ord1", '{"path":"big.lua","content":' .. content_json .. '}')
    local content_first, content_job = preview_of("ord2", '{"content":' .. content_json .. ',"path":"big.lua"}')
    check(path_first ~= nil and path_first:find("big.lua", 1, true) ~= nil, "path 在前时预览带出路径")
    check(content_first ~= nil and content_first:find("big.lua", 1, true) ~= nil, "content 在前时预览仍带出路径")
    check(content_first ~= nil and content_first:find("content", 1, true) ~= nil, "content 在前的预览仍写出字段名")
    check(content_first ~= nil and content_first:find("…", 1, true) ~= nil, "content 在前的预览仍按宽度截断")
    check(path_first == content_first, "两种键序给出同一份预览")

    -- 缓存不退化：大参数只编码一次，同一调用后续帧不动内容
    local started_again = vim.uv.hrtime()
    stub.stdout(S, content_job, tool_update("ord2", "write", "写入中"))
    local repeat_ms = (vim.uv.hrtime() - started_again) / 1e6
    check(repeat_ms < 10, ("content 在前的大参数后续帧 %.2f ms < 10 ms"):format(repeat_ms))

    -- 短参数：空格、引号、中文与反斜杠的路径完整可见，预览仍是合法 JSON
    local tricky = '目录/带 空格 与"引号" 和\\反斜杠.lua'
    local short = preview_of("ord3", '{"content":"短值","path":' .. vim.json.encode(tricky) .. '}')
    check(short ~= nil and short:find("目录/带 空格", 1, true) ~= nil, "短参数带出含空格与中文的路径")
    check(short ~= nil and short:find("…", 1, true) == nil, "短参数不截断")
    local short_decoded = short and vim.json.decode(short:match("(%{.*%})") or "") or nil
    check(short_decoded ~= nil and short_decoded.path == tricky, "预览是合法 JSON 且转义可解回原路径")
    check(short_decoded ~= nil and short_decoded.content == "短值", "预览保留同一份参数值")

    -- 全览：预览展开到全部时不再截断，整份参数仍可解回
    local medium = {}
    for index = 1, 40 do medium[#medium + 1] = ("第 %d 行 内容"):format(index) end
    local medium_text = table.concat(medium, "\n")
    local clipped = preview_of("ord4", '{"path":"big.lua","content":' .. vim.json.encode(medium_text) .. '}')
    check(clipped ~= nil and clipped:find("…", 1, true) ~= nil, "中长参数先给截断预览")
    toggle(row_of("▾ write"))
    local full
    for _, line in ipairs(lines()) do
        if line:find("参数 ", 1, true) then full = line end
    end
    check(full ~= nil and full:find("…", 1, true) == nil, "全览不再截断")
    local full_decoded = full and vim.json.decode(full:match("(%{.*%})") or "") or nil
    check(full_decoded ~= nil and full_decoded.content == medium_text, "全览保留完整内容")
    check(full_decoded ~= nil and full_decoded.path == "big.lua", "全览保留同一份路径")
end

-- 字符串参数被整体替换：缓存按原文失效，新路径可见、旧路径消失
local function check_string_args_cache()
    local job = reset()
    api.nvim_win_set_width(view_win(), 90)
    vim.wait(40)
    -- 参数以 JSON 文本给出，同一 toolCallId 连续两次换成不同路径
    local function start_with(args_text)
        stub.stdout(S, job, ('{"type":"tool_execution_start","toolCallId":"s1","toolName":"write","args":%s}')
            :format(vim.json.encode(args_text)) .. "\n")
        vim.wait(40)
        local found
        for _, line in ipairs(lines()) do
            if line:find("参数 ", 1, true) then found = line end
        end
        return found
    end
    stub.stdout(S, job, start())
    local first = start_with('{"path":"old.lua"}')
    check(first ~= nil and first:find("old.lua", 1, true) ~= nil, "字符串参数首次显示旧路径")
    local second = start_with('{"path":"new.lua"}')
    check(second ~= nil and second:find("new.lua", 1, true) ~= nil, "同一调用换参数后显示新路径")
    check(second ~= nil and second:find("old.lua", 1, true) == nil, "旧路径不再出现")
    check(count_of(output(), "参数 ") == 1, "参数行只出现一次")
end

local function run()
    check_read()
    check_stale_partial()
    check_late_update()
    check_long_output()
    check_failure()
    check_parallel()
    check_edit_diff()
    check_folded_visibility()
    check_narrow()
    check_collapse()
    check_thinking()
    check_icons()
    check_config_absent()
    check_large_args()
    check_string_args_cache()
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
