-- /new /resume /tree /fork /clone /compact：会话菜单、能力降级与旧请求隔离
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 己"
local OTHER = DIR .. "/项目 辛"
local SESS = DIR .. "/sessions"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(OTHER .. "/.git", "p")
vim.fn.writefile({ "x" }, OTHER .. "/f.txt")
vim.fn.mkdir(SESS, "p")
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

local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
    vim.wait(60)
end

local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end

--- 真实按键提交命令，草稿保留到操作结束再处理。
local function submit_text(text, cursor)
    menu = nil
    set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), cursor or { 1, 0 })
    keys("i<CR><Esc>")
    vim.wait(40)
end

local function commands_of(job, kind) return stub.of_type(S, job, kind) end
local function last_request(job, kind)
    local list = commands_of(job, kind)
    return list[#list]
end

--- 扩展弹窗的答复：每个请求最多一次，答完即取消。
local function dialog_replies(job)
    local list = {}
    for _, line in ipairs(S.writes[job] or {}) do
        local ok, record = pcall(vim.json.decode, line)
        if ok and type(record) == "table" and record.type == "extension_ui_response" then
            list[#list + 1] = record
        end
    end
    return list
end

local function dialog_request(job, id, title)
    stub.stdout(S, job, stub.record({
        type = "extension_ui_request", id = id, method = "confirm", title = title, message = "会被丢弃。",
    }))
    vim.wait(80)
end

local function answer(job, kind, data)
    local request = last_request(job, kind)
    assert(request, "没有 " .. kind .. " 请求")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = kind, success = true, data = data,
    }))
    vim.wait(60)
end

local function answer_at(job, kind, data, index)
    local request = commands_of(job, kind)[index]
    assert(request, "没有第 " .. tostring(index) .. " 个 " .. kind .. " 请求")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = kind, success = true, data = data,
    }))
    vim.wait(60)
end

local function fail_at(job, kind, message, index)
    local request = commands_of(job, kind)[index]
    assert(request, "没有第 " .. tostring(index) .. " 个 " .. kind .. " 请求")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = kind, success = false, error = message,
    }))
    vim.wait(40)
end

local function fail(job, kind, message)
    local request = last_request(job, kind)
    assert(request, "没有 " .. kind .. " 请求")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = kind, success = false, error = message,
    }))
    vim.wait(60)
end

local function unknown(job, kind)
    fail(job, kind, "Unknown command: " .. kind)
end

--- 会话文件：只写文件头，模拟已保存的会话。
local function write_session(dir, id, cwd, when)
    local path = dir .. "/" .. when .. "_" .. id .. ".jsonl"
    vim.fn.writefile({
        vim.json.encode({ type = "session", version = 3, id = id, timestamp = when, cwd = cwd }),
    }, path)
    return path
end

local CURRENT = write_session(SESS, "current-session", PROJECT, "2026-01-01T10:00:00.000Z")
write_session(SESS, "other-session-1", PROJECT .. "/另一处", "2026-01-02T10:00:00.000Z")
write_session(SESS, "other-session-2", PROJECT, "2026-01-03T10:00:00.000Z")

