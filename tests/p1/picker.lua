-- /model 与 /thinking：原生选择菜单、真实状态确认与失败隔离
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 戊"
local OTHER = DIR .. "/项目 庚"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(OTHER .. "/.git", "p")
vim.fn.writefile({ "x" }, OTHER .. "/f.txt")
local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local candidates = require("neovimPi.candidates")
local piSession = require("neovimPi.session")

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function window_of(filetype)
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == filetype then return win end
    end
end
local function prompt_win() return window_of("piprompt") end
local function prompt_buf() return api.nvim_win_get_buf(prompt_win()) end
local function draft() return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n") end
local function statusline()
    local win = prompt_win()
    return win and vim.wo[win].statusline or ""
end
local function view_text()
    local win = window_of("pioutput")
    if not win then return "" end
    return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), "\n")
end

local menu
local function capture_menu()
    menu = nil
    vim.ui.select = function(items, opts, on_choice)
        menu = { items = items, opts = opts, choose = on_choice }
    end
end

local function commands_of(job, kind) return stub.of_type(S, job, kind) end

local function answer(job, kind, data)
    local list = commands_of(job, kind)
    local request = list[#list]
    assert(request, "没有 " .. kind .. " 请求")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = kind, success = true, data = data,
    }))
    vim.wait(60)
end

local function fail(job, kind, message)
    local list = commands_of(job, kind)
    local request = list[#list]
    assert(request, "没有 " .. kind .. " 请求")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = kind, success = false, error = message,
    }))
    vim.wait(60)
end

local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
    vim.wait(60)
end

local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end

--- 用真实按键提交多行草稿：光标先放到指定行，再在插入模式回车。
local function submit_text(text, cursor)
    set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), cursor or { 1, 0 })
    keys("i<CR><Esc>")
    vim.wait(40)
end

--- 用真实按键提交命令，先清掉上次捕获的菜单。
local function submit_command(text, cursor)
    menu = nil
    submit_text(text, cursor)
end

local function state(model_id, provider, name, thinking)
    return {
        model = { id = model_id, provider = provider, name = name },
        thinkingLevel = thinking,
        messageCount = 4,
    }
end

local MODELS = {
    models = {
        { provider = "p", id = "m1", name = "模型一", reasoning = true },
        { provider = "p", id = "m2", name = "模型二", reasoning = false },
    },
}

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    capture_menu()
    local session = candidates.session_for(prompt_buf())
    assert(session ~= nil, "找不到面板会话")
    return job, session
end

