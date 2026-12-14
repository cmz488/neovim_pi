-- Markdown 渲染：块级样式、流式围栏收尾、宽窄重排、原文复制与降级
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

local config = require("neovimPi.config")

--- 用真实配置模块；用例只改内存里的取值，不写用户配置。
local function use_config(opts)
    if opts then config.setup(opts) else config.reset() end
end

--- 把焦点还给输入框，后续用例按“输入区取最近回复”的路径继续。
local function back_to_prompt()
    for _, buf in ipairs(api.nvim_list_bufs()) do
        local win = vim.bo[buf].filetype == "piprompt" and vim.fn.bufwinid(buf) or -1
        if win > 0 then
            api.nvim_set_current_win(win)
            return
        end
    end
end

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

local function output()
    local buf = view_buf()
    if not buf then return "" end
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function marks()
    local buf = view_buf()
    local ns = api.nvim_get_namespaces()["neovimPiMarkdown"]
    if not buf or not ns then return {} end
    return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end

local function groups()
    local found = {}
    for _, mark in ipairs(marks()) do
        local group = mark[4] and mark[4].hl_group
        if group then found[group] = (found[group] or 0) + 1 end
    end
    return found
end

local function text_update(text)
    return record({
        type = "message_update",
        assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = text },
    })
end

local function end_message(text)
    return record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { { type = "text", text = text } }, stopReason = "stop" },
    })
end

local function start_message()
    return record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    })
end

local function render(text)
    local job = #S.jobs
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(text))
    stub.stdout(S, job, end_message(text))
    vim.wait(60)
end

local SAMPLE = table.concat({
    "# 标题一级",
    "",
    "中文正文包含 **加粗**、`行内代码` 与 [链接](https://example.com)，还有一条很长很长的中文行用来验证按窗口宽度折行而不是溢出到屏幕外。",
    "",
    "- 项目甲",
    "- 项目乙",
    "",
    "> 引用一段中文说明",
    "",
    "| 名称 | 说明 |",
    "| --- | --- |",
    "| 甲 | 短 |",
}, "\n")

local function check_blocks()
    vim.cmd("PiChat")
    stub.answer_history(S, 1, {})
    vim.wait(30)
    render(SAMPLE)
    local text = output()
    check(text:find("标题一级", 1, true) ~= nil, "标题去掉井号后仍可读")
    check(text:find("加粗", 1, true) ~= nil and text:find("%*%*") == nil, "行内标记不进入正文")
    check(text:find("• 项目甲", 1, true) ~= nil, "无序列表使用项目符号")
    check(text:find("│ 引用一段中文说明", 1, true) ~= nil, "引用带边线")
    check(text:find("名称 │ 说明", 1, true) ~= nil, "表格按列拼接")
    local found = groups()
    check(found.PiMarkdownHeading1 and found.PiMarkdownHeading1 > 0, "标题使用标题高亮")
    check(found.PiMarkdownBold and found.PiMarkdownBold > 0, "加粗使用加粗高亮")
    check(found.PiMarkdownCode and found.PiMarkdownCode > 0, "行内代码使用代码高亮")
    check(found.PiMarkdownTable and found.PiMarkdownTable > 0, "表格使用表格高亮")
    check(not text:find("\27%[", 1), "正文不含终端控制符")
end

-- 流式围栏：未闭合时代码块照样渲染，闭合后收尾
local function check_stream_fence()
    local job = #S.jobs
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("先看代码：\n\n```lua\nlocal x = "))
    vim.wait(60)
    local partial = output()
    check(partial:find("local x =", 1, true) ~= nil, "未闭合围栏的内容已经显示")
    local found = groups()
    check(found.PiCode and found.PiCode > 0, "未闭合围栏已按代码块高亮")

    local full = "先看代码：\n\n```lua\nlocal x = 1\nprint(x)\n```\n\n完成。"
    stub.stdout(S, job, text_update("\nprint(x)\n```\n\n完成。"))
    stub.stdout(S, job, end_message(full))
    vim.wait(60)
    local final = output()
    check(final:find("print%(x%)") ~= nil, "闭合后代码内容完整")
    check(final:find("完成。", 1, true) ~= nil, "围栏闭合后正文继续")
    check(not final:find("```", 1, true), "围栏标记不进入正文")
end

-- 宽窄重排：缓冲区文本不变，显示高度随宽度变化
local function check_reflow()
    local win = view_win()
    api.nvim_win_set_width(win, 40)
    vim.wait(80)
    local narrow = api.nvim_win_text_height(win, {}).all
    local narrow_text = output()
    api.nvim_win_set_width(win, 100)
    vim.wait(80)
    local wide = api.nvim_win_text_height(win, {}).all
    local wide_text = output()
    check(narrow > wide, "变窄后显示行数增加")
    check(narrow_text == wide_text, "重排不改动缓冲区文本")
    check(narrow_text:find("标题一级", 1, true) ~= nil, "重排后内容仍在")
end

