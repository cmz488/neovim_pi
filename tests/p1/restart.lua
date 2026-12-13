-- Neovim 0.13 原生 :restart 后的面板交接：真实终端里跑子进程，逐项核对红绿
local ROOT = vim.fn.getcwd()
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project 甲"
local OTHER = DIR .. "/project 乙"
local BIN = DIR .. "/bin"
local HOME = DIR .. "/home"
local AGENT = DIR .. "/agent"
local DRAFT_HEAD = "草稿第一行"
local RESUMED = "原会话的回复"

local node = vim.fn.exepath("node")
local python = vim.fn.exepath("python3")
assert(node ~= "", "PATH 中找不到 node")
if python == "" then
    print("SKIP 需要 python3 提供真实终端")
    vim.cmd("qa!")
    return
end

for _, dir in ipairs({ PROJECT, OTHER }) do
    vim.fn.mkdir(dir .. "/.git", "p")
    vim.fn.writefile({ "示例" }, dir .. "/f.txt")
end
vim.fn.mkdir(BIN, "p")
vim.fn.mkdir(HOME, "p")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(node) .. " "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/restartPi.js") .. ' "$(pwd)" "$@"',
}, BIN .. "/pi")
vim.fn.setfperm(BIN .. "/pi", "rwx------")

--- 每次运行一份独立沙箱：启动日志、RPC 日志、会话文件与界面快照都在里面。
local function sandbox(case)
    local dir = DIR .. "/case-" .. case
    vim.fn.mkdir(dir, "p")
    for _, name in ipairs({ "launch.log", "rpc.log", "run.txt", "step1.json", "step1b.json",
        "step2.json", "exit.json", "manual-session.vim" }) do
        vim.fn.delete(dir .. "/" .. name)
    end
    -- pi 只有聊过才落盘会话；给替身一个真实存在的会话文件
    vim.fn.writefile({ vim.json.encode({ type = "session", id = "session-1", cwd = PROJECT }) },
        dir .. "/original-session.jsonl")
    return dir
end

local function child_env(case)
    local dir = DIR .. "/case-" .. case
    return {
        PATH = BIN .. ":/usr/bin:/bin:/usr/sbin:/sbin:" .. vim.env.PATH,
        HOME = HOME,
        XDG_CONFIG_HOME = DIR .. "/xdg/config",
        XDG_STATE_HOME = DIR .. "/xdg/state",
        XDG_DATA_HOME = DIR .. "/xdg/data",
        XDG_CACHE_HOME = DIR .. "/xdg/cache",
        PI_CODING_AGENT_DIR = AGENT,
        NVIM_PI_ROOT = ROOT,
        NVIM_PI_SANDBOX = dir,
        NVIM_PI_LAUNCH = dir .. "/launch.log",
        NVIM_PI_RPC_LOG = dir .. "/rpc.log",
        NVIM_PI_SESSION = dir .. "/original-session.jsonl",
        TUI_LOG = dir .. "/tui.log",
        TUI_COLS = "120",
        TUI_ROWS = "34",
        TUI_TIMEOUT = "30",
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    }
end

