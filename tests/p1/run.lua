local api = vim.api
local ROOT = vim.fn.getcwd()
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project with spaces"
local LOG = PROJECT .. "/received.jsonl"
vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(DIR .. "/bin", "p")
local executable = vim.fn.exepath("pi")
assert(executable ~= "")
local wrapper = DIR .. "/bin/pi"
vim.fn.writefile({
    "#!/bin/sh",
    "echo \"$NVIM_PI_SOCKET\" > socket",
    "exec " .. vim.fn.shellescape(executable) .. " --offline --no-session --no-tools --no-mcp --no-skills --no-context-files -e "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/capture.ts") .. ' "$@"',
}, wrapper)
vim.fn.setfperm(wrapper, "rwx------")
vim.env.PATH = DIR .. "/bin:" .. vim.fn.expand("~/.pi/agent/bin") .. ":" .. vim.env.PATH
vim.env.HOME = DIR
vim.env.PI_CODING_AGENT_DIR = DIR .. "/agent"
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")
vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
vim.o.columns = 140
vim.o.lines = 42
local entered = false
api.nvim_create_autocmd("TermEnter", {callback = function() entered = true end})

local function wait_for(label, condition)
    assert(vim.wait(6000, condition, 10), label)
    print("PASS " .. label)
end

local function ready()
    if vim.fn.filereadable("socket") == 0 then return false end
    return vim.uv.fs_stat(vim.fn.readfile("socket")[1]) ~= nil
end

local function terminal()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local buf = api.nvim_win_get_buf(win)
        if vim.bo[buf].buftype == "terminal" then return win, vim.bo[buf].channel end
    end
    error("未找到 pi 终端")
end

local function keys(input)
    api.nvim_feedkeys(api.nvim_replace_termcodes(input, true, false, true), "xt", false)
end

local function check_menu(view)
    local promptWin = api.nvim_get_current_win()
    keys("i/model<CR><Esc>")
    wait_for("model command", function() return api.nvim_get_current_line() == "" end)
    local warnings = {}
    local notify = vim.notify
    vim.notify = function(msg) table.insert(warnings, msg) end
    keys("i保留草稿<CR><Esc>")
    vim.wait(2000, function() return #warnings > 0 end)
    vim.notify = notify
    assert(warnings[1] and warnings[1]:find("菜单"), vim.inspect(warnings))
    assert(api.nvim_get_current_line() == "保留草稿")
    api.nvim_set_current_win(view)
    keys("<Esc>")
    api.nvim_set_current_win(promptWin)
    vim.wait(200)
    keys("A<CR><Esc>")
    wait_for("menu cancel and retry", function() return #vim.fn.readfile(LOG) == 2 end)
    assert(vim.json.decode(vim.fn.readfile(LOG)[2]) == "保留草稿")
    wait_for("retry ack", function() return api.nvim_get_current_line() == "" end)
end

local function check_restart(job)
    vim.uv.kill(vim.fn.jobpid(job), 9)
    wait_for("unexpected exit", function() return not ready() end)
    vim.cmd("PiChat")
    wait_for("restart", ready)
    assert(api.nvim_get_current_line() == "下一条保留")
    local _, newJob = terminal()
    assert(newJob ~= job)
    return newJob
end

local function check_project(job)
    local other = DIR .. "/another"
    vim.fn.mkdir(other .. "/.git", "p")
    vim.cmd("PiHide")
    vim.cmd("cd " .. vim.fn.fnameescape(other))
    vim.cmd("PiChat")
    wait_for("second project", ready)
    assert(api.nvim_get_current_line() == "")
    local _, otherJob = terminal()
    assert(otherJob ~= job)
    vim.cmd("PiQuit")
    vim.cmd("cd " .. vim.fn.fnameescape(PROJECT))
    vim.cmd("PiChat")
    local _, restored = terminal()
    assert(job == restored and api.nvim_get_current_line() == "下一条保留")
    print("PASS project isolation")
end

local function run()
    local origin = api.nvim_get_current_win()
    vim.cmd("PiChat")
    assert(vim.bo.filetype == "piprompt")
    local prompt = api.nvim_get_current_buf()
    local view, job = terminal()
    assert(api.nvim_win_get_width(view) == 56)
    wait_for("pi bridge", ready)
    api.nvim_win_set_width(view, 61)
    keys("i第一行<S-CR>第二行<Esc>")
    vim.cmd("PiHide")
    assert(api.nvim_get_current_win() == origin)
    assert(vim.fn.jobwait({job}, 0)[1] == -1)
    vim.cmd("PiToggle")
    local newView, sameJob = terminal()
    assert(sameJob == job and api.nvim_win_get_width(newView) == 61)
    assert(api.nvim_get_current_buf() == prompt)
    assert(vim.deep_equal(api.nvim_buf_get_lines(prompt, 0, -1, false), {"第一行","第二行"}))
    print("PASS layout, draft and process restored")
    keys("A<CR><Esc>")
    wait_for("send", function() return vim.fn.filereadable(LOG) == 1 end)
    assert(vim.json.decode(vim.fn.readfile(LOG)[1]) == "第一行\n第二行")
    wait_for("ack", function() return api.nvim_get_current_line() == "" end)
    check_menu(newView)
    keys("i下一条<CR>保留<Esc>")
    wait_for("send again", function() return #vim.fn.readfile(LOG) == 3 end)
    assert(api.nvim_get_current_line() == "下一条保留")
    job = check_restart(job)
    check_project(job)
    assert(not entered)
    vim.cmd("PiQuit")
    assert(vim.fn.jobwait({job}, 3000)[1] ~= -1)
    assert(not ready())
    assert(api.nvim_get_current_win() == origin)
    print("PASS exit and cleanup")
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    print(err)
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        print(table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), "\n"))
    end
end
require("neovimPi").shutdown()
vim.cmd("cd " .. vim.fn.fnameescape(ROOT))
vim.fn.delete(DIR, "rf")
if not ok then vim.cmd("cquit 1") end
vim.cmd("qa!")