-- 高亮落在正确的字节范围：中文前缀、列表/引用加粗、表格标题与分隔线
local function check_marks_range()
    local job = #S.jobs
    -- 表格紧跟在第 1 行之后：相对行号与绝对行号会发生碰撞，旧实现会重复移位
    local body = table.concat({
        "前文一行",
        "| 名称 | 说明 |",
        "| --- | --- |",
        "| 甲 | 短 |",
        "",
        "> 引用**加粗**中文",
        "",
        "- 列表**加粗**中文",
    }, "\n")
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(body))
    stub.stdout(S, job, end_message(body))
    vim.wait(60)

    local buf = view_buf()
    local ns = api.nvim_get_namespaces()["neovimPiMarkdown"]
    local rows = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local row, col, details = mark[2], mark[3], mark[4]
        local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
        rows[#rows + 1] = { row = row, text = line:sub(col + 1, details.end_col), group = details.hl_group }
    end
    local function find(group, text)
        for _, item in ipairs(rows) do
            if item.group == group and item.text == text then return item end
        end
    end
    local bold_quote = find("PiMarkdownBold", "加粗")
    check(bold_quote ~= nil, "引用里的中文加粗按字节定位")
    local quoted
    for _, item in ipairs(rows) do
        if item.group == "PiMarkdownBold" and item.text == "加粗" then quoted = quoted or item end
    end
    check(quoted ~= nil, "加粗范围与非中文前缀对齐")
    local header = find("PiMarkdownTable", "名称 │ 说明")
    check(header ~= nil, "表格标题覆盖整行")
    local border = find("PiMarkdownTableBorder", "─────┼─────")
    check(border ~= nil, "表格分隔线覆盖整行")
    check(find("PiMarkdownTable", "甲   │ 短") ~= nil, "表格数据行覆盖整行（短格补到列宽）")
    -- 整行高亮＝覆盖整行的样式：纵向排版的键与值各占一段，不算重复
    local per_row = {}
    for _, item in ipairs(rows) do
        if item.group == "PiMarkdownTable" or item.group == "PiMarkdownTableBorder" then
            local line = api.nvim_buf_get_lines(buf, item.row, item.row + 1, false)[1] or ""
            if item.text == line then per_row[item.row] = (per_row[item.row] or 0) + 1 end
        end
    end
    local duplicated = false
    for _, total in pairs(per_row) do
        if total > 1 then duplicated = true end
    end
    check(not duplicated, "表格每一行只有一条整行高亮")
    local list_bold
    for _, item in ipairs(rows) do
        local line = api.nvim_buf_get_lines(buf, item.row, item.row + 1, false)[1] or ""
        if item.group == "PiMarkdownBold" and line:sub(1, #"• ") == "• " and item.text == "加粗" then
            list_bold = item
        end
    end
    check(list_bold ~= nil, "列表里的加粗按前缀字节定位")
end

-- 原文复制：逐字节等于该条回复的 Markdown，不含前缀与填充
local function check_copy()
    local job = #S.jobs
    local reply = "第一段\n\n```lua\nlocal z = 3\n```\n\n收尾。"
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(60)
    -- 输入框里执行时取最近一条回复
    local prompt_buf
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "piprompt" then prompt_buf = buf end
    end
    assert(prompt_buf, "没有输入框")
    api.nvim_set_current_buf(prompt_buf)
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == reply, "输入区复制最近回复的原文逐字节一致")
    -- 输出区里按光标所在回复
    local win = view_win()
    api.nvim_set_current_win(win)
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("收尾。", 1, true) then row = index end
    end
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == reply, "输出区复制光标所在回复逐字节一致")
    check(not vim.fn.getreg(vim.v.register):find("pi 已连接", 1, true), "复制不带连接路径")
    check(not vim.fn.getreg(vim.v.register):find("> ", 1, true), "复制不带用户提示前缀")
end

-- 多轮与日志：只复制回复，不混入日志、stderr 与用户提示
local function check_copy_multi()
    local job = #S.jobs
    stub.stderr(S, job, "启动日志：不应出现在复制里\n")
    local first, second = "第一轮回复", "第二轮回复"
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(first))
    stub.stdout(S, job, end_message(first))
    vim.wait(40)
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(second))
    stub.stdout(S, job, end_message(second))
    vim.wait(60)
    local win = view_win()
    api.nvim_set_current_win(win)
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find(first, 1, true) then row = index end
    end
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == first, "多轮里按光标取到第一轮回复")
    local last
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find(second, 1, true) then last = index end
    end
    api.nvim_win_set_cursor(win, { last, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == second, "多轮里按光标取到第二轮回复")
    local copied = vim.fn.getreg(vim.v.register)
    check(not copied:find("启动日志", 1, true) and not copied:find("> ", 1, true) and not copied:find("pi 已连接", 1, true),
        "复制不含日志、用户提示与连接行")
end

-- 纯过程条目（只有 thinking 与 toolCall）不算正文，复制回退到上一条正文回复
local function check_copy_process()
    local job = #S.jobs
    -- 先一条正文回复
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("上一条正文回复"))
    stub.stdout(S, job, end_message("上一条正文回复"))
    vim.wait(40)
    -- 再一条只有 thinking 与 toolCall 的回复
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant",
            timestamp = 2,
            content = {
                { type = "thinking", thinking = "过程思考" },
                { type = "toolCall", id = "c1", name = "read", arguments = {} },
            },
            stopReason = "toolUse",
        },
    }))
    vim.wait(60)
    check(output():find("思考 1 段", 1, true) ~= nil, "纯过程条目在输出区可见")
    vim.fn.setreg(vim.v.register, "保留的旧内容")
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "上一条正文回复", "纯过程条目时复制上一条正文回复")

    -- 混合块只复制正文
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant",
            timestamp = 3,
            content = {
                { type = "thinking", thinking = "混合思考" },
                { type = "text", text = "混合里的正文" },
                { type = "toolCall", id = "c2", name = "bash", arguments = {} },
            },
            stopReason = "toolUse",
        },
    }))
    vim.wait(60)
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "混合里的正文", "混合块只复制正文块")
end

