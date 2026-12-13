-- :restart 真实终端里的驱动：第一次打开面板并写草稿，重启后观察界面并写快照
-- 场景由 NVIM_PI_SCENARIO 选择：visible（默认）、hidden、bang、startup
local ROOT = assert(vim.env.NVIM_PI_ROOT, "缺少 NVIM_PI_ROOT")
local SANDBOX = assert(vim.env.NVIM_PI_SANDBOX, "缺少 NVIM_PI_SANDBOX")
local SCENARIO = vim.env.NVIM_PI_SCENARIO or "visible"
local DRAFT = vim.env.NVIM_PI_DRAFT or "草稿第一行\n第二行 带空格 "
local RESUMED = "原会话的回复"

vim.o.laststatus = 3
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"
vim.opt.more = false
vim.opt.mouse = ""
vim.opt.runtimepath:prepend(ROOT)

--- 记录本次是启动后的第几次运行，:restart 会带着同一份 argv 重来一次。
local function run_index()
    local path = SANDBOX .. "/run.txt"
    local count = 0
    if vim.fn.filereadable(path) == 1 then count = tonumber(vim.fn.readfile(path)[1]) or 0 end
    count = count + 1
    vim.fn.writefile({ tostring(count) }, path)
    return count
end

local RUN = 0

--- 当前界面快照：窗口、缓冲区类型、面板归属、正文与草稿光标。
local function snapshot()
    local api = vim.api
    local windows = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local buf = api.nvim_win_get_buf(win)
        windows[#windows + 1] = {
            win = win,
            width = api.nvim_win_get_width(win),
            bar = api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str,
            height = api.nvim_win_get_height(win),
            filetype = vim.bo[buf].filetype,
            buftype = vim.bo[buf].buftype,
            piRoot = vim.b[buf].piRoot,
            cursor = api.nvim_win_get_cursor(win),
            text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"),
        }
    end
    return {
        run = RUN,
        scenario = SCENARIO,
        startreason = (pcall(function() return vim.v.startreason end)) and vim.v.startreason or "",
        exitreason = (pcall(function() return vim.v.exitreason end)) and vim.v.exitreason or "",
        cwd = vim.fn.getcwd(),
        columns = vim.o.columns,
        windows = windows,
        -- 交接用的环境变量读后即清，重启后不应再留给子进程
        state_env = vim.fn.getenv("NVIM_PI_RESTART_STATE"),
    }
end

--- 找到提示输入框。
local function prompt_buf()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "piprompt" then return buf end
    end
end

local function write_json(name, data)
    vim.fn.writefile({ vim.json.encode(data) }, string.format("%s/%s", SANDBOX, name))
end

local function quit(code, reason)
    write_json("exit.json", { run = RUN, reason = reason, code = code })
    pcall(vim.cmd, code == 0 and "qall!" or "cquit 1")
end

RUN = run_index()
vim.cmd("runtime plugin/neovimPi.lua")
-- 检查卡住时也要退出，父测试不会等下去
vim.defer_fn(function()
    write_json("watchdog.json", snapshot())
    quit(1, "watchdog")
end, 15000)

--- 场景 startup：普通启动不应自己打开面板，也不该起进程。
if SCENARIO == "startup" then
    vim.defer_fn(function()
        write_json("step1.json", snapshot())
        quit(0, "startup")
    end, 300)
    return
end

--- 第一次运行：按场景开面板、写草稿，然后重启。
local function prepare()
    vim.cmd("PiChat")
    -- 等面板双窗与 pi 的会话标识就绪，模拟用户已经聊过一轮
    vim.wait(8000, function()
        local buf = prompt_buf()
        if not buf then return false end
        local outputs = 0
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "pioutput" then outputs = outputs + 1 end
        end
        return outputs == 1 and vim.b[buf].piSessionFile ~= nil
    end, 50)
    local buf = assert(prompt_buf(), "未找到提示输入框")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(DRAFT, "\n", { plain = true }))
    local win = vim.fn.bufwinid(buf)
    vim.api.nvim_win_set_cursor(win, { 2, 10 })
    vim.wait(300)
    write_json("step1.json", snapshot())
    if SCENARIO == "hidden" then vim.cmd("PiHide") end
    if SCENARIO == "mksession" then
        -- 用户手写会话文件：面板不应该跟着进文件，也不能因此关掉
        vim.cmd("mksession! " .. vim.fn.fnameescape(SANDBOX .. "/manual-session.vim"))
        vim.wait(600)
        write_json("step1b.json", snapshot())
        return quit(0, "mksession")
    end
    vim.defer_fn(function()
        vim.cmd(SCENARIO == "bang" and "restart!" or "restart")
    end, 100)
end

--- 第二次运行：等面板恢复，然后写快照退出。
local function observe()
    local function restored()
        local outputs, prompts = 0, 0
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local filetype = vim.bo[vim.api.nvim_win_get_buf(win)].filetype
            if filetype == "pioutput" then outputs = outputs + 1 end
            if filetype == "piprompt" then prompts = prompts + 1 end
        end
        return outputs == 1 and prompts == 1
    end
    vim.wait(5000, restored, 50)
    if SCENARIO == "visible" and vim.env.NVIM_PI_NO_RESUME ~= "1" then
        vim.wait(5000, function()
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                local buf = vim.api.nvim_win_get_buf(win)
                if vim.bo[buf].filetype == "pioutput" then
                    local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
                    return text:find(RESUMED, 1, true) ~= nil
                end
            end
            return false
        end, 50)
    end
    write_json("step2.json", snapshot())
    quit(0, "observed")
end

-- 不能在 -u 里阻塞：会话恢复与 VimEnter 都要等启动走完
vim.api.nvim_create_autocmd("VimEnter", {
    once = true,
    callback = function()
        vim.defer_fn(function()
            if RUN == 1 then
                prepare()
            else
                observe()
            end
        end, 80)
    end,
})
