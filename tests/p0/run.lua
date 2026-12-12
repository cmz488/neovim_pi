local ROOT = vim.fn.getcwd()
local temp = vim.fn.tempname()
vim.fn.mkdir(temp, "p", 448)
vim.fn.writefile({"test"}, temp .. "/probeFile.lua")
vim.o.columns = 110
vim.o.lines = 36
local job, view, channel, prompt
local reply, partial
local function screen()
    return table.concat(vim.api.nvim_buf_get_lines(view, 0, -1, false), "\n")
end

local function wait_for(label, predicate)
    assert(vim.wait(6000, predicate, 20), label .. "\n" .. screen())
    print("PASS " .. label)
end

local function visible(token)
    return screen():find(token, 1, true) ~= nil
end

local function stop()
    if channel then vim.fn.chanclose(channel); channel = nil end
    if job then
        vim.fn.jobstop(job)
        vim.fn.jobwait({job}, 2000)
        job = nil
    end
end

local function receive(_, lines)
    partial = partial .. table.concat(lines, "\n")
    if partial:sub(-1) == "\n" then
        reply = vim.json.decode(partial)
        partial = ""
    end
end

local function launch(name, files, other)
    local path = temp .. "/" .. name
    local cmd = {"pi", "--offline", "--no-session", "--no-tools", "--no-mcp", "--no-skills", "--no-context-files"}
    for _, file in ipairs(files) do
        vim.list_extend(cmd, {"-e", ROOT .. "/tests/p0/" .. file .. ".ts"})
    end
    vim.cmd("silent! only! | enew!")
    view = vim.api.nvim_get_current_buf()
    job = vim.fn.jobstart(cmd, {
        term = true, cwd = temp, clear_env = true, env = {
            LANG = "en_US.UTF-8", TMPDIR = temp,
            HOME = temp, PI_CODING_AGENT_DIR = temp .. "/agent", TERM = "xterm-256color",
            NVIM_PI_PROBE = path, NVIM_PI_OTHER = other and "1" or "",
            PATH = vim.fn.expand("~/.pi/agent/bin") .. ":" .. vim.env.PATH,
        },
    })
    assert(job > 0)
    vim.cmd("belowright 3new")
    prompt = vim.api.nvim_get_current_buf()
    wait_for(name .. " widget", function() return visible("P0_WIDGET") end)
    if name == "standalone" then
        assert(not vim.uv.fs_stat(path))
        return
    end
    wait_for(name .. " socket", function() return vim.uv.fs_stat(path) ~= nil end)
    partial = ""
    channel = vim.fn.sockconnect("pipe", path, {on_data = receive})
    assert(channel > 0)
end

local function request(draft)
    reply = nil
    vim.fn.chansend(channel, vim.json.encode({draft = draft}) .. "\n")
    assert(vim.wait(1500, function() return reply ~= nil end, 5), screen())
    return reply
end

