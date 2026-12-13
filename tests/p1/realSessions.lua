-- 真实离线 pi：会话类命令在宿主能力内的行为与降级提示
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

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
        NVIM_PI_DIALOG_LOG = DIR .. "/log.jsonl",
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

local function current_filetype()
    return pi.live([[
        return vim.bo[vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())].filetype
    ]])
end

--- 真实菜单出现时按 Esc 取消，并把菜单信息记下来。
local function install_cancel_menu()
    pi.live([[
        _G.__sess_select = nil
        local original = vim.ui.select
        vim.ui.select = function(items, opts, on_choice)
            _G.__sess_select = { count = #items, prompt = opts and opts.prompt }
            vim.defer_fn(function()
                vim.api.nvim_feedkeys(
                    vim.api.nvim_replace_termcodes("\27\r", true, false, true), "n", false)
            end, 120)
            return original(items, opts, on_choice)
        end
    ]])
end

local function last_menu()
    return pi.live([[return _G.__sess_select]])
end

local function run()
    pi.command("PiChat")
    wait_for("面板打开", function() return harness.output(pi).text:find("pi 已连接", 1, true) ~= nil end)
    install_cancel_menu()

    -- 新建：宿主支持时真的新建，并只去掉命令行
    harness.submit(pi, "/new\n保留草稿")
    wait_for("新建会话", function()
        return view_text():find("[会话] 已新建会话", 1, true) ~= nil
    end)
    check(prompt_text() == "保留草稿", "新建后正文保留")
    check(not ("\n" .. view_text() .. "\n"):find("\n" .. "/new" .. "\n", 1, true), "新建命令没有发给模型")
    check(current_filetype() == "piprompt", "新建后焦点仍在提示输入框")

    -- 恢复：--no-session 没有落盘，如实说明限制
    harness.submit(pi, "/resume\n保留草稿")
    wait_for("恢复会话的限制", function()
        return view_text():find("没有落盘", 1, true) ~= nil
    end)
    check(prompt_text() == "/resume\n保留草稿", "缺少恢复能力时草稿不动")

    -- 会话树：真实 pi 返回条目，菜单取消后原文保留
    harness.submit(pi, "/tree\n保留草稿")
    wait_for("会话树菜单取消", function()
        local text = view_text()
        return text:find("已取消，当前分支未变", 1, true) ~= nil
            or text:find("还没有可导航的条目", 1, true) ~= nil
    end)
    local tree_menu = last_menu()
    if view_text():find("已取消", 1, true) ~= nil then
        check(tree_menu ~= nil and tree_menu.count >= 1, "真实会话树菜单列出了宿主返回的条目")
    end
    check(prompt_text() == "/tree\n保留草稿", "取消树菜单后草稿不动")

    -- fork：没有用户消息时说明限制，或菜单取消
    harness.submit(pi, "/fork\n保留草稿")
    wait_for("fork 的限制", function()
        local text = view_text()
        return text:find("没有可分支的用户消息", 1, true) ~= nil
            or text:find("已取消，当前会话未变", 1, true) ~= nil
    end)
    check(prompt_text() == "/fork\n保留草稿", "fork 不可用时草稿不动")

    -- 压缩：离线没有模型可用时也会给出明确的失败原因，进程仍可用
    harness.submit(pi, "/compact\n保留草稿")
    wait_for("压缩结果", function()
        local text = view_text()
        return text:find("已压缩上下文", 1, true) ~= nil or text:find("压缩失败", 1, true) ~= nil
    end)
    local carried = prompt_text()
    if carried == "保留草稿" then
        check(view_text():find("已压缩上下文", 1, true) ~= nil, "压缩成功时保留正文")
    else
        check(carried == "/compact\n保留草稿", "压缩失败时原文保留")
    end
    check(current_filetype() == "piprompt", "压缩后焦点仍在提示输入框")

    -- 会话命令全程不写 prompt，面板仍然可用
    check(not ("\n" .. view_text() .. "\n"):find("\n" .. "/compact" .. "\n", 1, true), "压缩命令没有发给模型")
    harness.submit(pi, "/thinking\n保留草稿")
    wait_for("后续命令仍可用", function()
        return view_text():find("[思考]", 1, true) ~= nil
    end)
    check(current_filetype() == "piprompt", "会话命令之后面板仍正常")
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
