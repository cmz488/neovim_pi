-- 统一验收：真实 Neovim 界面跑 RPC 重放与离线真实 pi 的完整流程
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"
local OTHER = DIR .. "/other"
local LOG = DIR .. "/accept.jsonl"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(OTHER .. "/.git", "p")
vim.fn.mkdir(DIR .. "/bin", "p")
vim.fn.writefile({ "示例内容" }, PROJECT .. "/示例.txt")

local node = vim.fn.exepath("node")
assert(node ~= "", "PATH 中找不到 node")
local pi = vim.fn.exepath("pi")
assert(pi ~= "", "PATH 中找不到 pi")

--- 阶段一用 RPC 替身：历史、流式正文、工具过程、状态与连续弹窗。
local function replay_script()
    vim.fn.writefile({
        "#!/bin/sh",
        "exec " .. vim.fn.shellescape(node) .. " "
            .. vim.fn.shellescape(ROOT .. "/tests/p1/acceptancePi.js") .. ' "$@"',
    }, DIR .. "/bin/pi")
    vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")
end

--- 阶段二用真实离线 pi：命令、模板、技能、文件候选与连续问答。
local function real_script()
    vim.fn.mkdir(DIR .. "/agent/prompts", "p")
    vim.fn.mkdir(DIR .. "/agent/skills/演示技能", "p")
    vim.fn.writefile({
        "---", "name: 演示技能", "description: 本地验收技能", "---", "技能正文。",
    }, DIR .. "/agent/skills/演示技能/SKILL.md")
    vim.fn.writefile({
        "---", "description: 验收模板", "---", "请验收 ${@:-全部改动}",
    }, DIR .. "/agent/prompts/验收.md")
    vim.fn.writefile({
        "#!/bin/sh",
        "exec " .. vim.fn.shellescape(pi)
            .. " --offline --no-session --no-tools --no-mcp --no-context-files -e "
            .. vim.fn.shellescape(ROOT .. "/tests/p1/acceptProbe.ts") .. ' "$@"',
    }, DIR .. "/bin/pi")
    vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")
end

local function start(cwd, extra)
    local env = {
        PATH = DIR .. "/bin:" .. vim.env.PATH,
        HOME = DIR,
        PI_CODING_AGENT_DIR = DIR .. "/agent",
        NVIM_PI_ACCEPT_LOG = LOG,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    }
    for key, value in pairs(extra or {}) do env[key] = value end
    return harness.start({
        root = ROOT, cwd = cwd, columns = 130, lines = 36, timeout = 20000, env = env,
    })
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function view_of(child)
    return harness.output(child).text
end

local function draft(child)
    return harness.draft(child).text
end

local function statusline(child)
    return child.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "piprompt" then return vim.wo[win].statusline end
        end
        return ""
    ]])
end

local function rows(child, filetype, pattern)
    local text = filetype == "pioutput" and view_of(child)
        or table.concat((harness.windows(child, filetype)[1] or {}).text or {}, "\n")
    local found
    for index, line in ipairs(vim.split(text, "\n", { plain = true })) do
        if line:find(pattern, 1, true) then found = index end
    end
    return found
end

local function submit(child, text)
    harness.submit(child, text)
end