local function sync()
    local lines = vim.api.nvim_buf_get_lines(prompt, 0, -1, false)
    local pos = vim.api.nvim_win_get_cursor(0)
    local prefix = lines[pos[1]]:sub(1, pos[2])
    local col = vim.fn.exists("*strutf16len") == 1 and vim.fn.strutf16len(prefix) or select(2, vim.str_utfindex(prefix))
    local text = table.concat(lines, "\n")
    local state = request({text = text, line = pos[1] - 1, col = col})
    assert(state.text == text and state.cursor.line == pos[1] - 1 and state.cursor.col == col, vim.inspect(state))
    assert(#state.submissions == 0)
end

local function edit(text)
    vim.api.nvim_buf_set_lines(prompt, 0, -1, false, vim.split(text, "\n", {plain=true}))
    vim.cmd("normal! G$l")
    sync()
end

local function send(keys)
    assert(vim.fn.mode() == "n" and vim.api.nvim_get_current_buf() == prompt)
    vim.fn.chansend(job, keys)
end

local function check_candidate(prefix, token)
    edit(prefix)
    wait_for("candidate " .. token, function() return visible(token) and request().candidates end)
    send("\t")
    wait_for("accept " .. token, function()
        local state = request()
        return not state.candidates and state.text:find(token, 1, true) ~= nil
    end)
    local text = request().text
    vim.api.nvim_buf_set_lines(prompt, 0, -1, false, {text})
    assert(vim.api.nvim_get_current_line() == text)
end

local function check_draft()
    edit("第一行🙂\n第二行")
    vim.cmd("normal! gg$l")
    sync()
    -- 将删除操作与初始化草稿分为两个撤销块。
    vim.bo.undolevels = vim.bo.undolevels
    vim.cmd("normal! 0x")
    sync()
    vim.cmd("silent undo")
    sync()
    assert(request().text == "第一行🙂\n第二行")
    edit("光标🙂示例\n下一行")
    vim.cmd("normal! gg02l")
    sync()
    assert(request().cursor.col == 2)
    assert(not visible("光标🙂示例"))
    print("PASS draft edit, undo, cursor and hidden editor")
end

local function check_menus()
    edit("/model")
    wait_for("model candidates ready", function() return request().candidates end)
    send("\r")
    wait_for("model menu", function() return not request().focused end)
    assert(not request({text = "ignore", line = 0, col = 0}).focused)
    send("\027")
    wait_for("cancel model menu", function() return request().focused end)
    assert(request().text == "")
    edit("/probe-menu")
    send("\r")
    wait_for("extension menu", function() return visible("P0_SELECT") and not request().focused end)
    send("\027[B")
    send("\r")
    wait_for("extension selection", function() return visible("P0_RESULT_second") and request().focused end)
end

local function check_submit()
    local text = "第一行🙂\n第二行"
    edit(text)
    send("\r")
    wait_for("single submit", function() return #request().submissions > 0 end)
    local state = request()
    assert(vim.deep_equal(state.submissions, {text}) and state.text == "", vim.inspect(state))
end

-- 子进程走真实终端输入解码，分别注入 CSI u 和传统回车。
local function check_keys()
    local path = temp .. "/keys"
    job = vim.fn.jobstart({vim.v.progpath, "-i", "NONE", "-n", "-u", ROOT .. "/tests/p0/keys.lua"}, {
        pty = true, env = {NVIM_PI_KEYS = path, TERM = "xterm-256color", HOME = temp},
    })
    assert(job > 0)
    assert(vim.wait(4000, function() return vim.fn.filereadable(path) == 1 end))
    vim.fn.chansend(job, "\027[13;2u\r")
    vim.wait(2000, function() return #vim.fn.readfile(path) >= 3 end)
    local keys = vim.fn.readfile(path)
    assert(vim.deep_equal(keys, {"ready", "newline", "submit"}), vim.inspect(keys))
    print("PASS Shift+Enter (CSI u) and Enter")
    stop()
end

local function run()
    check_keys()
    local enteredTerminal = false
    vim.api.nvim_create_autocmd("TermEnter", {
        callback = function() enteredTerminal = true end,
    })
    launch("standalone", {"fixture"})
    stop()
    launch("bridge", {"fixture", "bridge"})
    vim.wo.virtualedit = "onemore"
    check_draft()
    check_candidate("/mod", "/model")
    check_candidate("@probe", "probeFile.lua")
    check_menus()
    check_submit()
    stop()
    launch("otherLast", {"bridge", "fixture"}, true)
    wait_for("other editor wins", function() return visible("P0_OTHER_EDITOR") and not request().focused end)
    stop()
    launch("bridgeLast", {"fixture", "bridge"}, true)
    assert(request().focused and not visible("P0_OTHER_EDITOR"))
    print("PASS bridge wins")
    assert(not enteredTerminal)
    print("PASS no Terminal mode")
end

local ok, err = xpcall(run, debug.traceback)
stop()
vim.fn.delete(temp, "rf")
if not ok then print(err); vim.cmd("cquit 1") end
vim.cmd("qa!")
