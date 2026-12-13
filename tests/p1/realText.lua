-- 真实离线 pi + 测试扩展：选择、单行输入与多行编辑的连续问答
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

--- 弹窗关闭后可能停在插入模式，按键前先回到普通模式。
local function ensure_normal()
    pi.live([[
        if vim.fn.mode() ~= "n" then vim.cmd("stopinsert") end
    ]])
    vim.wait(30)
end

local function keys(sequence)
    ensure_normal()
    pi.live([[
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes((...), true, false, true), "xt", false)
    ]], { sequence })
    vim.wait(60)
end

--- 找当前对话框：返回 filetype、标题、缓冲区内容与占位提示。
local function dialog()
    return pi.live([[
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local buf = vim.api.nvim_win_get_buf(win)
            local ft = vim.bo[buf].filetype
            if ft == "piinput" or ft == "pieditor" or ft == "pidialog" then
                local config = vim.api.nvim_win_get_config(win)
                local title = config.title and config.title[1] and config.title[1][1] or ""
                return {
                    ft = ft,
                    title = title,
                    lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
                    placeholder = vim.b[buf].pi_placeholder,
                }
            end
        end
        return false
    ]])
end

local function dialog_text()
    local current = dialog()
    if not current then return "" end
    return table.concat(current.lines, "\n")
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
    pi.live([[
        local win
        for _, candidate in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.bo[vim.api.nvim_win_get_buf(candidate)].filetype == "piprompt" then win = candidate end
        end
        vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(win), 0, -1, false, { "原草稿" })
    ]])

    check(prompt_text() == "原草稿", "问答前草稿保持原样")

    -- 选择 → 单行输入 → 多行编辑
    harness.submit(pi, "/askmix")
    wait_for("弹出选择", function()
        local current = dialog()
        return current and current.ft == "pidialog" and current.title:find("选择", 1, true) ~= nil
    end)
    keys("j")
    keys("<CR>")
    wait_for("弹出单行输入", function()
        local current = dialog()
        return current and current.ft == "piinput"
    end)
    local input = dialog()
    check(input.title:find("姓名", 1, true) ~= nil, "input 显示标题")
    check(input.placeholder == "输入姓名", "input 显示占位提示")
    keys("i张三<CR>")
    wait_for("弹出多行编辑", function()
        local current = dialog()
        return current and current.ft == "pieditor"
    end)
    check(vim.inspect(dialog().lines) == vim.inspect({ "第一行", "第二行 中文" }), "editor 保留预填多行中文")
    keys("Go第三行<CR>第四行<Esc>")
    check(vim.inspect(dialog().lines) == vim.inspect({ "第一行", "第二行 中文", "第三行", "第四行" }),
        "editor 普通回车只换行")
    keys("<C-s>")
    wait_for("扩展收到问答序列", function()
        local value = entry("mix")
        return value ~= nil and value.text ~= nil
    end)
    local mix = entry("mix")
    check(mix.choice == "乙型", "选择结果按选项原文回传")
    check(mix.name == "张三", "单行输入回传完整值")
    check(mix.text == "第一行\n第二行 中文\n第三行\n第四行", "多行编辑回传完整文本")
    check(not dialog(), "答完最后一问弹窗关闭")
    check(prompt_text() == "", "弹窗没有写入提示草稿")

    -- 空值：提交空字符串，不是取消
    harness.submit(pi, "/asktext empty")
    wait_for("空值输入", function()
        local current = dialog()
        return current and current.ft == "piinput" and current.title:find("姓名", 1, true) ~= nil
    end)
    keys("<CR>")
    wait_for("空值后的编辑", function()
        local current = dialog()
        return current and current.ft == "pieditor"
    end)
    keys("<C-s>")
    wait_for("扩展收到空值与默认编辑", function() return entry("empty") ~= nil end)
    local empty = entry("empty")
    check(empty.name == "", "空输入回传空字符串")
    check(empty.text == "预填", "编辑器不改预填直接提交")
    check(prompt_text() == "", "空值问答没有写入提示草稿")

    -- 取消：和空值语义不同
    harness.submit(pi, "/asktext cancel")
    wait_for("取消用的输入框", function()
        local current = dialog()
        return current and current.ft == "piinput"
    end)
    keys("<Esc>")
    wait_for("扩展收到取消", function() return entry("cancel") ~= nil end)
    check(entry("cancel").name == "undefined", "取消回传 cancelled")
    check(prompt_text() == "", "取消问答没有写入提示草稿")

    -- 超时：客户端撤界面不答复，pi 自己按超时收尾
    harness.submit(pi, "/asktext timeout")
    wait_for("限时输入", function()
        local current = dialog()
        return current and current.ft == "piinput"
    end)
    vim.wait(500)
    check(not dialog(), "超时后输入框撤销")
    wait_for("扩展收到超时", function() return entry("timeout") ~= nil end)
    check(entry("timeout").name == "undefined", "超时由 pi 收尾")

    -- 全程焦点回到提示框，草稿不变
    wait_for("焦点回到提示框", function()
        return pi.live([[
            local buf = vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())
            return vim.bo[buf].filetype == "piprompt"
        ]])
    end)
    check(prompt_text() == "", "全部问答结束后草稿仍为空")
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
