-- 输入框与多行编辑器：标题、占位、空值、换行、取消、排队与草稿恢复
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 乙"

vim.fn.mkdir(PROJECT .. "/.git", "p")
local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local candidates = require("neovimPi.candidates")

local function prompt_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
    end
end
local function prompt_buf() return api.nvim_win_get_buf(prompt_win()) end
local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end
local function draft() return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n") end
local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
    vim.wait(60)
end

--- 找当前编辑器类窗口：输入框与编辑器各有自己的 filetype。
local function text_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local ft = vim.bo[api.nvim_win_get_buf(win)].filetype
        if ft == "piinput" or ft == "pieditor" then return win end
    end
end
local function text_buf()
    local win = text_win()
    return win and api.nvim_win_get_buf(win)
end
local function text_lines()
    local buf = text_buf()
    if not buf then return {} end
    return api.nvim_buf_get_lines(buf, 0, -1, false)
end
local function text_text() return table.concat(text_lines(), "\n") end

--- 浮窗标题：输入与编辑都写在边框上，用来区分排队中的请求。
local function text_title()
    local win = text_win()
    if not win then return "" end
    local config = api.nvim_win_get_config(win)
    local title = config.title and config.title[1]
    return title and title[1] or ""
end

local function writes(job)
    local list = {}
    for _, line in ipairs(S.writes[job] or {}) do
        local ok, record = pcall(vim.json.decode, line)
        if ok and type(record) == "table" and record.type == "extension_ui_response" then
            list[#list + 1] = record
        end
    end
    return list
end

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

local INPUT = {
    type = "extension_ui_request", id = "input-1", method = "input",
    title = "姓名", placeholder = "输入姓名",
}
local EDITOR = {
    type = "extension_ui_request", id = "editor-1", method = "editor",
    title = "说明", prefill = "第一行\n第二行 中文",
}

-- input：标题在边框，占位在缓冲区上，直接可输入
local function check_input_show()
    local job = reset()
    request(job, INPUT)
    local win = text_win()
    check(win ~= nil, "input 打开独立缓冲区")
    check(vim.bo[text_buf()].filetype == "piinput", "input 使用 piinput 文件类型")
    check(api.nvim_win_get_config(win).title[1][1]:find("姓名", 1, true) ~= nil, "input 显示标题")
    check(vim.b[text_buf()].pi_placeholder == "输入姓名", "input 显示占位提示")
    check(text_text() == "", "input 初始为空")
    keys("i张三")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "input-1" and replies[1].value == "张三", "input 回车提交完整值")
    check(text_win() == nil, "提交后输入框关闭")
end