local function open_model()
    local job, session = reset()
    submit_command("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    return job, session
end

-- 菜单显示真实选项与当前值，选择后按 pi 返回的状态确认
local function check_model_success()
    local job, session = open_model()
    local startup_state = commands_of(job, "get_state")[1]
    assert(startup_state ~= nil, "启动时应请求过状态")
    check(draft() == "/model", "菜单打开时原文仍在草稿里")
    check(menu ~= nil, "打开原生选择菜单")
    check(#menu.items == 2, "菜单列出 pi 返回的模型")
    check(menu.opts.prompt:find("p/m1", 1, true) ~= nil, "菜单标题显示当前模型")
    check(menu.opts.format_item(menu.items[1]):find("当前", 1, true) ~= nil, "当前模型带标记")
    check(menu.opts.format_item(menu.items[2]):find("模型二", 1, true) ~= nil, "其他模型正常显示")
    check(statusline():find("模型一", 1, true) ~= nil, "状态栏显示 pi 的当前模型")

    menu.choose(menu.items[2])
    vim.wait(30)
    local set = commands_of(job, "set_model")
    check(#set == 1 and set[1].provider == "p" and set[1].modelId == "m2", "按选项发 set_model")
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    check(draft() == "", "成功切换后只去掉命令那一行")
    check(view_text():find("[模型] 已切换到 模型二", 1, true) ~= nil, "切换成功按 pi 状态确认")
    check(statusline():find("模型二", 1, true) ~= nil, "状态栏更新为新模型")

    -- 启动时更早的 get_state 迟到，不能把菜单切换的结果覆盖回旧模型
    stub.stdout(S, job, stub.record({
        id = startup_state.id, type = "response", command = "get_state", success = true,
        data = { model = { id = "m1", provider = "p", name = "模型一" }, thinkingLevel = "low" },
    }))
    vim.wait(60)
    check(statusline():find("模型二", 1, true) ~= nil and statusline():find("模型一", 1, true) == nil,
        "更早的快照不覆盖模型菜单切换")
    check(statusline():find("思考 high", 1, true) ~= nil, "更早的快照不覆盖切换后的思考级别")
    check(#commands_of(job, "prompt") == 0, "菜单命令不作为提示发送")
    check(session.picker_token ~= nil, "菜单请求仍属于当前会话")
end

-- 取消与已选当前项都不发切换请求
local function check_cancel_and_current()
    local job = open_model()
    menu.choose(nil)
    check(view_text():find("[模型] 已取消", 1, true) ~= nil, "取消给出提示")
    check(draft() == "/model", "取消后命令草稿还在，可重试")
    check(#commands_of(job, "set_model") == 0, "取消不发 set_model")

    job = open_model()
    menu.choose(menu.items[1])
    check(view_text():find("当前已是 p/m1", 1, true) ~= nil, "选中当前项时说明未改动")
    check(draft() == "", "选中当前项算完成，只去掉命令那一行")
    check(#commands_of(job, "set_model") == 0, "已选当前项不发 set_model")
end

-- 切换失败与状态不一致都不宣布成功
local function check_model_failure()
    local job = open_model()
    menu.choose(menu.items[2])
    vim.wait(30)
    fail(job, "set_model", "model not found")
    check(view_text():find("切换模型失败：model not found", 1, true) ~= nil, "失败原因来自 pi")
    check(view_text():find("已切换到", 1, true) == nil, "失败不宣布成功")
    check(statusline():find("模型一", 1, true) ~= nil, "失败后状态栏保持旧模型")

    job = open_model()
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    check(view_text():find("与请求的 p/m2 不同", 1, true) ~= nil, "实际状态不一致时报错")
    check(view_text():find("已切换到", 1, true) == nil, "状态不一致不宣布成功")
end

-- 缺少接口或没有可选值时不弹菜单，说明限制
local function check_missing_capability()
    local job = open_model()
    check(menu ~= nil, "先有一个可用菜单")
    job = reset()
    submit_command("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    fail(job, "get_available_models", "Unknown command: get_available_models")
    check(menu == nil, "缺少接口时不弹菜单")
    check(draft() == "/model", "缺少模型列表时草稿不动")
    check(view_text():find("未返回可用模型", 1, true) ~= nil, "说明缺少模型列表")
    check(view_text():find("Unknown command", 1, true) ~= nil, "保留 pi 的错误说明")

    job = reset()
    submit_command("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", { models = {} })
    check(menu == nil, "空模型列表不弹菜单")
    check(view_text():find("未返回可用模型", 1, true) ~= nil, "空列表说明限制")
end

-- 思考级别：真实选项、切换确认与缺失能力
local function check_thinking()
    local job = reset()
    submit_command("/thinking")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_thinking_levels", { levels = { "low", "high" } })
    check(menu ~= nil and #menu.items == 2, "思考菜单列出 pi 返回的级别")
    check(menu.opts.prompt:find("low", 1, true) ~= nil, "思考菜单显示当前级别")
    check(menu.opts.format_item("low"):find("当前", 1, true) ~= nil, "当前级别带标记")

    menu.choose("high")
    vim.wait(30)
    local set = commands_of(job, "set_thinking_level")
    check(#set == 1 and set[1].level == "high", "按选项发 set_thinking_level")
    answer(job, "set_thinking_level", {})
    answer(job, "get_state", state("m1", "p", "模型一", "high"))
    check(view_text():find("[思考] 已切换到 high", 1, true) ~= nil, "思考切换按 pi 状态确认")
    check(statusline():find("思考 high", 1, true) ~= nil, "状态栏显示新思考级别")

    job = reset()
    submit_command("/thinking")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_thinking_levels", { levels = {} })
    check(menu == nil, "没有思考级别时不弹菜单")
    check(view_text():find("未返回可用思考级别", 1, true) ~= nil, "说明当前模型不支持思考")
end

-- 每次打开都重新问 pi，模型切换后的能力随之更新
local function check_capability_refresh()
    local job = reset()
    submit_command("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))

    local before = #commands_of(job, "get_available_thinking_levels")
    submit_command("/thinking")
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    answer(job, "get_available_thinking_levels", { levels = {} })
    check(#commands_of(job, "get_available_thinking_levels") == before + 1, "每次打开都重新取能力")
    check(menu == nil, "新模型不支持思考时不弹菜单")
    check(view_text():find("未返回可用思考级别", 1, true) ~= nil, "新模型的能力变化如实显示")
end

-- 重启后旧菜单与旧回包都不生效
local function check_session_switch()
    local job = reset()
    submit_command("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    local pending = menu
    check(pending ~= nil, "重启前菜单已打开")

    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(60)
    capture_menu()
    pending.choose(pending.items[2])
    vim.wait(30)
    check(#commands_of(next_job, "set_model") == 0, "旧菜单不会切到新会话")
    check(view_text():find("已切换到", 1, true) == nil, "旧菜单不宣布成功")

    -- 旧进程的迟到回包也不再弹菜单
    submit_command("/model")
    local old_job = next_job
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local latest = #S.jobs
    stub.answer_history(S, latest, {})
    vim.wait(60)
    capture_menu()
    answer(old_job, "get_state", state("m1", "p", "模型一", "low"))
    check(menu == nil, "旧进程的迟到回包不弹菜单")
    check(#commands_of(latest, "set_model") == 0, "旧回包不触发新会话切换")
end

-- 真实按键与非空多行草稿：取消、失败、缺能力都恢复原文与光标，成功只去掉命令行
local function check_draft_protection()
    local job = reset()

    local function open_with(prefix, cursor)
        submit_text(prefix .. "\n保留草稿", cursor or { 2, 2 })
        check(draft() == prefix .. "\n保留草稿", "菜单期间草稿原文保持不变")
    end

    -- 取消：原文与光标都回来
    open_with("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    keys("gg")
    menu.choose(nil)
    check(draft() == "/model\n保留草稿", "取消后原文完整恢复")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect({ 2, 2 }), "取消后光标回到提交位置")

    -- 复审原做法：直接 send(draft())，取消后两行草稿必须完整
    job = reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("/model\n保留草稿")
    piSession.send(session, draft())
    vim.wait(30)
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    menu.choose(nil)
    check(draft() == "/model\n保留草稿", "直接提交时取消也恢复两行草稿")

    -- 读状态失败：原文不动
    job = reset()
    open_with("/model")
    fail(job, "get_state", "boom")
    check(draft() == "/model\n保留草稿", "读状态失败时草稿不动")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect({ 2, 2 }), "读状态失败时恢复光标")

    -- 缺能力：原文不动
    job = reset()
    open_with("/thinking")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_thinking_levels", { levels = {} })
    check(draft() == "/thinking\n保留草稿", "没有可选值时草稿不动")
    check(menu == nil, "没有可选值时不弹菜单")

    -- 切换失败：原文不动
    job = reset()
    open_with("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    menu.choose(menu.items[2])
    vim.wait(30)
    fail(job, "set_model", "bad model")
    check(draft() == "/model\n保留草稿", "切换失败时草稿不动")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect({ 2, 2 }), "切换失败时恢复光标")

    -- 成功：只去掉命令行，正文保留
    job = reset()
    open_with("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    check(draft() == "保留草稿", "成功切换后正文保留")

    -- 成功期间有新增编辑：迟到回调不能覆盖
    job = reset()
    open_with("/model")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    keys("Go新增一行<Esc>")
    check(draft() == "/model\n保留草稿\n新增一行", "菜单期间可以继续编辑")
    local edited = api.nvim_win_get_cursor(prompt_win())
    check(edited[1] == 3, "编辑后光标停在新增行")
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    check(draft() == "保留草稿\n新增一行", "迟到回调不覆盖期间新增内容")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect({ edited[1] - 1, edited[2] }),
        "删除命令行后光标留在编辑处上移一行")

    -- 思考级别同样保护草稿
    job = reset()
    open_with("/thinking")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_thinking_levels", { levels = { "low", "high" } })
    menu.choose(nil)
    check(draft() == "/thinking\n保留草稿", "思考菜单取消也恢复原文")

    job = reset()
    open_with("/thinking")
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_thinking_levels", { levels = { "low", "high" } })
    menu.choose("high")
    vim.wait(30)
    answer(job, "set_thinking_level", {})
    answer(job, "get_state", state("m1", "p", "模型一", "high"))
    check(draft() == "保留草稿", "思考切换成功只去掉命令行")
    check(#commands_of(job, "prompt") == 0, "全程不发送提示")
end

-- 其他内置操作仍然只提示不支持，草稿与焦点不受影响
local function check_other_builtin()
    local job, session = reset()
    local before = api.nvim_get_current_win()
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, { "/login" })
    piSession.send(session, "/login")
    check(view_text():find("内置操作，需要在 pi 界面里执行", 1, true) ~= nil, "其他内置操作仍提示限制")
    check(api.nvim_get_current_win() == before, "处理内置命令不抢焦点")
    check(#commands_of(job, "prompt") == 0, "内置命令不作为提示发出")
end

-- 菜单初查与后台刷新交错：按发起顺序定胜负，较新的后台状态不能被旧回包覆盖
local function check_interleaved_order()
    local job = reset()
    submit_command("/model")
    local menu_state = commands_of(job, "get_state")[2]
    assert(menu_state ~= nil, "菜单应有自己的状态查询")

    -- agent_settled 触发更晚的后台查询
    stub.stdout(S, job, stub.record({ type = "agent_settled" }))
    vim.wait(60)
    check(#commands_of(job, "get_state") == 3, "后台刷新发出更晚的状态查询")
    answer(job, "get_state", state("m2", "p", "NEW", "high"))
    check(statusline():find("NEW", 1, true) ~= nil, "后台查询先回时显示 NEW")

    -- 菜单初查的回包后来才到：不能覆盖 NEW
    stub.stdout(S, job, stub.record({
        id = menu_state.id, type = "response", command = "get_state", success = true,
        data = state("m1", "p", "OLD", "low"),
    }))
    -- 菜单仍按这次回包继续取选项，只是不再写状态
    answer(job, "get_available_models", MODELS)
    vim.wait(60)
    check(statusline():find("NEW", 1, true) ~= nil, "较旧的菜单初查不覆盖后台的 NEW")
    check(statusline():find("OLD", 1, true) == nil, "状态栏不出现 OLD")
    check(menu ~= nil, "菜单仍然打开，不因后台刷新而挂起")
    check(view_text():find("[模型] 已切换到", 1, true) == nil, "没有误报切换")
    check(draft() == "/model", "菜单期间草稿不丢")
    menu.choose(nil)
end

-- 首次菜单查询没有运行事件时，isStreaming=true 仍显示生成中
local function check_menu_streaming()
    local job = reset()
    submit_command("/model")
    answer(job, "get_state", {
        model = { id = "m1", provider = "p", name = "模型甲" }, thinkingLevel = "low", isStreaming = true,
    })
    answer(job, "get_available_models", MODELS)
    check(menu ~= nil, "菜单照常打开")
    check(statusline():find("生成中", 1, true) ~= nil, "首次菜单查询的 isStreaming=true 显示生成中")
    check(statusline():find("读取状态", 1, true) == nil, "不会卡在读取状态")
    menu.choose(nil)
end

--- 造一次菜单初查与后台刷新的竞态；order 是 "menu-first" 或 "background-first"。
---@return integer job, table menu_state
local function race_state(order)
    local job = reset()
    submit_command("/model")
    local menu_state = commands_of(job, "get_state")[2]
    assert(menu_state ~= nil, "菜单应有自己的状态查询")
    stub.stdout(S, job, stub.record({ type = "agent_settled" }))
    vim.wait(40)
    local background = commands_of(job, "get_state")[3]
    assert(background ~= nil, "后台刷新应有更晚的状态查询")

    local function send_old()
        stub.stdout(S, job, stub.record({
            id = menu_state.id, type = "response", command = "get_state", success = true,
            data = state("m1", "p", "模型一", "low"),
        }))
        vim.wait(50)
    end
    local function send_new()
        stub.stdout(S, job, stub.record({
            id = background.id, type = "response", command = "get_state", success = true,
            data = state("m2", "p", "模型二", "high"),
        }))
        vim.wait(50)
    end
    if order == "menu-first" then
        send_old()
        answer(job, "get_available_models", MODELS)
        send_new()
    else
        send_new()
        send_old()
        answer(job, "get_available_models", MODELS)
    end
    return job
end

local function pick(items, id)
    for _, item in ipairs(items) do
        if item.id == id then return item end
    end
end

-- 菜单持有旧快照时，选择必须按最新 provider/id 判断；真实不同只切一次并保留命令
local function check_menu_current_latest()
    for _, order in ipairs({ "menu-first", "background-first" }) do
        local job = race_state(order)
        check(menu ~= nil, order .. "：菜单照常打开")
        check(statusline():find("模型二", 1, true) ~= nil, order .. "：状态栏是最新的模型二")
        menu.choose(pick(menu.items, "m1"))
        vim.wait(40)
        check(#commands_of(job, "set_model") == 1, order .. "：选旧显示的当前项仍发一次 set_model")
        check(draft() == "/model", order .. "：确认前保留命令草稿")
        answer(job, "set_model", { provider = "p", id = "m1", name = "模型一" })
        answer(job, "get_state", state("m1", "p", "模型一", "low"))
        check(draft() == "", order .. "：确认后才去掉命令行")

        job = race_state(order)
        menu.choose(pick(menu.items, "m2"))
        vim.wait(40)
        check(#commands_of(job, "set_model") == 0, order .. "：选最新当前项不重复设置")
        check(draft() == "", order .. "：同项视为完成，去掉命令行")
        check(view_text():find("当前已是 p/m2", 1, true) ~= nil, order .. "：同项给出未改动提示")
    end
end

-- thinking 菜单同样按最新级别判断
local function check_menu_thinking_latest()
    for _, order in ipairs({ "menu-first", "background-first" }) do
        local job = reset()
        submit_command("/thinking")
        local menu_state = commands_of(job, "get_state")[2]
        stub.stdout(S, job, stub.record({ type = "agent_settled" }))
        vim.wait(40)
        local background = commands_of(job, "get_state")[3]
        local function send_old()
            stub.stdout(S, job, stub.record({
                id = menu_state.id, type = "response", command = "get_state", success = true,
                data = state("m1", "p", "模型一", "low"),
            }))
            vim.wait(50)
        end
        local function send_new()
            stub.stdout(S, job, stub.record({
                id = background.id, type = "response", command = "get_state", success = true,
                data = state("m1", "p", "模型一", "high"),
            }))
            vim.wait(50)
        end
        if order == "menu-first" then
            send_old()
            answer(job, "get_available_thinking_levels", { levels = { "low", "high" } })
            send_new()
        else
            send_new()
            send_old()
            answer(job, "get_available_thinking_levels", { levels = { "low", "high" } })
        end
        check(menu ~= nil, order .. "：思考菜单照常打开")
        check(statusline():find("思考 high", 1, true) ~= nil, order .. "：状态栏是最新思考级别")
        menu.choose("low")
        vim.wait(40)
        check(#commands_of(job, "set_thinking_level") == 1, order .. "：选旧显示的当前级别仍发一次切换")
        check(draft() == "/thinking", order .. "：确认前保留命令草稿")
        answer(job, "set_thinking_level", {})
        answer(job, "get_state", state("m1", "p", "模型一", "low"))
        check(draft() == "", order .. "：确认后才去掉命令行")

        job = reset()
        submit_command("/thinking")
        menu_state = commands_of(job, "get_state")[2]
        stub.stdout(S, job, stub.record({ type = "agent_settled" }))
        vim.wait(40)
        background = commands_of(job, "get_state")[3]
        stub.stdout(S, job, stub.record({
            id = background.id, type = "response", command = "get_state", success = true,
            data = state("m1", "p", "模型一", "high"),
        }))
        vim.wait(50)
        stub.stdout(S, job, stub.record({
            id = menu_state.id, type = "response", command = "get_state", success = true,
            data = state("m1", "p", "模型一", "low"),
        }))
        vim.wait(50)
        answer(job, "get_available_thinking_levels", { levels = { "low", "high" } })
        menu.choose("high")
        vim.wait(40)
        check(#commands_of(job, "set_thinking_level") == 0, order .. "：选最新当前级别不重复设置")
        check(draft() == "", order .. "：同项视为完成，去掉命令行")
    end
end

-- 菜单期间改写正文或命令行：成功只删掉那条没被改过的命令行
local function check_draft_rewrite()
    local job = reset()
    submit_text("/model\n保留草稿", { 2, 2 })
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 2, 0 })
    keys("S改写后的正文<Esc>")
    check(draft() == "/model\n改写后的正文", "菜单期间可以改写正文")
    local ns = api.nvim_create_namespace("piDraftReview")
    local mark = api.nvim_buf_set_extmark(prompt_buf(), ns, 1, 3, {})
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    check(draft() == "改写后的正文", "成功只去掉命令行，改写后的正文保留")
    local pos = api.nvim_buf_get_extmark_by_id(prompt_buf(), ns, mark, {})
    check(pos[1] == 0 and pos[2] == 3, "删除命令行后正文标记跟随原文字")

    -- 命令行本身被改写：不再当成那条命令删除，用户写下的文字不动
    job = reset()
    submit_text("/model\n保留草稿", { 2, 2 })
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    keys("S/model 改写过<Esc>")
    check(draft() == "/model 改写过\n保留草稿", "菜单期间可以改写命令行")
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    check(draft() == "/model 改写过\n保留草稿", "改写的命令行不被当成命令删除")

    -- 期间加过行再取消：只丢掉菜单，不动文字，也不把光标拉回提交位置
    job = reset()
    submit_text("/model\n保留草稿", { 2, 2 })
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    keys("Go追加<Esc>")
    local edited = api.nvim_win_get_cursor(prompt_win())
    menu.choose(nil)
    check(draft() == "/model\n保留草稿\n追加", "取消不改动期间新增的文字")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect(edited),
        "改过缓冲区后取消不动光标")
end

--- 切到另一个项目：在新项目的普通窗口打开文件后重启面板。
local function enter(root)
    local origin
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "piprompt" and filetype ~= "pioutput" then
            origin = win
            break
        end
    end
    assert(origin ~= nil, "找不到普通窗口")
    api.nvim_set_current_win(origin)
    vim.cmd("edit " .. vim.fn.fnameescape(root .. "/f.txt"))
    vim.cmd("PiChat")
    stub.answer_history(S, #S.jobs, {})
    vim.wait(60)
    capture_menu()
end

--- 跨项目：旧项目菜单与迟到确认只动自己那份草稿，不改当前项目的草稿与光标。
local function check_cross_project()
    local job = reset()
    local project_a = prompt_buf()
    submit_text("/model\n甲项目草稿", { 2, 4 })
    answer(job, "get_state", state("m1", "p", "模型一", "low"))
    answer(job, "get_available_models", MODELS)
    local stale_menu = menu
    check(stale_menu ~= nil, "甲项目菜单已打开")

    enter(OTHER)
    local project_b = prompt_buf()
    check(project_b ~= project_a, "切到乙项目后是另一个草稿缓冲区")
    set_draft("乙项目草稿")
    api.nvim_win_set_cursor(prompt_win(), { 1, 3 })
    local other_cursor = api.nvim_win_get_cursor(prompt_win())

    -- 甲项目的菜单与确认都在切项目之后才回来
    stale_menu.choose(stale_menu.items[2])
    vim.wait(30)
    answer(job, "set_model", { provider = "p", id = "m2", name = "模型二" })
    answer(job, "get_state", state("m2", "p", "模型二", "high"))
    vim.wait(40)
    check(draft() == "乙项目草稿", "乙项目草稿不受甲项目迟到确认影响")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect(other_cursor), "乙项目光标不受影响")
    check(table.concat(api.nvim_buf_get_lines(project_a, 0, -1, false), "\n") == "甲项目草稿",
        "迟到确认只删甲项目自己的命令行")
    check(#commands_of(job, "prompt") == 0, "跨项目的菜单操作不作为提示发送")

    -- 回甲项目：自己的草稿保留，重新打开不重复插入命令行
    enter(PROJECT)
    check(prompt_buf() == project_a, "回甲项目复用原来的草稿缓冲区")
    check(draft() == "甲项目草稿", "甲项目草稿保留")
    check(#commands_of(job, "set_model") == 1, "甲项目的切换只发一次")
end

local function run()
    check_model_success()
    check_cancel_and_current()
    check_model_failure()
    check_missing_capability()
    check_thinking()
    check_capability_refresh()
    check_session_switch()
    check_draft_protection()
    check_interleaved_order()
    check_menu_streaming()
    check_menu_current_latest()
    check_menu_thinking_latest()
    check_draft_rewrite()
    check_cross_project()
    check_other_builtin()
end

local ok, err = xpcall(run, debug.traceback)
local messages = vim.fn.execute("messages")
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