-- 历史里最后的纯过程回复同样跳过，取更早的正文回复
local function check_copy_history_process()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    local request
    for _, command in ipairs(stub.of_type(S, job, "get_entries")) do request = command end
    assert(request, "没有历史请求")
    stub.stdout(S, job, record({
        id = request.id,
        type = "response",
        command = "get_entries",
        success = true,
        data = {
            leafId = "h3",
            entries = {
                { type = "message", id = "h1", parentId = nil,
                  message = { role = "assistant", timestamp = 11, content = { { type = "text", text = "历史正文回复" } }, stopReason = "stop" } },
                { type = "message", id = "h2", parentId = "h1",
                  message = { role = "user", content = "再来一次", timestamp = 12 } },
                { type = "message", id = "h3", parentId = "h2",
                  message = { role = "assistant", timestamp = 13, stopReason = "toolUse",
                              content = { { type = "thinking", thinking = "历史过程" }, { type = "toolCall", id = "c9", name = "read", arguments = {} } } } },
            },
        },
    }))
    vim.wait(80)
    check(output():find("思考 1 段", 1, true) ~= nil, "历史纯过程条目在输出区可见")
    vim.fn.setreg(vim.v.register, "保留内容")
    local win = view_win()
    api.nvim_set_current_win(win)
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("过程 ·", 1, true) then row = index end
    end
    assert(row, "没有过程摘要行")
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "历史正文回复", "历史纯过程条目不复制摘要，回退上一条正文")
end

-- 光标停在中间的过程条目：只能向上取，不能取到后面的正文
local function check_copy_backward_only()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("正文甲"))
    stub.stdout(S, job, end_message("正文甲"))
    vim.wait(40)
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 31, stopReason = "toolUse",
            content = { { type = "thinking", thinking = "中间过程" }, { type = "toolCall", id = "c31", name = "read", arguments = {} } },
        },
    }))
    vim.wait(60)
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("正文乙"))
    stub.stdout(S, job, end_message("正文乙"))
    vim.wait(60)

    local win = view_win()
    api.nvim_set_current_win(win)
    local rows = api.nvim_buf_get_lines(view_buf(), 0, -1, false)
    local first_body, second_body, process_row
    for index, line in ipairs(rows) do
        if line:find("正文甲", 1, true) then first_body = index end
        if line:find("正文乙", 1, true) then second_body = index end
    end
    for index, line in ipairs(rows) do
        if line:find("过程 ·", 1, true) and first_body and second_body
            and index > first_body and index < second_body then process_row = index end
    end
    check(process_row ~= nil, "中间过程条目在输出区可见")
    api.nvim_win_set_cursor(win, { process_row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "正文甲", "中间过程条目复制光标之前的正文甲而不是后面的乙")

    -- 首条就是过程条目、正文在其后：不向前取不到，寄存器保持
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local second = #S.jobs
    stub.answer_history(S, second, {})
    vim.wait(40)
    stub.stdout(S, second, start_message())
    stub.stdout(S, second, record({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 41, stopReason = "toolUse",
            content = { { type = "toolCall", id = "c41", name = "read", arguments = {} } },
        },
    }))
    vim.wait(60)
    stub.stdout(S, second, start_message())
    stub.stdout(S, second, text_update("后面的正文"))
    stub.stdout(S, second, end_message("后面的正文"))
    vim.wait(60)
    local win2 = view_win()
    api.nvim_set_current_win(win2)
    local first_row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("读取 1", 1, true) then first_row = index end
    end
    check(first_row ~= nil, "首条过程条目可见")
    api.nvim_win_set_cursor(win2, { first_row, 0 })
    vim.fn.setreg(vim.v.register, "保持不动")
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "保持不动", "首条过程条目之前没有正文时保留寄存器")

    -- 输入区仍取全局最近正文
    local prompt_buf
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "piprompt" then prompt_buf = buf end
    end
    api.nvim_set_current_buf(prompt_buf)
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "后面的正文", "输入区取全局最近一条正文")
end

-- 完全没有正文回复时保留寄存器
-- 完全没有正文回复时保留寄存器
local function check_copy_none()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 21, content = { { type = "thinking", thinking = "只有过程" } }, stopReason = "stop" },
    }))
    vim.wait(60)
    vim.fn.setreg(vim.v.register, "原有内容")
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == "原有内容", "没有正文回复时不动寄存器")
end

-- 渲染不可用：保留可读正文与代码块
local function check_fallback()
    local markdown = require("neovimPi.markdown")
    local real = markdown.render
    markdown.render = function() error("渲染不可用") end
    local job = #S.jobs
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("# 降级标题\n\n正文仍在\n\n```lua\nlocal y = 2\n```"))
    stub.stdout(S, job, end_message("# 降级标题\n\n正文仍在\n\n```lua\nlocal y = 2\n```"))
    vim.wait(60)
    markdown.render = real
    local text = output()
    check(text:find("降级标题", 1, true) ~= nil, "降级后标题文字仍在")
    check(text:find("正文仍在", 1, true) ~= nil, "降级后正文仍在")
    check(text:find("local y = 2", 1, true) ~= nil, "降级后代码内容仍在")
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("降级标题", 1, true) then row = index - 1 end
    end
    local on_row = 0
    for _, mark in ipairs(marks()) do
        if mark[2] == row then on_row = on_row + 1 end
    end
    check(on_row == 0, "降级后不残留取巧的高亮")
end

