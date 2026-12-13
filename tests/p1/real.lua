local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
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

local pi = harness.start({
    root = ROOT,
    cwd = PROJECT,
    columns = 120,
    lines = 32,
    timeout = 20000,
    env = {
        PATH = DIR .. "/bin:" .. vim.env.PATH,
        HOME = DIR,
        PI_CODING_AGENT_DIR = DIR .. "/agent",
        NVIM_PI_CAPTURE = CAPTURE,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
})

local function output() return harness.output(pi) end
local function draft() return harness.draft(pi) end
local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end

local function run()
    pi.command("PiChat")
    local prompt = draft()
    assert(output(), "PiChat 没有打开输出区")
    assert(prompt.current, "PiChat 没有聚焦提示输入框")
    for _, win in ipairs(harness.windows(pi)) do
        assert(win.buftype ~= "terminal", "面板里出现了终端缓冲区")
    end

    harness.submit(pi, DRAFT)
    wait_for("真实 pi 收到提示", function() return vim.fn.filereadable(CAPTURE) == 1 end)
    local captured = vim.fn.readfile(CAPTURE)
    assert(#captured == 1, "提示被发送了多次：" .. vim.inspect(captured))
    assert(vim.json.decode(captured[1]) == DRAFT, "提示内容被改动：" .. captured[1])
    wait_for("发送成功后清空草稿", function() return draft().text == "" end)
    wait_for("输出区显示用户提示", function() return ("\n" .. output().text .. "\n"):find("\n" .. DRAFT .. "\n", 1, true) ~= nil end)
    assert(not output().text:find("命令 prompt 失败", 1, true), "真实 pi 拒绝了提示：\n" .. output().text)
    print("PASS 离线真实 pi 完成一次提示收发")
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
