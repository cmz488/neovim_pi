-- 扩展原生弹窗：select/confirm 的键盘应答、取消、排队与过期撤销
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 甲"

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
local function draft() return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n") end
local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end
local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
    vim.wait(60)
end

local function dialog_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "pidialog" then return win end
    end
end
local function dialog_text()
    local win = dialog_win()
    if not win then return "" end
    return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), "\n")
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

local SELECT = {
    type = "extension_ui_request", id = "req-1", method = "select",
    title = "允许危险命令？", options = { "允许", "阻止" },
}
local CONFIRM = {
    type = "extension_ui_request", id = "req-2", method = "confirm",
    title = "清空会话？", message = "全部消息将丢失。",
}

-- select：显示标题与全部选项，返回所选原文
local function check_select()
    local job = reset()
    set_draft("待发送草稿")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 3 })
    vim.wait(60)
    local saved_cursor = api.nvim_win_get_cursor(prompt_win())
    request(job, SELECT)
    local text = dialog_text()
    check(text:find("允许危险命令？", 1, true) ~= nil, "select 显示标题")
    check(text:find("允许", 1, true) ~= nil and text:find("阻止", 1, true) ~= nil, "select 显示全部选项")
    keys("j")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "req-1", "select 只答复一次并带请求 ID")
    check(replies[1].value == "阻止", "select 返回所选选项原文")
    check(dialog_win() == nil, "答复后弹窗关闭")
    check(api.nvim_get_current_win() == prompt_win(), "答复后焦点回到提示输入框")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect(saved_cursor),
        "答复后光标回到原位置")
    check(draft() == "待发送草稿", "答复不改动草稿")
end

