local api = vim.api
local ROOT = vim.fn.getcwd()
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project with spaces"
local LOG = DIR .. "/stdin.jsonl"

vim.fn.mkdir(PROJECT .. "/.git", "p")
local REAL = assert(vim.uv.fs_realpath(PROJECT))
vim.fn.mkdir(DIR .. "/bin", "p")
vim.fn.writefile({
    "#!/bin/sh",
    "pwd > " .. vim.fn.shellescape(DIR .. "/launch.txt"),
    "echo \"$@\" >> " .. vim.fn.shellescape(DIR .. "/launch.txt"),
    "exec " .. vim.fn.shellescape(vim.fn.exepath("node")) .. " "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/fakePi.js") .. ' "$@"',
}, DIR .. "/bin/pi")
vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")
vim.env.PATH = DIR .. "/bin:" .. vim.env.PATH
vim.env.NVIM_PI_FAKE_LOG = LOG
vim.env.HOME = DIR
vim.env.PI_CODING_AGENT_DIR = DIR .. "/agent"
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")
vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
vim.o.columns = 140
vim.o.lines = 42

local function buffers(filetype)
    local found = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local buf = api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == filetype then
            found[#found + 1] = {
                win = win,
                buf = buf,
                text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"),
            }
        end
    end
    return found
end

local function output()
    return buffers("pioutput")[1] or error("未找到 pi 输出缓冲区")
end

local function draft()
    return buffers("piprompt")[1] or error("未找到提示缓冲区")
end

local function wait_for(label, condition)
    assert(vim.wait(10000, condition, 20), label .. "\n" .. output().text)
    print("PASS " .. label)
end

local function submit(text, times)
    local prompt = draft()
    api.nvim_set_current_win(prompt.win)
    api.nvim_buf_set_lines(prompt.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    local keys = "i" .. string.rep("<CR>", times or 1) .. "<Esc>"
    api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
end

local function sent_prompts()
    if vim.fn.filereadable(LOG) == 0 then return {} end
    local prompts = {}
    for _, line in ipairs(vim.fn.readfile(LOG)) do
        local ok, command = pcall(vim.json.decode, line)
        if ok and type(command) == "table" and command.type == "prompt" then
            prompts[#prompts + 1] = command
        end
    end
    return prompts
end

local function check_layout()
    vim.cmd("PiChat")
    local view, prompt = output(), draft()
    assert(api.nvim_get_current_win() == prompt.win, "打开面板后没有聚焦提示输入框")
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        assert(vim.bo[api.nvim_win_get_buf(win)].buftype ~= "terminal", "面板里出现了终端缓冲区")
    end
    local viewPos, promptPos = api.nvim_win_get_position(view.win), api.nvim_win_get_position(prompt.win)
    assert(promptPos[1] > viewPos[1] and promptPos[2] == viewPos[2], "提示输入框不在输出区下方")
    assert(api.nvim_win_get_width(view.win) == math.floor(140 * 0.4), "面板宽度不是编辑区的 40%")
    assert(viewPos[2] == 140 - api.nvim_win_get_width(view.win), "面板不在编辑区右侧")
    assert(api.nvim_win_get_height(prompt.win) == 3, "输入框初始高度不是 3 行")
    assert(output().text:sub(1, 1) ~= "\n", "输出区以空行开头")
    wait_for("从项目目录以 rpc 模式启动 pi", function()
        if vim.fn.filereadable(DIR .. "/launch.txt") == 0 then return false end
        local launch = vim.fn.readfile(DIR .. "/launch.txt")
        return launch[1] == REAL and launch[2]:find("--mode rpc", 1, true) ~= nil
    end)
    wait_for("命令失败与 stderr 分开呈现", function()
        local text = output().text
        return text:find("[stderr] 启动日志：替身已就绪", 1, true) ~= nil
    end)
    wait_for("无法解析的记录只报错不中断", function()
        return output().text:find("无法解析", 1, true) ~= nil
    end)
end

local REPLACEMENT = "\239\191\189" -- U+FFFD，LuaJIT 没有 \u 转义

local function check_stream()
    submit("你好 pi", 2)
    wait_for("一条提示只产生一次 prompt 请求", function() return #sent_prompts() == 1 end)
    wait_for("流式正文", function() return output().text:find("第二段收尾。", 1, true) ~= nil end)
    local text = output().text
    assert(select(2, text:gsub("第二段收尾。", "")) == 1, "最终正文重复出现\n" .. text)
    assert(select(2, text:gsub("第一段", "")) == 1, "增量正文与最终消息重复\n" .. text)
    assert(not text:find(REPLACEMENT, 1, true), "正文出现乱码\n" .. text)
    assert(text:find("第一段🙂中文\n第二段收尾。", 1, true), "正文缺字或错位\n" .. text)
    assert(text:find("> 你好 pi", 1, true), "缺少用户提示\n" .. text)
    assert(not text:find("命令 prompt 失败", 1, true), "把过期响应或 stderr 当成了命令失败\n" .. text)
    assert(text:find("stderr 行不应被解析", 1, true), "没有呈现 stderr 原文\n" .. text)
    wait_for("发送成功后清空草稿", function() return draft().text == "" end)
    vim.wait(300)
    assert(#sent_prompts() == 1, "发送一次产生了多个 prompt 请求")
end

local function check_failure()
    submit("拒绝这条")
    wait_for("命令失败提示", function()
        return output().text:find("[错误] 命令 prompt 失败：agent is streaming", 1, true) ~= nil
    end)
    assert(draft().text == "拒绝这条", "命令失败后丢失草稿")
    assert(#sent_prompts() == 2, "失败重发被视为重复请求")
end

local function check_hide()
    local before = output().text
    vim.cmd("PiHide")
    assert(#buffers("pioutput") == 0 and #buffers("piprompt") == 0, "PiHide 后仍有面板窗口")
    vim.cmd("PiChat")
    assert(output().text == before, "重新打开面板改变了已有内容")
    assert(select(2, output().text:gsub("pi 已连接", "")) == 1, "重新打开面板重启了进程")
    assert(draft().text == "拒绝这条", "重新打开面板丢失草稿")
end

local function run()
    check_layout()
    check_stream()
    check_failure()
    check_hide()
    vim.cmd("PiQuit")
    assert(#buffers("pioutput") == 0 and #buffers("piprompt") == 0, "PiQuit 后仍有面板窗口")
    print("PASS PiQuit 关闭面板")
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