-- 阶段一：RPC 重放
local function phase_replay()
    replay_script()
    local child = start(PROJECT)
    local wait_for = function(label, condition) return harness.wait_for(child, label, condition) end

    child.command("PiChat")
    wait_for("历史载入", function() return harness.output(child).text:find("历史回复", 1, true) ~= nil end)
    local exists = child.live([[
        return {
            chat = vim.fn.exists(":PiChat"),
            hide = vim.fn.exists(":PiHide"),
            toggle = vim.fn.exists(":PiToggle"),
            quit = vim.fn.exists(":PiQuit"),
        }
    ]])
    check(exists.chat == 2, "公开命令 :PiChat 存在")
    check(exists.hide == 2 and exists.toggle == 2, "公开命令 :PiHide 与 :PiToggle 存在")
    check(exists.quit == 2, "公开命令 :PiQuit 存在")

    -- 草稿在隐藏与恢复之间保留
    local function set_draft(text)
        child.live([[
            local text = ...
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                local buf = vim.api.nvim_win_get_buf(win)
                if vim.bo[buf].filetype == "piprompt" then
                    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
                end
            end
        ]], { text })
    end
    set_draft("草稿保留")
    vim.wait(60)
    child.command("PiHide")
    check(#harness.windows(child, "pioutput") == 0, "隐藏后没有输出窗口")
    child.command("PiToggle")
    wait_for("面板恢复", function() return #harness.windows(child, "pioutput") == 1 end)
    check(draft(child) == "草稿保留", "隐藏与恢复后草稿保留")

    -- 一次提问：流式正文、工具摘要、状态栏、折叠与连续弹窗
    submit(child, "验收问题")
    wait_for("正文流式显示", function() return view_of(child):find("验收回复", 1, true) ~= nil end)
    wait_for("过程摘要", function() return view_of(child):find("过程", 1, true) ~= nil end)
    local text = view_of(child)
    check(text:find("1 次工具", 1, true) ~= nil, "摘要统计工具次数")
    local line = statusline(child)
    check(line:find("验收模型", 1, true) ~= nil, "状态栏显示真实模型")
    check(line:find("上下文 3%", 1, true) ~= nil, "状态栏显示上下文占用")
    check(line:find("等待输入", 1, true) ~= nil or line:find("空闲", 1, true) ~= nil, "状态栏显示真实状态")

    -- 连续弹窗：选择与输入都由 pi 发起，答复写到 stdin
    wait_for("选择弹窗", function() return #harness.windows(child, "pidialog") == 1 end)
    child.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("j<CR>", true, false, true), "xt", false)
    ]])
    vim.wait(100)
    wait_for("输入弹窗", function() return #harness.windows(child, "piinput") == 1 end)
    child.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("i备注<CR>", true, false, true), "xt", false)
    ]])
    vim.wait(150)
    local log = table.concat(vim.fn.readfile(LOG), "\n")
    check(log:find('"value":"停止"', 1, true) ~= nil, "选择答复回传所选原文")
    check(log:find('"value":"备注"', 1, true) ~= nil, "输入答复回传完整值")

    local function toggle(pattern)
        local row = rows(child, "pioutput", pattern)
        assert(row ~= nil, "找不到可折叠的行：" .. pattern)
        child.live([[
            local row = ...
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                local buf = vim.api.nvim_win_get_buf(win)
                if vim.bo[buf].filetype == "pioutput" then
                    vim.api.nvim_set_current_win(win)
                    vim.api.nvim_win_set_cursor(win, { row, 0 })
                    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
                end
            end
        ]], { row })
        vim.wait(80)
    end
    toggle("过程")
    toggle("读取")
    check(view_of(child):find("read", 1, true) ~= nil, "展开过程看到工具调用")

    -- 项目隔离：另一个项目有自己的会话与草稿
    local other = start(OTHER)
    other.command("PiChat")
    harness.wait_for(other, "另一个项目打开", function()
        return #harness.windows(other, "pioutput") == 1
    end)
    other.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].filetype == "piprompt" then
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "另一个项目草稿" })
            end
        end
    ]])
    check(view_of(child):find("验收回复", 1, true) ~= nil, "另一个项目不影响本项目内容")
    check(draft(child) == "验收问题" or draft(child) == "", "本项目草稿保持")
    harness.stop(other)

    -- 退出：结束进程，界面清空
    child.command("PiQuit")
    vim.wait(120)
    check(#harness.windows(child, "pioutput") == 0, "退出后面板关闭")
    harness.stop(child)
end

-- 阶段二：离线真实 pi
local function phase_real()
    real_script()
    vim.fn.mkdir(DIR .. "/agent", "p")
    local child = start(PROJECT)
    child.command("PiChat")
    harness.wait_for(child, "真实 pi 面板", function()
        return #harness.windows(child, "piprompt") == 1
    end)

    local function commands(prefix)
        return child.live([[
            local result = {}
            for _, buf in ipairs(vim.api.nvim_list_bufs()) do
                if vim.bo[buf].filetype == "piprompt" and vim.b[buf].pi_commands then
                    result = vim.b[buf].pi_commands((...))
                end
            end
            return result
        ]], { prefix })
    end
    -- 已映射的内置命令一启动就在候选里，所以等扩展命令真的到达，而不是等非空
    harness.wait_for(child, "命令列表", function()
        for _, item in ipairs(commands("/")) do
            if item.name == "accept" then return true end
        end
        return false
    end)
    local names = {}
    for _, item in ipairs(commands("/")) do names[item.name] = true end
    check(names["accept"] == true, "扩展命令进入候选")
    check(names["验收"] == true, "提示模板进入候选")
    check(names["skill:演示技能"] == true, "技能进入候选")

    local files = child.live([[
        local result = {}
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            if vim.bo[buf].filetype == "piprompt" and vim.b[buf].pi_candidates then
                result = vim.b[buf].pi_candidates((...))
            end
        end
        return result
    ]], { "示例" })
    local has_file = false
    for _, item in ipairs(files) do if item.path and item.path:find("示例", 1, true) then has_file = true end end
    check(has_file, "文件候选包含当前项目文件")

    -- 连续问答：选择、输入与多行编辑
    harness.submit(child, "/accept")
    harness.wait_for(child, "验收选择弹窗", function()
        return #harness.windows(child, "pidialog") == 1
    end)
    child.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("j<CR>", true, false, true), "xt", false)
    ]])
    harness.wait_for(child, "验收输入弹窗", function()
        return #harness.windows(child, "piinput") == 1
    end)
    child.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("i备注<CR>", true, false, true), "xt", false)
    ]])
    harness.wait_for(child, "验收编辑弹窗", function()
        return #harness.windows(child, "pieditor") == 1
    end)
    child.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("Go第三行<Esc><C-s>", true, false, true), "xt", false)
    ]])
    harness.wait_for(child, "扩展收到连续问答", function()
        local ok, lines = pcall(vim.fn.readfile, LOG)
        if not ok then return false end
        for _, line in ipairs(lines) do
            if line:find('"stage":"accept"', 1, true) then return true end
        end
        return false
    end)
    local entries = vim.fn.readfile(LOG)
    local last = entries[#entries] or ""
    check(last:find('"choice":"停止"', 1, true) ~= nil, "选择结果回传选项原文")
    check(last:find('"note":"备注"', 1, true) ~= nil, "输入结果回传完整值")
    check(last:find("第三行", 1, true) ~= nil, "编辑器结果包含编辑后的多行文本")
    check(draft(child) == "", "问答结束后草稿清空")
    harness.stop(child)
end

local ok, err = xpcall(function()
    phase_replay()
    phase_real()
end, debug.traceback)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
