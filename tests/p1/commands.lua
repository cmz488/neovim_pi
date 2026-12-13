-- 斜杠命令候选：发现、过滤、接受与发送
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 甲"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.writefile({ "x" }, PROJECT .. "/a.lua")

local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local commands = require("neovimPi.commands")
local candidates = require("neovimPi.candidates")

local function prompt_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
    end
end

local function prompt_buf() return api.nvim_win_get_buf(prompt_win()) end
local function draft() return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n") end
local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end
local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
end
local function output()
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == "pioutput" then
            return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        end
    end
    return ""
end
local function prompts(job)
    return stub.of_type(S, job or #S.jobs, "prompt")
end
local function commands_request(job)
    local list = stub.of_type(S, job, "get_commands")
    return list[#list]
end

local function answer_commands(job, items)
    local request = commands_request(job)
    assert(request, "没有向 job " .. job .. " 请求 get_commands")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = "get_commands", success = true,
        data = { commands = items },
    }))
    vim.wait(60)
end

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    return job
end

local SAMPLE = {
    { name = "fix-tests", description = "修好失败的测试", source = "prompt",
      sourceInfo = { scope = "project", origin = "top-level", path = "/x/fix-tests.md" } },
    { name = "发布", description = "生成发布说明", source = "extension",
      sourceInfo = { scope = "user", origin = "package" } },
    { name = "review", description = "代码审查", source = "skill",
      sourceInfo = { scope = "user" } },
    { name = "skill:deploy", description = "部署技能", source = "skill" },
}

-- 插件已经接到 RPC 的内置命令：get_commands 不返回它们，要插件自己并入候选
local BUILTINS = {
    "model", "thinking", "new", "resume", "session",
    "tree", "fork", "clone", "compact",
}

local function names_of(list)
    local names = {}
    for _, item in ipairs(list) do names[commands.display_name(item)] = item end
    return names
end

local function fail_commands(job, error_text)
    local request = commands_request(job)
    assert(request, "没有向 job " .. job .. " 请求 get_commands")
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = "get_commands", success = false,
        error = error_text or "boom",
    }))
    vim.wait(60)
end

-- 内置识别：只有完整的命令词才算内置
local function check_builtin_words()
    check(commands.builtin_of("\n/new") == nil, "第二行的内置命令不会切换会话")
    check(commands.builtin_of("/model") == "model", "完整内置命令被识别")
    check(commands.builtin_of("  /compact 说明") == "compact", "前导空白不影响内置识别")
    check(commands.builtin_of("/model:inspect 中文") == nil, "带冒号的同前缀命令不是内置")
    check(commands.builtin_of("/new/path") == nil, "斜杠路径不是内置命令")
    check(commands.builtin_of("/echo-args 中文") == nil, "扩展命令不是内置")
    check(commands.builtin_of("普通文本 /model") == nil, "不在开头的内置名不拦截")
end

