-- 真实离线 pi + 真实 Neovim 菜单：/model 与 /thinking 的切换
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
    lines = 40,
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

local function current_filetype()
    return pi.live([[
        return vim.bo[vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())].filetype
    ]])
end

--- 包住真实的 vim.ui.select：菜单照旧用默认实现，只在打开时投入按键。
local function install_menu_answer()
    pi.live([[
        _G.__pi_select_answers = {}
        _G.__pi_select_calls = 0
        local original = vim.ui.select
        vim.ui.select = function(items, opts, on_choice)
            local answer = table.remove(_G.__pi_select_answers, 1) or "1"
            _G.__pi_select_calls = _G.__pi_select_calls + 1
            _G.__pi_select_last = { count = #items, prompt = opts and opts.prompt }
            vim.defer_fn(function()
                vim.api.nvim_feedkeys(
                    vim.api.nvim_replace_termcodes(answer .. "\r", true, false, true), "n", false)
            end, 120)
            return original(items, opts, on_choice)
        end
    ]])
end

local function queue_answer(answer)
    pi.live([[
        table.insert(_G.__pi_select_answers, (...))
    ]], { answer })
end

local function last_menu()
    return pi.live([[return _G.__pi_select_last]])
end

local function run()
    pi.command("PiChat")
    wait_for("面板打开", function() return harness.output(pi).text:find("pi 已连接", 1, true) ~= nil end)
    install_menu_answer()

    -- /thinking：真实 pi 的可用级别与当前值
    queue_answer("1")
    harness.submit(pi, "/thinking\n保留草稿")
    wait_for("思考切换结果", function()
        return view_text():find("[思考]", 1, true) ~= nil
    end)
    local menu = last_menu()
    check(menu ~= nil and menu.prompt:find("思考级别", 1, true) ~= nil, "真实菜单显示思考级别与当前值")
    check(menu.count >= 1, "菜单里有 pi 返回的思考级别")
    check(view_text():find("当前已是", 1, true) ~= nil, "选中当前级别时说明未改动")
    check(prompt_text() == "保留草稿", "成功后只去掉命令行，正文保留")
    check(current_filetype() == "piprompt", "菜单结束后焦点回到提示输入框")
    check(not ("\n" .. view_text() .. "\n"):find("\n" .. "/thinking" .. "\n", 1, true), "命令没有发给模型")

    -- 取消：Esc 关闭真实菜单，不改变状态
    local before = prompt_statusline()
    local calls = pi.live([[return _G.__pi_select_calls]])
    queue_answer("\27")
    harness.submit(pi, "/thinking\n保留草稿")
    wait_for("取消思考菜单", function()
        return view_text():find("[思考] 已取消", 1, true) ~= nil
    end)
    check(prompt_statusline() == before, "取消后状态栏不变")
    check(pi.live([[return _G.__pi_select_calls]]) == calls + 1, "取消也经过真实菜单")
    check(current_filetype() == "piprompt", "取消后焦点仍在提示输入框")
    check(prompt_text() == "/thinking\n保留草稿", "取消后原文与正文完整恢复")

    -- /model：列出真实模型并切换；没有可用模型时如实说明限制
    local select_calls = pi.live([[return _G.__pi_select_calls]])
    queue_answer("2")
    harness.submit(pi, "/model\n保留草稿")
    wait_for("模型结果", function()
        local text = view_text()
        return text:find("已切换到", 1, true) ~= nil or text:find("[模型] pi 未返回可用模型", 1, true) ~= nil
    end)
    local text = view_text()
    if text:find("已切换到", 1, true) ~= nil then
        check(last_menu().count >= 2, "菜单里有 pi 返回的多个模型")
        check(prompt_statusline():find("模型", 1, true) ~= nil or prompt_statusline():find("·", 1, true) ~= nil,
            "状态栏按 pi 返回更新")
        check(pi.live([[return _G.__pi_select_calls]]) == select_calls + 1, "模型选择经过真实菜单")
    else
        check(pi.live([[return _G.__pi_select_calls]]) == select_calls, "没有可用模型时不弹菜单")
        check(text:find("未返回可用模型", 1, true) ~= nil, "缺少模型列表时说明限制")
    end
    if text:find("已切换到", 1, true) ~= nil then
        check(prompt_text() == "保留草稿", "模型切换成功后正文保留")
    else
        check(prompt_text() == "/model\n保留草稿", "缺少模型列表时原文不动")
    end
    check(not ("\n" .. view_text() .. "\n"):find("\n" .. "/model" .. "\n", 1, true), "模型命令没有发给模型")
    check(current_filetype() == "piprompt", "模型命令结束后焦点回到提示输入框")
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
