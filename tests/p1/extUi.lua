-- 扩展的非对话界面：通知、状态、文本组件、标题与编辑器写入
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 丙"

vim.fn.mkdir(PROJECT .. "/.git", "p")
local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local candidates = require("neovimPi.candidates")
local ui = require("neovimPi.ui")

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
    vim.wait(60)
end

local function window_of(filetype)
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == filetype then return win end
    end
end
local function prompt_win() return window_of("piprompt") end
local function prompt_buf() return api.nvim_win_get_buf(prompt_win()) end
local function view_text()
    local win = window_of("pioutput")
    if not win then return "" end
    return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), "\n")
end
local function draft() return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n") end
local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end
local function statusline(win)
    if not win then return "" end
    return vim.wo[win].statusline
end

local function replies(job)
    local list = {}
    for _, line in ipairs(S.writes[job] or {}) do
        local ok, record = pcall(vim.json.decode, line)
        if ok and type(record) == "table" and record.type == "extension_ui_response" then
            list[#list + 1] = record
        end
    end
    return list
end
local function prompt_count(job) return #stub.of_type(S, job, "prompt") end

local function request(job, record)
    stub.stdout(S, job, stub.record(record))
    vim.wait(80)
end

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    return job
end

local function widget_marks()
    local ns = api.nvim_get_namespaces()["neovimPiWidget"]
    local buf = prompt_win() and prompt_buf()
    if not ns or not buf then return {} end
    return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end

local function mark_lines(mark)
    local details = mark[4] or {}
    local lines = {}
    for _, chunk in ipairs(details.virt_lines or {}) do
        lines[#lines + 1] = chunk[1] and chunk[1][1] or ""
    end
    return lines
end

-- 通知按类型带前缀进输出区，任何非对话请求都不回包
local function check_notify()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "n1", method = "notify", message = "构建完成", notifyType = "info" })
    request(job, { type = "extension_ui_request", id = "n2", method = "notify", message = "有点慢", notifyType = "warning" })
    request(job, { type = "extension_ui_request", id = "n3", method = "notify", message = "失败了", notifyType = "error" })
    request(job, { type = "extension_ui_request", id = "n4", method = "notify", message = "默认级别" })
    local text = view_text()
    check(text:find("[通知] 构建完成", 1, true) ~= nil, "通知显示在输出区")
    check(text:find("[警告] 有点慢", 1, true) ~= nil, "警告通知带警告前缀")
    check(text:find("[扩展错误] 失败了", 1, true) ~= nil, "错误通知带错误前缀")
    check(text:find("[通知] 默认级别", 1, true) ~= nil, "缺少类型时按通知显示")
    check(#replies(job) == 0, "通知不发送答复")
    check(#S.writes[job] > 0, "写出通道只用于普通命令")
end

-- 状态按 key 更新与清除，只保留最新值，并且不动焦点
local function check_status()
    local job = reset()
    local before = api.nvim_get_current_win()
    request(job, { type = "extension_ui_request", id = "s1", method = "setStatus", statusKey = "演示", statusText = "第一步" })
    check(statusline(prompt_win()):find("第一步", 1, true) ~= nil, "状态显示在状态栏")
    check(api.nvim_get_current_win() == before, "状态更新不抢焦点")

    request(job, { type = "extension_ui_request", id = "s2", method = "setStatus", statusKey = "演示", statusText = "第二步" })
    local line = statusline(prompt_win())
    check(line:find("第二步", 1, true) ~= nil, "同 key 更新显示新值")
    check(line:find("第一步", 1, true) == nil, "同 key 不重复累加")

    request(job, { type = "extension_ui_request", id = "s3", method = "setStatus", statusKey = "演示" })
    check(statusline(prompt_win()):find("第二步", 1, true) == nil, "缺省文本清除该状态")

    request(job, { type = "extension_ui_request", id = "s4", method = "setStatus", statusKey = "别的", statusText = "保留" })
    request(job, { type = "extension_ui_request", id = "s5", method = "setStatus", statusKey = "演示", statusText = "回来" })
    local both = statusline(prompt_win())
    check(both:find("保留", 1, true) ~= nil and both:find("回来", 1, true) ~= nil, "不同 key 各自保留")
    check(#replies(job) == 0, "状态更新不发送答复")
end

-- 扩展状态常带 ANSI 颜色码：控制码不能进状态栏，也不能挤掉核心字段
local function check_status_control_codes()
    local job = reset()
    local win = prompt_win()
    api.nvim_win_set_width(win, 68)
    vim.wait(40)
    request(job, {
        type = "extension_ui_request", id = "cc1", method = "setStatus", statusKey = "lsp",
        statusText = "\27[38;5;2mLSP Active: cpp\27[39m",
    })
    local raw = statusline(win)
    check(raw:find("\27", 1, true) == nil, "状态栏里没有 ESC 控制码")
    check(raw:find("LSP Active: cpp", 1, true) ~= nil, "去掉控制码后保留扩展文字")
    local session = candidates.session_for(prompt_buf())
    assert(session ~= nil, "找到会话")
    local parts = ui.status_parts(session)
    check(#parts == 1 and parts[1].text == "LSP Active: cpp", "扩展状态按纯文本保存")
    check(parts[1].priority > 4, "扩展状态优先级排在模型、思考、上下文之后")

    -- 多个扩展按设置顺序排队，后来的优先级更低
    request(job, { type = "extension_ui_request", id = "cc2", method = "setStatus", statusKey = "build", statusText = "编译中" })
    parts = ui.status_parts(session)
    check(#parts == 2 and parts[2].priority > parts[1].priority, "多个扩展按设置顺序排优先级")

    -- 只有控制码的状态等于没有状态，不能留下空字段与分隔符
    request(job, {
        type = "extension_ui_request", id = "cc3", method = "setStatus", statusKey = "empty",
        statusText = "\27[31m\27[39m",
    })
    parts = ui.status_parts(session)
    check(#parts == 2, "控制码清掉后为空的状态不入队")
end

-- 组件按 key 替换、按位置显示、撤销后消失，缓冲区内容保持原样
local function check_widget()
    local job = reset()
    set_draft("原草稿")
    local lines = draft()
    request(job, {
        type = "extension_ui_request", id = "w1", method = "setWidget", widgetKey = "演示",
        widgetLines = { "组件甲", "组件乙" }, widgetPlacement = "aboveEditor",
    })
    local marks = widget_marks()
    check(#marks == 1, "组件挂成一个附件")
    check(vim.inspect(mark_lines(marks[1])) == vim.inspect({ "组件甲", "组件乙" }), "组件显示全部行")
    check(marks[1][4].virt_lines_above == true, "aboveEditor 显示在草稿上方")
    check(draft() == lines, "组件不改动草稿缓冲区")

    request(job, {
        type = "extension_ui_request", id = "w2", method = "setWidget", widgetKey = "演示",
        widgetLines = { "新的组件" },
    })
    marks = widget_marks()
    check(#marks == 1, "同 key 更新不重复挂")
    check(vim.inspect(mark_lines(marks[1])) == vim.inspect({ "新的组件" }), "同 key 更新换成新内容")

    request(job, {
        type = "extension_ui_request", id = "w3", method = "setWidget", widgetKey = "下方",
        widgetLines = { "贴底组件" }, widgetPlacement = "belowEditor",
    })
    marks = widget_marks()
    check(#marks == 2, "不同 key 各自一个组件")
    local below
    for _, mark in ipairs(marks) do
        if mark_lines(mark)[1] == "贴底组件" then below = mark end
    end
    check(below ~= nil and below[4].virt_lines_above == false, "belowEditor 显示在草稿下方")

    request(job, { type = "extension_ui_request", id = "w4", method = "setWidget", widgetKey = "演示" })
    check(#widget_marks() == 1, "撤销一个组件只删自己")
    request(job, { type = "extension_ui_request", id = "w5", method = "setWidget", widgetKey = "下方", widgetLines = {} })
    check(#widget_marks() == 0, "空组件列表也按撤销处理")
    check(draft() == lines, "组件增删都不碰草稿")
    check(#replies(job) == 0, "组件更新不发送答复")
end

-- 标题显示在输出区状态栏，更新替换，空串清除
-- 组件位置跟随草稿行数：增删行、重写、隐藏重开都贴住对应行，撤销不留残留
local function check_widget_follow()
    local job = reset()
    local before_win = api.nvim_get_current_win()

    -- 复审场景：首挂后 setTitle 触发刷新，不能多出一个附件
    request(job, { type = "extension_ui_request", id = "f0", method = "setWidget", widgetKey = "跟", widgetLines = { "跟一行" } })
    check(#widget_marks() == 1, "首挂后只有 1 个附件")
    request(job, { type = "extension_ui_request", id = "f1", method = "setTitle", title = "刷新一次" })
    check(#widget_marks() == 1, "标题刷新不会复制附件")
    check(api.nvim_get_current_win() == before_win, "组件与标题更新不抢焦点")
    request(job, { type = "extension_ui_request", id = "f2", method = "setWidget", widgetKey = "跟" })
    check(#widget_marks() == 0, "撤销后没有残留附件")

    -- 下方组件贴最后一行，并随草稿行数移动
    set_draft("")
    request(job, {
        type = "extension_ui_request", id = "f3", method = "setWidget", widgetKey = "底",
        widgetLines = { "底部组件" }, widgetPlacement = "belowEditor",
    })
    local marks = widget_marks()
    check(#marks == 1 and marks[1][2] == 0, "空草稿时下方组件贴第 0 行")

    request(job, { type = "extension_ui_request", id = "f4", method = "set_editor_text", text = "一\n二\n三" })
    marks = widget_marks()
    check(#marks == 1 and marks[1][2] == 2, "写入三行后下方组件贴末行第 2 行")

    keys("o新行<Esc>")
    marks = widget_marks()
    check(draft():find("新行", 1, true) ~= nil, "草稿确实增加了一行")
    check(#marks == 1 and marks[1][2] == 3, "手动增加一行后组件跟着下移")
    check(draft() ~= "", "组件移动不改动草稿")

    keys("dd")
    marks = widget_marks()
    check(#marks == 1 and marks[1][2] == 2, "删除一行后组件跟着上移")

    -- 重写缓冲区：先清空再整体写入
    set_draft("")
    request(job, { type = "extension_ui_request", id = "f5", method = "set_editor_text", text = "a\nb\nc\nd\ne" })
    marks = widget_marks()
    check(#marks == 1 and marks[1][2] == 4, "重写五行后下方组件贴第 4 行")

    -- 隐藏再重开：位置与数量都保持
    vim.cmd("PiHide")
    vim.cmd("PiChat")
    vim.wait(80)
    marks = widget_marks()
    check(#marks == 1 and marks[1][2] == 4, "隐藏重开后下方组件仍在末行")

    -- 上方组件始终贴第 0 行
    request(job, {
        type = "extension_ui_request", id = "f6", method = "setWidget", widgetKey = "顶",
        widgetLines = { "顶部组件" }, widgetPlacement = "aboveEditor",
    })
    local top
    for _, mark in ipairs(widget_marks()) do
        if mark_lines(mark)[1] == "顶部组件" then top = mark end
    end
    check(top ~= nil and top[2] == 0, "上方组件贴第 0 行")
    keys("Gdd")
    marks = widget_marks()
    check(#marks == 2, "增删行不影响组件数量")
    for _, mark in ipairs(marks) do
        if mark_lines(mark)[1] == "顶部组件" then top = mark end
    end
    check(top[2] == 0, "上方组件不随行数移动")

    -- 两个都撤销，命名空间不留标记
    request(job, { type = "extension_ui_request", id = "f7", method = "setWidget", widgetKey = "底" })
    request(job, { type = "extension_ui_request", id = "f8", method = "setWidget", widgetKey = "顶" })
    check(#widget_marks() == 0, "全部撤销后没有残留标记")
    check(#replies(job) == 0, "组件移动与撤销都不发送答复")
end

-- 整段或单行替换后按实际 extmark 位置核对，缓存行号不可信
local function check_widget_replace()
    local job = reset()
    set_draft("a\nb\nc")
    request(job, {
        type = "extension_ui_request", id = "p1", method = "setWidget", widgetKey = "顶",
        widgetLines = { "顶部组件" }, widgetPlacement = "aboveEditor",
    })
    request(job, {
        type = "extension_ui_request", id = "p2", method = "setWidget", widgetKey = "底",
        widgetLines = { "底部组件" }, widgetPlacement = "belowEditor",
    })
    local function snapshot()
        local list = {}
        for _, mark in ipairs(widget_marks()) do
            list[#list + 1] = { row = mark[2], text = mark_lines(mark)[1] }
        end
        table.sort(list, function(left, right) return left.row < right.row end)
        return list
    end
    local marks = snapshot()
    check(#marks == 2 and marks[1].row == 0 and marks[2].row == 2, "三行草稿时两个附件贴首末行")

    -- 等行数整段替换：extmark 会被 Neovim 自己搬走
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, { "x", "y", "z" })
    vim.wait(150)
    marks = snapshot()
    check(#marks == 2, "整段替换后仍是两个附件")
    check(marks[1].row == 0 and marks[1].text == "顶部组件", "整段替换后上方组件回到第 0 行")
    check(marks[2].row == 2 and marks[2].text == "底部组件", "整段替换后下方组件回到末行")
    check(draft() == "x\ny\nz", "整段替换不改写草稿内容")

    -- 单行替换
    api.nvim_buf_set_lines(prompt_buf(), 1, 2, false, { "Y" })
    vim.wait(150)
    marks = snapshot()
    check(#marks == 2, "单行替换后附件数量不变")
    check(marks[1].row == 0 and marks[2].row == 2, "单行替换后两个附件位置不变")

    -- 增删行后重新贴住末行
    api.nvim_buf_set_lines(prompt_buf(), 0, 1, false, {})
    vim.wait(150)
    marks = snapshot()
    check(#marks == 2 and marks[2].row == 1, "删掉一行后下方组件贴新的末行")
    api.nvim_buf_set_lines(prompt_buf(), 1, 1, false, { "mid" })
    vim.wait(150)
    marks = snapshot()
    check(#marks == 2 and marks[2].row == 2, "插入一行后下方组件贴新的末行")
    check(marks[1].row == 0, "插入行不影响上方组件")

    request(job, { type = "extension_ui_request", id = "p3", method = "setWidget", widgetKey = "顶" })
    request(job, { type = "extension_ui_request", id = "p4", method = "setWidget", widgetKey = "底" })
    check(#widget_marks() == 0, "替换后撤销没有残留附件")
    check(#replies(job) == 0, "替换与撤销都不发送答复")
end

local function check_title()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "t1", method = "setTitle", title = "演示标题" })
    check(statusline(window_of("pioutput")):find("演示标题", 1, true) ~= nil, "标题显示在面板")
    check(statusline(window_of("pioutput")):find("项目 丙", 1, true) ~= nil, "标题不影响项目名")
    request(job, { type = "extension_ui_request", id = "t2", method = "setTitle", title = "新标题" })
    local line = statusline(window_of("pioutput"))
    check(line:find("新标题", 1, true) ~= nil and line:find("演示标题", 1, true) == nil, "标题更新替换旧值")
    request(job, { type = "extension_ui_request", id = "t3", method = "setTitle", title = "" })
    check(statusline(window_of("pioutput")):find("新标题", 1, true) == nil, "空标题清除显示")
    check(#replies(job) == 0, "标题更新不发送答复")
end

-- 空草稿时写入编辑器：可见、不发送、不抢焦点
local function check_editor_text_blank()
    local job = reset()
    local before = api.nvim_get_current_win()
    request(job, { type = "extension_ui_request", id = "e1", method = "set_editor_text", text = "扩展写入第一行\n第二行" })
    check(draft() == "扩展写入第一行\n第二行", "空草稿接收扩展文字")
    check(api.nvim_get_current_win() == before, "写入编辑器不抢焦点")
    check(api.nvim_win_get_cursor(prompt_win())[1] == 2, "光标落在写入内容末尾")
    check(prompt_count(job) == 0, "写入编辑器不自动发送")
    check(#replies(job) == 0, "写入编辑器不发送答复")
    set_draft("")
    request(job, { type = "extension_ui_request", method = "set_editor_text", text = "甲\r\n乙\r\n" })
    check(draft() == "甲\n乙\n", "扩展写入 CRLF 时保留末尾换行且不残留回车")
end

-- 已有草稿时拒绝覆盖，给出可见提示，仍然不发送
local function check_editor_text_existing()
    local job = reset()
    set_draft("原草稿")
    request(job, { type = "extension_ui_request", id = "e2", method = "set_editor_text", text = "扩展文字" })
    check(draft() == "原草稿", "已有草稿不被覆盖")
    check(view_text():find("草稿非空已保留", 1, true) ~= nil, "拒绝覆盖时给出提示")
    check(prompt_count(job) == 0, "拒绝覆盖不自动发送")
    check(#replies(job) == 0, "拒绝覆盖不发送答复")

    -- 撤销草稿后再次写入即可覆盖
    set_draft("")
    request(job, { type = "extension_ui_request", id = "e3", method = "set_editor_text", text = "清空后写入" })
    check(draft() == "清空后写入", "草稿为空时可以写入")
end

-- 两个项目各自记账，互不污染
local function check_isolation()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "i1", method = "setStatus", statusKey = "演示", statusText = "甲项目状态" })
    request(job, { type = "extension_ui_request", id = "i2", method = "setWidget", widgetKey = "演示", widgetLines = { "甲组件" } })
    request(job, { type = "extension_ui_request", id = "i3", method = "setTitle", title = "甲标题" })
    assert(prompt_win() ~= nil, "甲项目面板已显示")
    local session_a = candidates.session_for(prompt_buf())
    assert(session_a ~= nil, "找到甲项目会话")

    local other = DIR .. "/项目 丁"
    vim.fn.mkdir(other .. "/.git", "p")
    vim.cmd("cd " .. vim.fn.fnameescape(other))
    api.nvim_set_current_buf(api.nvim_create_buf(true, false))
    vim.cmd("PiChat")
    local job_b = #S.jobs
    stub.answer_history(S, job_b, {})
    vim.wait(60)
    assert(prompt_win() ~= nil, "乙项目面板已显示")
    local session_b = candidates.session_for(prompt_buf())
    assert(session_b ~= nil, "乙项目面板有会话")
    check(session_b ~= session_a, "乙项目有独立会话")
    check(#ui.status_parts(session_b) == 0, "乙项目没有甲项目的状态")
    check(#widget_marks() == 0, "乙项目没有甲项目的组件")
    check(statusline(window_of("pioutput")):find("甲标题", 1, true) == nil, "乙项目没有甲项目的标题")

    vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
    api.nvim_set_current_buf(api.nvim_create_buf(true, false))
    vim.cmd("PiChat")
    vim.wait(60)
    check(statusline(prompt_win()):find("甲项目状态", 1, true) ~= nil, "回到甲项目状态仍在")
    check(#widget_marks() == 1, "回到甲项目组件仍在")
    check(statusline(window_of("pioutput")):find("甲标题", 1, true) ~= nil, "回到甲项目标题仍在")
end

-- 进程退出后清空状态、组件与标题，历史通知保留
local function check_reset()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "r1", method = "notify", message = "退出前的通知" })
    request(job, { type = "extension_ui_request", id = "r2", method = "setStatus", statusKey = "演示", statusText = "退出前状态" })
    request(job, { type = "extension_ui_request", id = "r3", method = "setWidget", widgetKey = "演示", widgetLines = { "退出前组件" } })
    request(job, { type = "extension_ui_request", id = "r4", method = "setTitle", title = "退出前标题" })
    stub.exit(S, job, 0)
    vim.wait(120)
    local session = candidates.session_for(prompt_buf())
    if session then
        check(#ui.status_parts(session) == 0, "退出后状态清空")
        check(#widget_marks() == 0, "退出后组件清空")
        check(statusline(window_of("pioutput")):find("退出前标题", 1, true) == nil, "退出后标题清空")
    end
    check(view_text():find("退出前的通知", 1, true) ~= nil, "历史通知仍留在输出区")
    check(#replies(job) == 0, "退出过程没有多余答复")
end

local function run()
    check_notify()
    check_status()
    check_status_control_codes()
    check_widget()
    check_widget_follow()
    check_widget_replace()
    check_title()
    check_editor_text_blank()
    check_editor_text_existing()
    check_isolation()
    check_reset()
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