-- 数学与代码块：行内、独立公式、公式围栏与代码框在同一轮里共存
local function check_math()
    use_config({ style = "rails", renderLatex = true })
    local job = #S.jobs
    local reply = table.concat({
        "公式 $E = mc^2$ 与 $\\frac{a}{b}$ 并列。",
        "",
        "$$",
        "\\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}",
        "$$",
        "",
        "```latex",
        "\\sum_{i=1}^{n} i",
        "```",
        "",
        "```lua",
        "local x = 1",
        "```",
    }, "\n")
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(80)
    local text = output()
    check(text:find("E = mc²", 1, true) ~= nil, "面板里的行内公式渲染成 Unicode")
    check(text:find("a/b", 1, true) ~= nil, "面板里的行内分式保持单行")
    check(text:find("─", 1, true) ~= nil, "面板里的独立分式画横线")
    check(text:find("∑", 1, true) ~= nil and text:find("i=1", 1, true) ~= nil, "公式围栏渲染出上下限")
    check(text:find("── lua ", 1, true) ~= nil, "代码块画语言顶线")
    check(text:find("  local x = 1", 1, true) ~= nil, "代码行缩进显示")
    check(not text:find("```", 1, true), "围栏标记不进入正文")
    local found = groups()
    check(found.PiMath and found.PiMath > 0, "数学使用 PiMath 高亮")
    check(found.PiCode and found.PiCode > 0, "代码块内容使用 PiCode 高亮")
    check(found.PiBorder and found.PiBorder > 0, "代码框线使用 PiBorder 高亮")
    check(found.PiMarkdownCode and found.PiMarkdownCode > 0, "行内代码仍用原 Markdown 组")

    -- 数学高亮的字节范围贴着渲染后的文字
    local buf = view_buf()
    local ns = api.nvim_get_namespaces()["neovimPiMarkdown"]
    local hits = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local details = mark[4]
        if details and details.hl_group == "PiMath" then
            local line = api.nvim_buf_get_lines(buf, mark[2], mark[2] + 1, false)[1] or ""
            hits[#hits + 1] = line:sub(mark[3] + 1, details.end_col)
        end
    end
    local covered = table.concat(hits, "|")
    check(covered:find("E = mc²", 1, true) ~= nil, "数学高亮覆盖渲染后的行内公式")
    check(covered:find("a/b", 1, true) ~= nil, "数学高亮覆盖行内分式")

    -- 复制仍是该条回复的原文，公式与围栏都不改写
    local win = view_win()
    api.nvim_set_current_win(win)
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("local x = 1", 1, true) then row = index end
    end
    assert(row, "没有代码行")
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == reply, "复制保留公式与围栏原文")
    back_to_prompt()
end

-- 流式：公式未闭合时保留原文，闭合后排版
local function check_math_stream()
    use_config({ style = "rails", renderLatex = true })
    local job = #S.jobs
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("推导：\n\n$$\n\\frac{a}{b}"))
    vim.wait(60)
    check(output():find("\\frac{a}{b}", 1, true) ~= nil, "独立公式未闭合时保留原文")
    stub.stdout(S, job, text_update("\n$$\n\n完成。"))
    stub.stdout(S, job, end_message("推导：\n\n$$\n\\frac{a}{b}\n$$\n\n完成。"))
    vim.wait(80)
    local final = output()
    check(final:find("─", 1, true) ~= nil, "独立公式闭合后排版")
    check(final:find("完成。", 1, true) ~= nil, "公式之后的正文继续渲染")

    -- 未闭合的公式围栏同样不提前排版：先显示原文，闭合后才画分式
    local fence = #S.jobs
    stub.stdout(S, fence, start_message())
    stub.stdout(S, fence, text_update("```latex\n\\frac{c}{d}"))
    vim.wait(60)
    local raw_row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("\\frac{c}{d}", 1, true) then raw_row = index - 1 end
    end
    check(raw_row ~= nil, "未闭合的公式围栏保留原文")
    local math_on_row = 0
    for _, mark in ipairs(marks()) do
        if mark[2] == raw_row and mark[4] and mark[4].hl_group == "PiMath" then math_on_row = math_on_row + 1 end
    end
    check(math_on_row == 0, "未闭合的公式围栏不提前排版")

    stub.stdout(S, fence, text_update("\n```"))
    stub.stdout(S, fence, end_message("```latex\n\\frac{c}{d}\n```"))
    vim.wait(60)
    local closed_row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line == "c" then closed_row = index - 1 end
    end
    check(closed_row ~= nil, "围栏闭合后排版成上下分式")
    local typed = 0
    for _, mark in ipairs(marks()) do
        if mark[2] == closed_row and mark[4] and mark[4].hl_group == "PiMath" then typed = typed + 1 end
    end
    check(typed > 0, "闭合后的公式带 PiMath 高亮")
end

-- 关闭公式渲染：保留原文，不产出数学高亮
local function check_math_disabled()
    use_config({ style = "rails", renderLatex = false })
    local job = #S.jobs
    local reply = "公式 $E = mc^2$ 保持原文\n\n$$\n  \\frac{a}{b}\n$$"
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(60)
    check(output():find("$E = mc^2$", 1, true) ~= nil, "关闭公式渲染后保留原文")
    -- 只看这一条回复所在的行：前面几轮的数学高亮仍在缓冲区里
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("保持原文", 1, true) then row = index - 1 end
    end
    local on_row = 0
    for _, mark in ipairs(marks()) do
        if mark[2] == row and mark[4] and mark[4].hl_group == "PiMath" then on_row = on_row + 1 end
    end
    check(on_row == 0, "关闭后不产出数学高亮")
    local rows = api.nvim_buf_get_lines(view_buf(), 0, -1, false)
    local seen = {}
    for _, line in ipairs(rows) do seen[line] = (seen[line] or 0) + 1 end
    check(seen["$$"] == 2, "关闭后独立公式保留两行 $$ 定界符")
    check(seen["  \\frac{a}{b}"] == 1, "关闭后独立公式保留缩进与原文")
    use_config({ renderLatex = true })
end