-- input：空提交是值，取消是取消，两者语义不同
local function check_input_empty_and_cancel()
    local job = reset()
    request(job, INPUT)
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].value == "" and replies[1].cancelled == nil,
        "空输入提交返回空字符串")

    request(job, { type = "extension_ui_request", id = "input-2", method = "input", title = "姓名" })
    keys("<Esc>")
    replies = writes(job)
    check(#replies == 2 and replies[2].cancelled == true and replies[2].value == nil,
        "取消返回 cancelled 而不是空值")

    request(job, { type = "extension_ui_request", id = "input-3", method = "input", title = "姓名" })
    keys("i中断<C-c>")
    replies = writes(job)
    check(#replies == 3 and replies[3].cancelled == true, "插入模式 Ctrl+C 取消")
end

-- editor：预填多行中文原样保留，普通回车换行不提交
local function check_editor_prefill()
    local job = reset()
    request(job, EDITOR)
    check(vim.bo[text_buf()].filetype == "pieditor", "editor 使用 pieditor 文件类型")
    check(vim.inspect(text_lines()) == vim.inspect({ "第一行", "第二行 中文" }), "editor 保留预填中文与换行")
    check(api.nvim_win_get_cursor(text_win())[1] == 2, "editor 光标落在预填末尾")

    keys("Go第三行<CR>第四行<Esc>")
    check(text_win() ~= nil, "普通回车换行不提交")
    check(vim.inspect(text_lines()) == vim.inspect({ "第一行", "第二行 中文", "第三行", "第四行" }),
        "editor 可继续用 Vim 编辑")
    check(#writes(job) == 0, "编辑过程中没有回传")

    keys("<C-s>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].value == "第一行\n第二行 中文\n第三行\n第四行", "editor 提交完整多行文本")
end

-- 连续问答：前一个答案不落到下一个输入框
local function check_sequence()
    local job = reset()
    request(job, INPUT)
    keys("i一")
    keys("<CR>")
    request(job, { type = "extension_ui_request", id = "input-2", method = "input", title = "第二问" })
    check(text_text() == "", "下一问从空内容开始")
    keys("<Esc>")
    request(job, EDITOR)
    check(vim.inspect(text_lines()) == vim.inspect({ "第一行", "第二行 中文" }), "下一问不带上一个值")
    keys("<C-s>")
    local replies = writes(job)
    check(#replies == 3 and replies[1].value == "一" and replies[2].id == "input-2"
        and replies[3].value == "第一行\n第二行 中文", "各问答案各自回传")
end

-- 隐藏面板后重新打开：已输入内容保留，可继续编辑提交
local function check_hidden_keeps_text()
    local job = reset()
    request(job, EDITOR)
    keys("Go草稿行<Esc>")
    vim.cmd("PiHide")
    check(text_win() == nil, "隐藏面板时编辑窗口收起")
    vim.cmd("PiDialog")
    check(text_win() ~= nil, ":PiDialog 重新打开编辑器")
    check(vim.inspect(text_lines()) == vim.inspect({ "第一行", "第二行 中文", "草稿行" }),
        "重新打开保留已输入内容")
    keys("<C-s>")
    check(writes(job)[1].value == "第一行\n第二行 中文\n草稿行", "重新打开后提交完整内容")
end

-- 限时请求：到期撤销界面，不答复，也不影响下一题
local function check_expire()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "input-t", method = "input", title = "限时", timeout = 100 })
    keys("i半截文字")
    vim.wait(250)
    check(text_win() == nil, "到期后输入框撤销")
    check(#writes(job) == 0, "到期不答复")
    request(job, { type = "extension_ui_request", id = "input-next", method = "input", title = "下一问" })
    check(text_text() == "", "过期内容不会带到下一题")
    keys("<CR>")
    check(writes(job)[1].id == "input-next", "下一题正常答复")
end

-- 进程退出：窗口随手消失，没有悬挂的答复
local function check_exit()
    local job = reset()
    request(job, EDITOR)
    keys("Go写完再退出<Esc>")
    stub.exit(S, job, 0)
    vim.wait(120)
    check(text_win() == nil, "进程退出后编辑窗口消失")
    check(#writes(job) == 0, "退出后不再答复")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(60)
    request(next_job, INPUT)
    check(text_win() ~= nil, "重启后还能正常问答")
end

-- 问答不改提示草稿，结束后焦点与光标回到原处
local function check_draft_restore()
    local job = reset()
    set_draft("原草稿")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 1 })
    vim.wait(60)
    local saved_cursor = api.nvim_win_get_cursor(prompt_win())
    request(job, INPUT)
    keys("i答案")
    keys("<CR>")
    check(api.nvim_get_current_win() == prompt_win(), "提交后焦点回到提示输入框")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect(saved_cursor), "提交后光标回到原位置")
    check(draft() == "原草稿", "问答不改原草稿")
end

local function placeholder_shown()
    local buf = text_buf()
    local ns = api.nvim_get_namespaces()["neovimPiDialog"]
    if not buf or not ns then return false end
    return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0
end

-- 重开已有文字的输入：占位不能让位给 overlay，内容清空后才显示
local function check_placeholder_hidden()
    local job = reset()
    request(job, INPUT)
    keys("i已有文字<Esc>")
    vim.cmd("PiHide")
    vim.cmd("PiDialog")
    check(text_text() == "已有文字", "重开保留已输入文字")
    check(vim.b[text_buf()].pi_placeholder == nil, "重开有文字的输入不显示占位")
    check(not placeholder_shown(), "占位 overlay 不遮挡已有文字")
    api.nvim_buf_set_lines(text_buf(), 0, -1, false, { "" })
    -- 面板此时已隐藏，先显示再收起，浮窗才会真正关闭并保存空白内容
    vim.cmd("PiChat")
    vim.cmd("PiHide")
    vim.cmd("PiDialog")
    check(vim.b[text_buf()].pi_placeholder == "输入姓名", "内容清空后重新打开显示占位")
    check(placeholder_shown(), "空内容时占位可见")
    keys("<Esc>")
