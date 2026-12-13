-- 真实离线 pi + 测试扩展：扩展弹窗的选择、确认与取消
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"
local LOG = DIR .. "/dialogs.jsonl"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(DIR .. "/bin", "p")
local executable = vim.fn.exepath("pi")
assert(executable ~= "", "PATH 中找不到 pi")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(executable)
        .. " --offline --no-session --no-tools --no-mcp --no-skills --no-context-files -e "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/dialogProbe.ts") .. ' "$@"',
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
        NVIM_PI_DIALOG_LOG = LOG,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
})

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end

local function keys(sequence)
    pi.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes((...), true, false, true), "xt", false)
    ]], { sequence })
    vim.wait(60)
end

local function dialog_open()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "pidialog" then return true end
        end
        return false
    ]])
end

local function dialog_text()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "pidialog" then
                return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
            end
        end
        return ""
    ]])
end

local function logged()
    if vim.fn.filereadable(LOG) == 0 then return {} end
    local entries = {}
    for _, line in ipairs(vim.fn.readfile(LOG)) do
        local ok, value = pcall(vim.json.decode, line)
        if ok then entries[#entries + 1] = value end
    end
    return entries
end

local function run()
    pi.command("PiChat")
    wait_for("面板打开", function() return harness.output(pi).text:find("pi 已连接", 1, true) ~= nil end)

    -- 第一次：选择第二项后确认
    harness.submit(pi, "/ask")
    wait_for("扩展弹出选择框", function() return dialog_open() end)
    local text = dialog_text()
    check(text:find("选一个", 1, true) ~= nil, "选择框显示标题")
    check(text:find("选项甲", 1, true) ~= nil and text:find("选项乙", 1, true) ~= nil, "选择框显示全部选项")
    keys("j")
    keys("<CR>")
    wait_for("扩展弹出确认框", function()
        return dialog_open() and dialog_text():find("继续？", 1, true) ~= nil
    end)
    check(dialog_text():find("确认继续测试。", 1, true) ~= nil, "确认框显示消息")
    keys("y")
    wait_for("扩展收到选择与确认", function()
        for _, entry in ipairs(logged()) do
            if entry.choice ~= nil and entry.ok ~= nil then return entry.choice == "选项乙" and entry.ok == true end
        end
        return false
    end)
    check(not dialog_open(), "答复后弹窗关闭")
    wait_for("焦点回到提示输入框", function()
        return pi.live([[
            local buf = vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())
            return vim.bo[buf].filetype == "piprompt"
        ]])
    end)

    -- 第二次：主动关闭选择框按取消处理
    harness.submit(pi, "/ask")
    wait_for("再次弹出选择框", function() return dialog_open() end)
    keys("q")
    wait_for("扩展收到取消", function()
        for _, entry in ipairs(logged()) do
            if entry.cancelled == true then return true end
        end
        return false
    end)
    check(not dialog_open(), "取消后弹窗关闭")
    check(vim.fn.filereadable(LOG) == 1, "扩展写入了结果")

    -- 第三轮：A 展示期间 B 到期，答完 A 后跳过 B 直接展示 C
    harness.submit(pi, "/race")
    wait_for("并发请求先展示 A", function()
        return dialog_open() and dialog_text():find("A 选择", 1, true) ~= nil
    end)
    check(dialog_text():find("B 确认", 1, true) == nil, "B 与 C 在队列里等待")
    vim.wait(650)
    check(dialog_text():find("A 选择", 1, true) ~= nil, "等待期间 A 仍是当前弹窗")
    keys("<CR>")
    wait_for("跳过过期 B 后展示 C", function()
        return dialog_open() and dialog_text():find("C 选择", 1, true) ~= nil
    end)
    check(dialog_text():find("B 确认", 1, true) == nil, "过期的 B 没有弹出")
    keys("<CR>")
    wait_for("扩展收到 A 与 C 的结果", function()
        for _, entry in ipairs(logged()) do
            if entry.a ~= nil and entry.c ~= nil then return entry.a == "甲" and entry.c == "丙" end
        end
        return false
    end)
    local race
    for _, entry in ipairs(logged()) do
        if entry.a ~= nil and entry.c ~= nil then race = entry end
    end
    check(race.b == false, "B 由 pi 按超时收尾，客户端未答复")
    check(not dialog_open(), "答完 C 后弹窗关闭")
end

local ok, err = xpcall(run, debug.traceback)
local messages = harness.stop(pi)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print(tostring(messages))
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
