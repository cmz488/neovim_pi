-- 两个隔离项目：根目录选择、进程复用、切换与隐藏、退出清理、崩溃后重启
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local A = DIR .. "/app 甲"
local B = DIR .. "/app 乙"
local LOOSE = DIR .. "/无仓库"
local LAUNCH = DIR .. "/launch.log"
local LOG = DIR .. "/stdin.log"

for _, dir in ipairs({ A, B }) do
    vim.fn.mkdir(dir .. "/.git", "p")
    vim.fn.writefile({ "x" }, dir .. "/f.txt")
end
vim.fn.mkdir(LOOSE, "p")
vim.fn.writefile({ "y" }, LOOSE .. "/f.txt")
vim.fn.mkdir(DIR .. "/bin", "p")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(vim.fn.exepath("node")) .. " "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/projectPi.js") .. ' "$(pwd)" "$@"',
}, DIR .. "/bin/pi")
vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")

local pi = harness.start({
    root = ROOT,
    cwd = DIR,
    columns = 140,
    lines = 42,
    env = {
        PATH = DIR .. "/bin:" .. vim.env.PATH,
        HOME = DIR,
        PI_CODING_AGENT_DIR = DIR .. "/agent",
        NVIM_PI_LAUNCH = LAUNCH,
        NVIM_PI_FAKE_LOG = LOG,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
    timeout = 15000,
})

local function real(path) return assert(vim.uv.fs_realpath(path)) end
local A_ROOT, B_ROOT, DIR_ROOT = real(A), real(B), real(DIR)

local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end
local function window_count() return #harness.windows(pi) end
local function panels(root, kind) return harness.of_root(pi, kind, root) end
local function output_text(root) return harness.output_text(pi, root) end

local function launches()
    if vim.fn.filereadable(LAUNCH) == 0 then return {} end
    return vim.fn.readfile(LAUNCH)
end

local function launched(root)
    local count = 0
    for _, line in ipairs(launches()) do
        if line == root then count = count + 1 end
    end
    return count
end

-- 统计真实存活的项目进程，命令由包装脚本把项目目录作为第一个参数传入
local function processes(root)
    local listing = vim.fn.system({ "ps", "-A", "-ww", "-o", "command" })
    local count = 0
    for line in listing:gmatch("[^\n]+") do
        if line:find("projectPi.js", 1, true) and line:find(root, 1, true) then
            count = count + 1
        end
    end
    return count
end

-- 按项目根取替身收到的 prompt 原文，验证崩溃后不自动重发
local function prompts(root)
    if vim.fn.filereadable(LOG) == 0 then return {} end
    local found = {}
    for _, line in ipairs(vim.fn.readfile(LOG)) do
        local owner, payload = line:match("^(.-)\t(.*)$")
        local ok, record = pcall(vim.json.decode, payload or "")
        if ok and owner == root and type(record) == "table" and record.type == "prompt" then
            found[#found + 1] = record.message
        end
    end
    return found
end

local function count_of(list, value)
    local count = 0
    for _, item in ipairs(list) do
        if item == value then count = count + 1 end
    end
    return count
end

local function check_root_and_reuse()
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    wait_for("从 Git 仓库根启动 pi", function() return launched(A_ROOT) == 1 end)
    assert(window_count() == 3, "打开面板后的窗口数不是 3：" .. window_count())
    pi.command("PiChat")
    pi.command("PiChat")
    assert(launched(A_ROOT) == 1, "重复打开同一项目启动了多个进程")
    assert(window_count() == 3, "重复打开同一项目多开了窗口：" .. window_count())
    print("PASS 同一项目反复打开复用一个进程")

    harness.edit(pi, LOOSE .. "/f.txt")
    pi.command("PiChat")
    wait_for("无仓库时用当前工作目录启动", function() return launched(DIR_ROOT) == 1 end)
    assert(launched(A_ROOT) == 1, "切到无仓库目录后丢掉了项目甲的进程")
    assert(window_count() == 3, "切换项目后窗口数不是 3：" .. window_count())
    assert(#panels(A_ROOT, "pioutput") == 0, "切换项目后旧项目的面板没有收起")
    assert(#panels(DIR_ROOT, "pioutput") == 1, "新项目的输出区没有打开")
    print("PASS 仓库根优先，无仓库时回退到工作目录")
end

local function check_switch_keeps_state()
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    assert(window_count() == 3, "切回项目甲后窗口数不是 3：" .. window_count())
    assert(#panels(DIR_ROOT, "pioutput") == 0, "切回后无仓库目录的面板没有收起")
    local text = output_text(A_ROOT)
    local banners = select(2, text:gsub("pi 已连接", ""))
    assert(banners == 1, "切回项目甲重启了进程或重复插入连接行：" .. banners)
    assert(launched(A_ROOT) == 1, "切回项目甲重启了进程")
    print("PASS 切换项目保留对话且只显示一个面板")
end

local function check_hide_keeps_running()
    harness.submit(pi, "慢一点")
    wait_for("慢流开始", function() return output_text(A_ROOT):find("慢", 1, true) ~= nil end)
    local view = panels(A_ROOT, "pioutput")[1]
    pi.live("vim.api.nvim_win_set_width((...), 44)", { view.win })
    pi.command("PiHide")
    assert(window_count() == 1, "PiHide 后仍有面板窗口：" .. window_count())
    wait_for("隐藏期间仍收到输出", function()
        return output_text(A_ROOT):find("慢流一二三", 1, true) ~= nil
    end)
    harness.set_draft(pi, "隐藏期间的草稿", A_ROOT)
    pi.command("PiToggle")
    local view_again = panels(A_ROOT, "pioutput")[1]
    assert(view_again, "PiToggle 没有重新打开输出区")
    assert(view_again.width == 44, "重开后宽度没有恢复：" .. view_again.width)
    local prompt = panels(A_ROOT, "piprompt")[1]
    assert(prompt.text == "隐藏期间的草稿", "重开后丢失草稿：" .. prompt.text)
    local text = output_text(A_ROOT)
    assert(select(2, text:gsub("慢流一二三", "")) == 1, "重开重复插入隐藏期间的输出\n" .. text)
    print("PASS 隐藏不结束任务，重开恢复宽度、草稿和隐藏期间的输出")
end

local function check_quit_only_current()
    harness.edit(pi, B .. "/f.txt")
    pi.command("PiChat")
    wait_for("项目乙启动自己的进程", function() return launched(B_ROOT) == 1 end)
    harness.submit(pi, "乙收到吗")
    wait_for("项目乙的回复", function() return output_text(B_ROOT):find("收到：乙收到吗", 1, true) ~= nil end)
    assert(processes(A_ROOT) == 1 and processes(B_ROOT) == 1, "两个项目应各有一个进程")
    pi.command("PiQuit")
    vim.wait(3000, function() return processes(B_ROOT) == 0 end)
    assert(processes(B_ROOT) == 0, "PiQuit 没有结束项目乙的进程")
    assert(processes(A_ROOT) == 1, "PiQuit 结束了别的项目的进程")
    assert(#panels(B_ROOT, "pioutput") == 0 and #panels(B_ROOT, "piprompt") == 0, "PiQuit 没有关闭项目乙的面板")
    print("PASS PiQuit 只结束当前项目")

    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    assert(window_count() == 3, "切回项目甲后窗口数不是 3：" .. window_count())
    local text = output_text(A_ROOT)
    assert(text:find("慢流一二三", 1, true), "项目甲的对话没有保留\n" .. text)
    assert(launched(A_ROOT) == 1 and processes(A_ROOT) == 1, "项目甲的进程被重启")
    print("PASS 项目甲进程与对话在项目乙退出后仍在")
end

local function check_crash_and_late_events()
    harness.submit(pi, "崩溃一次")
    wait_for("崩溃后追加退出原因", function()
        return output_text(A_ROOT):find("[退出] pi 退出，状态码 3", 1, true) ~= nil
    end)
    assert(panels(A_ROOT, "piprompt")[1].text == "崩溃一次", "崩溃后丢失草稿")
    local before = output_text(A_ROOT)
    assert(before:find("崩前片段", 1, true), "崩溃前的正文没有保留\n" .. before)
    assert(count_of(prompts(A_ROOT), "崩溃一次") == 1, "崩溃提示被发送了多次")

    pi.command("PiChat")
    wait_for("崩溃后重启进程", function() return launched(A_ROOT) == 2 end)
    local after = output_text(A_ROOT)
    local added = after:sub(#before + 1)
    assert(not added:find("旧进程尾音", 1, true), "旧进程的迟到事件写进了新会话\n" .. added)
    assert(not added:find("崩前片段", 1, true), "旧进程的迟到事件写进了新会话\n" .. added)
    assert(select(2, after:gsub("pi 已连接", "")) == 2, "重启后连接行数量不对\n" .. after)
    assert(panels(A_ROOT, "piprompt")[1].text == "崩溃一次", "重启后丢失草稿")
    vim.wait(500)
    assert(count_of(prompts(A_ROOT), "崩溃一次") == 1, "重启后自动重发了崩溃的提示")
    print("PASS 崩溃保留草稿，重开后迟到事件不影响新会话且不自动重发")

    harness.submit(pi, "重启后再来一次")
    wait_for("重启后继续对话", function()
        return output_text(A_ROOT):find("收到：重启后再来一次", 1, true) ~= nil
    end)
    assert(processes(A_ROOT) == 1, "重启后的进程数不对：" .. processes(A_ROOT))
    print("PASS 崩溃重启后可以继续对话")
end

local function check_leave_cleanup()
    harness.edit(pi, B .. "/f.txt")
    pi.command("PiChat")
    wait_for("退出前两个项目各有进程", function()
        return processes(A_ROOT) == 1 and processes(B_ROOT) == 1
    end)
    pcall(pi.command, "qa!")
    vim.fn.jobwait({ pi.child }, 5000)
    vim.wait(3000, function() return processes(A_ROOT) == 0 and processes(B_ROOT) == 0 end)
    assert(processes(A_ROOT) == 0, "退出 Neovim 后项目甲的进程仍在")
    assert(processes(B_ROOT) == 0, "退出 Neovim 后项目乙的进程仍在")
    print("PASS 退出 Neovim 清理所有子进程")
end

local function run()
    check_root_and_reuse()
    check_switch_keeps_state()
    check_hide_keeps_running()
    check_quit_only_current()
    check_crash_and_late_events()
    check_leave_cleanup()
end

local ok, err = xpcall(run, debug.traceback)
if ok then pcall(harness.stop, pi) end
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
