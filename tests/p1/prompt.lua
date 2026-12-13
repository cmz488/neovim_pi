-- 原生输入框：真实按键下的多行编辑、确认、失败、超时、中断与误删恢复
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

local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
end

local function prompt_buffers()
    local found = {}
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "piprompt" and api.nvim_buf_is_loaded(buf) then found[#found + 1] = buf end
    end
    return found
end

local function prompt_windows()
    local found = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then found[#found + 1] = win end
    end
    return found
end

local function draft()
    local buf = prompt_buffers()[1]
    if not buf then return "" end
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function output()
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "pioutput" then
            return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        end
    end
    return ""
end

local function focus_prompt()
    local win = prompt_windows()[1]
    assert(win, "没有提示输入框")
    api.nvim_set_current_win(win)
    return win
end

local function set_draft(text)
    local buf = prompt_buffers()[1]
    assert(buf, "没有提示缓冲区")
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function reply(job, text, id)
    stub.stdout(S, job, stub.record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    }))
    stub.stdout(S, job, stub.record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { { type = "text", text = text } }, stopReason = "stop" },
    }))
    stub.stdout(S, job, stub.record({ id = id, type = "response", command = "prompt", success = true }))
    vim.wait(30)
end

local function check_multiline_keys()
    vim.cmd("PiChat")
    check(#S.jobs == 1, "打开面板只启动一个进程")
    stub.answer_history(S, 1, {})
    vim.wait(20)
    focus_prompt()
    keys("i第一行中文<S-CR>第二行🙂<Esc>")
    check(draft() == "第一行中文\n第二行🙂", "插入模式用 S-CR 换行编辑中文多行")
    keys("ggVj<Esc>")
    check(vim.fn.mode() == "n", "Esc 返回普通模式，可视模式可以选中草稿")
    keys("i<CR><CR><Esc>")
    local sent = stub.of_type(S, 1, "prompt")
    check(#sent == 1, "连续回车只产生一条 prompt 请求")
    check(sent[1].message == "第一行中文\n第二行🙂", "多行中文原样发出")
    reply(1, "收到多行", sent[1].id)
    check(draft() == "", "确认到达后清空草稿")
end

local function check_late_ack()
    focus_prompt()
    keys("i第二条<Esc>")
    keys("i<CR><Esc>")
    check(draft() == "第二条", "确认到达前保留草稿")
    keys("A继续输入")
    check(draft() == "第二条继续输入", "发送后仍可继续输入")
    reply(1, "延迟回复", stub.last_prompt_id(S, 1))
    check(draft() == "第二条继续输入", "确认前又编辑过就不清空草稿")
    set_draft("")
end

local function check_failure_retry()
    focus_prompt()
    keys("i拒绝这条<Esc>")
    keys("i<CR><Esc>")
    local id = stub.last_prompt_id(S, 1)
    stub.stdout(S, 1, stub.record({
        id = id, type = "response", command = "prompt", success = false, error = "agent is streaming",
    }))
    vim.wait(30)
    check(output():find("命令 prompt 失败：agent is streaming", 1, true) ~= nil, "失败时显示 pi 返回的错误")
    check(draft() == "拒绝这条", "失败保留草稿")
    check(not ("\n" .. output() .. "\n"):find("\n" .. "拒绝这条" .. "\n", 1, true), "被拒绝的提示不留在输出区")
    local before = #stub.of_type(S, 1, "prompt")
    keys("i<CR><Esc>")
    check(#stub.of_type(S, 1, "prompt") == before + 1, "失败后可以重试")
    reply(1, "重试成功", stub.last_prompt_id(S, 1))
    check(draft() == "", "重试确认后清空草稿")
end

local function check_timeout()
    vim.g.pi_ack_timeout_ms = 200
    focus_prompt()
    keys("i超时草稿<Esc>")
    keys("i<CR><Esc>")
    local before = #stub.of_type(S, 1, "prompt")
    vim.wait(1500, function() return output():find("未确认", 1, true) ~= nil end)
    check(output():find("命令 prompt 未确认", 1, true) ~= nil, "超时后记录未确认")
    check(draft() == "超时草稿", "超时保留草稿")
    vim.wait(200)
    check(#stub.of_type(S, 1, "prompt") == before, "超时不会自动重发")
    keys("i<CR><Esc>")
    check(#stub.of_type(S, 1, "prompt") == before + 1, "超时后释放发送状态，可以手动重试")
    reply(1, "超时后回复", stub.last_prompt_id(S, 1))
    vim.g.pi_ack_timeout_ms = 60000
    set_draft("")
end

local function unconfirmed()
    return select(2, output():gsub("未确认", ""))
end

-- A 超时后不改草稿直接重发 B：A 的迟到成功或失败都不能动 B 的草稿、锁和计时器
local function check_stale_ack()
    vim.g.pi_ack_timeout_ms = 200
    local base = unconfirmed()
    focus_prompt()
    set_draft("同文重试")
    keys("i<CR><Esc>")
    local id_a = stub.last_prompt_id(S, 1)
    vim.wait(1500, function() return unconfirmed() >= base + 1 end)
    check(unconfirmed() == base + 1, "A 超时后记录未确认")
    local sent = #stub.of_type(S, 1, "prompt")

    keys("i<CR><Esc>")
    check(#stub.of_type(S, 1, "prompt") == sent + 1, "超时后不改草稿就能重发同文")
    stub.stdout(S, 1, stub.record({ id = id_a, type = "response", command = "prompt", success = true }))
    vim.wait(50)
    check(draft() == "同文重试", "A 的迟到成功不清空 B 的草稿")
    keys("i<CR><Esc>")
    check(#stub.of_type(S, 1, "prompt") == sent + 1, "A 的迟到成功不放开 B 的发送锁")
    check(unconfirmed() == base + 1, "A 的迟到成功不改变 B 的等待状态")
    vim.wait(1500, function() return unconfirmed() >= base + 2 end)
    check(unconfirmed() == base + 2, "B 的计时器没有被 A 的迟到响应停掉")

    set_draft("迟到失败")
    keys("i<CR><Esc>")
    local id_a2 = stub.last_prompt_id(S, 1)
    vim.wait(1500, function() return unconfirmed() >= base + 3 end)
    check(unconfirmed() == base + 3, "第二次超时同样记录未确认")
    keys("i<CR><Esc>")
    local sent2 = #stub.of_type(S, 1, "prompt")
    local before = output()
    stub.stdout(S, 1, stub.record({ id = id_a2, type = "response", command = "prompt", success = false, error = "迟到失败" }))
    vim.wait(50)
    check(draft() == "迟到失败", "A2 的迟到失败不清空 B2 的草稿")
    keys("i<CR><Esc>")
    check(#stub.of_type(S, 1, "prompt") == sent2, "A2 的迟到失败不放开 B2 的发送锁")
    check(output() == before, "A2 的迟到失败不改变输出区")

    stub.stdout(S, 1, stub.record({ id = stub.last_prompt_id(S, 1), type = "response", command = "prompt", success = true }))
    vim.wait(50)
    check(draft() == "", "B2 自己的确认照常清空草稿")
    set_draft("确认后再发")
    keys("i<CR><Esc>")
    check(#stub.of_type(S, 1, "prompt") == sent2 + 1, "B2 确认后发送锁放开")
    stub.stdout(S, 1, stub.record({ id = stub.last_prompt_id(S, 1), type = "response", command = "prompt", success = true }))
    vim.wait(50)
    vim.g.pi_ack_timeout_ms = 60000
    set_draft("")
end

-- v:exiting 退出前是 null，退出时是退出码，正常退出的 0 也算退出
local function check_exiting_semantics()
    local panel = require("neovimPi.panel")
    check(panel.exiting(vim.NIL) == false, "退出前 v:exiting 为 null，不算退出")
    check(panel.exiting(0) == true, "正常退出码 0 也算退出")
    check(panel.exiting(1) == true, "非零退出码也算退出")
    check(panel.exiting() == false, "当前不在退出流程")
    check(panel.wants_restore({ open = true }, vim.NIL) == true, "可见且未退出时允许恢复")
    check(panel.wants_restore({ open = true }, 0) == false, "退出码 0 时不恢复输入框")
    check(panel.wants_restore({ open = false }, vim.NIL) == false, "面板隐藏时不恢复")
    check(panel.wants_restore({ open = true, restoring = true }, vim.NIL) == false, "恢复进行中不重复恢复")
end

local function check_abort()
    focus_prompt()
    keys("i中断一下<Esc>")
    keys("i<CR><Esc>")
    reply(1, "", stub.last_prompt_id(S, 1))
    stub.stdout(S, 1, stub.record({
        type = "message_update",
        assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "进行中" },
    }))
    vim.wait(30)
    keys("<C-c>")
    local abort = stub.of_type(S, 1, "abort")
    check(#abort == 1, "Ctrl+C 发出一条中断请求")
    stub.stdout(S, 1, stub.record({ id = abort[1].id, type = "response", command = "abort", success = true }))
    vim.wait(30)
    check(output():find("[中断] 已中断当前任务", 1, true) ~= nil, "中断成功后记录一行提示")
    vim.cmd("PiAbort")
    check(#stub.of_type(S, 1, "abort") == 2, ":PiAbort 同样发出中断请求")
    stub.stdout(S, 1, stub.record({
        id = stub.of_type(S, 1, "abort")[2].id, type = "response", command = "abort", success = true,
    }))
    vim.wait(30)
end

local function check_close_restore()
    focus_prompt()
    set_draft("关闭前一\n关闭前二")
    api.nvim_win_set_cursor(prompt_windows()[1], { 2, 3 })
    vim.wait(30)
    vim.cmd("close")
    vim.wait(500, function() return #prompt_windows() == 1 end)
    check(#prompt_windows() == 1 and #prompt_buffers() == 1, ":close 后只恢复一个输入框")
    check(draft() == "关闭前一\n关闭前二", ":close 后保留草稿")
    local cursor = api.nvim_win_get_cursor(prompt_windows()[1])
    check(cursor[1] == 2 and cursor[2] == 3, ":close 后光标回到原位置")
end

local function check_delete_restore()
    focus_prompt()
    api.nvim_win_set_cursor(prompt_windows()[1], { 1, 1 })
    vim.wait(30)
    vim.cmd("bdelete")
    vim.wait(500, function() return #prompt_windows() == 1 end)
    check(#prompt_windows() == 1 and #prompt_buffers() == 1, ":bdelete 后只恢复一个输入框")
    check(draft() == "关闭前一\n关闭前二", ":bdelete 后保留草稿")
    local cursor = api.nvim_win_get_cursor(prompt_windows()[1])
    check(cursor[1] == 1 and cursor[2] == 1, ":bdelete 后光标回到原位置")
end

local function check_wipeout_restore()
    focus_prompt()
    vim.cmd("bwipeout")
    vim.wait(500, function() return #prompt_windows() == 1 end)
    check(#prompt_windows() == 1 and #prompt_buffers() == 1, ":bwipeout 后只恢复一个输入框")
    check(draft() == "关闭前一\n关闭前二", ":bwipeout 后保留草稿")
end

local function check_hide_keeps()
    focus_prompt()
    api.nvim_win_set_cursor(prompt_windows()[1], { 2, 1 })
    vim.wait(30)
    local before = prompt_buffers()[1]
    vim.cmd("PiHide")
    vim.wait(300)
    check(#prompt_windows() == 0, "PiHide 后输入框不在屏幕上")
    check(#prompt_buffers() == 1 and draft() == "关闭前一\n关闭前二", "PiHide 不重建，草稿留在原缓冲区")
    vim.cmd("PiChat")
    check(#prompt_windows() == 1 and #prompt_buffers() == 1, "重开后只有一个输入框")
    check(prompt_buffers()[1] == before, "隐藏与重开沿用同一个输入框缓冲区")
    check(not vim.fn.execute("messages"):find("恢复输入框失败", 1, true), "主动隐藏不会触发恢复或重建")
    check(draft() == "关闭前一\n关闭前二", "重开后草稿仍在")
    local cursor = api.nvim_win_get_cursor(prompt_windows()[1])
    check(cursor[1] == 2 and cursor[2] == 1, "重开后光标回到原位置")
end

local function check_quit_keeps()
    vim.cmd("PiQuit")
    vim.wait(300)
    check(#prompt_windows() == 0 and #prompt_buffers() == 0, "PiQuit 不重建输入框")
end

local function run()
    check_multiline_keys()
    check_late_ack()
    check_failure_retry()
    check_timeout()
    check_stale_ack()
    check_exiting_semantics()
    check_abort()
    check_close_restore()
    check_delete_restore()
    check_wipeout_restore()
    check_hide_keeps()
    check_quit_keeps()
end

local ok, err = xpcall(run, debug.traceback)
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