end

--- 在目录下用一个没有项目标记的普通缓冲区开会话。
local function open_project(dir)
    vim.cmd("cd " .. vim.fn.fnameescape(dir))
    api.nvim_set_current_buf(api.nvim_create_buf(true, false))
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(60)
    return job
end

-- 换工作目录后，从浮动窗口执行命令仍作用在发起请求的项目上
local function check_project_binding()
    local other = DIR .. "/另一个项目"
    vim.fn.mkdir(other .. "/.git", "p")
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, INPUT)
    check(vim.b[text_buf()].piRoot == session.root, "弹窗缓冲区带着所属项目")
    vim.cmd("cd " .. vim.fn.fnameescape(other))
    vim.cmd("PiHide")
    check(text_win() == nil, "换目录后 PiHide 关闭发起请求的弹窗")
    check(prompt_win() == nil, "发起请求的面板确实收起")
    vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
end

-- 从浮窗执行 PiQuit：只结束所属项目，另一个项目的会话与窗口保持
local function check_quit_isolation()
    local other = DIR .. "/另一个项目"
    vim.fn.mkdir(other .. "/.git", "p")
    pcall(vim.cmd, "PiQuit")
    local other_job = open_project(other)
    local job = open_project(PROJECT)
    request(job, INPUT)
    vim.cmd("cd " .. vim.fn.fnameescape(other))
    vim.cmd("PiQuit")
    vim.wait(80)
    check(S.stopped[job] == true, "PiQuit 结束发起请求的会话")
    check(S.stopped[other_job] == nil, "另一个项目的会话不受影响")
    check(text_win() == nil, "结束后弹窗关闭")
    pcall(vim.cmd, "PiQuit")
    vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
end

