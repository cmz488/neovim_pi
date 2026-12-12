local api = vim.api
local ROOT = vim.fn.getcwd()
local DIR = vim.fn.tempname()
vim.fn.mkdir(DIR .. "/bin", "p")
vim.fn.writefile({"test"}, DIR .. "/probeFile.lua")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(vim.fn.exepath("pi"))
        .. " --offline --no-session --no-tools --no-mcp --no-skills --no-context-files -e "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/capture.ts") .. ' "$@"',
}, DIR .. "/bin/pi")
vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")
local child = vim.fn.jobstart({vim.v.progpath, "--embed", "-i", "NONE", "-u", ROOT .. "/tests/minimal.lua"}, {
    rpc = true, cwd = DIR, env = {
        HOME = DIR, PI_CODING_AGENT_DIR = DIR .. "/agent",
        PATH = DIR .. "/bin:" .. vim.fn.expand("~/.pi/agent/bin") .. ":" .. vim.env.PATH,
    },
})
local function call(method, ...) return vim.rpcrequest(child, method, ...) end
local function eval(expr) return call("nvim_eval", expr) end
local function input(text) call("nvim_input", text) end
local function wait_for(label, check)
    assert(vim.wait(3000, check, 30), label .. " " .. eval("execute('messages')"))
    print("PASS " .. label)
end

local function check_candidates(prefix, suffix, word, expected)
    input("i" .. prefix)
    wait_for(prefix, function() return eval("pumvisible()") == 1 end)
    input(suffix)
    wait_for(word, function()
        local items = eval("complete_info().items")
        return items[1] and vim.trim(items[1].word) == word
    end)
    input("<Tab>")
    wait_for("accept " .. word, function() return vim.trim(eval("getline('.')")) == expected end)
    input("<Esc>0D")
end

local function run()
    call("nvim_ui_attach", 140, 40, {rgb = true})
    call("nvim_exec_lua", 'vim.opt.runtimepath:prepend(...); vim.cmd("runtime plugin/neovimPi.lua"); vim.cmd("PiChat")', {ROOT})
    input("i草稿<Esc>")
    wait_for("draft", function() return eval("getline('.')") == "草稿" end)
    for _, cmd in ipairs({"close", "bdelete!", "bwipeout!"}) do
        call("nvim_command", cmd)
        wait_for(cmd, function() return eval("&ft == 'piprompt' && getline('.') == '草稿'") == 1 end)
    end
    input("0D")
    check_candidates("/", "mod", "/model", "/model")
    input("i/mod")
    wait_for("selection menu", function() return eval("pumvisible()") == 1 end)
    input("<C-n><CR>")
    wait_for("select without sending", function() return vim.trim(eval("getline('.')")) == "/model" end)
    input("<Esc>0D")
    check_candidates("中文 @", "probe", "@probeFile.lua", "中文 @probeFile.lua")
    assert(vim.fn.filereadable(DIR .. "/received.jsonl") == 0)
    call("nvim_command", "PiHide")
    vim.wait(100)
    local visible = call("nvim_exec_lua", [[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.b[vim.api.nvim_win_get_buf(win)].piRoot then return true end
        end
        return false
    ]], {})
    assert(not visible, "PiHide 后仍有面板窗口")
    print("PASS PiHide")
end
local ok, err = xpcall(run, debug.traceback)
pcall(call, "nvim_command", "PiQuit")
vim.fn.jobstop(child)
vim.fn.jobwait({child}, 3000)
vim.fn.delete(DIR, "rf")
if not ok then print(err); vim.cmd("cquit 1") end
