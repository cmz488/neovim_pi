local api = vim.api
local ROOT = vim.fn.getcwd()
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"
local CAPTURE = DIR .. "/captured.jsonl"
local DRAFT = "你好，pi\n第二行"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(DIR .. "/bin", "p")
local executable = vim.fn.exepath("pi")
assert(executable ~= "", "PATH 中找不到 pi")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(executable)
        .. " --offline --no-session --no-tools --no-mcp --no-skills --no-context-files -e "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/capture.ts") .. ' "$@"',
}, DIR .. "/bin/pi")
vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")
vim.env.PATH = DIR .. "/bin:" .. vim.env.PATH
vim.env.HOME = DIR
vim.env.PI_CODING_AGENT_DIR = DIR .. "/agent"
vim.env.NVIM_PI_CAPTURE = CAPTURE
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")
vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
vim.o.columns = 120
vim.o.lines = 32

local function wait_for(label, condition)
    assert(vim.wait(20000, condition, 20), label)
    print("PASS " .. label)
end

local function panel(filetype)
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local buf = api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == filetype then return win, buf end
    end
end

local function content()
    local _, buf = panel("pioutput")
    return buf and table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") or ""
end

local function draft()
    local _, buf = panel("piprompt")
    assert(buf, "未找到提示缓冲区")
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function run()
    vim.cmd("PiChat")
    local promptWin, promptBuf = panel("piprompt")
    assert(promptWin and promptBuf, "PiChat 没有打开提示输入框")
    assert(panel("pioutput"), "PiChat 没有打开输出区")
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        assert(vim.bo[api.nvim_win_get_buf(win)].buftype ~= "terminal", "面板里出现了终端缓冲区")
    end

    api.nvim_set_current_win(promptWin)
    api.nvim_buf_set_lines(promptBuf, 0, -1, false, vim.split(DRAFT, "\n", { plain = true }))
    api.nvim_feedkeys(api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)

    wait_for("真实 pi 收到提示", function() return vim.fn.filereadable(CAPTURE) == 1 end)
    local captured = vim.fn.readfile(CAPTURE)
    assert(#captured == 1, "提示被发送了多次：" .. vim.inspect(captured))
    assert(vim.json.decode(captured[1]) == DRAFT, "提示内容被改动：" .. captured[1])
    wait_for("发送成功后清空草稿", function() return draft() == "" end)
    wait_for("输出区显示用户提示", function() return content():find("> 你好，pi", 1, true) ~= nil end)
    assert(not content():find("命令 prompt 失败", 1, true), "真实 pi 拒绝了提示：\n" .. content())
    assert(draft() == "", "草稿没有清空")
    print("PASS 离线真实 pi 完成一次提示收发")
end

local ok, err = xpcall(run, debug.traceback)
require("neovimPi").shutdown()
vim.cmd("cd " .. vim.fn.fnameescape(ROOT))
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