local STATE = {
    model = { id = "m1", provider = "p", name = "模型一" },
    thinkingLevel = "low",
    messageCount = 3,
    sessionFile = CURRENT,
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

local function settle_reload(job)
    vim.wait(60)
    if last_request(job, "get_entries") then stub.answer_history(S, job, {}) end
    vim.wait(40)
end

-- 新建：成功重读会话，取消与失败保留原会话与草稿
local function check_new()
    local job = reset()
    submit_text("/new\n保留草稿", { 2, 2 })
    check(draft() == "/new\n保留草稿", "新建期间草稿原文不动")
    local before = #commands_of(job, "get_entries")
    answer(job, "new_session", { cancelled = false })
    check(view_text():find("[会话] 已新建会话", 1, true) ~= nil, "新建成功有提示")
    check(#commands_of(job, "get_entries") == before + 1, "新建后重读会话历史")
    check(draft() == "保留草稿", "新建后只去掉命令行")
    settle_reload(job)

    job = reset()
    submit_text("/new\n保留草稿", { 2, 2 })
    before = #commands_of(job, "get_entries")
    answer(job, "new_session", { cancelled = true })
    check(view_text():find("新建会话已取消", 1, true) ~= nil, "取消新建不宣布成功")
    check(#commands_of(job, "get_entries") == before, "取消新建不重读会话")
    check(draft() == "/new\n保留草稿", "取消新建恢复草稿")

    job = reset()
    submit_text("/new\n保留草稿", { 2, 2 })
    before = #commands_of(job, "get_entries")
    fail(job, "new_session", "state busy")
    check(view_text():find("新建会话失败：state busy", 1, true) ~= nil, "新建失败报 pi 错误")
    check(#commands_of(job, "get_entries") == before, "失败不重读会话")
    check(draft() == "/new\n保留草稿", "失败恢复草稿")
end

-- 恢复：列出同目录会话、选中切换；取消与缺能力不动会话
local function check_resume()
    local job = reset()
    submit_text("/resume\n保留草稿", { 2, 2 })
    answer(job, "get_state", STATE)
    check(menu ~= nil and #menu.items == 2, "菜单列出当前会话之外的会话")
    check(menu.opts.prompt:find("选择会话", 1, true) ~= nil, "菜单标题说明用途")
    local first = menu.items[1]
    menu.choose(first)
    vim.wait(30)
    local switch = last_request(job, "switch_session")
    check(switch.sessionPath == first.path, "按所选会话发 switch_session")
    answer(job, "switch_session", { cancelled = false })
    check(view_text():find("[会话] 已切换到会话", 1, true) ~= nil, "切换成功有提示")
    check(draft() == "保留草稿", "切换后只去掉命令行")
    settle_reload(job)

    job = reset()
    submit_text("/resume\n保留草稿", { 2, 2 })
    answer(job, "get_state", STATE)
    menu.choose(nil)
    check(draft() == "/resume\n保留草稿", "取消选择恢复草稿")
    check(view_text():find("已取消，当前会话未变", 1, true) ~= nil, "取消选择有提示")

    job = reset()
    submit_text("/resume\n保留草稿", { 2, 2 })
    answer(job, "get_state", STATE)
    local before = #commands_of(job, "switch_session")
    menu.choose(menu.items[2])
    vim.wait(30)
    answer(job, "switch_session", { cancelled = true })
    check(#commands_of(job, "switch_session") == before + 1, "确实发起了切换")
    check(view_text():find("切换会话已取消", 1, true) ~= nil, "pi 取消切换不宣布成功")
    check(draft() == "/resume\n保留草稿", "pi 取消切换恢复草稿")

    -- 没有落盘：说明限制，不弹菜单
    job = reset()
    submit_text("/resume\n保留草稿", { 2, 2 })
    answer(job, "get_state", { model = STATE.model, thinkingLevel = "low", sessionFile = vim.NIL })
    check(menu == nil, "没有会话文件时不弹菜单")
    check(view_text():find("没有落盘", 1, true) ~= nil, "说明没有落盘无法列出")
    check(draft() == "/resume\n保留草稿", "缺能力时草稿不动")
end

local TREE = {
    tree = {
        {
            entry = { type = "message", id = "u1", parentId = vim.NIL, timestamp = "t1",
                message = { role = "user", content = "第一问" } },
            children = {
                {
                    entry = { type = "message", id = "a1", parentId = "u1", timestamp = "t2",
                        message = { role = "assistant", content = { { type = "text", text = "回答一" } } } },
                    children = {
                        { entry = { type = "message", id = "u2", parentId = "a1", timestamp = "t3",
                            message = { role = "user", content = "第二问" } }, children = {} },
                        { entry = { type = "message", id = "u2b", parentId = "a1", timestamp = "t4",
                            message = { role = "user", content = "另一分支的问题" } }, children = {} },
                    },
                },
            },
        },
    },
    leafId = "u2",
}

-- 父链成环：pi 会把 parentId 指向自己的节点当根返回，互指的两个节点也可能一起出现
local CYCLE_TREE = {
    tree = {
        { entry = { type = "message", id = "s1", parentId = "s1", timestamp = "t1",
            message = { role = "user", content = "自环节点" } }, children = {} },
        { entry = { type = "message", id = "c1", parentId = "c2", timestamp = "t2",
            message = { role = "user", content = "环甲" } }, children = {} },
        { entry = { type = "message", id = "c2", parentId = "c1", timestamp = "t3",
            message = { role = "user", content = "环乙" } }, children = {} },
    },
    leafId = "s1",
}

--- 当前分支上的条目 id，按标记收集。
local function marked_ids()
    local marked = {}
    for _, item in ipairs(menu and menu.items or {}) do
        if item.label:find("•", 1, true) then marked[#marked + 1] = item.id end
    end
    return marked
end

-- 会话树的父链成环时不能卡住，标记与导航语义与正常树一致
local function check_tree_cycle()
    local job = reset()
    submit_text("/tree", { 1, 0 })
    answer(job, "get_tree", CYCLE_TREE)
    check(menu ~= nil and #menu.items == 3, "父链成环时仍列出全部节点")
    local marked = marked_ids()
    check(#marked == 1 and marked[1] == "s1", "自环节点只标记自己")

    job = reset()
    submit_text("/tree", { 1, 0 })
    local crossed = vim.deepcopy(CYCLE_TREE)
    crossed.leafId = "c1"
    answer(job, "get_tree", crossed)
    check(menu ~= nil and #menu.items == 3, "叶子落在互指的环里时仍列出全部节点")
    marked = marked_ids()
    check(#marked == 2 and marked[1] == "c1" and marked[2] == "c2", "互指的两个节点都带当前标记")

    local before = #commands_of(job, "navigate_tree")
    menu.choose(menu.items[2])
    vim.wait(30)
    local list = commands_of(job, "navigate_tree")
    check(#list == before + 1 and list[#list].entryId == "c1", "成环时导航请求仍指向所选条目")
end

-- 会话树：当前分支带标记，旧版没有导航时从用户消息 fork 回退
local function check_tree()
    local job = reset()
    submit_text("/tree\n保留草稿", { 2, 2 })
    answer(job, "get_tree", TREE)
    check(menu ~= nil and #menu.items == 4, "树菜单列出全部节点")
    check(menu.opts.format_item(menu.items[1]):find("•", 1, true) ~= nil, "当前分支节点带标记")
    local labels = {}
    for _, item in ipairs(menu.items) do
        labels[item.id] = item.label
    end
    check(labels.u2b:find("另", 1, true) ~= nil and labels.u2b:find("•", 1, true) == nil, "旁支节点不带当前标记")

    -- 旧版没有导航：助手节点只说明限制
    menu.choose(menu.items[2])
    vim.wait(30)
    unknown(job, "navigate_tree")
    check(view_text():find("没有树导航 RPC", 1, true) ~= nil, "缺少树导航时说明限制")
    check(draft() == "/tree\n保留草稿", "降级时草稿不动")

    -- 用户消息回退到 fork
    job = reset()
    submit_text("/tree\n保留草稿", { 2, 2 })
    answer(job, "get_tree", TREE)
    local branch
    for _, item in ipairs(menu.items) do
        if item.id == "u2b" then branch = item end
    end
    menu.choose(branch)
    vim.wait(30)
    unknown(job, "navigate_tree")
    vim.wait(30)
    check(menu ~= nil and menu.opts.prompt:find("fork", 1, true) ~= nil, "降级前先说明并询问是否分支")
    check(#commands_of(job, "fork") == 0, "询问前不擅自创建分支")
    menu.choose("取消")
    check(#commands_of(job, "fork") == 0, "取消后不发 fork")
    check(view_text():find("已取消，未创建分支", 1, true) ~= nil, "取消分支有提示")
    check(draft() == "/tree\n保留草稿", "取消分支恢复草稿")

    job = reset()
    submit_text("/tree\n保留草稿", { 2, 2 })
    answer(job, "get_tree", TREE)
    for _, item in ipairs(menu.items) do
        if item.id == "u2b" then branch = item end
    end
    menu.choose(branch)
    vim.wait(30)
    unknown(job, "navigate_tree")
    vim.wait(30)
    menu.choose("创建分支")
    vim.wait(30)
    local fork_request = last_request(job, "fork")
    check(fork_request ~= nil and fork_request.entryId == "u2b", "确认后 fork 该消息")
    answer(job, "fork", { cancelled = false })
    check(view_text():find("已从消息创建分支", 1, true) ~= nil, "回退分支有提示")
    settle_reload(job)

    -- 新版支持导航时直接导航
    job = reset()
    submit_text("/tree\n保留草稿", { 2, 2 })
    answer(job, "get_tree", TREE)
    menu.choose(menu.items[3])
    vim.wait(30)
    answer(job, "navigate_tree", { cancelled = false })
    check(view_text():find("已导航到所选条目", 1, true) ~= nil, "支持导航时导航成功")
    settle_reload(job)
end

-- fork 菜单与取消
local function check_fork()
    local job = reset()
    submit_text("/fork\n保留草稿", { 2, 2 })
    answer(job, "get_fork_messages", {
        messages = { { entryId = "u1", text = "第一问" }, { entryId = "u2", text = "第二问" } },
    })
    check(menu ~= nil and #menu.items == 2, "fork 菜单列出可分支消息")
    menu.choose(menu.items[1])
    vim.wait(30)
    local request = last_request(job, "fork")
    check(request.entryId == "u1", "按所选消息发起 fork")
    answer(job, "fork", { cancelled = true })
    check(view_text():find("分支已取消", 1, true) ~= nil, "取消分支不宣布成功")
    check(draft() == "/fork\n保留草稿", "取消分支恢复草稿")

    job = reset()
    submit_text("/fork\n保留草稿", { 2, 2 })
    answer(job, "get_fork_messages", { messages = {} })
    check(menu == nil, "没有可分支消息时不弹菜单")
    check(view_text():find("没有可分支的用户消息", 1, true) ~= nil, "说明没有可分叉的消息")
end

-- clone 与 compact：成功重读，失败与降级保留会话
local function check_clone_and_compact()
    local job = reset()
    submit_text("/clone\n保留草稿", { 2, 2 })
    answer(job, "clone", { cancelled = false })
    check(view_text():find("已克隆当前分支", 1, true) ~= nil, "克隆成功有提示")
    settle_reload(job)

    job = reset()
    submit_text("/clone\n保留草稿", { 2, 2 })
    fail(job, "clone", "fork cancelled")
    check(view_text():find("克隆会话失败：fork cancelled", 1, true) ~= nil, "克隆失败报错误")
    check(draft() == "/clone\n保留草稿", "克隆失败恢复草稿")

    job = reset()
    submit_text("/compact 说明文字\n保留草稿", { 2, 2 })
    answer(job, "compact", { tokensBefore = 150000, estimatedTokensAfter = 32000 })
    local request = last_request(job, "compact")
    check(request.customInstructions == "说明文字", "压缩带上命令行里的说明")
    check(view_text():find("已压缩上下文", 1, true) ~= nil, "压缩成功有提示")
    check(view_text():find("150000", 1, true) ~= nil, "压缩结果写出来源 token")
    settle_reload(job)

    job = reset()
    submit_text("/compact\n保留草稿", { 2, 2 })
    unknown(job, "compact")
    check(view_text():find("不支持压缩上下文", 1, true) ~= nil, "缺少压缩接口时说明限制")
    check(draft() == "/compact\n保留草稿", "降级时草稿不动")

    -- 失败时同样保留原会话
    job = reset()
    submit_text("/compact\n保留草稿", { 2, 2 })
    local before = #commands_of(job, "get_entries")
    fail(job, "compact", "nothing to compact")
    check(view_text():find("压缩失败：nothing to compact", 1, true) ~= nil, "压缩失败报 pi 错误")
    check(#commands_of(job, "get_entries") == before, "失败不重读会话")
    check(draft() == "/compact\n保留草稿", "失败恢复草稿")
end

-- 旧会话与旧回包不能串到新会话
local function check_isolation()
    local job = reset()
    submit_text("/new\n保留草稿", { 2, 2 })

    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(60)
    capture_menu()
    local before = #commands_of(next_job, "get_entries")
    answer(job, "new_session", { cancelled = false })
    check(#commands_of(next_job, "get_entries") == before, "重启前的回包不触发新会话重读")
    check(view_text():find("已新建会话", 1, true) == nil, "重启前的回包不宣布成功")

    -- 切换会话后，之前还没回来的菜单请求不能再弹菜单或改会话
    job = reset()
    submit_text("/tree\n保留草稿", { 2, 2 })
    vim.wait(30)
    local stale_tree = last_request(job, "get_tree")
    set_draft("/resume\n保留草稿")
    keys("i<CR><Esc>")
    vim.wait(30)
    answer(job, "get_state", STATE)
    menu.choose(menu.items[1])
    vim.wait(30)
    answer(job, "switch_session", { cancelled = false })
    vim.wait(40)
    capture_menu()
    stub.stdout(S, job, stub.record({
        id = stale_tree.id, type = "response", command = "get_tree", success = true,
        data = TREE,
    }))
    vim.wait(60)
    check(menu == nil, "切换会话后旧树请求不再弹菜单")

    -- 重读会话时，之前那次历史请求的迟到响应必须丢弃
    job = reset()
    local session_now = candidates.session_for(prompt_buf())
    assert(session_now ~= nil, "找不到面板会话")
    piSession.reload(session_now)
    vim.wait(30)
    local first = last_request(job, "get_entries")
    piSession.reload(session_now)
    vim.wait(30)
    stub.stdout(S, job, stub.record({
        id = first.id, type = "response", command = "get_entries", success = true,
        data = {
            entries = {
                {
                    type = "message", id = "old-1", parentId = vim.NIL, timestamp = "2000-01-01T00:00:00.000Z",
                    message = { role = "user", content = "旧会话的迟到内容", timestamp = 1 },
                },
            },
            leafId = "old-1",
        },
    }))
    vim.wait(60)
    check(view_text():find("旧会话的迟到内容", 1, true) == nil, "旧历史回包不写进新会话")
    stub.answer_history(S, job, {})
end

-- 切换会话后旧菜单、旧快照与旧状态都不能再生效
local function check_cross_switch()
    local job = reset()
    -- 打开树菜单后新建会话
    submit_text("/tree\n保留草稿", { 2, 2 })
    answer(job, "get_tree", TREE)
    local tree_menu = menu
    check(tree_menu ~= nil, "切换前树菜单已打开")

    local startup_state = last_request(job, "get_state")
    set_draft("/new\n保留草稿")
    keys("i<CR><Esc>")
    vim.wait(30)
    local before_tree = #commands_of(job, "navigate_tree")
    local before_fork = #commands_of(job, "fork")
    answer(job, "new_session", { cancelled = false })
    vim.wait(40)
    -- 新会话的状态：模型 NEW 与会话标识
    answer(job, "get_state", {
        model = { id = "m-new", provider = "p", name = "新模型" },
        thinkingLevel = "high", messageCount = 1,
        sessionId = "sess-new", sessionFile = "/tmp/new.jsonl",
    })
    vim.wait(40)
    local session_now = candidates.session_for(prompt_buf())
    check(statusline():find("新模型", 1, true) ~= nil, "新会话状态显示新模型")
    check(session_now.session_id == "sess-new", "保存 get_state 的 sessionId")
    check(session_now.session_file == "/tmp/new.jsonl", "保存 get_state 的 sessionFile")
    check(vim.b[prompt_buf()].piSessionId == "sess-new", "会话标识同步到缓冲区")

    -- 旧启动快照迟到：不能覆盖新状态
    stub.stdout(S, job, stub.record({
        id = startup_state.id, type = "response", command = "get_state", success = true,
        data = { model = { id = "m-old", provider = "p", name = "旧模型" },
            thinkingLevel = "low", messageCount = 9, sessionId = "sess-old" },
    }))
    vim.wait(60)
    check(statusline():find("旧模型", 1, true) == nil, "旧状态快照不覆盖新会话")
    check(session_now.session_id == "sess-new", "旧快照不改会话标识")

    -- 旧树菜单回调：不能再发 navigate_tree 或 fork
    tree_menu.choose((function()
        for _, item in ipairs(tree_menu.items) do
            if item.id == "u2b" then return item end
        end
    end)())
    vim.wait(60)
    check(#commands_of(job, "navigate_tree") == before_tree, "旧树菜单不再发导航请求")
    check(#commands_of(job, "fork") == before_fork, "旧树菜单不再发 fork")

    -- 旧 picker 菜单回调：不能再切模型
    set_draft("/model")
    keys("i<CR><Esc>")
    vim.wait(30)
    answer(job, "get_state", { model = { id = "m-new", provider = "p", name = "新模型" }, thinkingLevel = "high" })
    answer(job, "get_available_models", {
        models = { { provider = "p", id = "m-new", name = "新模型" }, { provider = "p", id = "m-other", name = "别的" } },
    })
    local picker_menu = menu
    set_draft("/new")
    keys("i<CR><Esc>")
    vim.wait(30)
    answer(job, "new_session", { cancelled = false })
    vim.wait(40)
    local before_set = #commands_of(job, "set_model")
    picker_menu.choose(picker_menu.items[2])
    vim.wait(60)
    check(#commands_of(job, "set_model") == before_set, "旧模型菜单切换会话后不再生效")
end

-- 会话标识随切换/重读/重启立即清空，null 或缺字段不残留旧值
local function check_identity_reset()
    local job = reset()
    answer(job, "get_state", {
        model = { id = "m1", provider = "p", name = "模型一" }, thinkingLevel = "low",
        sessionId = "old-id", sessionFile = "/tmp/old.jsonl",
    })
    local session = candidates.session_for(prompt_buf())
    assert(session ~= nil, "找不到面板会话")
    check(vim.b[prompt_buf()].piSessionId == "old-id", "旧标识写入提示缓冲区")

    local stale = last_request(job, "get_state")
    submit_text("/new\n保留草稿", { 2, 2 })
    answer(job, "new_session", { cancelled = false })
    vim.wait(40)
    check(session.session_id == nil, "重读会话后立即清掉旧 sessionId")
    check(session.session_file == nil, "重读会话后立即清掉旧 sessionFile")
    check(vim.b[prompt_buf()].piSessionId == nil, "提示缓冲区旧 piSessionId 立即清除")
    check(vim.b[prompt_buf()].piSessionFile == nil, "提示缓冲区旧 piSessionFile 立即清除")

    -- 新 get_state 缺字段或为 null 也不能把旧值带回来
    answer(job, "get_state", { model = { id = "m2", provider = "p", name = "模型二" } })
    check(session.session_id == nil and session.session_file == nil, "缺字段时不恢复旧标识")
    answer(job, "get_state", { model = { id = "m2", provider = "p", name = "模型二" },
        sessionId = vim.NIL, sessionFile = vim.NIL })
    check(session.session_id == nil and session.session_file == nil, "null 字段时不恢复旧标识")

    -- 旧回包不能恢复旧标识
    stub.stdout(S, job, stub.record({
        id = stale.id, type = "response", command = "get_state", success = true,
        data = { model = { id = "m1", provider = "p", name = "模型一" }, thinkingLevel = "low",
            sessionId = "old-id", sessionFile = "/tmp/old.jsonl" },
    }))
    vim.wait(60)
    check(session.session_id == nil and session.session_file == nil, "旧 get_state 回包不恢复旧标识")
    check(vim.b[prompt_buf()].piSessionId == nil, "旧回包不写回提示缓冲区")

    -- 再重读一次，新的 get_state 正常写入新标识
    piSession.reload(session)
    vim.wait(40)
    stub.answer_history(S, job, {})
    answer(job, "get_state", { model = { id = "m3", provider = "p", name = "模型三" },
        sessionId = "new-id", sessionFile = "/tmp/new.jsonl" })
    check(session.session_id == "new-id" and vim.b[prompt_buf()].piSessionId == "new-id", "新标识正常写入")

    -- 进程重启也要先清空，避免沿用上一次的标识
    stub.exit(S, job, 0)
    vim.wait(120)
    check(session.session_id == nil and session.session_file == nil, "进程退出后清掉会话标识")
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(80)
    check(vim.b[prompt_buf()].piSessionId == nil and vim.b[prompt_buf()].piSessionFile == nil,
        "重启后提示缓冲区不残留旧标识")
end

-- 切换会话后，旧的 abort 成功或失败都不能写进新会话；当前会话的中断仍然有效
local function check_stale_abort()
    local job = reset()
    vim.cmd("PiAbort")
    submit_text("/new\n保留草稿", { 2, 2 })
    answer(job, "new_session", { cancelled = false })
    vim.wait(40)
    local mark = #commands_of(job, "abort")
    check(mark >= 1, "切换前发出过 abort")
    answer_at(job, "abort", {}, mark)
    vim.wait(60)
    check(view_text():find("已中断当前任务", 1, true) == nil, "旧 abort 成功不写进新会话")

    job = reset()
    vim.cmd("PiAbort")
    submit_text("/new\n保留草稿", { 2, 2 })
    answer(job, "new_session", { cancelled = false })
    vim.wait(40)
    mark = #commands_of(job, "abort")
    fail_at(job, "abort", "nothing to abort", mark)
    vim.wait(60)
    check(view_text():find("命令 abort 失败", 1, true) == nil, "旧 abort 失败不写进新会话")

    -- 当前会话的中断仍然有效
    local before = #commands_of(job, "abort")
    vim.cmd("PiAbort")
    vim.wait(30)
    answer(job, "abort", {})
    vim.wait(60)
    check(#commands_of(job, "abort") == before + 1, "当前会话照常发出 abort")
    check(view_text():find("已中断当前任务", 1, true) ~= nil, "当前会话的中断仍有提示")
end

--- 切换会话重读时，同一进程里没答复的弹窗随旧会话撤销，旧请求不再答复。
local function check_reload_dialog()
    local job = reset()
    dialog_request(job, "req-reload", "重读前的问题")
    check(window_of("pidialog") ~= nil, "切换前扩展弹窗可见")
    local replies = #dialog_replies(job)

    submit_text("/new\n保留草稿", { 2, 2 })
    answer(job, "new_session", { cancelled = false })
    vim.wait(100)
    check(window_of("pidialog") == nil, "切换会话后旧弹窗撤销")
    check(#dialog_replies(job) == replies, "切换会话后不再答复旧弹窗请求")
    check(draft() == "保留草稿", "撤销弹窗不影响切换后的草稿")
    settle_reload(job)
end

--- 结束进程前撤销未答复的弹窗，不再向旧进程写出答复。
local function check_stop_dialog()
    local job, session = reset()
    dialog_request(job, "req-quit", "退出前的问题")
    check(window_of("pidialog") ~= nil, "退出前扩展弹窗可见")
    local replies = #dialog_replies(job)

    vim.cmd("PiQuit")
    vim.wait(80)
    check(window_of("pidialog") == nil, "PiQuit 撤销未答复的弹窗")
    check(require("neovimPi.dialog").pending(session) == nil, "PiQuit 清空待处理弹窗")
    check(#dialog_replies(job) == replies, "PiQuit 后不再答复旧弹窗请求")
    check(S.stopped[job] == true, "PiQuit 停掉进程")
end

-- 没有映射的内置操作仍然只提示限制
local function check_unsupported_builtin()
    local job, session = reset()
    set_draft("/login")
    piSession.send(session, "/login")
    vim.wait(40)
    check(view_text():find("内置操作，需要在 pi 界面里执行", 1, true) ~= nil, "没有映射的内置操作说明限制")
    check(#commands_of(job, "prompt") == 0, "没有映射的内置操作不发送")
end

-- 成功与失败都不发提示；编辑器内容保护沿用 picker 规则
local function check_no_prompt()
    local job = reset()
    submit_text("/tree\n保留草稿", { 2, 2 })
    answer(job, "get_tree", TREE)
    menu.choose(nil)
    check(#commands_of(job, "prompt") == 0, "会话命令不作为提示发送")
    check(("\n" .. view_text() .. "\n"):find("\n" .. "/tree" .. "\n", 1, true) == nil, "输出区没有把命令当消息回显")
end

--- 菜单期间改写正文或命令行：成功只删掉那条没被改过的命令行。
local function check_draft_rewrite()
    local job = reset()
    submit_text("/new\n保留草稿", { 2, 2 })
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 2, 0 })
    keys("S改写后的正文<Esc>")
    check(draft() == "/new\n改写后的正文", "菜单期间可以改写正文")
    answer(job, "new_session", { cancelled = false })
    check(draft() == "改写后的正文", "成功只去掉命令行，改写后的正文保留")
    settle_reload(job)

    job = reset()
    submit_text("/new\n保留草稿", { 2, 2 })
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    keys("S/new 改写过<Esc>")
    check(draft() == "/new 改写过\n保留草稿", "菜单期间可以改写命令行")
    answer(job, "new_session", { cancelled = false })
    check(draft() == "/new 改写过\n保留草稿", "改写的命令行不被当成命令删除")
    settle_reload(job)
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
    submit_text("/resume\n甲项目草稿", { 2, 4 })
    answer(job, "get_state", STATE)
    local stale_menu = menu
    check(stale_menu ~= nil, "甲项目会话菜单已打开")

    enter(OTHER)
    check(prompt_buf() ~= project_a, "切到乙项目后是另一个草稿缓冲区")
    set_draft("乙项目草稿")
    api.nvim_win_set_cursor(prompt_win(), { 1, 3 })
    local other_cursor = api.nvim_win_get_cursor(prompt_win())

    -- 甲项目的选择与切换回包都在切项目之后才回来
    stale_menu.choose(stale_menu.items[1])
    vim.wait(30)
    answer(job, "switch_session", { cancelled = false })
    vim.wait(40)
    check(draft() == "乙项目草稿", "乙项目草稿不受甲项目迟到回包影响")
    check(vim.inspect(api.nvim_win_get_cursor(prompt_win())) == vim.inspect(other_cursor), "乙项目光标不受影响")
    check(table.concat(api.nvim_buf_get_lines(project_a, 0, -1, false), "\n") == "甲项目草稿",
        "迟到确认只删甲项目自己的命令行")
    check(#commands_of(job, "prompt") == 0, "跨项目的菜单操作不作为提示发送")
    settle_reload(job)

    -- 回甲项目：自己的草稿保留，不重复插入命令行
    enter(PROJECT)
    check(prompt_buf() == project_a, "回甲项目复用原来的草稿缓冲区")
    check(draft() == "甲项目草稿", "甲项目草稿保留")
end

--- 会话菜单与模型菜单共用草稿模块，不再借 picker 的草稿操作。
local function check_module_boundary()
    package.loaded["neovimPi.picker"] = nil
    package.loaded["neovimPi.sessions"] = nil
    require("neovimPi.sessions")
    check(package.loaded["neovimPi.picker"] == nil, "会话菜单不再加载 picker")
    local draft = require("neovimPi.draft")
    check(type(draft.snapshot) == "function" and type(draft.restore) == "function"
        and type(draft.consume) == "function", "草稿模块提供快照、恢复与删命令行")
end

local function run()
    check_module_boundary()
    check_new()
    check_resume()
    check_tree()
    check_tree_cycle()
    check_fork()
    check_clone_and_compact()
    check_isolation()
    check_cross_switch()
    check_identity_reset()
    check_stale_abort()
    check_reload_dialog()
    check_stop_dialog()
    check_unsupported_builtin()
    check_no_prompt()
    check_draft_rewrite()
    check_cross_project()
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
