-- 真实离线 pi + 测试扩展：通知、状态、组件、标题与编辑器写入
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
        NVIM_PI_UI_PROBE = "1",
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
})

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end

local function windows()
    return pi.live([[
        local found = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            found[vim.bo[buf].filetype] = found[vim.bo[buf].filetype] or {}
            table.insert(found[vim.bo[buf].filetype], win)
        end
        return found
    ]])
end

local function prompt_text()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "piprompt" then
                return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
            end
        end
        return ""
    ]])
end

local function prompt_statusline()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "piprompt" then return vim.wo[win].statusline end
        end
        return ""
    ]])
end

local function view_statusline()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "pioutput" then return vim.wo[win].statusline end
        end
        return ""
    ]])
end

local function view_text()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "pioutput" then
                return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
            end
        end
        return ""
    ]])
end

--- 组件附件：每项含行号、是否贴在草稿上方与全部文本行。
local function widgets()
    return pi.live([[
        local ns = vim.api.nvim_get_namespaces()["neovimPiWidget"]
        if not ns then return {} end
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "piprompt" then
                local found = {}
                for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
                    local lines = {}
                    for _, chunk in ipairs(mark[4].virt_lines or {}) do
                        lines[#lines + 1] = chunk[1] and chunk[1][1] or ""
                    end
                    found[#found + 1] = {
                        row = mark[2],
                        above = mark[4].virt_lines_above == true,
                        lines = lines,
                    }
                end
                return found
            end
        end
        return {}
    ]])
end

local function widget_lines()
    local lines = {}
    for _, widget in ipairs(widgets()) do
        for _, line in ipairs(widget.lines) do lines[#lines + 1] = line end
    end
    return lines
end

local function current_filetype()
    return pi.live([[
        return vim.bo[vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())].filetype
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

local function entry(stage)
    for _, value in ipairs(logged()) do
        if value.stage == stage then return value end
    end
end

local function run()
    pi.command("PiChat")
    wait_for("面板打开", function() return harness.output(pi).text:find("pi 已连接", 1, true) ~= nil end)

    -- 空草稿时扩展写入多行：文字出现但不发送、不抢焦点，下方组件贴末行
    wait_for("扩展写入空编辑器", function() return prompt_text() == "一\n二\n三" end)
    check(current_filetype() == "piprompt", "写入后焦点仍在提示输入框")
    check(not ("\n" .. view_text() .. "\n"):find("\n" .. "一" .. "\n", 1, true), "扩展写入不会自动发送")
    check(windows().pidialog == nil and windows().piinput == nil, "界面更新不弹对话窗")
    wait_for("下方组件贴末行", function()
        local found = widgets()
        return #found == 1 and found[1].above == false and found[1].row == 2
    end)

    -- 通知、状态、组件、标题与已有草稿时的写入
    harness.submit(pi, "/uimix")
    wait_for("扩展完成界面更新", function()
        local value = entry("mix")
        return value ~= nil
    end)
    wait_for("通知进入输出区", function()
        return view_text():find("[通知] 扩展通知一行", 1, true) ~= nil
    end)
    wait_for("状态进入状态栏", function()
        return prompt_statusline():find("第一步", 1, true) ~= nil
    end)
    check(view_statusline():find("演示标题", 1, true) ~= nil, "标题显示在面板状态栏")
    wait_for("组件挂到草稿上方", function()
        for _, widget in ipairs(widgets()) do
            if widget.above and widget.lines[1] == "组件甲" and widget.lines[2] == "组件乙" then return true end
        end
        return false
    end)
    check(prompt_text() ~= "扩展写入的文字", "已有草稿不被扩展覆盖")
    check(#widgets() == 2, "新组件与下方组件各一个附件")
    wait_for("拒绝覆盖有提示", function()
        return view_text():find("草稿非空已保留", 1, true) ~= nil
    end)
    check(current_filetype() == "piprompt", "界面更新后焦点仍在提示输入框")
    check(not view_text():find("[错误]", 1, true), "界面更新没有产生错误记录")

    -- 清除状态、组件与标题
    harness.submit(pi, "/uimix clear")
    wait_for("扩展清空界面", function() return entry("clear") ~= nil end)
    wait_for("状态清空", function()
        return prompt_statusline():find("第一步", 1, true) == nil
    end)
    check(#widget_lines() == 0, "组件撤销后从草稿上方消失")
    check(view_statusline():find("演示标题", 1, true) == nil, "标题清空后不再显示")
    check(view_text():find("[警告] 准备清空", 1, true) ~= nil, "清空动作的通知可见")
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
