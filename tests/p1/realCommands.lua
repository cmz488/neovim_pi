-- 真实离线 pi + 测试扩展：命令发现与执行
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"
local LOG = DIR .. "/commands.jsonl"
local ARGS = "中文 参数"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(DIR .. "/bin", "p")
vim.fn.mkdir(DIR .. "/agent/prompts", "p")
vim.fn.mkdir(DIR .. "/agent/skills/演示技能", "p")
vim.fn.writefile({
    "---",
    "name: 演示技能",
    "description: 本地测试技能",
    "---",
    "这是测试技能正文。",
}, DIR .. "/agent/skills/演示技能/SKILL.md")
vim.fn.writefile({
    "---",
    "description: 审查改动",
    "---",
    "请审查 ${@:-全部改动}",
}, DIR .. "/agent/prompts/review.md")

local executable = vim.fn.exepath("pi")
assert(executable ~= "", "PATH 中找不到 pi")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(executable)
        .. " --offline --no-session --no-tools --no-mcp --no-context-files -e "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/commandProbe.ts") .. ' "$@"',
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
        NVIM_PI_COMMAND_LOG = LOG,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
})

local function output() return harness.output(pi).text end
local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end
vim.opt.runtimepath:prepend(ROOT)
local command_module = require("neovimPi.commands")

-- 插件接到 RPC 的内置命令：真实 pi 的 get_commands 不返回它们
local BUILTINS = {
    "model", "thinking", "new", "resume", "session",
    "tree", "fork", "clone", "compact",
}

local function command_items(prefix)
    return pi.live([[
        local result = {}
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            if vim.bo[buf].filetype == "piprompt" and vim.b[buf].pi_commands then
                result = vim.b[buf].pi_commands((...))
            end
        end
        return result
    ]], { prefix or "/" })
end

local function run()
    pi.command("PiChat")
    -- 内置命令一启动就在列表里，所以等扩展命令真的到达，而不是等非空
    wait_for("真实 pi 返回扩展命令", function()
        for _, item in ipairs(command_items("/")) do
            if item.name == "echo-args" then return true end
        end
        return false
    end)
    local list = command_items("/")
    local names, sources = {}, {}
    for _, item in ipairs(list) do
        names[item.name] = true
        sources[item.name] = item.source
    end
    check(names["echo-args"] == true, "发现扩展注册的命令")
    check(sources["echo-args"] == "extension", "扩展命令来源正确")
    check(names["review"] == true, "发现提示模板命令")
    check(sources["review"] == "prompt", "模板命令来源正确")
    check(names["skill:演示技能"] == true, "发现本地技能命令")
    check(sources["skill:演示技能"] == "skill", "技能命令来源正确")
    local skill_name
    for _, item in ipairs(list) do
        if item.source == "skill" then skill_name = command_module.display_name(item) end
    end
    check(skill_name == "skill:演示技能", "技能名自带 skill: 前缀，不重复添加")

    -- 内置命令：真实 pi 不把它们放进 get_commands，要插件自己并进来
    for _, name in ipairs(BUILTINS) do
        check(names[name] == true, "真实候选里有内置 /" .. name)
    end
    for _, name in ipairs(BUILTINS) do
        check(sources[name] == "builtin", "内置 /" .. name .. " 的来源标记是 builtin")
    end
    local described = 0
    for _, item in ipairs(list) do
        if sources[item.name] == "builtin" and type(item.description) == "string" and item.description ~= "" then
            described = described + 1
        end
    end
    check(described == #BUILTINS, "每条内置命令都带说明")
    local only_builtin = command_items("/mo")
    check(#only_builtin == 1 and only_builtin[1].name == "model", "前缀 /mo 收窄到内置 /model")

    local function logged()
        if vim.fn.filereadable(LOG) == 0 then return {} end
        local entries = {}
        for _, line in ipairs(vim.fn.readfile(LOG)) do
            local ok, record = pcall(vim.json.decode, line)
            if ok and type(record) == "table" then entries[#entries + 1] = record end
        end
        return entries
    end

    harness.submit(pi, "/echo-args " .. ARGS)
    wait_for("扩展命令收到参数", function()
        for _, entry in ipairs(logged()) do
            if entry.kind == "command" and entry.args == ARGS then return true end
        end
        return false
    end)
    check(not output():find("命令 prompt 失败", 1, true), "真实 pi 接受了命令提示\n" .. output())

    -- 模板：命令被发现，发送时参数原样到达 pi（展开由 pi 负责）
    local before = #logged()
    harness.submit(pi, "/review " .. ARGS)
    wait_for("模板命令被 pi 接收", function()
        local entries = logged()
        for index = before + 1, #entries do
            local entry = entries[index]
            if entry.kind == "input" and entry.text:find("/review " .. ARGS, 1, true) then return true end
        end
        return false
    end)
    check(not output():find("命令 prompt 失败", 1, true), "模板命令没有被 pi 拒绝")

    -- 技能：命令被发现，中文参数原样到达 pi（展开由 pi 负责）
    local before_skill = #logged()
    harness.submit(pi, "/skill:演示技能 " .. ARGS)
    wait_for("技能命令与参数到达 pi", function()
        local entries = logged()
        for index = before_skill + 1, #entries do
            local entry = entries[index]
            if entry.kind == "input" and entry.text == "/skill:演示技能 " .. ARGS then return true end
        end
        return false
    end)
    check(not output():find("命令 prompt 失败", 1, true), "技能命令没有被 pi 拒绝")
    -- 内置命令：回车走 RPC，不作为提示发给 pi
    local before_builtin = #logged()
    harness.submit(pi, "/model")
    wait_for("内置 /model 打开模型菜单流程", function()
        return output():find("模型", 1, true) ~= nil
    end)
    check(not output():find("是内置操作，需要在 pi 界面里执行", 1, true),
        "内置 /model 不再提示需要在 pi 界面执行")
    vim.wait(300)
    check(#logged() == before_builtin, "内置 /model 没有作为提示发给 pi")

    harness.submit(pi, "/new")
    wait_for("内置 /new 新建会话", function()
        return output():find("已新建会话", 1, true) ~= nil
    end)
    check(#logged() == before_builtin, "内置 /new 没有作为提示发给 pi")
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