--- 在真实终端里跑一份子 Neovim；返回退出码与它写下的快照。
local function run_tui(name, opts)
    local dir = sandbox(name)
    local env = child_env(name)
    if opts.scenario then env.NVIM_PI_SCENARIO = opts.scenario end
    if opts.draft then env.NVIM_PI_DRAFT = opts.draft end
    if opts.no_state then env.NVIM_PI_NO_STATE = "1" end
    if opts.no_resume then env.NVIM_PI_NO_RESUME = "1" end
    local output = {}
    local job = vim.fn.jobstart({ python, ROOT .. "/tests/p1/tuiRestart.py", vim.v.progpath,
        "-u", ROOT .. "/tests/p1/restartInit.lua", "-i", "NONE" }, {
        cwd = opts.dir,
        env = env,
        clear_env = true,
        stdout_buffered = false,
        on_stdout = function(_, data)
            for _, line in ipairs(data) do
                if line ~= "" then output[#output + 1] = line end
            end
        end,
        on_stderr = function(_, data)
            for _, line in ipairs(data) do
                if line ~= "" then output[#output + 1] = line end
            end
        end,
    })
    assert(job > 0, "无法启动终端用例 " .. name)
    local codes = vim.fn.jobwait({ job }, 40000)
    return { name = name, dir = dir, code = codes[1], output = table.concat(output, "\n") }
end

local function read_json(case, name)
    local path = case.dir .. "/" .. name
    if vim.fn.filereadable(path) == 0 then return nil end
    local ok, decoded = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
    return ok and decoded or nil
end

local function read_lines(path)
    if vim.fn.filereadable(path) == 0 then return {} end
    return vim.fn.readfile(path)
end

--- 快照里指定类型的窗口。
local function of_type(snapshot, filetype)
    local found = {}
    for _, win in ipairs(snapshot and snapshot.windows or {}) do
        if win.filetype == filetype then found[#found + 1] = win end
    end
    return found
end

local function launch_count(case)
    return #read_lines(case.dir .. "/launch.log")
end

--- RPC 日志里某类命令出现次数，detail 给定时还要匹配原文。
local function rpc_count(case, kind, detail)
    local count = 0
    for _, line in ipairs(read_lines(case.dir .. "/rpc.log")) do
        local _, found, extra = line:match("^(.-)\t(.-)\t(.*)$")
        if found == kind and (detail == nil or extra == detail) then count = count + 1 end
    end
    return count
end

--- 指定项目下仍在运行的替身进程数。
local function live_processes(root)
    local listing = vim.fn.system({ "ps", "-A", "-ww", "-o", "command" })
    local count = 0
    for line in listing:gmatch("[^\n]+") do
        if line:find("restartPi.js", 1, true) and line:find(root, 1, true) then count = count + 1 end
    end
    return count
end

--- 用例结束后不该留下替身进程。
local function assert_no_leftovers(case, project)
    assert(live_processes(vim.uv.fs_realpath(project)) == 0, "用例留下了 pi 进程：" .. case.name)
end

local function describe(case)
    return string.format("用例 %s（退出码 %s）\n%s", case.name, tostring(case.code), case.output)
end

--- 场景可见：重启后恢复同一项目的双窗、原会话与草稿，且只起一个进程。
local function check_visible()
    local case = run_tui("visible", { dir = PROJECT })
    assert(case.code == 0, "终端用例没有正常结束\n" .. describe(case))
    local first, second = read_json(case, "step1.json"), read_json(case, "step2.json")
    assert(first and second, "缺少界面快照\n" .. describe(case))
    assert(second.startreason == "restart", "启动原因不是 restart：" .. tostring(second.startreason))

    local outputs, prompts = of_type(second, "pioutput"), of_type(second, "piprompt")
    assert(#outputs == 1 and #prompts == 1, "重启后不是一对输出区与输入框\n" .. describe(case))
    assert(#second.windows == 3, ("重启后窗口数为 %d，应为用户窗口加面板双窗"):format(#second.windows))
    assert(outputs[1].piRoot ~= nil, "输出区缺少项目归属")
    assert(vim.uv.fs_realpath(outputs[1].piRoot) == vim.uv.fs_realpath(PROJECT), "输出区不属于原项目")
    assert(outputs[1].width == of_type(first, "pioutput")[1].width,
        ("面板宽度没有恢复：%d → %d"):format(of_type(first, "pioutput")[1].width, outputs[1].width))
    assert(prompts[1].text == DRAFT_HEAD .. "\n第二行 带空格 ", "草稿没有恢复：" .. vim.inspect(prompts[1].text))
    assert(vim.deep_equal(prompts[1].cursor, { 2, 10 }), "草稿光标没有恢复：" .. vim.inspect(prompts[1].cursor))
    for _, field in ipairs({ "M2", "high", "42%" }) do
        assert(prompts[1].bar:find(field, 1, true), "重启后顶栏缺少 " .. field .. "，实际为 " .. prompts[1].bar)
    end
    assert(outputs[1].text:find(RESUMED, 1, true), "输出区没有原会话内容\n" .. describe(case))
    assert(second.state_env == "" or second.state_env == vim.NIL, "交接用的环境变量留在新进程里")
    assert(launch_count(case) == 2, ("pi 启动次数为 %d，应为两次"):format(launch_count(case)))
    assert(rpc_count(case, "switch_session") == 1,
        ("切回原会话的请求数为 %d"):format(rpc_count(case, "switch_session")))
    assert(rpc_count(case, "switch_session", case.dir .. "/original-session.jsonl") == 1, "切换的不是原会话文件")
    assert(rpc_count(case, "get_entries", "resumed") >= 1, "重启后没有读取原会话历史")
    assert(rpc_count(case, "prompt") == 0, "重启后自动发送了提示")
    assert_no_leftovers(case, PROJECT)
    print("PASS 可见面板在 :restart 后恢复双窗、原会话与草稿")
end

--- 场景隐藏：重启后不打开面板，也不额外起进程。
local function check_hidden()
    local case = run_tui("hidden", { dir = PROJECT, scenario = "hidden" })
    assert(case.code == 0, "终端用例没有正常结束\n" .. describe(case))
    local first, second = read_json(case, "step1.json"), read_json(case, "step2.json")
    assert(second, "缺少重启后的快照\n" .. describe(case))
    assert(#of_type(first, "pioutput") == 1, "隐藏前没有面板")
    assert(#of_type(second, "pioutput") == 0 and #of_type(second, "piprompt") == 0,
        "隐藏的面板在重启后自己打开了\n" .. describe(case))
    assert(launch_count(case) == 1, "隐藏面板却在重启后起了进程")
    assert(rpc_count(case, "switch_session") == 0, "隐藏面板却切了会话")
    assert_no_leftovers(case, PROJECT)
    print("PASS 隐藏面板在 :restart 后保持隐藏且不起进程")
end

--- 没有会话标识时（pi 还没落盘、或旧版不回 get_state）只恢复面板与草稿。
local function check_no_session()
    local case = run_tui("nosession", { dir = OTHER, no_state = true, no_resume = true })
    assert(case.code == 0, "无会话用例没有正常结束\n" .. describe(case))
    local second = read_json(case, "step2.json")
    assert(second, "缺少重启后的快照\n" .. describe(case))
    local prompt = of_type(second, "piprompt")[1]
    assert(prompt and #of_type(second, "pioutput") == 1, "没有会话时也应当恢复双窗\n" .. describe(case))
    assert(prompt.text == DRAFT_HEAD .. "\n第二行 带空格 ", "没有会话时草稿没恢复")
    assert(launch_count(case) == 2, "没有会话时起的进程数不对")
    assert(rpc_count(case, "switch_session") == 0, "没有会话文件却发了切换请求")
    assert_no_leftovers(case, OTHER)
    print("PASS 没有会话标识时只恢复面板与草稿")
end

--- 场景 :mksession：面板不写进会话文件，也不因为写会话被关掉。
local function check_mksession()
    local case = run_tui("mksession", { dir = OTHER, scenario = "mksession" })
    assert(case.code == 0, "写会话用例没有正常结束\n" .. describe(case))
    local before, after = read_json(case, "step1.json"), read_json(case, "step1b.json")
    assert(before and after, "缺少 :mksession 前后的快照\n" .. describe(case))
    local prompt = of_type(after, "piprompt")[1]
    assert(prompt and #of_type(after, "pioutput") == 1, "写会话后面板没有回来\n" .. describe(case))
    assert(prompt.text == of_type(before, "piprompt")[1].text, "写会话后草稿变了")
    assert(#after.windows == #before.windows, "写会话后窗口数变了")
    assert(launch_count(case) == 1, "写会话后多起了进程")
    assert_no_leftovers(case, OTHER)
    local file = case.dir .. "/manual-session.vim"
    assert(vim.fn.filereadable(file) == 1, "没有写出会话文件")
    local body = table.concat(read_lines(file), "\n")
    assert(not body:find("piprompt", 1, true) and not body:find("pioutput", 1, true),
        "面板缓冲区被写进了会话文件")
    print("PASS :mksession 不带走面板，面板也不会被关掉")
end

--- 场景 restart!：不保存会话，因此也不恢复面板。
local function check_bang()
    local case = run_tui("bang", { dir = PROJECT, scenario = "bang" })
    assert(case.code == 0, "终端用例没有正常结束\n" .. describe(case))
    local second = read_json(case, "step2.json")
    assert(second, "缺少 restart! 之后的快照\n" .. describe(case))
    assert(second.startreason == "restart!", "启动原因不是 restart!：" .. tostring(second.startreason))
    assert(#of_type(second, "pioutput") == 0, "restart! 之后不该恢复面板\n" .. describe(case))
    assert(#second.windows == 1, "restart! 之后窗口数不对：" .. tostring(#second.windows))
    assert(launch_count(case) == 1, "restart! 之后多起了进程")
    assert_no_leftovers(case, PROJECT)
    print("PASS restart! 不恢复面板，也不额外起进程")
end

--- 场景普通启动：没有交接状态时什么都不做。
local function check_startup()
    local case = run_tui("startup", { dir = OTHER, scenario = "startup" })
    assert(case.code == 0, "普通启动没有正常结束\n" .. describe(case))
    local first = read_json(case, "step1.json")
    assert(first, "缺少普通启动的快照\n" .. describe(case))
    assert(first.startreason == "normal", "普通启动原因不对：" .. tostring(first.startreason))
    assert(#of_type(first, "pioutput") == 0, "普通启动自己打开了面板")
    assert(launch_count(case) == 0, "普通启动起了 pi 进程")
    print("PASS 普通启动不打开面板、不起进程")
end

--- 两个实例同时重启：各自恢复自己的项目与草稿，互不串台。
local function check_isolation()
    local draft_a = DRAFT_HEAD .. " 甲\n第二行 甲 "
    local draft_b = DRAFT_HEAD .. " 乙\n第二行 乙 "
    local a = sandbox("isolation-a")
    local b = sandbox("isolation-b")
    local jobs = {}
    for index, item in ipairs({
        { name = "isolation-a", dir = PROJECT, draft = draft_a },
        { name = "isolation-b", dir = OTHER, draft = draft_b },
    }) do
        local env = child_env(item.name)
        env.NVIM_PI_DRAFT = item.draft
        jobs[index] = vim.fn.jobstart({ python, ROOT .. "/tests/p1/tuiRestart.py", vim.v.progpath,
            "-u", ROOT .. "/tests/p1/restartInit.lua", "-i", "NONE" }, {
            cwd = item.dir, env = env, clear_env = true,
        })
        assert(jobs[index] > 0, "无法启动隔离用例 " .. item.name)
    end
    vim.fn.jobwait(jobs, 40000)

    local cases = { { dir = a, draft = draft_a, project = PROJECT }, { dir = b, draft = draft_b, project = OTHER } }
    for index, item in ipairs(cases) do
        local snapshot = read_json(item, "step2.json")
        assert(snapshot, "隔离用例 " .. index .. " 缺少快照")
        local prompt = of_type(snapshot, "piprompt")[1]
        assert(prompt, "隔离用例 " .. index .. " 没有恢复输入框")
        assert(prompt.text == item.draft, "隔离用例 " .. index .. " 的草稿串台：" .. vim.inspect(prompt.text))
        assert(vim.uv.fs_realpath(prompt.piRoot or "") == vim.uv.fs_realpath(item.project),
            "隔离用例 " .. index .. " 的项目串台：" .. tostring(prompt.piRoot))
        assert(launch_count(item) == 2, "隔离用例 " .. index .. " 的启动次数不对")
        assert_no_leftovers({ name = "isolation-" .. index }, item.project)
    end
    print("PASS 同时重启的两个实例各自恢复，互不串台")
end

--- 草稿不进普通文件：项目、HOME、XDG 与 pi 目录里都没有草稿原文。
local function check_no_files()
    local token = "草稿标记-Zx9Q"
    local case = run_tui("files", { dir = PROJECT, draft = token .. "\n第二行 " })
    assert(case.code == 0, "用例没有正常结束\n" .. describe(case))
    local second = read_json(case, "step2.json")
    assert(second and of_type(second, "piprompt")[1], "草稿没有恢复\n" .. describe(case))
    assert(of_type(second, "piprompt")[1].text:find(token, 1, true), "恢复的草稿内容不对")
    assert_no_leftovers(case, PROJECT)
    local scanned = { PROJECT, OTHER, HOME, DIR .. "/xdg", AGENT, DIR .. "/case-files" }
    local hits = {}
    for _, dir in ipairs(scanned) do
        for _, path in ipairs(vim.fn.globpath(dir, "**/*", false, true)) do
            local name = vim.fn.fnamemodify(path, ":t")
            local ours = name:match("^step%d%.json$") or name == "watchdog.json" or name == "exit.json"
                or name == "tui.log"
            if not ours and vim.fn.filereadable(path) == 1 and vim.fn.getfsize(path) < 1024 * 1024 then
                local text = table.concat(vim.fn.readfile(path, "b"), "\n")
                if text:find(token, 1, true) then hits[#hits + 1] = path end
            end
        end
    end
    assert(#hits == 0, "草稿被写进了普通文件：" .. vim.inspect(hits))
    print("PASS 草稿只经过内存与环境变量，没有写进普通文件")
end

local function run()
    check_startup()
    check_visible()
    check_hidden()
    check_mksession()
    check_no_session()
    check_bang()
    check_isolation()
    check_no_files()
end

local ok, err = xpcall(run, debug.traceback)
if ok then
    vim.fn.delete(DIR, "rf")
end
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
