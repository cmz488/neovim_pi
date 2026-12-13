local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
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

local pi = harness.start({
    root = ROOT,
    cwd = PROJECT,
    columns = 140,
    lines = 42,
    env = {
        PATH = DIR .. "/bin:" .. vim.env.PATH,
        HOME = DIR,
        PI_CODING_AGENT_DIR = DIR .. "/agent",
        NVIM_PI_FAKE_LOG = LOG,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
})

local function output() return harness.output(pi) end
local function draft() return harness.draft(pi) end
local function windows(filetype) return harness.windows(pi, filetype) end
local function submit(text, times) return harness.submit(pi, text, times) end
local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end

local function sent_prompts()
    if vim.fn.filereadable(LOG) == 0 then return {} end
    local prompts = {}
    for _, line in ipairs(vim.fn.readfile(LOG)) do
        local ok, record = pcall(vim.json.decode, line)
        if ok and type(record) == "table" and record.type == "prompt" then
            prompts[#prompts + 1] = record
        end
    end
    return prompts
end

local function check_layout()
    pi.command("PiChat")
    local view, prompt = output(), draft()
    assert(prompt.current, "打开面板后没有聚焦提示输入框")
    for _, win in ipairs(harness.windows(pi)) do
        assert(win.buftype ~= "terminal", "面板里出现了终端缓冲区")
    end
    assert(prompt.row > view.row and prompt.col == view.col, "提示输入框不在输出区下方")
    assert(view.width == math.floor(140 * 0.4), "面板宽度不是编辑区的 40%")
    assert(view.col == 140 - view.width, "面板不在编辑区右侧")
    assert(prompt.height == 3, "输入框初始高度不是 3 行")
    assert(output().text:sub(1, 1) ~= "\n", "输出区以空行开头")
    wait_for("从项目目录以 rpc 模式启动 pi", function()
        if vim.fn.filereadable(DIR .. "/launch.txt") == 0 then return false end
        local launch = vim.fn.readfile(DIR .. "/launch.txt")
        -- 替身分两次写 pwd 与参数，第二次落盘前第二行可能还不存在
        return launch[1] == REAL and launch[2] ~= nil and launch[2]:find("--mode rpc", 1, true) ~= nil
    end)
    wait_for("stderr 与协议记录分开呈现", function()
        return output().text:find("[stderr] 启动日志：替身已就绪", 1, true) ~= nil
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
    assert(("\n" .. text .. "\n"):find("\n" .. "你好 pi" .. "\n", 1, true), "缺少用户提示\n" .. text)
    assert(not text:find("命令 prompt 失败", 1, true), "把过期响应或 stderr 当成了命令失败\n" .. text)
    assert(text:find("stderr 行不应被解析", 1, true), "没有呈现 stderr 原文\n" .. text)
    assert(select(2, text:gsub("无法解析", "")) == 1, "U+2028 或分片的记录被误当成记录边界\n" .. text)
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
    assert(not ("\n" .. output().text .. "\n"):find("\n" .. "拒绝这条" .. "\n", 1, true), "被拒绝的提示仍被记成已发出\n" .. output().text)
    print("PASS 被拒绝的提示不写入输出区")
end

-- 崩溃后重启：内容保留、不重复、回复落在新 banner 之后
local function check_restart()
    submit("崩溃一下")
    wait_for("流式途中崩溃后追加退出原因", function()
        return output().text:find("[退出] pi 退出，状态码 3", 1, true) ~= nil
    end)
    assert(output().text:find("崩前片段", 1, true), "崩溃前的正文没有保留")
    pi.command("PiChat")
    wait_for("进程退出后重启", function()
        return select(2, output().text:gsub("pi 已连接", "")) == 2
    end)
    local base = #output().text
    submit("重启后再来一次")
    wait_for("重启后的回复", function()
        return output().text:sub(base):find("第二段收尾。", 1, true) ~= nil
    end)
    local after = output().text:sub(base)
    assert(select(2, after:gsub("第二段收尾。", "")) == 1, "重启后正文重复\n" .. after)
    assert(select(2, output().text:gsub("崩前片段", "")) == 1, "重启清掉或复制了崩溃前的内容\n" .. output().text)
    print("PASS 崩溃后重启保留内容并继续对话")
end

local function check_hide()
    local before = output().text
    pi.command("PiHide")
    assert(#windows("pioutput") == 0 and #windows("piprompt") == 0, "PiHide 后仍有面板窗口")
    pi.command("PiChat")
    assert(output().text == before, "重新打开面板改变了已有内容")
    assert(select(2, output().text:gsub("pi 已连接", "")) == 1, "重新打开面板重启了进程")
    assert(draft().text == "拒绝这条", "重新打开面板丢失草稿")
    print("PASS 隐藏后保留进程、内容和草稿")
end

-- 分片与乱序边界：增量先于 message_start、CRLF 跨分片、同批全文加半条
local function check_replay_edges()
    local base = #output().text
    submit("乱序到达")
    wait_for("增量先于 message_start 到达", function()
        return output().text:sub(base):find("先到后到", 1, true) ~= nil
    end)
    wait_for("乱序回复后清空草稿", function() return draft().text == "" end)
    local body = output().text:sub(base)
    assert(select(2, body:gsub("先到后到", "")) == 1, "最终正文重复\n" .. body)
    assert(select(2, body:gsub("先到", "")) == 1, "乱序到达留下重复的半截正文\n" .. body)
    print("PASS 增量先于 message_start 时正文不重复")

    base = #output().text
    submit("跨分片换行")
    wait_for("CRLF 跨分片的记录", function()
        return output().text:sub(base):find("换行正常", 1, true) ~= nil
    end)
    wait_for("跨分片回复后清空草稿", function() return draft().text == "" end)
    body = output().text:sub(base)
    assert(not body:find("[错误]", 1, true), "把 CRLF 跨分片的记录当成坏记录\n" .. body)
    assert(select(2, body:gsub("换行正常", "")) == 1, "CRLF 跨分片的正文重复\n" .. body)
    print("PASS CRLF 跨分片仍是一条记录")

    base = #output().text
    submit("同批半条")
    wait_for("同批完整记录加半条记录", function()
        return output().text:sub(base):find("半条拼回", 1, true) ~= nil
    end)
    wait_for("半条记录后清空草稿", function() return draft().text == "" end)
    body = output().text:sub(base)
    assert(not body:find("[错误]", 1, true), "把半条记录当成坏记录\n" .. body)
    assert(select(2, body:gsub("半条拼回", "")) == 1, "半条记录拼回的正文重复\n" .. body)
    print("PASS 同批完整记录与半条记录拼回")
end

local function run()
    check_layout()
    check_stream()
    check_failure()
    check_hide()
    check_replay_edges()
    check_restart()
    pi.command("PiQuit")
    assert(#windows("pioutput") == 0 and #windows("piprompt") == 0, "PiQuit 后仍有面板窗口")
    print("PASS PiQuit 关闭面板")
end

local ok, err = xpcall(run, debug.traceback)
local logged = harness.stop(pi)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print(tostring(logged))
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
