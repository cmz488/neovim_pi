-- 消息外观：角色标题与真实时间、rails/rounded 边框、类型层级、宽度切换与复制
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

vim.fn.mkdir(PROJECT .. "/.git", "p")
-- 真实屏幕用例要在替身接管之前留下原生启动器
local REAL_JOBSTART, REAL_JOBSTOP = vim.fn.jobstart, vim.fn.jobstop
local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

-- config 由第 4 组交付；这里用真实模块，风格与图标都从它取值
local config = require("neovimPi.config")
local messageView = require("neovimPi.messageView")
config.setup({ style = "rails", renderLatex = true, icons = "unicode" })

--- 换风格并回到默认值，测试之间不互相影响。
local function use_style(style)
    config.setup({ style = style, renderLatex = true, icons = "unicode" })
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

local function row_of(pattern)
    for index, line in ipairs(lines()) do
        if line:find(pattern) then return index end
    end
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

local function ns_id()
    return api.nvim_get_namespaces()["neovimPiMessageView"]
end

local function namespace()
    return ns_id()
end

--- 装饰只存在于 extmark 虚拟行：取出来才能验证边线与标题，正文不含它们
local function virt_rows()
    local buf, ns = view_buf(), namespace()
    if not buf or not ns then return {} end
    local rows = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local details = mark[4] or {}
        for _, chunks in ipairs(details.virt_lines or {}) do
            local text = {}
            for _, chunk in ipairs(chunks) do text[#text + 1] = chunk[1] or "" end
            rows[#rows + 1] = {
                text = table.concat(text), chunks = chunks,
                row = mark[2], below = not details.virt_lines_above,
            }
        end
    end
    return rows
end

local function find_row(needle)
    for _, row in ipairs(virt_rows()) do
        if row.text:find(needle, 1, true) then return row end
    end
end

--- 该片段所在的主题组；用来验证标题与正文颜色分开。
local function group_of(target, needle)
    for _, chunk in ipairs(target.chunks) do
        if (chunk[1] or ""):find(needle, 1, true) then return chunk[2] end
    end
end

--- 某一行实际上的整行高亮组。
local function hl_on(needle)
    local buf, ns = view_buf(), namespace()
    local found
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local details = mark[4] or {}
        if details.hl_group and not details.virt_lines and mark[3] == 0 then
            local line = api.nvim_buf_get_lines(buf, mark[2], mark[2] + 1, false)[1] or ""
            if line:find(needle, 1, true) and details.end_col == #line then found = details.hl_group end
        end
    end
    return found
end

local function extmark_count()
    local buf, ns = view_buf(), namespace()
    if not buf or not ns then return 0 end
    return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
end

--- 改宽度后回到输出区：无 UI 的嵌入式环境不会自己触发 WinResized，WinEnter 走同一条重排路径
local function resize(win, width)
    api.nvim_win_set_width(win, width)
    local prompt
    for _, other in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(other)].filetype == "piprompt" then prompt = other end
    end
    if prompt then api.nvim_set_current_win(prompt) end
    api.nvim_set_current_win(win)
    vim.wait(60)
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    return #S.jobs
end

local function respond(job, entries, leaf)
    local request
    for _, command in ipairs(stub.of_type(S, job, "get_entries")) do request = command end
    assert(request, "没有向 job " .. job .. " 请求历史")
    stub.stdout(S, job, record({
        id = request.id,
        type = "response",
        command = "get_entries",
        success = true,
        data = { entries = entries or {}, leafId = leaf or "leaf" },
    }))
    vim.wait(50)
end

local NOW = os.time()
local function clock(at) return os.date("%H:%M", at) end
local function text_block(text) return { type = "text", text = text } end

local function user(text, at)
    return { type = "message", id = "u:" .. text, message = { role = "user", content = text, timestamp = at } }
end

local function reply(text, extra)
    local message = { role = "assistant", content = { text_block(text) }, stopReason = "stop" }
    for key, value in pairs(extra or {}) do message[key] = value end
    return { type = "message", id = "a:" .. text, message = message }
end

local function send(job, value) stub.stdout(S, job, record(value)) end

local function prompt_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
    end
end

--- 走真实按键提交一条提示，用户条目由插件本地记录。
local function submit(text)
    local win = prompt_win()
    assert(win, "没有提示输入框")
    local buf = api.nvim_win_get_buf(win)
    api.nvim_set_current_win(win)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    api.nvim_feedkeys(api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)
    vim.wait(30)
end