-- confirm：确认与拒绝分别返回布尔值
local function check_confirm()
    local job = reset()
    request(job, CONFIRM)
    local text = dialog_text()
    check(text:find("清空会话？", 1, true) ~= nil and text:find("全部消息将丢失。", 1, true) ~= nil,
        "confirm 显示标题与消息")
    keys("y")
    local replies = writes(job)
    check(#replies == 1 and replies[1].confirmed == true, "确认返回 true")

    request(job, { type = "extension_ui_request", id = "req-3", method = "confirm", title = "继续？" })
    keys("n")
    replies = writes(job)
    check(#replies == 2 and replies[2].confirmed == false, "拒绝返回 false")
end

-- 主动关闭按取消处理，每个请求最多答复一次
local function check_cancel()
    local job = reset()
    request(job, SELECT)
    keys("q")
    local replies = writes(job)
    check(#replies == 1 and replies[1].cancelled == true, "按 q 取消并答复 cancelled")

    request(job, { type = "extension_ui_request", id = "req-4", method = "confirm", title = "关闭？" })
    vim.cmd("close")
    vim.wait(60)
    replies = writes(job)
    check(#replies == 2 and replies[2].cancelled == true, ":close 关闭弹窗按取消处理")

    -- 一次按键只答一题：连按两个回车也只产生一次答复
    request(job, { type = "extension_ui_request", id = "req-5", method = "select", title = "允许危险命令？", options = { "允许", "阻止" } })
    keys("<CR><CR>")
    replies = writes(job)
    check(#replies == 3 and replies[3].id == "req-5", "连按回车仍只答复一次")
end

-- 连续请求依次展示
local function check_queue()
    local job = reset()
    stub.stdout(S, job, stub.record(SELECT) .. stub.record(CONFIRM))
    vim.wait(120)
    check(dialog_text():find("允许危险命令？", 1, true) ~= nil, "先展示第一个请求")
    check(dialog_text():find("清空会话？", 1, true) == nil, "第二个请求排队等待")
    keys("j")
    keys("<CR>")
    vim.wait(120)
    check(dialog_text():find("清空会话？", 1, true) ~= nil, "答复后展示排队中的第二个请求")
    keys("y")
    vim.wait(80)
    local replies = writes(job)
    check(#replies == 2, "两个请求各答复一次")
    check(replies[1].value == "阻止" and replies[2].confirmed == true, "答复按请求 ID 对应")
end

-- 超时撤掉过期界面，不答复；迟到操作不影响下一题
local function check_timeout()
    local job = reset()
    request(job, {
        type = "extension_ui_request", id = "req-timeout", method = "select",
        title = "限时选择", options = { "甲", "乙" }, timeout = 100,
    })
    check(dialog_win() ~= nil, "超时前弹窗可见")
    vim.wait(300)
    check(dialog_win() == nil, "超时后弹窗撤销")
    check(#writes(job) == 0, "超时由 pi 收尾，客户端不再答复")

    request(job, { type = "extension_ui_request", id = "req-next", method = "confirm", title = "下一题" })
    check(dialog_win() ~= nil, "后面的请求正常展示")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "req-next" and replies[1].confirmed == true,
        "迟到操作不会答复已超时的请求")

    -- 面板隐藏期间仍然按超时撤销，:PiDialog 不再打开过期请求
    vim.cmd("PiHide")
    request(job, {
        type = "extension_ui_request", id = "req-hidden-timeout", method = "confirm",
        title = "隐藏时超时", timeout = 100,
    })
    vim.wait(300)
    vim.cmd("PiDialog")
    check(dialog_win() == nil, "隐藏期间的超时请求不再打开")
    check(vim.fn.execute("messages"):find("没有待处理的请求", 1, true) ~= nil, "隐藏超时后没有待处理请求")
end

-- 断线或会话切换撤销过期界面
local function check_disconnect()
    local job = reset()
    request(job, SELECT)
    check(dialog_win() ~= nil, "断线前弹窗可见")
    stub.exit(S, job, 0)
    vim.wait(120)
    check(dialog_win() == nil, "进程退出后弹窗撤销")
    check(#writes(job) == 0, "断线后不再向旧进程答复")

    local next_job = reset()
    request(next_job, CONFIRM)
    check(dialog_win() ~= nil, "新会话的请求正常展示")
    keys("n")
    check(#writes(next_job) == 1 and writes(next_job)[1].confirmed == false, "新会话按自己的请求 ID 答复")
end

-- 隐藏面板时提示待处理，:PiDialog 打开并恢复焦点、光标和草稿
local function check_hidden()
    local job = reset()
    set_draft("草稿一行\n草稿二行")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 2, 3 })
    vim.wait(60)
    local session = candidates.session_for(prompt_buf())
    assert(session ~= nil, "找不到面板会话")
    vim.cmd("PiHide")
    request(job, CONFIRM)
    check(dialog_win() == nil, "隐藏面板时不弹窗")
    check(vim.fn.execute("messages"):find("等待确认", 1, true) ~= nil, "隐藏时提示有待处理请求")

    local before_dialog = api.nvim_get_current_win()
    vim.cmd("PiDialog")
    check(dialog_win() ~= nil, ":PiDialog 打开待处理弹窗")
    keys("y")
    check(dialog_win() == nil, "答复后弹窗关闭")
    check(api.nvim_get_current_win() == before_dialog, "答复后焦点回到打开前的窗口")
    check(table.concat(api.nvim_buf_get_lines(session.prompt, 0, -1, false), "\n") == "草稿一行\n草稿二行",
        "弹窗不改动草稿")
end

-- 历史载入期间直接弹窗，不排进历史队列；期限照样从收到时算
local function check_during_history()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    request(job, CONFIRM)
    check(dialog_win() ~= nil, "历史载入期间直接弹窗")
    check(dialog_text():find("清空会话？", 1, true) ~= nil, "载入期间的请求内容完整")
    keys("n")
    local replies = writes(job)
    check(#replies == 1 and replies[1].confirmed == false, "载入期间的答复正常回传")
    stub.answer_history(S, job, {})
    vim.wait(120)

    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    job = #S.jobs
    request(job, {
        type = "extension_ui_request", id = "hist-timeout", method = "confirm",
        title = "载入中超时", timeout = 100,
    })
    check(dialog_win() ~= nil, "载入中的限时请求照样展示")
    vim.wait(220)
    check(dialog_win() == nil, "载入中到期即撤销")
    stub.answer_history(S, job, {})
    vim.wait(150)
    check(dialog_win() == nil, "历史载入结束后不补放过期请求")
    check(#writes(job) == 0, "载入中过期的请求不答复")
end

-- 期限从收到请求起算：排队等待不重置，过期请求跳过且不答复
local function check_deadline()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "dlg-a", method = "select", title = "A 选择", options = { "甲", "乙" } })
    request(job, { type = "extension_ui_request", id = "dlg-b", method = "confirm", title = "B 确认", timeout = 500 })
    check(dialog_text():find("A 选择", 1, true) ~= nil, "A 先展示")
    check(dialog_text():find("B 确认", 1, true) == nil, "B 在队列里等待")
    vim.wait(650)
    check(dialog_text():find("A 选择", 1, true) ~= nil, "等待期间 A 仍是当前弹窗")
    keys("<CR>")
    vim.wait(150)
    check(dialog_win() == nil, "过期 B 被跳过、不弹出")

    -- 同 ID 重投不再弹窗，也不再答复
    request(job, { type = "extension_ui_request", id = "dlg-a", method = "select", title = "A 选择", options = { "甲", "乙" } })
    check(dialog_win() == nil, "重投同 ID 不重新弹出")

    request(job, { type = "extension_ui_request", id = "dlg-c", method = "select", title = "C 选择", options = { "丙", "丁" } })
    check(dialog_text():find("C 选择", 1, true) ~= nil, "跳过过期 B 后 C 正常展示")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 2, "只答复 A 与 C")
    check(replies[1].id == "dlg-a" and replies[2].id == "dlg-c", "旧回调不影响 C")
end

-- 事件循环没跑到计时器时，答复前仍按真实时钟拒绝过期请求
local function check_stale_clock()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "late-confirm", method = "confirm", title = "迟到确认", timeout = 250 })
    check(dialog_win() ~= nil, "限时确认先展示")
    request(job, { type = "extension_ui_request", id = "after-late", method = "confirm", title = "下一题" })
    local callback = vim.fn.maparg("y", "n", false, true).callback
    check(type(callback) == "function", "找到确认键映射")

    -- 阻塞事件循环：到期计时器还没被调度，uv.now() 也停在旧值
    vim.uv.sleep(300)
    vim.uv.update_time()
    callback()
    check(#writes(job) == 0, "计时器未调度时也不答复过期请求")
    vim.wait(150)
    check(dialog_text():find("下一题", 1, true) ~= nil, "过期收尾后正常推进下一题")

    -- 再次触发同一回调不会重复收尾或答复
    pcall(callback)
    check(#writes(job) == 0, "重复触发过期回调不再答复")
    keys("y")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "after-late", "只有下一题被答复")
end

-- 同一进程内按 ID 去重：展示中、排队、已答复、已超时都只处理一次
local function check_dedupe()
    local job = reset()
    request(job, SELECT)
    request(job, SELECT)
    check(dialog_text():find("允许危险命令？", 1, true) ~= nil, "重复请求只保留一个弹窗")
    keys("<CR>")
    check(#writes(job) == 1, "展示中的重复请求只答复一次")

    request(job, SELECT)
    check(dialog_win() == nil, "已答复的重复请求不再弹出")
    check(#writes(job) == 1, "已答复的重复请求不再回传")

    request(job, { type = "extension_ui_request", id = "dedupe-a", method = "confirm", title = "先出现" })
    request(job, { type = "extension_ui_request", id = "dedupe-b", method = "confirm", title = "排队一次" })
    request(job, { type = "extension_ui_request", id = "dedupe-b", method = "confirm", title = "排队一次" })
    keys("y")
    vim.wait(120)
    check(dialog_text():find("排队一次", 1, true) ~= nil, "排队中的重复请求只留一个")
    keys("n")
    vim.wait(80)
    local replies = writes(job)
    check(#replies == 3 and replies[2].id == "dedupe-a" and replies[3].id == "dedupe-b",
        "排队中的重复请求只答复一次")

    request(job, { type = "extension_ui_request", id = "dedupe-t", method = "confirm", title = "会超时", timeout = 100 })
    vim.wait(220)
    request(job, { type = "extension_ui_request", id = "dedupe-t", method = "confirm", title = "会超时", timeout = 100 })
    check(dialog_win() == nil, "已超时的重复请求不再弹出")
    check(#writes(job) == 3, "已超时的重复请求不再回传")

    -- 重启进程后同一 ID 可以复用
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(80)
    request(next_job, SELECT)
    check(dialog_text():find("允许危险命令？", 1, true) ~= nil, "重启后同一 ID 可以复用")
    keys("<CR>")
    check(#writes(next_job) == 1, "重启后的复用请求正常答复")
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

local function transcript_text(session)
    if not session.view or not api.nvim_buf_is_valid(session.view) then return "" end
    return table.concat(api.nvim_buf_get_lines(session.view, 0, -1, false), "\n")
end

-- 隐藏后重开：请求还在，选择位置与排队顺序都不变
local function check_hidden_reopen()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "reopen-a", method = "select", title = "重开选择", options = { "甲", "乙", "丙" } })
    keys("j")
    vim.cmd("PiHide")
    check(dialog_win() == nil, "PiHide 收起选择弹窗")
    check(session.dialog.current ~= nil and session.dialog.current.state == "pending", "收起后请求仍在等待")
    check(#writes(job) == 0, "收起弹窗不答复")
    vim.cmd("PiDialog")
    check(dialog_text():find("重开选择", 1, true) ~= nil, "重开后仍是同一个请求")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].value == "乙", "重开后保留收起前选中的选项")

    -- 队列里的请求在面板隐藏时只等待，:PiDialog 每次打开一个
    request(job, { type = "extension_ui_request", id = "reopen-b", method = "confirm", title = "第二题" })
    request(job, { type = "extension_ui_request", id = "reopen-c", method = "confirm", title = "第三题" })
    vim.cmd("PiHide")
    vim.cmd("PiDialog")
    check(dialog_text():find("第二题", 1, true) ~= nil, "重开先展示队列里的第二题")
    keys("n")
    vim.wait(80)
    check(dialog_win() == nil, "面板隐藏时答完不自动弹出第三题")
    check(session.dialog.current ~= nil and session.dialog.current.id == "reopen-c", "第三题留在队列里等待")
    vim.cmd("PiDialog")
    check(dialog_text():find("第三题", 1, true) ~= nil, ":PiDialog 继续打开第三题")
    keys("y")
    replies = writes(job)
    check(#replies == 3 and replies[2].id == "reopen-b" and replies[3].id == "reopen-c", "重开后各答复一次")
end

-- 队列到期：排队中的限时请求到期即丢出队列，不影响当前弹窗
local function check_queue_expiry()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "qe-a", method = "select", title = "排队甲", options = { "一", "二" } })
    request(job, { type = "extension_ui_request", id = "qe-b", method = "confirm", title = "排队乙", timeout = 100 })
    request(job, { type = "extension_ui_request", id = "qe-c", method = "confirm", title = "排队丙" })
    check(dialog_text():find("排队甲", 1, true) ~= nil, "排队甲先展示")
    check(dialog_text():find("排队乙", 1, true) == nil, "排队乙在队列里等待")
    vim.wait(250)
    check(dialog_text():find("排队甲", 1, true) ~= nil, "排队请求到期不影响当前弹窗")
    keys("<CR>")
    vim.wait(120)
    check(dialog_text():find("排队丙", 1, true) ~= nil, "跳过到期请求后展示排队丙")
    check(dialog_text():find("排队乙", 1, true) == nil, "到期的排队请求不再弹出")
    keys("y")
    vim.wait(80)
    local replies = writes(job)
    check(#replies == 2 and replies[1].id == "qe-a" and replies[2].id == "qe-c", "到期请求不答复，其余各答一次")
    check(session.dialog.current == nil and #session.dialog.queue == 0, "答完后队列与当前请求都清空")

    -- 隐藏期间队列里的请求到期，:PiDialog 只打开还在等待的那个
    request(job, { type = "extension_ui_request", id = "qe-d", method = "select", title = "前台请求", options = { "一" } })
    vim.cmd("PiHide")
    request(job, { type = "extension_ui_request", id = "qe-e", method = "confirm", title = "暗队到期", timeout = 100 })
    vim.wait(250)
    vim.cmd("PiDialog")
    check(dialog_text():find("前台请求", 1, true) ~= nil, ":PiDialog 只打开仍在等待的请求")
    keys("<CR>")
    vim.wait(80)
    check(dialog_win() == nil, "隐藏期间到期的队列请求不再补放")
    check(#writes(job) == 3, "隐藏期间的到期请求不答复")
end

-- 旧窗口回调：已答复、已换进程的窗口不再影响当前弹窗
local function check_stale_callbacks()
    local job = reset()
    request(job, { type = "extension_ui_request", id = "stale-a", method = "select", title = "旧选择", options = { "一", "二" } })
    local stale_cancel = vim.fn.maparg("q", "n", false, true).callback
    check(type(stale_cancel) == "function", "找到旧窗口的取消映射")
    keys("<CR>")
    check(#writes(job) == 1, "旧请求先被答复")
    request(job, { type = "extension_ui_request", id = "stale-b", method = "confirm", title = "新确认" })
    check(dialog_text():find("新确认", 1, true) ~= nil, "新请求正常展示")
    stale_cancel()
    vim.wait(60)
    check(dialog_text():find("新确认", 1, true) ~= nil, "旧窗口回调不关闭新弹窗")
    check(#writes(job) == 1, "旧窗口回调不答复新请求")
    keys("y")
    local replies = writes(job)
    check(#replies == 2 and replies[2].id == "stale-b", "新请求照常答复一次")

    -- 换进程：旧窗口的回调属于旧进程
    request(job, { type = "extension_ui_request", id = "stale-c", method = "confirm", title = "旧进程确认" })
    local stale_confirm = vim.fn.maparg("y", "n", false, true).callback
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(80)
    request(next_job, { type = "extension_ui_request", id = "stale-d", method = "confirm", title = "新进程确认" })
    stale_confirm()
    vim.wait(60)
    check(dialog_text():find("新进程确认", 1, true) ~= nil, "旧进程回调不影响新弹窗")
    check(#writes(next_job) == 0, "旧进程回调不向新进程答复")
    keys("y")
    check(#writes(next_job) == 1 and writes(next_job)[1].id == "stale-d", "新进程照常答复一次")
end

-- 项目隔离：每个项目只展示和答复自己的请求
local function check_project_isolation()
    local other = DIR .. "/项目 丙"
    vim.fn.mkdir(other .. "/.git", "p")
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "iso-a", method = "select", title = "项目甲的选择", options = { "甲一", "甲二" } })
    check(dialog_text():find("项目甲的选择", 1, true) ~= nil, "项目甲展示自己的选择")

    -- 用户先离开浮窗，再在另一个项目的缓冲区里开会话
    vim.cmd("wincmd p")
    local job_b = open_project(other)
    check(dialog_win() == nil, "切到项目乙后项目甲的弹窗收起")
    check(#writes(job) == 0, "切项目不答复项目甲的请求")
    request(job_b, { type = "extension_ui_request", id = "iso-b", method = "confirm", title = "项目乙的确认" })
    check(dialog_text():find("项目乙的确认", 1, true) ~= nil, "项目乙展示自己的确认")
    check(dialog_text():find("项目甲的选择", 1, true) == nil, "项目乙看不到项目甲的请求")
    keys("y")
    check(#writes(job) == 0, "项目乙的答复不写到项目甲")
    local replies_b = writes(job_b)
    check(#replies_b == 1 and replies_b[1].id == "iso-b", "项目乙只答复自己的请求")

    local jobs_before = #S.jobs
    open_project(PROJECT)
    check(#S.jobs == jobs_before, "回到项目甲复用原进程")
    check(dialog_win() == nil, "回到项目甲不自动弹窗")
    check(session.dialog.current ~= nil and session.dialog.current.id == "iso-a", "项目甲的请求仍在等待")
    vim.cmd("PiDialog")
    check(dialog_text():find("项目甲的选择", 1, true) ~= nil, "回到项目甲用 :PiDialog 继续原请求")
    keys("j")
    keys("<CR>")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "iso-a" and replies[1].value == "甲二", "项目甲只答复自己的请求")
    check(#writes(job_b) == 1, "项目甲答完不影响项目乙的回包")
end

-- 写失败：弹窗照常收尾，输出区记录原因，后续请求不受影响
local function check_write_failure()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    request(job, { type = "extension_ui_request", id = "wf-1", method = "confirm", title = "写失败" })
    local chansend = vim.fn.chansend
    vim.fn.chansend = function() return false end
    keys("y")
    vim.wait(60)
    vim.fn.chansend = chansend
    check(dialog_win() == nil, "写失败后弹窗仍然收起")
    check(transcript_text(session):find("无法写入 pi 扩展答复", 1, true) ~= nil, "写失败在输出区留下记录")
    check(#writes(job) == 0, "写失败的答复没有落地")
    request(job, { type = "extension_ui_request", id = "wf-2", method = "confirm", title = "写成功" })
    keys("y")
    local replies = writes(job)
    check(#replies == 1 and replies[1].id == "wf-2", "写失败不影响后续请求")
end

-- 多行标题与多行选项：弹窗照常出现，序号对齐，答复仍是选项原文
local function check_multiline()
    local job = reset()
    request(job, { type = "extension_ui_request", method = "confirm", title = "缺少编号" })
    request(job, { type = "extension_ui_request", method = "confirm", id = vim.NIL })
    check(not dialog_win() and #writes(job) == 0, "无有效编号的弹窗不入队也不答复")
    request(job, {
        type = "extension_ui_request", id = "ml-title", method = "select",
        title = "第一行标题\n第二行标题", options = { "甲", "乙" },
    })
    check(dialog_win() ~= nil, "多行标题照样弹出选择框")
    check(dialog_text():find("第二行标题", 1, true) ~= nil, "多行标题整段显示")
    check(dialog_text():find("1. 甲", 1, true) ~= nil, "多行标题不影响选项序号")
    keys("2")
    local replies = writes(job)
    check(#replies == 1 and replies[1].value == "乙", "多行标题下序号直选正确")

    -- 选项本身带换行：序号、移动与确认都落在整项上
    request(job, {
        type = "extension_ui_request", id = "ml-option", method = "select",
        title = "选片段", options = { "第一段\n第二段", "另一个" },
    })
    check(dialog_win() ~= nil, "多行选项照样弹出选择框")
    check(dialog_text():find("第二段", 1, true) ~= nil, "多行选项的第二行可见")
    check(dialog_text():find("2. 另一个", 1, true) ~= nil, "多行选项后下一项序号连续")
    keys("j")
    keys("<CR>")
    replies = writes(job)
    check(#replies == 2 and replies[2].id == "ml-option" and replies[2].value == "另一个",
        "多行选项下移动后确认回传第二项")

    -- 确认框的多行标题：整段显示，按键照常生效
    request(job, {
        type = "extension_ui_request", id = "ml-confirm", method = "confirm",
        title = "第一行\n第二行", message = "全部消息将丢失。",
    })
    check(dialog_text():find("第二行", 1, true) ~= nil, "确认框多行标题整段显示")
    keys("n")
    replies = writes(job)
    check(#replies == 3 and replies[3].confirmed == false, "确认框多行标题下按 n 拒绝")

    -- 前面的多行请求不能卡住后面的请求
    request(job, { type = "extension_ui_request", id = "ml-after", method = "confirm", title = "后续请求" })
    check(dialog_text():find("后续请求", 1, true) ~= nil, "多行请求之后仍能展示下一题")
    keys("y")
    check(#writes(job) == 4, "后续请求正常答复")
end

local function run()
    check_select()
    check_confirm()
    check_cancel()
    check_queue()
    check_timeout()
    check_deadline()
    check_stale_clock()
    check_dedupe()
    check_hidden()
    check_hidden_reopen()
    check_queue_expiry()
    check_stale_callbacks()
    check_project_isolation()
    check_write_failure()
    check_multiline()
    check_disconnect()
    check_during_history()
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