-- 补全范围：只覆盖命令名，参数与非开头不触发
local function check_command_context()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("/echo-args 中文 参数")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/echo-args" })
    local context = commands.context(prompt_buf(), 1, #"/echo-args")
    check(context ~= nil and context.end_col == #"/echo-args", "引用只到命令名末尾")
    check(context.prefix == "/echo-args", "前缀不含参数")

    -- 在参数区不触发
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/echo-args 中文" })
    check(commands.context(prompt_buf(), 1, #"/echo-args 中文") == nil, "参数区不触发命令补全")
    check(commands.begin(session) == nil, "参数区不发起命令查询")

    -- 非行首不触发
    set_draft("请看 /echo-args")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"请看 /echo-args" })
    check(commands.context(prompt_buf(), 1, #"请看 /echo-args") == nil, "草稿中部不触发命令补全")
    check(commands.begin(session) == nil, "中部不发起命令查询")

    -- 多行草稿第二行的斜杠也不算命令（即使首行看起来像命令）
    set_draft("/echo\n/etc")
    api.nvim_win_set_cursor(prompt_win(), { 2, #"/etc" })
    check(commands.context(prompt_buf(), 2, #"/etc") == nil, "第二行的斜杠不算命令")
    check(commands.begin(session) == nil, "第二行不发起命令查询")

    -- 接受候选取代参数：参数与空白保留
    set_draft("/ech 中文 参数")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/ech" })
    local request = commands.begin(session)
    check(request ~= nil, "命令名区能发起查询")
    check(commands.accept(session, request, { name = "echo-args" }), "接受候选")
    check(draft() == "/echo-args 中文 参数", "只替换命令名，参数原有空白逐字节保留")
    check(#prompts(#S.jobs) == 0, "接受候选不发送")
end

-- 发现：保留来源与描述，技能名不重复前缀；内置命令一起并进来
local function check_discovery()
    local job = reset()
    answer_commands(job, SAMPLE)
    local items = commands.items(candidates.session_for(prompt_buf()))
    check(#items == #SAMPLE + #BUILTINS, "get_commands 的命令与内置命令一起给出")
    local by_name = names_of(items)
    check(by_name["fix-tests"].source == "prompt" and by_name["fix-tests"].scope == "project",
        "保留提示模板的来源与作用域")
    check(by_name["fix-tests"].description == "修好失败的测试", "保留命令描述")
    check(by_name["发布"].source == "extension" and by_name["发布"].origin == "package",
        "保留扩展命令的来源")
    check(by_name["skill:review"] ~= nil, "技能补上 skill: 前缀")
    check(by_name["skill:deploy"] ~= nil, "已带前缀的技能不重复添加")
end

-- 过滤：/ 列出全部，/skill: 只列技能，前缀也要能命中内置命令
local function check_filter()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    check(#commands.filter(session, "/") == #SAMPLE + #BUILTINS, "斜杠列出全部命令与内置命令")
    check(#commands.filter(session, "/fi") == 1, "按名称前缀过滤")
    check(#commands.filter(session, "/mo") == 1, "/mo 只命中内置命令")
    check(#commands.filter(session, "/f") == 2, "/f 同时给出模板命令与内置 /fork")
    check(#commands.filter(session, "/new") == 1, "/new 能按全名命中")
    local skills = commands.filter(session, "/skill:")
    check(#skills == 2, "/skill: 只列技能")
    local names = {}
    for _, item in ipairs(skills) do names[commands.display_name(item)] = true end
    check(names["skill:review"] and names["skill:deploy"], "技能列表不含其它来源")
    check(#commands.filter(session, "/skill:de") == 1, "/skill: 后继续按技能名过滤")
    check(#commands.filter(session, "/不存在") == 0, "无匹配返回空列表")
end

-- 空列表：没有扩展命令时只剩内置命令
local function check_empty()
    local job = reset()
    answer_commands(job, {})
    local session = candidates.session_for(prompt_buf())
    check(#commands.items(session) == #BUILTINS, "没有扩展命令时只剩内置命令")
    -- 普通模式光标最多停在最后一个字符上，用带一个字符的草稿发起查询
    set_draft("/x")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/x" })
    local request = commands.begin(session)
    check(request ~= nil, "空列表也能发起查询")
    check(#commands.query(session, request) == 0, "空列表返回空候选")
end

-- 内置命令：说明与来源都齐，且只列插件真的接到 RPC 的那些
local function check_builtin_items()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    local by_name = names_of(commands.items(session))
    local picker = require("neovimPi.picker")
    local sessions = require("neovimPi.sessions")
    for _, name in ipairs(BUILTINS) do
        local item = by_name[name]
        check(item ~= nil, "/" .. name .. " 出现在命令候选里")
        check(item.source == "builtin", "/" .. name .. " 的来源是内置命令")
        check(type(item.description) == "string" and item.description ~= "",
            "/" .. name .. " 带说明")
    end
    -- 候选里的每一项内置命令都必须有 RPC 映射，不虚构未支持的命令
    for name in pairs(names_of(commands.builtin_items())) do
        check(picker.supports(name) or sessions.supports(name), "/" .. name .. " 确实有 RPC 映射")
    end
    -- 同名扩展命令被去重：提交后由插件自己执行，不会走到 pi
    answer_commands(job, { { name = "model", description = "扩展的 model", source = "extension" } })
    local model_count = 0
    local model
    for _, item in ipairs(commands.items(session)) do
        if commands.display_name(item) == "model" then
            model_count = model_count + 1
            model = item
        end
    end
    check(model_count == 1, "同名扩展命令与内置命令只保留一条")
    check(model.source == "builtin" and model.description ~= "扩展的 model",
        "同名时保留内置命令的说明")
end

-- 失败与未回包：RPC 出问题时内置命令照样可补全、可接受
local function check_builtin_failure()
    -- 还没回包（reset 不回应 get_commands）
    reset()
    local session = candidates.session_for(prompt_buf())
    check(#commands.items(session) == #BUILTINS, "get_commands 未回包时先给出内置命令")

    -- 明确失败
    local job = reset()
    fail_commands(job, "boom")
    session = candidates.session_for(prompt_buf())
    local names = names_of(commands.items(session))
    check(#commands.items(session) == #BUILTINS, "get_commands 失败时只剩内置命令")
    check(names.model ~= nil and names.new ~= nil and names.fork ~= nil,
        "失败时 /model /new /fork 仍可补全")
    set_draft("/mo")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/mo" })
    local request = commands.begin(session)
    local items = commands.query(session, request)
    check(#items == 1 and items[1].name == "model", "失败后仍能查询内置命令")
    check(commands.accept(session, request, items[1]), "失败后仍能接受内置命令")
    check(draft() == "/model ", "接受内置命令只改草稿")
    check(#prompts(job) == 0, "接受内置命令不发送提示")
end

-- 回车：接受内置候选只填草稿，回车走对应 RPC，不发提示
local function check_builtin_enter()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    local function accept_and_enter(prefix, expected)
        set_draft(prefix)
        api.nvim_win_set_cursor(prompt_win(), { 1, #prefix })
        local request = commands.begin(session)
        assert(request, "没有为 " .. prefix .. " 发起查询")
        local items = commands.query(session, request)
        check(#items == 1, prefix .. " 只给出一个候选")
        check(commands.accept(session, request, items[1]), "接受 " .. prefix .. " 的候选")
        check(draft() == expected, "接受后草稿符合预期：" .. expected)
        check(#prompts(job) == 0, "接受 " .. prefix .. " 候选不发送提示")
        api.nvim_set_current_win(prompt_win())
        keys("i<CR><Esc>")
        vim.wait(60)
        check(#prompts(job) == 0, prefix .. " 回车后不发提示")
    end
    accept_and_enter("/new", "/new ")
    check(#stub.of_type(S, job, "new_session") == 1, "/new 回车走 new_session RPC")
    accept_and_enter("/fork", "/fork ")
    check(#stub.of_type(S, job, "get_fork_messages") == 1, "/fork 回车走 get_fork_messages RPC")
    local before_state = #stub.of_type(S, job, "get_state")
    accept_and_enter("/model", "/model ")
    check(#stub.of_type(S, job, "get_state") == before_state + 1,
        "/model 回车先读状态，走的不是提示")
end

-- 接受：只改草稿，不发送；中文参数留在原位
local function check_accept()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/fi 中文 参数")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local request = commands.begin(session)
    check(request ~= nil, "斜杠命令处发起查询")
    local items = commands.query(session, request)
    check(#items == 1 and items[1].name == "fix-tests", "查询按前缀过滤")
    check(commands.accept(session, request, items[1]), "接受命令候选")
    check(draft() == "/fix-tests 中文 参数", "只替换命令名，参数原有空白逐字节保留")
    check(#prompts(job) == 0, "接受候选不发送提示")
end

-- 技能接受：/skill: 输入只补一次前缀
local function check_skill_accept()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/skill:re")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/skill:re" })
    local request = commands.begin(session)
    local items = commands.query(session, request)
    check(#items == 1, "/skill: 前缀能匹配技能")
    check(commands.accept(session, request, items[1]), "接受技能候选")
    check(draft() == "/skill:review ", "技能名不重复添加前缀")
    set_draft("/ech")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/ech" })
    local plain_request = commands.begin(session)
    check(commands.accept(session, plain_request, { name = "echo-args" }), "没有参数时接受候选")
    check(draft() == "/echo-args ", "没有分隔符时补一个空格")
    check(#prompts(job) == 0, "接受技能候选不发送")
end

-- 过期：移动光标、切换会话后旧结果不可用
local function check_stale()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/fi")
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    local request = commands.begin(session)
    api.nvim_win_set_cursor(prompt_win(), { 1, 1 })
    check(not commands.valid(session, request), "同一命令内移动光标后请求失效")
    local ok, message = commands.accept(session, request, { name = "fix-tests" })
    check(not ok and message == "候选已过期", "过期候选被拒绝")
    check(draft() == "/fi", "过期候选不改动草稿")

    -- 重启后重新拉取：旧响应不能落到新的一轮
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    local old_request = commands.begin(session)
    local old_job = job
    local old_commands = commands_request(old_job)
    stub.exit(S, old_job, 0)
    vim.wait(60)
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(60)
    check(next_job ~= old_job, "重启后是新的进程")
    check(commands_request(next_job) ~= nil, "重启后重新请求命令列表")
    check(#commands.items(session) == #BUILTINS, "重启后先前的扩展命令已清空，只剩内置命令")
    stub.stdout(S, old_job, stub.record({
        id = old_commands.id, type = "response", command = "get_commands", success = true,
        data = { commands = SAMPLE },
    }))
    vim.wait(60)
    check(#commands.items(session) == #BUILTINS, "重启前发出的命令响应不会落到新进程")
    check(not commands.valid(session, old_request), "重启前发起的请求已失效")
    answer_commands(next_job, { { name = "only-new", description = "新进程命令", source = "extension" } })
    local merged = names_of(commands.items(session))
    check(merged["only-new"] ~= nil and #commands.items(session) == #BUILTINS + 1,
        "新进程的命令列表正常生效，内置命令不重复并入")
end

-- 发送：保留参数；内置操作不发送
local function check_send()
    local job = reset()
    answer_commands(job, SAMPLE)
    set_draft("/fix-tests 中文 参数")
    api.nvim_set_current_win(prompt_win())
    keys("i<CR><Esc>")
    vim.wait(60)
    local sent = prompts(job)
    check(#sent == 1, "命令与参数作为一条 prompt 发送")
    check(sent[1].message == "/fix-tests 中文 参数", "发送保留中文参数，交给 pi 展开")
    -- 回应这次 prompt，放开发送锁
    local request = stub.of_type(S, job, "prompt")[1]
    stub.stdout(S, job, stub.record({
        id = request.id, type = "response", command = "prompt", success = true, data = { disposition = "started" },
    }))
    vim.wait(60)
    stub.stdout(S, job, stub.record({ type = "agent_settled", aborted = false }))
    vim.wait(40)

    -- 没有 RPC 映射的内置操作：不作为聊天内容发送，保留草稿
    set_draft("/login 现在")
    api.nvim_set_current_win(prompt_win())
    keys("i<CR><Esc>")
    vim.wait(60)
    check(#prompts(job) == 1, "内置操作不发送给 pi")
    check(output():find("/login 是内置操作", 1, true) ~= nil, "内置操作给出提示")
    check(draft() == "/login 现在", "内置操作保留草稿")

    -- /model 交给选择菜单：不发送提示，草稿随菜单打开清空
    set_draft("/model")
    keys("i<CR><Esc>")
    vim.wait(60)
    check(#prompts(job) == 1, "模型命令不作为提示发送")
    check(draft() == "/model", "模型命令打开菜单时保留草稿，等菜单结果再处理")

    -- 同前缀命令与斜杠路径照常发送
    local function send_and_confirm(text)
        set_draft(text)
        api.nvim_set_current_win(prompt_win())
        keys("i<CR><Esc>")
        vim.wait(60)
        local list = prompts(job)
        local request = list[#list]
        if request then
            stub.stdout(S, job, stub.record({
                id = request.id, type = "response", command = "prompt", success = true,
                data = { disposition = "started" },
            }))
            stub.stdout(S, job, stub.record({ type = "agent_settled", aborted = false }))
            vim.wait(50)
        end
        return request
    end
    local same_prefix = send_and_confirm("/model:inspect 中文")
    check(same_prefix ~= nil and same_prefix.message == "/model:inspect 中文",
        "带冒号的同前缀命令照常发送")
    local slash_path = send_and_confirm("/new/path")
    check(slash_path ~= nil and slash_path.message == "/new/path", "斜杠路径照常发送")
end

-- 原生补全：/ 走命令候选，@ 仍走文件候选
local function check_native_completion()
    local job = reset()
    answer_commands(job, SAMPLE)
    check(type(vim.b[prompt_buf()].pi_commands) == "function", "提供命令候选统一接口")
    local listed = vim.b[prompt_buf()].pi_commands("/skill:")
    check(#listed == 2, "统一接口支持 /skill: 过滤")

    -- 词末尾补全：草稿后留一个空格，普通模式光标可以停在那里
    set_draft("/fi ")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local start = candidates.omnifunc(1, "")
    check(start == 1, "omnifunc 从斜杠之后开始")
    local items = candidates.omnifunc(0, "fi")
    check(#items == 1 and items[1].word == "fix-tests", "已有空白时不额外补空格")
    check(items[1].menu ~= nil and items[1].menu:find("prompt", 1, true) ~= nil, "菜单带来源")

    -- / 前缀里的 /skill: 只出技能
    set_draft("/skill: ")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/skill:" })
    local skill_items = candidates.omnifunc(0, "skill:")
    check(#skill_items == 2, "omnifunc 支持 /skill: 前缀")

    -- @ 仍然给出文件候选
    set_draft("@a")
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    local file_items = candidates.omnifunc(0, "a")
    check(#file_items == 1 and file_items[1].word == "a.lua", "@ 仍走文件候选")

    -- 真实按键：Ctrl-X Ctrl-O 接受第一条候选
    set_draft("")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    keys("i/fi\24\15\25<Esc>")
    vim.wait(100)
    check(draft() == "/fix-tests ", "真实 Ctrl-X Ctrl-O 加 Ctrl-Y 接受命令")
    check(#prompts(job) == 0, "真实补全接受不发送提示")

    -- 真实按键：取消不写入
    set_draft("")
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    keys("i/fi\24\15\5<Esc>")
    vim.wait(100)
    check(draft() == "/fi", "真实 Ctrl-X Ctrl-O 加 Ctrl-E 取消不写入")
    check(#prompts(job) == 0, "取消补全不发送提示")

    -- 真实按键：已有参数时在参数前接受，保留原有空白
    set_draft("/fi 中文 参数")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    api.nvim_set_current_win(prompt_win())
    keys("i\24\15\25<Esc>")
    vim.wait(120)
    check(draft() == "/fix-tests 中文 参数", "参数前接受候选不改动已有空白")

    -- 接受后直接发送，载荷与草稿一致
    api.nvim_set_current_win(prompt_win())
    keys("i<CR><Esc>")
    vim.wait(80)
    local sent = prompts(job)
    check(#sent >= 1 and sent[#sent].message == "/fix-tests 中文 参数", "发送载荷保留参数与空白")
    local last = sent[#sent]
    stub.stdout(S, job, stub.record({
        id = last.id, type = "response", command = "prompt", success = true,
        data = { disposition = "started" },
    }))
    stub.stdout(S, job, stub.record({ type = "agent_settled", aborted = false }))
    vim.wait(60)

    -- 光标在命令词中间时原生补全不返回候选，避免残留旧尾部
    set_draft("/fix-tests 中文")
    api.nvim_win_set_cursor(prompt_win(), { 1, 4 })
    check(candidates.omnifunc(1, "") == -3, "词中间不发原生补全")
    check(#candidates.omnifunc(0, "fi") == 0, "词中间没有命令候选")

    -- 真实按键：/skill: 前缀只补一次技能前缀
    set_draft("")
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    keys("i/skill:re\24\15\25<Esc>")
    vim.wait(120)
    check(draft() == "/skill:review ", "真实补全技能名不重复添加前缀")
end

-- 重复接受：第二次被拒绝，草稿不重复写入
local function check_repeat_accept()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/fi")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local request = commands.begin(session)
    local items = commands.query(session, request)
    check(commands.accept(session, request, items[1]), "第一次接受命令候选")
    check(draft() == "/fix-tests ", "第一次接受写入命令名与分隔空格")
    -- 普通模式光标最远停在行末字符上
    check(api.nvim_win_get_cursor(0)[2] == #"/fix-tests " - 1, "接受后光标停在插入文本末尾")
    check(not commands.valid(session, request), "接受后请求失效")
    local ok, message = commands.accept(session, request, items[1])
    check(not ok and message == "候选已过期", "重复接受被拒绝")
    check(draft() == "/fix-tests ", "重复接受不重复写入命令名")
end

-- 光标移动：移开失效，回到同一列按快照重新可用，草稿改动后失效
local function check_cursor_snapshot()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/fix 中文")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fix" })
    local request = commands.begin(session)
    check(request ~= nil, "命令词末尾发起查询")
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    check(not commands.valid(session, request), "光标移开后请求失效")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fix" })
    check(commands.valid(session, request), "光标回到同一列时快照仍然匹配")
    api.nvim_buf_set_lines(prompt_buf(), 0, 1, false, { "/fix 中文改" })
    check(not commands.valid(session, request), "草稿改动后请求失效")
    check(not commands.accept(session, request, { name = "fix-tests" }), "失效请求不写入")
    check(draft() == "/fix 中文改", "失效请求不改动草稿")
end

-- 跨类型过期：任一类型的查询都让另一类型先前的请求失效
local function check_cross_type_stale()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/fi @a")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi @a" })
    local file_request = candidates.begin(session)
    check(file_request ~= nil, "引用末尾发起文件查询")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local command_request = commands.begin(session)
    check(command_request ~= nil, "命令词末尾发起命令查询")
    check(commands.valid(session, command_request), "新的命令查询自身有效")
    check(not candidates.valid(session, file_request), "命令查询让先前的文件请求失效")
    check(not commands.valid(session, file_request), "文件请求不能当成命令请求使用")
    -- 光标回到引用末尾也不能复活被更晚查询取代的请求
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi @a" })
    check(not candidates.valid(session, file_request), "回到原位不复活旧请求")
    local ok, message = candidates.accept(session, file_request, { path = "a.lua" })
    check(not ok and message == "候选已过期", "跨类型过期后文件候选被拒绝")
    check(draft() == "/fi @a", "跨类型过期不改动草稿")

    -- 反向：新的文件查询让先前的命令请求失效
    local next_file = candidates.begin(session)
    check(next_file ~= nil, "再次发起文件查询")
    check(not commands.valid(session, command_request), "文件查询让先前的命令请求失效")
    check(not commands.accept(session, command_request, { name = "fix-tests" }), "命令候选同样被拒绝")
    check(draft() == "/fi @a", "反向跨类型过期也不改动草稿")
    check(#prompts(job) == 0, "跨类型过期不发送提示")
end

-- 中文命令名：替换范围与光标按字节计算，中文参数留在原位
local function check_chinese_columns()
    local job = reset()
    answer_commands(job, SAMPLE)
    local session = candidates.session_for(prompt_buf())
    set_draft("/发 中文 参数")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/发" })
    local request = commands.begin(session)
    check(request ~= nil, "中文命令名处发起查询")
    check(request.start_col == 0 and request.end_col == #"/发", "中文命令引用范围按字节计算")
    local items = commands.query(session, request)
    check(#items == 1 and items[1].name == "发布", "中文前缀能匹配中文命令名")
    check(commands.accept(session, request, items[1]), "接受中文命令候选")
    check(draft() == "/发布 中文 参数", "中文命令名替换后参数逐字节保留")
    -- 参数仍在光标之后，光标停在命令名与参数之间
    check(api.nvim_win_get_cursor(0)[2] == #"/发布", "光标按字节停在中文命令名之后")
end

local function run()
    check_builtin_words()
    check_command_context()
    check_discovery()
    check_filter()
    check_empty()
    check_builtin_items()
    check_builtin_failure()
    check_builtin_enter()
    check_accept()
    check_skill_accept()
    check_stale()
    check_send()
    check_native_completion()
    check_repeat_accept()
    check_cursor_snapshot()
    check_cross_type_stale()
    check_chinese_columns()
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