-- 行内多行结果：矩阵拆成真实行，流式不中断，PiCopy 仍取原文
local function check_inline_multiline()
    use_config({ style = "rails", renderLatex = true })
    local job = #S.jobs
    local matrix = "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}"
    local source = "矩阵 $" .. matrix .. "$ 结束"
    stub.stdout(S, job, start_message())
    local ok, err = pcall(stub.stdout, S, job, text_update(source))
    vim.wait(60)
    check(ok, "行内矩阵的流式增量不报错" .. (ok and "" or ("：" .. tostring(err))))
    local text = output()
    check(text:find("矩阵 ⎛ a │ b ⎞", 1, true) ~= nil, "行内矩阵的首行写入正文")
    check(text:find("⎝ c │ d ⎠ 结束", 1, true) ~= nil, "行内矩阵的续行带回矩阵后的文字")

    stub.stdout(S, job, text_update(" 后续"))
    vim.wait(60)
    check(output():find("⎝ c │ d ⎠ 结束 后续", 1, true) ~= nil, "矩阵之后的增量继续渲染")

    stub.stdout(S, job, end_message(source))
    vim.wait(60)
    local rows = api.nvim_buf_get_lines(view_buf(), 0, -1, false)
    local covered = {}
    for _, mark in ipairs(marks()) do
        local details = mark[4]
        if details and details.hl_group == "PiMath" then
            local line = rows[mark[2] + 1] or ""
            covered[line:sub(mark[3] + 1, details.end_col)] = true
        end
    end
    check(covered["⎛ a │ b ⎞"] and covered["⎝ c │ d ⎠"], "两行矩阵各有一条范围贴合的 PiMath 高亮")

    local win = view_win()
    api.nvim_set_current_win(win)
    local row
    for index, line in ipairs(rows) do
        if line:find("⎝ c │ d ⎠ 结束", 1, true) then row = index end
    end
    assert(row, "没有矩阵续行")
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == source, "PiCopy 复制含行内矩阵的原文")
    back_to_prompt()
end

-- 代码框样式：rails 与 rounded 按配置切换，窄窗整套退回横线
local function check_code_style()
    use_config({ style = "rails", renderLatex = true })
    local job = #S.jobs
    local reply = "```lua\nlocal x = 1\n```"
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(60)
    local rails = output()
    check(rails:find("── lua ", 1, true) ~= nil, "rails 代码框用横线顶线")
    check(not rails:find("╭", 1, true) and not rails:find("│ local", 1, true), "rails 不画圆角与侧边")

    use_config({ style = "rounded" })
    local second = #S.jobs
    stub.stdout(S, second, start_message())
    stub.stdout(S, second, text_update(reply))
    stub.stdout(S, second, end_message(reply))
    vim.wait(60)
    local rows = api.nvim_buf_get_lines(view_buf(), 0, -1, false)
    local rounded_top
    for _, line in ipairs(rows) do
        if line:find("╭─ lua ", 1, true) then rounded_top = line end
    end
    check(rounded_top ~= nil, "rounded 代码框用圆角顶线")
    local sided
    for _, line in ipairs(rows) do
        if line:find("│ local x = 1", 1, true) then sided = line end
    end
    check(sided ~= nil, "rounded 代码框带侧边线")
    use_config({ style = "rails" })
end

-- 公式回退：关闭或过窄时面板里逐字保留 $$ 定界符与空白
local function check_math_fallback()
    use_config({ style = "rails", renderLatex = false })
    local function count(target)
        local total = 0
        for _, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
            if line == target then total = total + 1 end
        end
        return total
    end
    local before_dollars, before_body = count("$$"), count("  \\frac{a}{b}")
    local job = #S.jobs
    local reply = "$$\n  \\frac{a}{b}\n$$"
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(60)
    check(count("$$") == before_dollars + 2, "关闭后面板里保留两行 $$ 定界符")
    check(count("  \\frac{a}{b}") == before_body + 1, "关闭后面板里保留缩进与原文")

    use_config({ renderLatex = true })
end

-- 表格单元格公式：先渲染再排版，字节高亮贴住渲染文字，复制仍是原文
local function check_table_math()
    use_config({ style = "rails", renderLatex = true })
    local job = #S.jobs
    local matrix = "$\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}$"
    local reply = table.concat({
        "| 名称 | 公式 |",
        "| --- | --- |",
        "| 平方 | $x^2$ |",
        "| 根式 | $\\sqrt{2}$ |",
        "| 竖线 | a \\| b |",
        "",
        "| 块 | 值 |",
        "| --- | --- |",
        "| 矩阵 | " .. matrix .. " |",
    }, "\n")
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(80)
    local text = output()
    check(text:find("平方 │ x²", 1, true) ~= nil, "面板里的表格单元格渲染上标")
    check(text:find("根式 │ √2", 1, true) ~= nil, "面板里的表格单元格渲染根式")
    check(text:find("$x^2$", 1, true) == nil, "表格单元格不再显示公式原文")
    check(text:find("竖线 │ a | b", 1, true) ~= nil, "单元格里的转义竖线按字面显示")
    check(text:find("矩阵 │ ⎛ a │ b ⎞", 1, true) ~= nil, "表格里的矩阵首行")
    check(text:find(" │ ⎝ c │ d ⎠", 1, true) ~= nil, "表格里的矩阵续行空闲列留空")
    local found = groups()
    check(found.PiMarkdownTable and found.PiMarkdownTable > 0, "表格行仍有整行高亮")
    local hits = {}
    for _, mark in ipairs(marks()) do
        local details = mark[4]
        if details and details.hl_group == "PiMath" then
            local line = api.nvim_buf_get_lines(view_buf(), mark[2], mark[2] + 1, false)[1] or ""
            hits[#hits + 1] = line:sub(mark[3] + 1, details.end_col)
        end
    end
    local covered = table.concat(hits, "\n")
    check(covered:find("x²", 1, true) ~= nil, "单元格里的上标带 PiMath 高亮")
    check(covered:find("√2", 1, true) ~= nil, "单元格里的根式带 PiMath 高亮")
    check(covered:find("⎛ a │ b ⎞", 1, true) ~= nil, "表格里的矩阵首行高亮贴合")
    check(covered:find("⎝ c │ d ⎠", 1, true) ~= nil, "表格里的矩阵续行高亮贴合")

    -- 复制仍是该条回复的原文，表格源码与定界符都不改写
    local win = view_win()
    api.nvim_set_current_win(win)
    local row
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("平方 │ x²", 1, true) then row = index end
    end
    assert(row, "没有表格数据行")
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == reply, "复制保留表格里的公式原文")
    back_to_prompt()