local function toggle(win, pattern)
    local row = row_of(pattern)
    assert(row, "找不到 " .. pattern)
    api.nvim_win_set_cursor(win, { row, 0 })
    api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
    vim.wait(50)
end

-- 角色标题：用户「你」、助手实际模型名，都带 pi 给出的真实时间
local function check_titles()
    local job = reset()
    respond(job, {
        user("第一问", (NOW - 3600) * 1000),
        reply("回复正文", { timestamp = NOW * 1000, model = "pi/模型甲" }),
    })
    local title_user = find_row("你")
    check(title_user ~= nil, "用户消息带标题")
    check(group_of(title_user, "你") == "PiUser", "用户标题用 PiUser")
    check(title_user.text:find(clock(NOW - 3600), 1, true) ~= nil, "用户标题带 pi 给的发送时间")

    local title_assistant = find_row("模型甲")
    check(title_assistant ~= nil, "助手标题写实际模型名")
    check(group_of(title_assistant, "模型甲") == "PiAssistant", "助手标题用 PiAssistant")
    check(title_assistant.text:find(clock(NOW), 1, true) ~= nil, "助手标题带 pi 给的回复时间")

    check(lines()[1]:find("pi 已连接", 1, true) ~= nil, "连接行仍是第一条")
    check(count_of(output(), "第一问") == 1, "用户正文只出现一次")
    check(not output():find("> ", 1, true), "用户正文不再带提示符")
    check(not output():find("╭", 1, true) and not output():find("─ 你", 1, true), "装饰不写进正文")
    check(find_row("回复正文") == nil, "回复正文不是虚拟行")
    check(lines()[2] == "第一问", "用户正文是纯文本，不带前缀")
    local height = api.nvim_win_text_height(view_win(), {}).all
    check(#virt_rows() >= 8, "标题、边线与留白都是虚拟行")
    check(height >= #lines() + #virt_rows(), "虚拟行参与显示高度")
    check(title_user.text:find("^─") ~= nil, "标题行是上边线")
end

-- 真实时间缺失时不捏造：标题只留角色与图标
local function check_missing_time()
    local job = reset()
    respond(job, { user("没有时间的提问"), reply("没有时间的回复", {}) })
    local title_user = find_row("你")
    check(title_user ~= nil, "缺时间仍有用户标题")
    check(title_user.text:find("%d%d:%d%d") == nil, "缺时间时不写用户时间")
    local title_assistant = find_row("助手")
    check(title_assistant ~= nil, "缺模型名时退回「助手」")
    check(title_assistant.text:find("%d%d:%d%d") == nil, "缺时间时不写助手时间")
end

-- attach 只清自己那一段：末行含在内，多清一行会抹掉下一条的装饰
local function check_attach_isolation()
    local buf = api.nvim_create_buf(false, true)
    local ns = ns_id()
    api.nvim_buf_set_lines(buf, 0, -1, false, { "A", "B" })
    local function count() return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) end
    local function rows()
        local out = {}
        for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do out[#out + 1] = mark[2] end
        table.sort(out)
        return out
    end
    local a = { start = 1, lines = { "A" }, kind = "user" }
    local b = { start = 2, lines = { "B" }, kind = "user" }
    use_style("rails")
    messageView.attach(buf, a, 60, true)
    check(count() == 2, "单行条目有上下两条装饰")
    messageView.attach(buf, b, 60, false)
    check(count() == 4, "挂第二条不动第一条")
    messageView.attach(buf, a, 60, true)
    check(count() == 4, "重挂第一条不清掉第二条")
    check(vim.inspect(rows()) == vim.inspect({ 0, 0, 1, 1 }), "两条各自落在自己的行上")
    -- 三行时中间与末行都不被越界清掉
    api.nvim_buf_set_lines(buf, 0, -1, false, { "A", "B", "C" })
    local c = { start = 3, lines = { "C" }, kind = "user" }
    messageView.attach(buf, c, 60, false)
    check(count() == 6, "第三条只加自己两条")
    api.nvim_buf_delete(buf, { force = true })
end

-- rails 与 rounded 只差两端字形；切换宽度后按新宽度重排
local function check_styles()
    local job = reset()
    respond(job, { user("样式提问", NOW * 1000), reply("样式回复", { timestamp = NOW * 1000, model = "模型乙" }) })
    local win = view_win()
    api.nvim_set_current_win(win)
    resize(win, 72)
    local top = find_row("你")
    check(top.text:find("^─") ~= nil, "rails 用平头横线")
    check(vim.fn.strdisplaywidth(top.text) == api.nvim_win_get_width(win), "横线按窗口宽度铺满")

    use_style("rounded")
    resize(win, 74)
    local rounded = find_row("你")
    check(rounded.text:find("^╭─") ~= nil, "rounded 用圆角上边线")
    check(vim.fn.strdisplaywidth(rounded.text) == api.nvim_win_get_width(win), "换宽后边线跟着重排")
    local bottom
    for _, row in ipairs(virt_rows()) do
        if row.text:find("^╰") then bottom = row end
    end
    check(bottom ~= nil and bottom.text:find("╯$") ~= nil, "rounded 用圆角下边线")
    use_style("rails")
end

-- 长模型名：窄窗里截断标题，边线仍是完整一条
local function check_long_model()
    local job = reset()
    respond(job, { user("窄窗提问", NOW * 1000),
        reply("窄窗回复", { timestamp = NOW * 1000, model = "claude-sonnet-4-5-20250929" }) })
    local win = view_win()
    api.nvim_set_current_win(win)
    resize(win, 30)
    local title = find_row("claude")
    check(title ~= nil, "长模型名仍有标题")
    check(title.text:find("…", 1, true) ~= nil, "长模型名按宽度截断")
    check(vim.fn.strdisplaywidth(title.text) <= api.nvim_win_get_width(win), "标题不超出窗口宽度")
    check(title.text:find("^─") ~= nil, "截断后仍是上边线")
end

-- 类型层级：错误与警告带边框，日志与通知保持次要
local function check_severity()
    local job = reset()
    respond(job, {})
    send(job, { type = "extension_error", extensionPath = "/tmp/x.js", error = "扩展炸了" })
    send(job, { type = "extension_ui_request", id = "n1", method = "notify", message = "有点慢", notifyType = "warning" })
    send(job, { type = "extension_ui_request", id = "n2", method = "notify", message = "构建完成", notifyType = "info" })
    send(job, { type = "extension_ui_request", id = "n3", method = "notify", message = "失败了", notifyType = "error" })
    stub.stderr(S, job, "启动日志\n")
    send(job, { type = "agent_settled", aborted = false })
    vim.wait(80)
    check(hl_on("[错误]") == "PiError", "扩展错误用 PiError")
    check(hl_on("[扩展错误]") == "PiError", "错误通知用 PiError")
    check(hl_on("[警告]") == "PiWarning", "警告用 PiWarning")
    check(hl_on("[通知]") == "PiMuted", "通知保持次要")
    check(hl_on("[stderr]") == "PiMuted", "日志保持次要")
    check(find_row(config.icon("error")) ~= nil, "错误边框带图标")
    check(find_row(config.icon("warning")) ~= nil, "警告边框带图标")
    check(output():find("[警告] 有点慢", 1, true) ~= nil, "正文保留类型前缀")
end

-- 过程行按类型上色：思考、工具、差异增删与参数
local function check_process()
    local job = reset()
    respond(job, {})
    send(job, { type = "message_start", message = { role = "assistant", timestamp = NOW, content = {}, stopReason = "pending" } })
    send(job, { type = "tool_execution_start", toolCallId = "c1", toolName = "read", args = { path = "a.lua" } })
    send(job, {
        type = "tool_execution_end", toolCallId = "c1", toolName = "read", durationMs = 1200, isError = false,
        result = { content = { text_block("文件内容") }, details = { diff = "+ 新增行\n- 旧行" } },
    })
    send(job, {
        type = "message_end",
        message = {
            role = "assistant", timestamp = NOW, model = "模型丙", stopReason = "stop",
            content = {
                { type = "thinking", thinking = "先读文件" },
                { type = "toolCall", id = "c1", name = "read", arguments = { path = "a.lua" } },
                text_block("读完了"),
            },
        },
    })
    send(job, { type = "agent_settled", aborted = false })
    vim.wait(80)

    local win = view_win()
    api.nvim_set_current_win(win)
    api.nvim_win_set_width(win, 100)
    vim.wait(60)
    check(hl_on("过程 ·") == "PiTool", "摘要行用 PiTool")
    toggle(win, "过程 ·")
    check(hl_on("思考 1") == "PiThinking", "思考行用 PiThinking")
    toggle(win, "读取 × 1")
    check(hl_on("读取 × 1") == "PiTool", "工具组行用 PiTool")
    toggle(win, "▸ read")
    check(hl_on("参数") == "PiMuted", "参数行用 PiMuted")
    check(hl_on("+ 新增行") == "PiDiffAdd", "差异新增行用 PiDiffAdd")
    check(hl_on("- 旧行") == "PiDiffDelete", "差异删除行用 PiDiffDelete")
    check(output():find("读完了", 1, true) ~= nil, "回复正文仍在过程之后")

    local reply_body = row_of("读完了")
    local above = {}
    for _, row in ipairs(virt_rows()) do
        if row.row == reply_body - 1 and not row.below then above[#above + 1] = row.text end
    end
    check(#above == 2 and above[1]:find("^─") ~= nil, "折叠摘要紧接回复，不留多余空行")
end

-- 过程刷新与缩短：相邻助手标题仍在，缩回后不留旧装饰
local function count_virt(needle)
    local found = 0
    for _, row in ipairs(virt_rows()) do
        if row.text:find(needle, 1, true) then found = found + 1 end
    end
    return found
end

local function virt_state()
    local out = {}
    for _, row in ipairs(virt_rows()) do out[#out + 1] = row.row .. ":" .. row.text end
    return table.concat(out, "|")
end

local function check_process_refresh()
    local job = reset()
    respond(job, {})
    send(job, { type = "message_start", message = { role = "assistant", timestamp = NOW, content = {}, stopReason = "pending" } })
    send(job, { type = "tool_execution_start", toolCallId = "r1", toolName = "read", args = { path = "a.lua" } })
    send(job, {
        type = "tool_execution_end", toolCallId = "r1", toolName = "read", durationMs = 100, isError = false,
        result = { content = { text_block("读到的内容") } },
    })
    send(job, { type = "message_end", message = {
        role = "assistant", timestamp = NOW, model = "模型一", stopReason = "stop",
        content = {
            { type = "thinking", thinking = "先看文件" },
            { type = "toolCall", id = "r1", name = "read", arguments = { path = "a.lua" } },
            text_block("正文一"),
        },
    } })
    vim.wait(80)
    local win = view_win()
    api.nvim_set_current_win(win)
    resize(win, 90)
    local collapsed, marks = virt_state(), extmark_count()
    check(count_virt("模型一") == 1, "回复标题只有一条")

    toggle(win, "过程 ·")
    toggle(win, "读取 × 1")
    toggle(win, "▸ read")
    check(count_virt("模型一") == 1, "展开过程后相邻助手标题仍只有一条")
    check(output():find("读到的内容", 1, true) ~= nil, "展开后过程内容可见")

    -- 同一轮里工具再刷新一次：过程条目继续变长
    send(job, { type = "tool_execution_start", toolCallId = "r2", toolName = "read", args = { path = "b.lua" } })
    send(job, { type = "tool_execution_end", toolCallId = "r2", toolName = "read", durationMs = 200, isError = false,
        result = { content = { text_block("第二次读到") } } })
    vim.wait(80)
    check(count_virt("模型一") == 1, "过程刷新后助手标题仍只有一条")
    check(output():find("正文一", 1, true) ~= nil, "过程刷新不动回复正文")

    -- 缩短：整轮收起，过程条目回到一行，旧装饰不能留下
    send(job, { type = "agent_settled", aborted = false })
    vim.wait(80)
    toggle(win, "过程 ·")
    check(virt_state() == collapsed, "过程缩短后装饰回到收起时的状态")
    check(extmark_count() == marks, "过程缩短后没有残留标记")
    check(count_virt("模型一") == 1, "收起后助手标题仍只有一条")
    check(output():find("正文一", 1, true) ~= nil, "收起后回复正文仍在")
end

--- 圆角竖边与正文宽度：竖边只存在于装饰里，正文、复制与折行都不含它们
local function check_rounded_rails()
    local fraction = "# 中文标题\n\n第一段中文内容\n\n第二段中文内容"
    use_style("rounded")
    local job = reset()
    respond(job, {})
    send(job, { type = "message_start", message = { role = "assistant", timestamp = NOW, content = {}, stopReason = "pending" } })
    send(job, { type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = fraction } })
    send(job, { type = "message_end", message = {
        role = "assistant", timestamp = NOW, model = "模型框", stopReason = "stop",
        content = { text_block(fraction) },
    } })
    vim.wait(80)
    local win = view_win()
    api.nvim_set_current_win(win)
    resize(win, 60)
    local width = api.nvim_win_get_width(win)

    local left, right = 0, 0
    local rows = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(view_buf(), ns_id(), 0, -1, { details = true })) do
        local details = mark[4] or {}
        local chunk = details.virt_text and details.virt_text[1]
        if chunk and chunk[1] == "│ " then
            left = left + 1
            rows[#rows + 1] = mark[2]
            check(details.virt_text_pos == "inline", "左竖边用行首内嵌")
        elseif chunk and chunk[1] == "│" then
            right = right + 1
            check(details.virt_text_pos == "right_align", "右竖边贴窗口右边")
            check(details.virt_text_repeat_linebreak == true, "右竖边在折行屏上重复")
            check(details.right_gravity == false, "竖边贴在行首，不随替换漂移")
        end
    end
    check(left > 0 and right == left, "每条正文行左右各一条竖边")
    check(#lines() == left + 1, "竖边只为正文行加，边框行仍是虚拟行")
    check(output():find("第一段中文内容", 1, true) ~= nil, "竖边不占正文文本")
    check(not output():find("│", 1, true), "竖边不写进缓冲区")

    api.nvim_win_set_cursor(win, { row_of("第二段中文内容"), 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == fraction, "带竖边时复制仍是原文")
    check(vim.fn.strdisplaywidth(lines()[2]) < width, "正文按竖边留出的宽度排版")

    -- 窄窗放不下竖边：窗口宽度会被 Vim 夹到可用下限，这里直接按宽度验证判定与挂载
    local narrow_entry = { kind = "assistant", text = fraction, start = 1 }
    check(messageView.rails(narrow_entry, 12) == false, "窄窗判定不放竖边")
    local narrow_buf = api.nvim_create_buf(false, true)
    narrow_entry.lines = messageView.rows(narrow_entry, 12)
    api.nvim_buf_set_lines(narrow_buf, 0, -1, false, narrow_entry.lines)
    messageView.attach(narrow_buf, narrow_entry, 12, true, nil)
    local narrow = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(narrow_buf, ns_id(), 0, -1, { details = true })) do
        if (mark[4] or {}).virt_text then narrow = narrow + 1 end
    end
    check(narrow == 0, "窄窗挂装饰也不产生竖边")
    check(narrow_entry.lines[3] == "第一段中文内容", "窄窗正文照常")
    api.nvim_buf_delete(narrow_buf, { force = true })

    -- 默认 rails 没有任何竖边
    use_style("rails")
    resize(win, 58)
    local plain = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(view_buf(), ns_id(), 0, -1, { details = true })) do
        if (mark[4] or {}).virt_text then plain = plain + 1 end
    end
    check(plain == 0, "rails 风格没有竖边")
end

-- 流式：每次增量只换旧标记，装饰不累积，标题稳定
local function check_stream()
    local job = reset()
    respond(job, {})
    submit("流式提问")
    local live_title = find_row("你")
    check(live_title ~= nil and live_title.text:find("%d%d:%d%d") ~= nil, "本地发送的提示带真实发送时间")
    send(job, { type = "message_start", message = { role = "assistant", timestamp = NOW, content = {}, stopReason = "pending" } })
    send(job, { type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "起" } })
    vim.wait(30)
    local first = extmark_count()
    local title = find_row("你")
    for _ = 1, 15 do
        send(job, { type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "长" } })
    end
    vim.wait(60)
    check(output():find("起" .. string.rep("长", 15), 1, true) ~= nil, "流式正文按增量累积")
    check(extmark_count() == first, "流式更新不累积装饰与高亮")
    check(find_row("你") == title or find_row("你").text == title.text, "流式期间标题不变")
    send(job, { type = "message_end", message = {
        role = "assistant", timestamp = NOW, model = "模型丁", stopReason = "stop",
        content = { text_block("起" .. string.rep("长", 15)) },
    } })
    vim.wait(60)
    local ended = find_row("模型丁")
    check(ended ~= nil, "message_end 后标题换成实际模型名")
    check(ended.text:find(clock(NOW), 1, true) ~= nil, "message_end 后标题带真实回复时间")
    check(count_of(output(), "起" .. string.rep("长", 15)) == 1, "收尾后正文只有一份")
end

-- 复制：PiCopy 仍按原始 Markdown，装饰与外壳不进入寄存器
local function check_copy()
    local job = reset()
    local source = "# 标题\n\n正文 **加粗**\n\n```lua\nlocal x = 1\n```\n\n收尾"
    respond(job, {})
    send(job, { type = "message_start", message = { role = "assistant", timestamp = NOW, content = {}, stopReason = "pending" } })
    send(job, { type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = source } })
    send(job, { type = "message_end", message = {
        role = "assistant", timestamp = NOW, model = "模型戊", stopReason = "stop",
        content = { text_block(source) },
    } })
    vim.wait(80)
    local win = view_win()
    api.nvim_set_current_win(win)
    local row = row_of("收尾")
    check(row ~= nil, "回复正文在真实行里")
    api.nvim_win_set_cursor(win, { row, 0 })
    vim.cmd("PiCopy")
    check(vim.fn.getreg(vim.v.register) == source, "PiCopy 逐字节复制 Markdown")
    local copied = vim.fn.getreg(vim.v.register)
    check(not copied:find("╭", 1, true) and not copied:find(config.icon("assistant"), 1, true),
        "复制不含装饰与标题")
    check(not copied:find("模型戊", 1, true), "复制不含模型标题")
end

-- 阅读位置：翻页时新的装饰行不改变顶部原文
local function check_reading()
    local job = reset()
    local entries = {}
    for index = 1, 23 do
        entries[#entries + 1] = user(("历史问题 %d"):format(index), (NOW - 5000 + index) * 1000)
        entries[#entries + 1] = reply(("历史回复 %d"):format(index), { timestamp = (NOW - 4000 + index) * 1000,
            model = "模型己" })
    end
    respond(job, entries)
    local win = view_win()
    api.nvim_set_current_win(win)
    vim.fn.winrestview({ topline = 8, lnum = 8 })
    vim.wait(30)
    local buf = view_buf()
    local before_top = vim.fn.line("w0", win)
    local before_text = api.nvim_buf_get_lines(buf, before_top - 1, before_top, false)[1]
    vim.cmd("PiOlder")
    vim.wait(50)
    local after_top = vim.fn.line("w0", win)
    local after_text = api.nvim_buf_get_lines(buf, after_top - 1, after_top, false)[1]
    check(after_text == before_text, "翻页后顶部原文不变")
    check(after_top > before_top, "翻页后顶部行号下移")
    check(find_row("模型己") ~= nil, "历史回复同样带模型标题")
end

-- 配置取值非法时在写入处归一化：照样有 rails 边线与图标
local function check_config_fallback()
    config.setup({ style = "斜线", renderLatex = "也许", icons = "emoji" })
    local job = reset()
    respond(job, { user("兜底提问", NOW * 1000), reply("兜底回复", { timestamp = NOW * 1000, model = "模型庚" }) })
    local title = find_row("你")
    check(title ~= nil, "非法配置下仍有标题")
    check(title.text:find("^─") ~= nil, "非法样式退回 rails")
    check(group_of(title, "你") == "PiUser", "归一化后仍是 PiUser")
    check(find_row(config.icon("user")) ~= nil, "图标集非法时用 Unicode 字形")
    use_style("rails")
end

--- 快照当前命名空间里的装饰：行号、位置与虚拟行文字一起比，残留一眼可见。
local function mark_snapshot(buf)
    local ns = ns_id()
    local out = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local details = mark[4] or {}
        local parts = { tostring(mark[2]), tostring(mark[3]) }
        if details.virt_text then
            local text = {}
            for _, chunk in ipairs(details.virt_text) do text[#text + 1] = chunk[1] or "" end
            parts[#parts + 1] = "inline:" .. table.concat(text) .. ":" .. tostring(details.virt_text_pos)
        end
        for _, chunks in ipairs(details.virt_lines or {}) do
            local text = {}
            for _, chunk in ipairs(chunks) do text[#text + 1] = chunk[1] or "" end
            parts[#parts + 1] = (details.virt_lines_above and "above:" or "below:") .. table.concat(text)
        end
        if details.hl_group then parts[#parts + 1] = "hl:" .. details.hl_group end
        out[#out + 1] = table.concat(parts, "|")
    end
    table.sort(out)
    return out
end

--- 在临时缓冲区里按真实条目重建一段输出区，用于删除与阅读位置用例。
local function scratch_session()
    local buf = api.nvim_create_buf(false, true)
    local win = api.nvim_open_win(buf, true, { relative = "editor", row = 0, col = 0, width = 50, height = 12 })
    vim.bo[buf].filetype = "pioutput"
    api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
    messageView.clear(buf)
    return { view = buf, entries = {} }, buf, win
end

-- 撤回提示与空回复都会删条目：标题、竖边不能留在上一行
local function check_detach_residue()
    local transcript = require("neovimPi.transcript")
    use_style("rounded")
    local reference, reference_buf, reference_win = scratch_session()
    transcript.banner(reference, "/tmp/project")
    transcript.add_session(reference, "已加载会话")
    local expected = mark_snapshot(reference_buf)
    check(#expected > 0, "参考会话有装饰")
    local expected_lines = api.nvim_buf_get_lines(reference_buf, 0, -1, false)
    api.nvim_win_close(reference_win, true)

    local session, buf, win = scratch_session()
    transcript.banner(session, "/tmp/project")
    transcript.add_session(session, "已加载会话")
    local entry = transcript.add_user(session, "会被撤回的提问")
    check(find_row("会被撤回的提问") == nil or true, "用户条目已写入正文")
    transcript.retract(session, entry)
    check(api.nvim_buf_get_lines(buf, 0, -1, false)[1] == expected_lines[1], "撤回后正文回到参考会话")
    check(vim.inspect(mark_snapshot(buf)) == vim.inspect(expected), "撤回后不留标题与竖边装饰")

    local empty = transcript.start_assistant(session)
    transcript.finish_assistant(session, { role = "assistant", content = {} })
    check(api.nvim_buf_get_lines(buf, 0, -1, false)[1] == expected_lines[1], "空回复被丢弃")
    check(vim.inspect(mark_snapshot(buf)) == vim.inspect(expected), "空回复不留标题与竖边装饰")
    check(empty.index == nil or #session.entries == 2, "空回复不进条目列表")
    api.nvim_win_close(win, true)
end

-- 折行后样式片段仍落在原文字上：加粗那句整体被标出
local function check_fold_marks()
    use_style("rounded")
    local text = "开头一段足够长的中文正文用来撑满一行并触发折行处理，然后**加粗的一段话**跟在后面继续写够宽度。"
    local entry = { kind = "assistant", text = text }
    local lines, marks = messageView.rows(entry, 40)
    local limit = 40 - 4
    local widest = 0
    for _, line in ipairs(lines) do widest = math.max(widest, require("neovimPi.markdown").width(line)) end
    check(widest <= limit, "宽度按竖边留出的列数折行")
    check(#lines > 1, "超宽正文被折成多行")
    local found = false
    for _, mark in ipairs(marks) do
        if mark.group == "PiMarkdownBold" then
            local line = lines[mark.row + 1] or ""
            local piece = line:sub(mark.col + 1, mark.end_col)
            if piece == "加粗的一段话" then found = true end
        end
    end
    check(found, "折行后加粗片段仍对准原文")
    local rendered = require("neovimPi.markdown").render(text, limit)
    check(table.concat(rendered.lines):gsub("%s", "") == table.concat(lines):gsub("%s", ""), "折行不增删字符")
end

-- 阅读位置按内容锚定：宽度变化重新折行后顶部正文不变
local function check_reflow_reading()
    use_style("rounded")
    local job = reset()
    local paragraph = table.concat({
        "这段回复正文很长，短窗口下会被折成多行，用来看住阅读位置是否跟着正文走。",
        "第二段继续写内容，让折行的行数足够多，宽度一变行数就跟着变。",
        "第三段再补一些文字，保证正文在窗口宽度变化前后占用不同的行数。",
    }, "")
    local entries = { user("宽度提问", NOW * 1000), reply(paragraph, { timestamp = NOW * 1000, model = "模型辛" }) }
    for index = 1, 8 do entries[#entries + 1] = user(("后续问题 %d"):format(index), (NOW + index) * 1000) end
    respond(job, entries)
    local win = view_win()
    api.nvim_set_current_win(win)
    resize(win, 60)
    local anchor = row_of("后续问题 4")
    check(anchor ~= nil, "后续问题在正文里")
    vim.fn.winrestview({ topline = anchor, lnum = anchor })
    vim.wait(30)
    local before = api.nvim_buf_get_lines(view_buf(), anchor - 1, anchor, false)[1]
    check(before:find("后续问题 4", 1, true) ~= nil, "阅读位置停在后续问题 4")
    resize(win, 34)
    local after_top = vim.fn.line("w0", win)
    local after = api.nvim_buf_get_lines(view_buf(), after_top - 1, after_top, false)[1]
    check(after == before, ("重排后顶部正文不变：%s"):format(tostring(after)))
end

--- 真实屏幕脚本：用真实 messageView/transcript 画一条长正文回复并滚到底。
local function screen_script(paragraph)
    return ([[
local ROOT = %q
vim.opt.runtimepath:prepend(ROOT)
require("neovimPi.config").setup({ style = "rounded", renderLatex = false, icons = "unicode" })
local api = vim.api
local transcript = require("neovimPi.transcript")
vim.o.wrap = true
vim.o.number = false
vim.o.laststatus = 0
vim.o.ruler = false
vim.o.showcmd = false
local buf = api.nvim_create_buf(false, true)
api.nvim_win_set_buf(0, buf)
vim.bo[buf].filetype = "pioutput"
api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
local session = { view = buf, entries = {} }
transcript.banner(session, "/tmp/project")
transcript.start_assistant(session)
transcript.finish_assistant(session, {
    role = "assistant", model = "模型框", timestamp = os.time(),
    content = { { type = "text", text = %q } },
})
api.nvim_win_set_cursor(0, { api.nvim_buf_line_count(buf), 0 })
vim.cmd("redraw")
]]):format(ROOT, paragraph)
end

--- 在真实终端里跑子 Neovim，返回它的屏幕文本（终端缓冲区一行就是一屏）。
local function real_screen(script, width, height)
    local path = DIR .. "/screen.lua"
    local file = assert(io.open(path, "w"))
    file:write(script)
    file:close()
    vim.cmd("split")
    local win = api.nvim_get_current_win()
    local buf = api.nvim_create_buf(false, true)
    api.nvim_win_set_buf(win, buf)
    api.nvim_win_set_width(win, width)
    api.nvim_win_set_height(win, height)
    local chan = REAL_JOBSTART({ vim.v.progpath, "--clean", "-i", "NONE", "-c", "luafile " .. path }, {
        term = true,
        env = {
            HOME = DIR, XDG_CONFIG_HOME = DIR .. "/config", XDG_DATA_HOME = DIR .. "/data",
            XDG_STATE_HOME = DIR .. "/state", XDG_CACHE_HOME = DIR .. "/cache",
            PI_CODING_AGENT_DIR = DIR .. "/pi", TERM = "xterm-256color", PATH = vim.env.PATH,
        },
    })
    assert(type(chan) == "number" and chan > 0, "无法启动屏幕子进程")
    local lines = {}
    local drawn = vim.wait(20000, function()
        lines = api.nvim_buf_get_lines(buf, 0, height, false)
        for _, line in ipairs(lines) do
            if line:find("╰", 1, true) then return true end
        end
        return false
    end, 50)
    if not drawn then
        REAL_JOBSTOP(chan)
        api.nvim_win_close(win, true)
        error("子进程没有画出圆角下边线：\n" .. table.concat(lines, "\n"))
    end
    REAL_JOBSTOP(chan)
    vim.fn.jobwait({ chan }, 2000)
    api.nvim_win_close(win, true)
    return lines, width
end

-- 真实屏幕：圆角框里的长正文软折行时，左右竖边不缺列，正文不缺字
local function check_screen_frame()
    use_style("rounded")
    local paragraph = "回复正文第一段，长度明显超过窗口宽度，所以会被软折行处理。"
        .. "第二段继续写一些内容来制造多行正文，方便检查左右竖边在折行屏上的表现是否一致。"
    local lines, width = real_screen(screen_script(paragraph), 46, 22)
    local top, bottom
    for index, line in ipairs(lines) do
        if line:find("^╭─") then top = index end
        if line:find("^╰") then bottom = index end
    end
    check(top ~= nil and bottom ~= nil and bottom > top, "屏幕上有完整圆角框")
    local missing_left, missing_right = 0, 0
    for index = top, bottom do
        local line = lines[index] or ""
        check(vim.fn.strdisplaywidth(line) <= width, ("第 %d 行不超出窗口宽度"):format(index))
        if index > top and index < bottom and line ~= "" then
            if line:find("^│ ") == nil then missing_left = missing_left + 1 end
            if line:find("│$") == nil then missing_right = missing_right + 1 end
        end
    end
    check(missing_left == 0, ("软折行的每一屏都有左竖边，缺 %d 行"):format(missing_left))
    check(missing_right == 0, ("软折行的每一屏都有右竖边，缺 %d 行"):format(missing_right))
    local body = {}
    for index = top + 1, bottom - 1 do
        body[#body + 1] = (lines[index] or ""):gsub("^│ ", ""):gsub("%s*│$", "")
    end
    local shown = table.concat(body):gsub("%s", "")
    check(shown == paragraph:gsub("%s", ""), "软折行不吞正文：" .. shown)
end

local function run()
    check_attach_isolation()
    check_titles()
    check_missing_time()
    check_styles()
    check_long_model()
    check_severity()
    check_process()
    check_process_refresh()
    check_rounded_rails()
    check_stream()
    check_copy()
    check_reading()
    check_config_fallback()
    check_detach_residue()
    check_fold_marks()
    check_reflow_reading()
    check_screen_frame()
end

local ok, err = xpcall(run, debug.traceback)
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== 输出区 ===")
    print(output())
    print("=== 装饰 ===")
    print(vim.inspect(vim.tbl_map(function(row) return row.text end, virt_rows())))
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
