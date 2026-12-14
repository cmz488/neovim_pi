-- 全局状态栏下的闪烁回归：用户的状态栏插件（如 lualine 的 globalstatus）把各窗口的局部
-- statusline 写成自己的内容，面板刷新状态时不得把它清空或占为己有，否则全局底栏会在
-- 「用户状态栏」和「一整行空白」之间闪。
-- 三种刷新来源分开重放：扩展状态、启动期状态回包、其它插件触发的窗口事件。
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

vim.fn.mkdir(PROJECT .. "/.git", "p")

local env = {
    HOME = DIR .. "/home",
    XDG_CONFIG_HOME = DIR .. "/config",
    XDG_DATA_HOME = DIR .. "/data",
    XDG_STATE_HOME = DIR .. "/state",
    XDG_CACHE_HOME = DIR .. "/cache",
    PI_CODING_AGENT_DIR = DIR .. "/pi",
    PATH = vim.env.PATH,
    LANG = "en_US.UTF-8",
    TERM = "xterm-256color",
}
vim.fn.mkdir(env.HOME, "p")

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function count_of(text, needle)
    local found, start = 0, 1
    while true do
        local at = text:find(needle, start, true)
        if not at then return found end
        found = found + 1
        start = at + #needle
    end
end

-- 子进程：读屏、pi 替身、第三方状态栏模型与三种刷新来源
local HELPERS = [[
    local root = ...
    local api = vim.api
    local module = dofile(root .. "/tests/p1/stub.lua")
    _G.PI_MODULE = module
    _G.PI_STUB = module.install()
    vim.o.laststatus = 3
    _G.PI_BAR = "%#PiFake# 第三方状态栏 1:1 %*"

    local function win_of(filetype)
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
            if vim.bo[api.nvim_win_get_buf(win)].filetype == filetype then return win end
        end
    end
    _G.PI_WIN = win_of

    local function prompt_win() return win_of("piprompt") end
    local function view_win() return win_of("pioutput") end

    local function local_statusline(win)
        if not win then return nil end
        return api.nvim_get_option_value("statusline", { scope = "local", win = win })
    end
    _G.PI_LOCAL = local_statusline

    -- 第三方状态栏的一次刷新：和 lualine 一样把每个窗口的局部 statusline 写成自己的内容
    _G.PI_THIRD_PARTY = function()
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
            vim.wo[win].statusline = _G.PI_BAR
        end
    end

    --- 交棒给第三方状态栏并确认它真的持有：面板在别处的迟到刷新会让第一次不成立。
    _G.PI_SETTLE = function()
        for _ = 1, 10 do
            _G.PI_THIRD_PARTY()
            vim.wait(60)
            if local_statusline(prompt_win()) == _G.PI_BAR and local_statusline(view_win()) == _G.PI_BAR then
                return true
            end
        end
        return false
    end

    -- 当前窗口的状态栏展开成真正画出来的文字
    _G.PI_EVAL_BAR = function()
        local win = api.nvim_get_current_win()
        local ok, evaluated = pcall(api.nvim_eval_statusline,
            api.nvim_get_option_value("statusline", { scope = "local", win = win }),
            { maxwidth = api.nvim_win_get_width(win), winid = win })
        return ok and evaluated.str or ""
    end

    _G.PI_EVAL_WINBAR = function(filetype)
        local win = win_of(filetype)
        if not win then return "" end
        local ok, evaluated = pcall(api.nvim_eval_statusline, vim.wo[win].winbar,
            { maxwidth = api.nvim_win_get_width(win), winid = win, use_winbar = true })
        return ok and evaluated.str or ""
    end

    -- 全局底栏当前画面：文字加逐格高亮
    _G.PI_FRAME = function()
        local row = vim.o.lines - vim.o.cmdheight
        local chars, attrs = {}, {}
        for column = 1, vim.o.columns do
            local cell = vim.fn.screenstring(row, column)
            chars[#chars + 1] = (cell == "" and " " or cell)
            attrs[#attrs + 1] = vim.fn.screenattr(row, column)
        end
        return { text = vim.trim(table.concat(chars)), attr = table.concat(attrs, ",") }
    end

    _G.PI_ANSWER = function(kind, data)
        local list = module.of_type(_G.PI_STUB, #_G.PI_STUB.jobs, kind)
        local request = list[#list]
        assert(request, "没有向 pi 请求 " .. kind)
        module.stdout(_G.PI_STUB, #_G.PI_STUB.jobs, module.record({
            id = request.id, type = "response", command = kind, success = true, data = data,
        }))
    end

    _G.PI_EVENT = function(value)
        module.stdout(_G.PI_STUB, #_G.PI_STUB.jobs, module.record(value))
    end

    local function session() return require("neovimPi").session_at(vim.fn.getcwd()) end

    -- 三种刷新来源：扩展状态、启动期状态回包、别的插件触发的窗口事件
    local TRIGGERS = {
        status = function(round)
            _G.PI_EVENT({
                type = "extension_ui_request", method = "setStatus",
                statusKey = "spinner", statusText = "同步 " .. round,
            })
        end,
        snapshot = function(round)
            require("neovimPi.session").request_state(session())
            _G.PI_ANSWER("get_state", { model = { name = "模型" .. round }, thinkingLevel = "off", messageCount = round })
            _G.PI_ANSWER("get_session_stats", { contextUsage = { percent = 10 + round } })
        end,
        window = function()
            api.nvim_exec_autocmds("WinEnter", {})
            api.nvim_exec_autocmds("BufEnter", {})
        end,
    }

    --- 一次刷新前后各取一帧：第三方状态栏先落定，再看面板刷新后的同一帧。
    _G.PI_ROUND = function(kind, round)
        if not _G.PI_SETTLE() then return { blocked = true } end
        -- 读屏前把状态栏按当前选项重画一遍，保证看到的是这一刻真正会画出来的画面
        vim.cmd("redrawstatus")
        local before = _G.PI_FRAME()
        TRIGGERS[kind](round)
        vim.wait(60)
        vim.cmd("redrawstatus")
        return {
            before = before,
            after = _G.PI_FRAME(),
            prompt_local = local_statusline(prompt_win()),
            view_local = local_statusline(view_win()),
            bar = _G.PI_EVAL_BAR(),
        }
    end

    _G.PI_REFRESH = function() require("neovimPi.panel").update_status(session()) end
]]

local h = harness.start({ root = ROOT, cwd = PROJECT, env = env, columns = 100, lines = 30, timeout = 10000 })

local ok, err = pcall(function()
    h.live(HELPERS, { ROOT })
    h.live([[
        vim.cmd("PiChat")
        dofile((... .. "/tests/p1/stub.lua")).answer_history(_G.PI_STUB, #_G.PI_STUB.jobs, {})
        _G.PI_ANSWER("get_state", { model = { name = "模型甲" }, thinkingLevel = "off", messageCount = 0 })
        _G.PI_ANSWER("get_session_stats", { contextUsage = { percent = 12 } })
    ]], { ROOT })

    check(h.live([[ return _G.PI_WIN("piprompt") ~= nil and _G.PI_WIN("pioutput") ~= nil ]]),
        "面板打开了输入区与输出区")
    check(h.live([[ return _G.PI_SETTLE() ]]), "第三方状态栏持有输入区与输出区的局部状态栏")
    check(h.live([[ return _G.PI_EVAL_BAR() ]]):find("第三方状态栏", 1, true) ~= nil,
        "全局底栏画的是用户自己的状态栏")
    check(h.live([[ return _G.PI_EVAL_WINBAR("piprompt") ]]):find("空闲", 1, true) ~= nil,
        "会话状态留在输入框顶栏")

    local function replay(label, kind, rounds)
        local changed, missing, stolen = 0, 0, 0
        local sample
        for round = 1, rounds do
            local result = h.live([[
                local kind, round = ...
                return _G.PI_ROUND(kind, round)
            ]], { kind, round })
            assert(not result.blocked, label .. "：第三方状态栏没能落定")
            sample = sample or result
            if result.after.text ~= result.before.text or result.after.attr ~= result.before.attr then
                changed = changed + 1
            end
            -- 宽字符在屏幕上占两格，读回来第二格是空格，比较前先去掉空白
            if result.after.text:gsub("%s+", ""):find("第三方状态栏", 1, true) == nil then
                missing = missing + 1
            end
            if result.prompt_local ~= result.before.prompt_local and result.prompt_local ~= h.live([[ return _G.PI_BAR ]]) then
                stolen = stolen + 1
            end
        end
        check(changed == 0, ("%s：%d 次刷新后全局底栏画面不变（实测变化 %d 次）"):format(label, rounds, changed))
        check(missing == 0, ("%s：每一帧的全局底栏都还是用户的状态栏（实测 %d 帧不是）"):format(label, missing))
        check(stolen == 0, ("%s：面板没有改动第三方状态栏（实测 %d 次）"):format(label, stolen))
        return sample
    end

    -- 1. 扩展状态刷新
    replay("扩展状态刷新", "status", 6)
    -- 2. 启动期状态回包：模型与上下文在变，全局底栏不能变
    local snapshot = replay("启动回包", "snapshot", 6)
    check(snapshot.bar:find("第三方状态栏", 1, true) ~= nil, "回包刷新后全局底栏仍是用户的状态栏")
    check(snapshot.bar:find("空闲", 1, true) == nil, "全局底栏不出现面板状态")
    -- 3. 别的插件触发的窗口事件
    replay("窗口事件", "window", 6)

    -- 4. 首条消息前后：发送与 settle 引起的刷新同样不能动全局底栏
    h.live([[
        local api = vim.api
        local win = _G.PI_WIN("piprompt")
        api.nvim_set_current_win(win)
        api.nvim_buf_set_lines(api.nvim_win_get_buf(win), 0, -1, false, { "第一条消息" })
        api.nvim_feedkeys(api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)
        vim.wait(60)
        _G.PI_ANSWER("prompt", { disposition = "started" })
        _G.PI_EVENT({ type = "agent_settled", aborted = false })
        vim.wait(60)
    ]])
    replay("首条消息之后", "status", 4)

    -- 5. 隐藏重开：面板重建窗口后，第三方状态栏仍归用户
    h.live([[
        vim.cmd("PiHide")
        vim.wait(60)
        vim.cmd("PiChat")
        vim.wait(200)
    ]])
    check(h.live([[ return _G.PI_SETTLE() ]]), "隐藏重开后第三方状态栏仍持有局部状态栏")
    replay("隐藏重开", "status", 4)

    -- 6. 焦点在输出区时同样不得抢全局底栏
    h.live([[
        vim.api.nvim_set_current_win(_G.PI_WIN("pioutput"))
        vim.wait(80)
    ]])
    replay("输出区为当前窗口", "status", 4)
    check(h.live([[ return _G.PI_EVAL_BAR() ]]):find("第三方状态栏", 1, true) ~= nil,
        "输出区为当前窗口时全局底栏仍是用户的状态栏")

    -- 7. 全局状态栏下扩展标题写在输出区顶栏，不占全局底栏
    h.live([[
        _G.PI_EVENT({ type = "extension_ui_request", method = "setTitle", title = "演示标题" })
        vim.wait(80)
    ]])
    check(h.live([[ return _G.PI_EVAL_WINBAR("pioutput") ]]):find("演示标题", 1, true) ~= nil,
        "扩展标题显示在输出区顶栏")
    check(h.live([[ return _G.PI_EVAL_BAR() ]]):find("演示标题", 1, true) == nil, "扩展标题不占全局底栏")
    check(h.live([[ return _G.PI_LOCAL(_G.PI_WIN("pioutput")) ]]) == h.live([[ return _G.PI_BAR ]]),
        "写完标题也不覆盖输出区的局部状态栏")
    h.live([[
        _G.PI_EVENT({ type = "extension_ui_request", method = "setTitle", title = vim.NIL })
        vim.wait(80)
    ]])
    check(h.live([[ return _G.PI_EVAL_WINBAR("pioutput") ]]):find("演示标题", 1, true) == nil,
        "标题清空后输出区顶栏不再显示")

    -- 8. laststatus 2 → 3：只收回面板自己写下的状态栏
    h.live([[
        vim.api.nvim_set_current_win(_G.PI_WIN("piprompt"))
        vim.o.laststatus = 2
        vim.wait(80)
        _G.PI_REFRESH()
        vim.wait(60)
    ]])
    local own = h.live([[ return _G.PI_LOCAL(_G.PI_WIN("piprompt")) ]])
    check(own ~= "" and own ~= h.live([[ return _G.PI_BAR ]]), "laststatus=2 时输入框状态栏由面板自己画")
    h.live([[
        vim.o.laststatus = 3
        vim.wait(80)
        _G.PI_REFRESH()
        vim.wait(60)
    ]])
    check(h.live([[ return _G.PI_LOCAL(_G.PI_WIN("piprompt")) ]]) == "", "2→3 时收回面板自己写的状态栏")

    -- 9. laststatus=3 下第三方写的局部状态栏不得被清掉
    h.live([[
        vim.wo[_G.PI_WIN("piprompt")].statusline = _G.PI_BAR
        _G.PI_REFRESH()
        vim.wait(60)
    ]])
    check(h.live([[ return _G.PI_LOCAL(_G.PI_WIN("piprompt")) ]]) == h.live([[ return _G.PI_BAR ]]),
        "laststatus=3 下不改写第三方状态栏")

    -- 10. 2→3 的切换也不清掉第三方状态栏
    h.live([[
        vim.o.laststatus = 2
        vim.wait(80)
        vim.wo[_G.PI_WIN("piprompt")].statusline = _G.PI_BAR
        vim.o.laststatus = 3
        vim.wait(80)
        _G.PI_REFRESH()
        vim.wait(60)
    ]])
    check(h.live([[ return _G.PI_LOCAL(_G.PI_WIN("piprompt")) ]]) == h.live([[ return _G.PI_BAR ]]),
        "2→3 时不覆盖第三方状态栏")

    -- 11. 3→2：面板重新画出自己的状态栏，状态仍可见
    h.live([[
        vim.o.laststatus = 2
        vim.wait(80)
        _G.PI_REFRESH()
        vim.wait(60)
    ]])
    local restored = h.live([[ return _G.PI_EVAL_BAR() ]])
    check(count_of(restored, "等待输入") == 1, "3→2 时输入框底栏重新显示面板状态")
    h.live([[ vim.o.laststatus = 3 ]])
end)

local messages = ""
pcall(function() messages = h.live("return vim.fn.execute('messages')") end)
harness.stop(h)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