-- 面板隐藏后收到 input：PiDialog 打开，再 PiHide 必须收起浮窗，请求与编辑都保留
local function check_hide_after_dialog()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    vim.cmd("PiHide")
    request(job, { type = "extension_ui_request", id = "hide-input", method = "input", title = "名字", placeholder = "姓名" })
    check(text_win() == nil, "面板隐藏时只提示，不弹窗")
    vim.cmd("PiDialog")
    check(text_win() ~= nil, ":PiDialog 打开隐藏面板里的输入请求")
    keys("i已输入文字<Esc>")
    check(text_text() == "已输入文字", "输入内容进入浮窗缓冲区")

    vim.cmd("PiHide")
    check(text_win() == nil, "面板已隐藏时 PiHide 仍能收起浮窗")
    check(session.dialog.current ~= nil and session.dialog.current.state == "pending", "收起后请求仍在等待")
    check(#writes(job) == 0, "收起浮窗不误答复")

    vim.cmd("PiDialog")
    check(text_win() ~= nil, "再次 :PiDialog 可以继续这个请求")
    check(text_text() == "已输入文字", "收起后编辑内容保留")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].value == "已输入文字", "继续后只答复一次且内容正确")

    -- 隐藏不会重置期限：到期后 :PiDialog 不再打开
    job = reset()
    session = candidates.session_for(prompt_buf())
    vim.cmd("PiHide")
    request(job, { type = "extension_ui_request", id = "hide-timeout", method = "input", title = "限时", timeout = 250 })
    vim.cmd("PiDialog")
    check(text_win() ~= nil, "限时请求先正常打开")
    vim.cmd("PiHide")
    vim.wait(320)
    vim.cmd("PiDialog")
    check(text_win() == nil, "经 PiHide 后期限照常到达，不再打开")
    check(#writes(job) == 0, "到期不补发答复")
end

-- 打开 A 的弹窗后切到普通窗口和项目 B：A 的浮窗必须收起，且不影响 B 焦点
local function check_switch_closes_dialog()
    local other = DIR .. "/项目 庚"
    vim.fn.mkdir(other .. "/.git", "p")
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    vim.cmd("PiHide")
    request(job, { type = "extension_ui_request", id = "switch-input", method = "input", title = "名字" })
    vim.cmd("PiDialog")
    keys("i切换前输入<Esc>")
    check(text_win() ~= nil, "A 的输入浮窗已打开")

    -- 用户先切到普通窗口，再打开另一个项目
    vim.cmd("wincmd p")
    local job_b = open_project(other)
    check(text_win() == nil, "切到项目 B 后 A 的浮窗收起")
    check(#writes(job) == 0, "切项目不会误答复 A 的请求")
    local focus = prompt_win()
    check(focus ~= nil and vim.b[prompt_buf()].piRoot == vim.uv.fs_realpath(other), "焦点在项目 B 的输入框")
    check(session.dialog.current ~= nil and session.dialog.current.state == "pending", "A 的请求仍在等待")

    -- 回到 A：请求、内容与期限都还在，答复只发一次
    local jobs_before = #S.jobs
    open_project(PROJECT)
    check(#S.jobs == jobs_before, "回到 A 复用原来的进程")
    vim.cmd("PiDialog")
    check(text_win() ~= nil, "回到 A 可以继续打开该请求")
    check(text_text() == "切换前输入", "切项目后编辑内容保留")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].value == "切换前输入", "回到 A 只答复一次")
    check(#writes(job_b) == 0, "项目 B 没有被写入多余回包")
end

-- 隐藏后重开：当前输入保留，队列里的下一问不丢失、不串内容
local function check_hidden_reopen_queue()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "hq-editor", method = "editor", title = "第一问", prefill = "甲" })
    keys("Go甲行<Esc>")
    request(job, { type = "extension_ui_request", id = "hq-input", method = "input", title = "第二问" })
    vim.cmd("PiHide")
    check(text_win() == nil, "PiHide 收起当前编辑浮窗")
    check(session.dialog.current ~= nil and session.dialog.current.id == "hq-editor", "收起后当前仍是第一问")
    vim.cmd("PiDialog")
    check(vim.inspect(text_lines()) == vim.inspect({ "甲", "甲行" }), "重开后保留第一问的输入")
    keys("<C-s>")
    check(#writes(job) == 1 and writes(job)[1].id == "hq-editor", "第一问只答复一次")
    check(text_win() == nil, "面板隐藏时不自动弹出第二问")
    check(session.dialog.current ~= nil and session.dialog.current.id == "hq-input", "第二问留在队列里等待")
    vim.cmd("PiDialog")
    check(text_title():find("第二问", 1, true) ~= nil, ":PiDialog 继续打开第二问")
    check(text_text() == "", "第二问不带上第一问的内容")
    keys("i乙<CR>")
    local replies = writes(job)
    check(#replies == 2 and replies[2].id == "hq-input" and replies[2].value == "乙", "第二问正常答复")
end

-- 队列到期：排队中的限时输入过期即丢出队列，不妨碍当前输入
local function check_queue_expiry()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "qe-now", method = "input", title = "前台输入" })
    keys("i前台文字")
    request(job, { type = "extension_ui_request", id = "qe-gone", method = "input", title = "排队到期", timeout = 100 })
    request(job, { type = "extension_ui_request", id = "qe-next", method = "input", title = "排队下一问" })
    vim.wait(250)
    check(text_win() ~= nil and text_text() == "前台文字", "排队请求到期不影响当前输入")
    keys("<CR>")
    vim.wait(120)
    check(text_win() ~= nil, "跳过到期请求后展示下一问")
    check(text_title():find("排队下一问", 1, true) ~= nil, "展示的是未到期的那一问")
    check(text_text() == "", "到期请求的内容不会带到下一问")
    keys("<CR>")
    vim.wait(80)
    local replies = writes(job)
    check(#replies == 2 and replies[1].id == "qe-now" and replies[2].id == "qe-next", "到期请求不答复，其余各答一次")
    check(session.dialog.current == nil and #session.dialog.queue == 0, "答完后队列与当前请求都清空")
end

-- 旧窗口回调：已答复或已换进程的输入框不再影响新窗口
local function check_stale_callbacks()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "stale-a", method = "input", title = "甲输入" })
    local stale_submit = vim.fn.maparg("<C-s>", "n", false, true).callback
    local stale_cancel = vim.fn.maparg("<Esc>", "n", false, true).callback
    check(type(stale_submit) == "function" and type(stale_cancel) == "function", "找到旧输入框的提交与取消映射")
    keys("i甲文字<CR>")
    check(#writes(job) == 1, "旧请求先被答复")
    request(job, { type = "extension_ui_request", id = "stale-b", method = "input", title = "乙输入" })
    keys("i乙文字<Esc>")
    stale_submit()
    stale_cancel()
    vim.wait(60)
    check(text_win() ~= nil, "旧窗口回调不关闭新编辑框")
    check(text_text() == "乙文字", "旧窗口回调不改动新内容")
    check(#writes(job) == 1, "旧窗口回调不答复新请求")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 2 and replies[2].id == "stale-b" and replies[2].value == "乙文字", "新请求照常答复一次")

    -- 换进程：旧输入框的回调属于旧进程
    request(job, { type = "extension_ui_request", id = "stale-c", method = "input", title = "旧进程输入" })
    local stale_old = vim.fn.maparg("<C-s>", "n", false, true).callback
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(60)
    request(next_job, { type = "extension_ui_request", id = "stale-d", method = "input", title = "新进程输入" })
    keys("i新文字<Esc>")
    stale_old()
    vim.wait(60)
    check(text_win() ~= nil and text_text() == "新文字", "旧进程回调不影响新输入框")
    check(#writes(next_job) == 0, "旧进程回调不向新进程答复")
    keys("<CR>")
    check(#writes(next_job) == 1 and writes(next_job)[1].id == "stale-d", "新进程照常答复一次")
end

-- 项目隔离：每个项目只展示、答复并保留自己的输入
local function check_project_isolation()
    local other = DIR .. "/项目 辛"
    vim.fn.mkdir(other .. "/.git", "p")
    pcall(vim.cmd, "PiQuit")
    local job = open_project(PROJECT)
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "iso-input-a", method = "input", title = "甲的名字" })
    keys("i甲的答案<Esc>")

    -- 用户先离开浮窗，再在另一个项目的缓冲区里开会话
    vim.cmd("wincmd p")
    local job_b = open_project(other)
    check(text_win() == nil, "切到另一个项目后甲的输入浮窗收起")
    check(#writes(job) == 0, "切项目不答复甲的请求")
    request(job_b, { type = "extension_ui_request", id = "iso-input-b", method = "input", title = "乙的名字" })
    check(text_text() == "", "另一个项目的输入框从空开始")
    keys("i乙的答案<CR>")
    check(#writes(job) == 0, "乙的答复不写到甲")
    local replies_b = writes(job_b)
    check(#replies_b == 1 and replies_b[1].id == "iso-input-b" and replies_b[1].value == "乙的答案", "乙只答复自己的请求")

    local jobs_before = #S.jobs
    open_project(PROJECT)
    check(#S.jobs == jobs_before, "回到甲复用原进程")
    check(session.dialog.current ~= nil and session.dialog.current.state == "pending", "甲的请求仍在等待")
    vim.cmd("PiDialog")
    check(text_text() == "甲的答案", "回到甲保留切走前的输入")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "iso-input-a" and replies[1].value == "甲的答案", "甲只答复自己的请求一次")
    check(#writes(job_b) == 1, "甲的答复不影响乙")
    pcall(vim.cmd, "PiQuit")
end

-- 浮窗里直接换缓冲区时，Neovim 正在擦除旧内容，插件只取消旧请求。
local function check_replace_buffer()
    local job = reset()
    set_draft("保留提示")
    request(job, INPUT)
    local win = text_win()
    local replacement = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(replacement)
    vim.wait(60)
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == INPUT.id and replies[1].cancelled,
        "换缓冲区只取消原请求一次")
    check(api.nvim_win_get_buf(win) == replacement, "替换后的缓冲区仍可用")
    check(draft() == "保留提示", "替换弹窗缓冲区不改提示草稿")
    api.nvim_win_close(win, true)
    api.nvim_buf_delete(replacement, { force = true })
    request(job, EDITOR)
    keys("<C-s>")
    check(#writes(job) == 2 and writes(job)[2].value == EDITOR.prefill, "后续请求正常提交")
end

local function run()
    check_input_show()
    check_input_empty_and_cancel()
    check_editor_prefill()
    check_sequence()
    check_hidden_keeps_text()
    check_expire()
    check_exit()
    check_placeholder_hidden()
    check_project_binding()
    check_quit_isolation()
    check_hide_after_dialog()
    check_switch_closes_dialog()
    check_hidden_reopen_queue()
    check_queue_expiry()
    check_stale_callbacks()
    check_project_isolation()
    check_draft_restore()
    check_replace_buffer()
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