end

-- 流式表格：单元格公式未闭合时保留原文，闭合后排版
local function check_table_stream()
    use_config({ style = "rails", renderLatex = true })
    local job = #S.jobs
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update("| 名称 | 公式 |\n| --- | --- |\n| 平方 | $x^2"))
    vim.wait(60)
    local partial = output()
    check(partial:find("名称 │ 公式", 1, true) ~= nil, "流式表格照样按列拼接")
    check(partial:find("$x^2", 1, true) ~= nil, "未闭合的单元格公式保留原文")
    stub.stdout(S, job, text_update("$\n| 根式 | $\\sqrt{2}$ |"))
    stub.stdout(S, job, end_message("| 名称 | 公式 |\n| --- | --- |\n| 平方 | $x^2$ |\n| 根式 | $\\sqrt{2}$ |"))
    vim.wait(80)
    local final = output()
    check(final:find("平方 │ x²", 1, true) ~= nil, "公式闭合后单元格排版")
    check(final:find("根式 │ √2", 1, true) ~= nil, "后续单元格一并排版")
    check(final:find("$x^2$", 1, true) == nil, "闭合后不再显示原文")
end

-- 三列混排：面板里的表格行按列宽补齐、列分隔对齐，复制仍是原文
local function check_table_padded()
    use_config({ style = "rails", renderLatex = true })
    local markdown = require("neovimPi.markdown")
    local function row_of(fragment)
        for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
            if line:find(fragment, 1, true) then return index end
        end
    end
    local function sep_column(line)
        local at = line:find("│", 1, true)
        if not at then return nil end
        return markdown.width(line:sub(1, at - 1))
    end
    local matrix = "$\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}$"
    local reply = table.concat({
        "| 名称 name | 值 | 备注 |",
        "| --- | --- | --- |",
        "| 中文 | ok | 说明 |",
        "| x | " .. matrix .. " | 尾 |",
    }, "\n")

    -- 宽窗：四行正文（含矩阵两行）的首个 │ 落在同一显示列
    local wide_win = view_win()
    local saved_width = api.nvim_win_get_width(wide_win)
    api.nvim_win_set_width(wide_win, 100)
    vim.wait(60)
    local job = #S.jobs
    stub.stdout(S, job, start_message())
    stub.stdout(S, job, text_update(reply))
    stub.stdout(S, job, end_message(reply))
    vim.wait(80)
    local first = row_of("名称 name")
    assert(first, "没有写入表头")
    local header = api.nvim_buf_get_lines(view_buf(), first - 1, first, false)[1]
    local expected = sep_column(header)
    check(expected == markdown.width("名称 name") + 1, "首列按最宽表头补齐：got " .. tostring(expected))
    local block = api.nvim_buf_get_lines(view_buf(), first - 1, first + 4, false)
    check(#block == 5, "表格占五行（含分隔线与矩阵续行）：got " .. #block)
    local table_lines, matrix_row = {}, nil
    for offset, line in ipairs(block) do
        if line:find("│", 1, true) then table_lines[#table_lines + 1] = line end
        if line:find("⎛ a │ b ⎞", 1, true) then matrix_row = first + offset - 1 end
    end
    check(#table_lines == 4, "四行正文各自带竖分隔：got " .. #table_lines)
    for _, line in ipairs(table_lines) do
        check(sep_column(line) == expected, "面板里首个 │ 对齐：" .. line)
        check(line:sub(-1) ~= " ", "表格行不靠空格收尾：" .. line)
    end
    local math_texts = {}
    for _, mark in ipairs(marks()) do
        local details = mark[4]
        if details and details.hl_group == "PiMath" then
            local line = api.nvim_buf_get_lines(view_buf(), mark[2], mark[2] + 1, false)[1] or ""
            math_texts[#math_texts + 1] = line:sub(mark[3] + 1, details.end_col)
        end
    end
    local covered = table.concat(math_texts, "\n")
    check(covered:find("⎛ a │ b ⎞", 1, true) ~= nil, "补齐后矩阵首行高亮仍贴合")
    check(covered:find("⎝ c │ d ⎠", 1, true) ~= nil, "补齐后矩阵续行高亮仍贴合")

    -- 复制：光标停在矩阵行，复制仍是完整原文（只看本条回复内的矩阵行）
    api.nvim_set_current_win(wide_win)
    assert(matrix_row, "没有矩阵行")
    api.nvim_win_set_cursor(wide_win, { matrix_row, 0 })
    vim.cmd("PiCopy")
    local copied = vim.fn.getreg(vim.v.register)
    check(copied == reply, "复制保留补齐前原文：got " .. vim.inspect(copied))
    back_to_prompt()

    -- 窄窗：进入时宽度就窄，补齐后的表格行仍不超宽且列对齐
    api.nvim_win_set_width(wide_win, 24)
    vim.wait(60)
    local before = api.nvim_buf_line_count(view_buf())
    local narrow_job = #S.jobs
    stub.stdout(S, narrow_job, start_message())
    stub.stdout(S, narrow_job, text_update(reply))
    stub.stdout(S, narrow_job, end_message(reply))
    vim.wait(80)
    local narrow_rows = {}
    for _, line in ipairs(api.nvim_buf_get_lines(view_buf(), before, -1, false)) do
        if line:find("│", 1, true) then narrow_rows[#narrow_rows + 1] = line end
    end
    check(#narrow_rows > 0, "窄窗里仍有表格行")
    local narrow_expected = sep_column(narrow_rows[1])
    for _, line in ipairs(narrow_rows) do
        check(sep_column(line) == narrow_expected, "窄窗里首个 │ 仍对齐：" .. line)
        check(markdown.width(line) <= 24, "窄窗补齐后不超宽：" .. line)
    end
    api.nvim_win_set_width(wide_win, saved_width)
    vim.wait(60)
end

-- Unicode 字素：ZWJ 连接、肤色修饰与变体选择符按显示宽度计，表格列不因此错位
local function check_emoji_width()
    local markdown = require("neovimPi.markdown")
    local samples = { "👍", "👍🏽", "👨‍👩‍👧", "🇨🇳", "☺️", "❤️", "1️⃣", "e\u{0301}", "中文", "─" }
    for _, text in ipairs(samples) do
        local ours, shown = markdown.width(text), vim.fn.strdisplaywidth(text)
        check(ours == shown, ("%s 宽度与显示一致：ours=%d nvim=%d"):format(text, ours, shown))
    end
    -- 字素簇不被折断：整簇作为独立片段参与折行
    local pieces = markdown.split_words("a👨‍👩‍👧b")
    local kept = 0
    for _, piece in ipairs(pieces) do
        if piece == "👨‍👩‍👧" then kept = kept + 1 end
    end
    check(kept == 1, "ZWJ 表情整簇保留：" .. vim.inspect(pieces))

    -- 表格：行首竖线在显示列上对齐，末列不被 emoji 挤歪
    local doc = table.concat({
        "| 标记 | 说明 |",
        "| --- | --- |",
        "| 👍🏽 | 手势 |",
        "| 中文 | 文字 |",
        "| ☺️ | 笑脸 |",
    }, "\n")
    local result = markdown.render(doc, 40)
    local columns = {}
    for _, line in ipairs(result.lines) do
        local at = line:find("│", 1, true)
        if at then columns[#columns + 1] = vim.fn.strdisplaywidth(line:sub(1, at - 1)) end
    end
    check(#columns >= 4, "表格每行都有竖线：got " .. #columns)
    for _, column in ipairs(columns) do
        check(column == columns[1], "行首竖线在显示列上对齐：got " .. vim.inspect(columns))
    end
end

-- 极窄窗口里的宽表格：先压紧分隔符给内容留列，实在放不下才按行纵向排版
local function check_narrow_table_fallback()
    use_config({ style = "rails", renderLatex = true })
    local MARK = "窄表检查："
    local doc = table.concat({
        MARK,
        "| 名称 | 状态 | 耗时 | 说明 |",
        "| --- | --- | --- | --- |",
        "| 构建 | 通过 | 12s | 缓存命中 |",
        "| 测试 | 失败 | 3s | 断言不符 |",
    }, "\n")
    local win = view_win()
    local saved = api.nvim_win_get_width(win)

    -- 只取最后一条回复：从自己的标记行往后读，避免被前面用例留下的表格干扰
    local function send()
        local job = #S.jobs
        stub.stdout(S, job, start_message())
        stub.stdout(S, job, text_update(doc))
        stub.stdout(S, job, end_message(doc))
        vim.wait(80)
        local buffer = api.nvim_buf_get_lines(view_buf(), 0, -1, false)
        local from = 1
        for index, line in ipairs(buffer) do
            if line == MARK then from = index + 1 end
        end
        local rows = {}
        for index = from, #buffer do rows[#rows + 1] = buffer[index] end
        return rows
    end

    -- 20 列：四列表格放不下常规分隔符，压成单列竖线后仍完整可读
    api.nvim_win_set_width(win, 20)
    vim.wait(60)
    local narrow = send()
    check(#narrow > 0, "窄窗里仍有表格内容")
    for _, row in ipairs(narrow) do
        check(vim.fn.strdisplaywidth(row) <= 20, "窄窗表格行不越宽：" .. row)
    end
    local joined = table.concat(narrow, "\n")
    check(joined:find("名称│状态", 1, true) ~= nil, "表头整行拼在一起：" .. joined)
    check(joined:find("构建│通过", 1, true) ~= nil, "数据行整行拼在一起：" .. joined)
    check(joined:find("缓存", 1, true) ~= nil and joined:find("断言", 1, true) ~= nil, "单元格内容不丢")

    -- 复制仍是原文，压缩分隔符不进寄存器
    api.nvim_set_current_win(win)
    for index, line in ipairs(api.nvim_buf_get_lines(view_buf(), 0, -1, false)) do
        if line:find("构建", 1, true) then
            api.nvim_win_set_cursor(win, { index, 0 })
            break
        end
    end
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == doc, "压缩后复制仍是原文：" .. vim.inspect(vim.fn.getreg(vim.v.register)))
    back_to_prompt()

    -- 22 列：常规分隔符只够每列一个字，改用压紧分隔符保住内容列
    api.nvim_win_set_width(win, 22)
    vim.wait(60)
    local cramped = send()
    local cramped_text = table.concat(cramped, "\n")
    for _, row in ipairs(cramped) do
        check(vim.fn.strdisplaywidth(row) <= 22, "22 列时表格行不越宽：" .. row)
    end
    check(cramped_text:find("名称│状态", 1, true) ~= nil, "22 列时改用压紧分隔符：" .. cramped_text)

    -- 10 列：连单列竖线都放不下，按行纵向排版
    api.nvim_win_set_width(win, 10)
    vim.wait(60)
    local stacked = send()
    local stacked_text = table.concat(stacked, "\n")
    check(stacked_text:find("名称: 构建", 1, true) ~= nil, "放不下时按行纵向排版：" .. stacked_text)
    for _, row in ipairs(stacked) do
        check(vim.fn.strdisplaywidth(row) <= 10, "纵向排版不越宽：" .. row)
    end

    -- 宽窗恢复：常规分隔符与列对齐照旧
    api.nvim_win_set_width(win, 100)
    vim.wait(60)
    local wide = table.concat(send(), "\n")
    check(wide:find("名称 │ 状态", 1, true) ~= nil, "宽窗恢复常规分隔符：" .. wide)
    api.nvim_win_set_width(win, saved)
    vim.wait(60)
end

-- 任意宽度下表格都不输出超宽行：常规 → 压紧 → 纵向，总有一档放得下
local function check_table_width_invariant()
    use_config({ style = "rails", renderLatex = true })
    local markdown = require("neovimPi.markdown")
    local atoms = { "中文", "a", "word", "12s", "👍🏽", "…", "很长很长的单元格内容", "x y", "" }
    local seed = 20260101
    math.randomseed(seed)
    local checked = 0
    for _ = 1, 40 do
        local columns = math.random(1, 5)
        local lines = {}
        for row = 1, math.random(2, 4) do
            local cells = {}
            for column = 1, columns do cells[column] = atoms[math.random(#atoms)] end
            lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
            if row == 1 then
                local marks = {}
                for column = 1, columns do marks[column] = "---" end
                lines[#lines + 1] = "| " .. table.concat(marks, " | ") .. " |"
            end
        end
        local doc = table.concat(lines, "\n")
        for _, limit in ipairs({ 10, 13, 17, 24, 40, 60 }) do
            local result = markdown.render(doc, limit)
            for _, line in ipairs(result.lines) do
                checked = checked + 1
                check(markdown.width(line) <= limit,
                    ("宽度 %d 的表格行不越宽：got %d 行 %q 源 %q"):format(limit, markdown.width(line), line, doc))
            end
        end
    end
    check(checked > 1000, "覆盖足够多的表格行：" .. checked)
end

-- 制表符：按所在显示列与缓冲区制表位算宽，展示时展开，字节坐标跟着展开后的文本
local function check_tab_width()
    use_config({ style = "rails", renderLatex = true })
    local markdown = require("neovimPi.markdown")
    local saved = vim.o.tabstop
    vim.o.tabstop = 8
    local width8 = markdown.render("a\tb", 40).lines[1]
    check(width8 == "a" .. string.rep(" ", 7) .. "b", "tabstop=8 时按 8 列对齐：got " .. vim.inspect(width8))
    vim.o.tabstop = 4
    local width4 = markdown.render("a\tb", 40).lines[1]
    check(width4 == "a" .. string.rep(" ", 3) .. "b", "tabstop=4 时按 4 列对齐：got " .. vim.inspect(width4))
    vim.o.tabstop = 8

    -- 非零起始列：引用前缀占 2 列，制表位仍停在 8
    local quote = markdown.render("> \tb", 40).lines[1]
    check(quote == "│ " .. string.rep(" ", 6) .. "b", "非零起始列按实际列对齐：got " .. vim.inspect(quote))
    -- 中文与 tab 混排：展开后按显示列计宽，与 Neovim 的显示宽度一致
    check(markdown.width("中文\tb") == vim.fn.strdisplaywidth("中文\tb"),
        "中文之后 tab 补到下一个制表位：got " .. markdown.width("中文\tb"))
    -- 高亮字节坐标贴住展开后的文字
    local plain, marks = markdown.inline("**粗**\t后")
    check(plain == "粗" .. string.rep(" ", 6) .. "后", "行内展开 tab：got " .. vim.inspect(plain))
    check(#marks == 1 and plain:sub(marks[1].col + 1, marks[1].end_col) == "粗", "展开后加粗片段字节正确")
    vim.o.tabstop = saved
end

-- 反复开关面板不累积全局 autocmd
local function check_reopen()
    local function count()
        return #api.nvim_get_autocmds({ event = { "VimResized", "WinResized" } })
    end
    local before = count()
    for _ = 1, 5 do
        vim.cmd("PiHide")
        vim.cmd("PiChat")
    end
    check(count() == before, "反复开关面板不累积宽度监听")
    check(view_buf() ~= nil, "反复开关后面板仍可用")
    local closed = #api.nvim_get_autocmds({ event = "WinClosed", pattern = "*" })
    check(closed <= 2, "反复开关面板不累积关窗监听")
end

-- 输出区误删期间 pi 仍会继续推送正文。
local function check_recreate_view()
    local job = #S.jobs
    render("重建前正文")
    stub.stdout(S, job, start_message() .. text_update("前半"))
    api.nvim_set_current_win(view_win())
    vim.cmd("bwipeout!")
    vim.cmd("PiChat")
    check(output():find("重建前正文", 1, true), "重建输出区保留已完成回复")
    stub.stdout(S, job, text_update("后半"))
    check(output():find("前半后半", 1, true), "重建输出区接续原流式回复")
    api.nvim_set_current_win(view_win())
    vim.cmd("bwipeout!")
    stub.stdout(S, job, end_message("完整回复"))
    render("窗口关闭期间的回复")
    vim.cmd("PiChat")
    check(output():find("完整回复", 1, true), "关闭期间收到终态仍更新原条目")
    check(output():find("窗口关闭期间的回复", 1, true), "关闭期间的新回复可恢复")
    check(#S.jobs == job, "重建不重复启动 pi")
end

local function run()
    check_blocks()
    check_stream_fence()
    check_math()
    check_math_stream()
    check_math_disabled()
    check_inline_multiline()
    check_code_style()
    check_math_fallback()
    check_table_math()
    check_table_stream()
    check_table_padded()
    check_emoji_width()
    check_narrow_table_fallback()
    check_table_width_invariant()
    check_tab_width()
    check_marks_range()
    check_reflow()
    check_copy()
    check_copy_multi()
    check_copy_process()
    check_copy_history_process()
    check_copy_backward_only()
    check_copy_none()
    check_fallback()
    check_reopen()
    check_recreate_view()
end

local ok, err = xpcall(run, debug.traceback)
local messages = vim.fn.execute("messages")
config.reset()
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
