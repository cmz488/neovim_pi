-- blink.cmp 候选源：与原生补全共用查询与替换范围，且只在提示草稿生效
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 甲"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.writefile({ "x" }, PROJECT .. "/a.lua")
vim.fn.writefile({ "x" }, PROJECT .. "/ab.lua")
vim.fn.writefile({ "x" }, PROJECT .. "/中文 文件.lua")
vim.fn.mkdir(PROJECT .. "/中文目录", "p")
vim.fn.writefile({ "x" }, PROJECT .. "/中文目录/深.md")

local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local candidates = require("neovimPi.candidates")
local commands = require("neovimPi.commands")
local source = require("neovimPi.blink")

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
local function prompts()
    return stub.of_type(S, #S.jobs, "prompt")
end

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    local request = stub.of_type(S, job, "get_commands")
    stub.stdout(S, job, stub.record({
        id = request[#request].id, type = "response", command = "get_commands", success = true,
        data = { commands = {
            { name = "fix-tests", description = "修好失败的测试", source = "prompt" },
            { name = "发布", description = "生成发布说明", source = "extension" },
            { name = "review", description = "代码审查", source = "skill" },
        } },
    }))
    vim.wait(40)
    return job
end

--- 回应最近一次 get_commands；failure 为字符串时当失败回包
local function answer_commands(job, data, failure)
    local requests = stub.of_type(S, job, "get_commands")
    local request = requests[#requests]
    assert(request, "没有向 job " .. job .. " 请求 get_commands")
    local record = { id = request.id, type = "response", command = "get_commands" }
    if failure then
        record.success = false
        record.error = failure
    else
        record.success = true
        record.data = data
    end
    stub.stdout(S, job, stub.record(record))
    vim.wait(60)
end

--- 用模块自身查询一次候选，返回 label -> item
-- blink v2 的 pos.row 从 0 起；这里按真实语义构造 context
local function query(col, row)
    local line = row or 1
    local items = nil
    source.new({}):get_completions({
        bufnr = prompt_buf(),
        pos = { row = line - 1, col = col },
        line = api.nvim_buf_get_lines(prompt_buf(), line - 1, line, false)[1],
    }, function(response) items = response.items end)
    return items or {}
end

-- 旧版 blink 用 cursor，行号从 1 起
local function query_legacy(col, row)
    local line = row or 1
    local items = nil
    source.new({}):get_completions({
        bufnr = prompt_buf(),
        cursor = { line, col },
        line = api.nvim_buf_get_lines(prompt_buf(), line - 1, line, false)[1],
    }, function(response) items = response.items end)
    return items or {}
end
local function by_label(items)
    local map = {}
    for _, item in ipairs(items) do map[item.label] = item end
    return map
end

local function number_of(map)
    local count = 0
    for _ in pairs(map) do count = count + 1 end
    return count
end

-- 未装 blink 时原生接口独立可用，源只在提示草稿启用
local function check_native_only()
    reset()
    -- 普通模式光标只能停在最后一个字符，命令词末尾用后面的空格表示
    set_draft("/fi ")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    check(candidates.omnifunc(1, "") == 1, "原生 omnifunc 从命令词之后开始")
    check(#candidates.omnifunc(0, "fi") == 1, "原生接口在未装 blink 时可用")

    local src = source.new({})
    check(src:enabled() == true, "提示草稿里源启用")
    check(vim.tbl_contains(src:get_trigger_characters(), "/"), "/ 是源的触发字符")
    check(vim.tbl_contains(src:get_trigger_characters(), "@"), "@ 是源的触发字符")
    local prompt = prompt_win()
    local prompt_buffer = prompt_buf()
    local other = api.nvim_create_buf(true, false)
    api.nvim_set_current_buf(other)
    check(src:enabled() == false, "普通文件里源不启用")
    local got
    src:get_completions({ bufnr = other, pos = { row = 1, col = 0 }, line = "/fi" }, function(response) got = response end)
    check(got ~= nil and #got.items == 0, "非提示缓冲区没有候选")
    -- 即使有人把会话登记到别的文件类型上，也按 filetype 拒绝
    candidates.register(other, candidates.session_for(prompt_buffer))
    check(src:enabled() == false, "非 piprompt 文件即使登记了也不启用")
    candidates.unregister(other)
    api.nvim_win_set_buf(prompt, prompt_buffer)
    api.nvim_set_current_win(prompt)
    api.nvim_buf_delete(other, { force = true })
end

-- 命令候选：标签、替换范围、分隔空格与原生一致
local function check_command_items()
    reset()
    set_draft("/fi")
    api.nvim_set_current_win(prompt_win())
    local raw_items = query(#"/fi")
    local items = by_label(raw_items)
    check(items["/fix-tests"] ~= nil, "命令候选用 /名称 作为标签")
    local item = items["/fix-tests"]
    check(item.textEdit.newText == "/fix-tests ", "行尾没有分隔符时补一个空格")
    check(item.textEdit.range.start.character == 0, "替换范围从行首开始")
    check(item.textEdit.range["end"].character == 3, "替换范围止于命令词末尾")
    check(item.labelDetails.description == "修好失败的测试", "候选带描述")
    check(item.filterText == "fix-tests", "过滤文本不含斜杠")

    -- 旧版 cursor 的行号从 1 起，且以传入的 cursor 为准
    local legacy = by_label(query_legacy(#"/fi"))
    check(legacy["/fix-tests"] ~= nil, "旧版 cursor 上下文同样返回命令候选")

    -- 与原生查询对比：同一份草稿给出同样的范围与候选
    local session = candidates.session_for(prompt_buf())
    local suggestion = candidates.suggestions(session, prompt_buf(), 1, #"/fi")
    check(suggestion.kind == "command", "原生与 blink 共用同一份查询")
    check(#suggestion.items == #raw_items, "两边候选数量一致")
    check(suggestion.start_col == item.textEdit.range.start.character
        and suggestion.end_col == item.textEdit.range["end"].character, "两边替换范围一致")

    -- 已有参数时不补空格
    set_draft("/fi 中文 参数")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local with_args = by_label(query(#"/fi"))
    check(with_args["/fix-tests"].textEdit.newText == "/fix-tests", "已有参数时不追加空格")
    check(with_args["/fix-tests"].textEdit.range["end"].character == 3, "参数不进入替换范围")

    -- 参数区没有候选
    set_draft("/fi 中文")
    check(#query(#"/fi 中文") == 0, "参数区没有候选")

    -- 词中间仍给候选，但 textEdit 覆盖整个命令词，接受后不会留下旧尾部
    set_draft("/fix-test")
    local middle = by_label(query(4))
    check(middle["/fix-tests"] ~= nil, "词中间也能给命令候选")
    check(middle["/fix-tests"].textEdit.range["end"].character == #"/fix-test",
        "词中间的替换范围覆盖整个命令词")
    set_draft("/fix-test")
    api.nvim_win_set_cursor(prompt_win(), { 1, 4 })
    check(candidates.omnifunc(1, "") == -3, "原生命中入口仍只允许词末触发")

    -- /skill: 只出技能，名字不重复前缀
    set_draft("/skill:re")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/skill:re" })
    local skills = by_label(query(#"/skill:re"))
    check(skills["/skill:review"] ~= nil and skills["/fix-tests"] == nil, "/skill: 只列技能")
    check(skills["/skill:review"].textEdit.newText == "/skill:review ", "技能名不重复前缀")

    -- 中文命令名：标签、过滤文本与替换范围都按字节
    set_draft("/发")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/发" })
    local chinese = by_label(query(#"/发"))["/发布"]
    check(chinese ~= nil, "中文命令名能给出候选")
    check(chinese.filterText == "发布", "中文过滤文本不带斜杠")
    check(chinese.labelDetails.description == "生成发布说明", "中文命令名带描述")
    check(chinese.textEdit.range["end"].character == #"/发", "中文命令词替换范围按字节")
    check(chinese.textEdit.newText == "/发布 ", "中文命令名后补分隔空格")
end

-- 内置命令：/ 与前缀都给候选，空响应与失败也不丢，重启后仍在
local function check_builtin_commands()
    local job = reset()
    set_draft("/")
    api.nvim_set_current_win(prompt_win())
    local all = by_label(query(1))
    for _, name in ipairs({ "model", "thinking", "new", "resume", "session",
        "tree", "fork", "clone", "compact" }) do
        check(all["/" .. name] ~= nil, "/ 菜单里出现内置 /" .. name)
    end
    check(all["/fix-tests"] ~= nil, "/ 菜单里同时有模板命令")
    local model = all["/model"]
    check(model.kind == 1, "内置命令用 Text kind")
    check(model.filterText == "model", "内置命令的过滤文本不带斜杠")
    check(type(model.labelDetails.description) == "string" and model.labelDetails.description ~= "",
        "内置命令带说明")
    check(model.textEdit.newText == "/model ", "内置命令接受后补分隔空格")
    check(model.textEdit.range.start.character == 0 and model.textEdit.range["end"].character == 1,
        "行首 / 的替换范围只盖住斜杠")

    -- 前缀收窄：只留内置 /model，与模板命令互不干扰
    set_draft("/mo")
    local narrowed = by_label(query(3))
    check(narrowed["/model"] ~= nil and narrowed["/new"] == nil, "前缀收窄到内置 /model")
    check(by_label(query(3))["/fix-tests"] == nil, "前缀收窄后不再给模板命令")

    -- 空响应：扩展命令清空，内置命令仍在
    answer_commands(job, { commands = {} })
    local empty = by_label(query(3))
    check(empty["/model"] ~= nil and empty["/fix-tests"] == nil, "空响应时只剩内置命令")

    -- 失败：同样不丢内置命令
    answer_commands(job, "boom", true)
    local failed = by_label(query(3))
    check(failed["/model"] ~= nil and failed["/fix-tests"] == nil, "失败时仍给内置命令")
    local suggestion = candidates.suggestions(candidates.session_for(prompt_buf()), prompt_buf(), 1, 3)
    check(suggestion ~= nil and #suggestion.items == number_of(failed), "与原生查询给出的候选一致")

    -- 重启：旧列表不残留，内置命令照常
    stub.exit(S, job, 0)
    vim.wait(60)
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(40)
    set_draft("/")
    local restarted = by_label(query(1))
    check(restarted["/model"] ~= nil, "重启后内置命令仍可补全")
    answer_commands(next_job, { commands = {
        { name = "only-new", description = "新进程命令", source = "extension" },
    } })
    local reloaded = by_label(query(1))
    check(reloaded["/only-new"] ~= nil and reloaded["/model"] ~= nil,
        "重启后新进程命令与内置命令并存")
    check(reloaded["/fix-tests"] == nil, "重启后旧进程的模板命令不残留")
end

-- blink 的插入文本与原生接受写进草稿的内容一致
local function check_same_text()
    reset()
    local session = candidates.session_for(prompt_buf())

    set_draft("/fi 中文")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local command_item = by_label(query(#"/fi"))["/fix-tests"]
    local command_request = commands.begin(session)
    check(commands.accept(session, command_request, { name = "fix-tests" }), "原生接受命令候选")
    check(draft() == command_item.textEdit.newText .. " 中文", "命令插入文本与原生替换一致")

    set_draft("看 @中文")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"看 @中文" })
    local directory_item = by_label(query(#"看 @中文"))["@中文目录/"]
    local file_request = candidates.begin(session)
    check(candidates.accept(session, file_request, { path = "中文目录/" }), "原生接受目录候选")
    check(draft() == "看 " .. directory_item.textEdit.newText, "目录插入文本与原生替换一致")
end

-- 文件候选：@ 引用与原生同样只替换引用本身
local function check_file_items()
    reset()
    set_draft("看 @a")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"看 @a" })
    local raw_items = query(#"看 @a")
    local items = by_label(raw_items)
    check(items["@a.lua"] ~= nil, "文件候选带 @ 前缀")
    local item = items["@a.lua"]
    check(item.textEdit.range.start.character == #"看 ", "文件替换范围从 @ 开始")
    check(item.textEdit.range["end"].character == #"看 @a", "文件替换范围止于引用末尾")
    check(item.textEdit.newText == "@a.lua", "接受后写入 @路径")

    -- 与原生查询一致
    local session = candidates.session_for(prompt_buf())
    local suggestion = candidates.suggestions(session, prompt_buf(), 1, #"看 @a")
    check(suggestion.kind == "file" and #suggestion.items == #raw_items, "文件候选两边一致")

    -- 旧版 cursor 以传入的行号为准，而不是当前窗口光标
    set_draft("第一行\n看 @a")
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    local legacy_multi = by_label(query_legacy(#"看 @a", 2))
    check(legacy_multi["@a.lua"] ~= nil, "旧版 cursor 按传入行号取草稿行")

    -- 多行草稿：替换范围落在光标所在行
    set_draft("第一行\n看 @a")
    api.nvim_win_set_cursor(prompt_win(), { 2, #"看 @a" })
    local multi = by_label(query(#"看 @a", 2))
    check(multi["@a.lua"] ~= nil, "多行草稿里也能给文件候选")
    check(multi["@a.lua"].textEdit.range.start.line == 1 and multi["@a.lua"].textEdit.range["end"].line == 1,
        "多行草稿的替换范围在第二行")

    -- 中文文件名：替换范围按字节，目录与文件用不同 kind
    set_draft("看 @中文")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"看 @中文" })
    local chinese_items = by_label(query(#"看 @中文"))
    check(chinese_items["@中文 文件.lua"] ~= nil, "中文文件名能给出候选")
    check(chinese_items["@中文 文件.lua"].textEdit.range.start.character == #"看 ",
        "中文引用起点按字节")
    check(chinese_items["@中文 文件.lua"].textEdit.range["end"].character == #"看 @中文",
        "中文引用终点按字节")
    check(chinese_items["@中文 文件.lua"].textEdit.newText == "@中文 文件.lua", "中文文件名写入 @路径")
    check(chinese_items["@中文目录/"] ~= nil, "中文目录也是候选")
    check(chinese_items["@中文目录/"].kind == 19 and chinese_items["@中文 文件.lua"].kind == 17,
        "目录与文件用不同 kind")
    check(chinese_items["@中文目录/"].textEdit.newText == "@中文目录/", "中文目录保留结尾斜杠")
end

-- 快速改写：每次查询都读当前草稿，不缓存旧结果
local function check_quick_rewrite()
    reset()
    set_draft("/fi")
    check(by_label(query(#"/fi"))["/fix-tests"] ~= nil, "第一次查询到命令")
    set_draft("/re")
    local next_items = by_label(query(2))
    check(next_items["/fix-tests"] == nil, "快速改写后不返回旧候选")
    check(#next_items == 0 or next_items["/skill:review"] == nil, "改写后按新前缀过滤")

    set_draft("/skill:re")
    check(by_label(query(#"/skill:re"))["/skill:review"] ~= nil, "再次改写后按新前缀命中")

    -- 取消：只查询不接受，草稿保持原样
    local before = draft()
    query(2)
    check(draft() == before, "取消候选不改动草稿")
end

-- 全部候选都不发送提示
local function check_no_submit()
    check(#prompts() == 0, "查询候选不发送提示")
end

-- 真实加载 blink.cmp：用它的 context、provider 与接受/取消流程
local function check_real_blink()
    local lib = vim.fn.expand("~/.local/share/nvim/site/pack/core/opt/blink.lib")
    local cmp_dir = vim.fn.expand("~/.local/share/nvim/site/pack/core/opt/blink.cmp")
    if vim.fn.isdirectory(lib) == 0 or vim.fn.isdirectory(cmp_dir) == 0 then
        print("SKIP 未安装 blink.cmp，跳过集成检查")
        return
    end
    vim.opt.runtimepath:append(lib)
    vim.opt.runtimepath:append(cmp_dir)
    local ok, err = pcall(function()
        require("blink.cmp").setup({
            keymap = { preset = "none" },
            completion = { trigger = { show_on_keyword = false }, menu = { auto_show = false } },
            sources = {
                default = { "pi" },
                providers = { pi = { name = "Pi", module = "neovimPi.blink", opts = {} } },
            },
        })
    end)
    check(ok, "blink.cmp 注册 neovimPi.blink 作为源" .. (ok and "" or ("：" .. tostring(err))))

    local config = require("blink.cmp.config")
    check(config.sources.providers.pi.module == "neovimPi.blink", "blink 配置里记录源模块名")
    check(vim.tbl_contains(config.sources.default, "pi"), "默认源列表包含 pi")

    -- 插件没有建立任何补全按键映射，用户的键位归 blink 管
    for _, key in ipairs({ "<C-n>", "<C-p>", "<C-space>" }) do
        local mapping = vim.fn.maparg(key, "i", false, true)
        local local_to_prompt = type(mapping) == "table" and mapping.buffer == prompt_buf()
        check(not local_to_prompt, "插件不占用按键 " .. key)
    end

    local provider = require("blink.cmp.sources.lib.provider").new("pi", config.sources.providers.pi)
    local context_module = require("blink.cmp.completion.trigger.context")

    -- 真实 context：blink v2 的 pos.row 从 0 起，首行是 0
    reset()
    set_draft("/fi")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    api.nvim_feedkeys(api.nvim_replace_termcodes("A", true, false, true), "xt", false)
    vim.wait(40)
    local first = context_module.new({ id = 1, trigger_kind = "manual", initial_trigger_kind = "manual", providers = { "pi" } })
    check(first.pos.row == 0, "blink context 首行 pos.row 是 0")
    local received
    provider:get_completions(first, function(items) received = items end)
    vim.wait(300, function() return received ~= nil end)
    check(received ~= nil and #received == 1, "首行命令候选按 0 起行号返回")
    check(received[1].label == "/fix-tests", "blink 候选标签正确")
    check(received[1].textEdit.newText == "/fix-tests ", "blink 候选插入文本带分隔空格")
    check(received[1].textEdit.range.start.line == 0, "首行替换范围在 0 行")

    -- 真实 context：多行中文文件在第二行（pos.row 为 1）
    reset()
    set_draft("第一行\n看 @中文 文件")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 2, #"看 @中文 文件" })
    api.nvim_feedkeys(api.nvim_replace_termcodes("A", true, false, true), "xt", false)
    vim.wait(40)
    local second = context_module.new({ id = 2, trigger_kind = "manual", initial_trigger_kind = "manual", providers = { "pi" } })
    check(second.pos.row == 1, "blink context 第二行 pos.row 是 1")
    local multi
    provider:get_completions(second, function(items) multi = items end)
    vim.wait(300, function() return multi ~= nil end)
    check(multi ~= nil and #multi == 1 and multi[1].label == "@中文 文件.lua", "多行中文文件候选返回")
    check(multi[1].textEdit.range.start.line == 1, "多行中文文件替换范围在第二行")

    -- 用 blink 自己的 menu 与接受流程（插入模式内触发）
    local function blink_cycle(text, action, row)
        local list = require("blink.cmp.completion.list")
        local cmp = require("blink.cmp")
        local done = false
        vim.keymap.set("i", "<F6>", function()
            cmp.show({ providers = { "pi" } })
            vim.wait(800, function() return #(list.items or {}) > 0 end)
            if action == "cancel" then
                cmp.hide()
            else
                cmp.select_and_accept()
            end
            done = true
        end, { buffer = prompt_buf() })
        api.nvim_set_current_win(prompt_win())
        api.nvim_win_set_cursor(prompt_win(), { row or 1, 0 })
        local keys = row and "A" or ("i" .. text)
        api.nvim_feedkeys(api.nvim_replace_termcodes(keys .. "<F6><Esc>", true, false, true), "xt", false)
        vim.wait(1500, function() return done end)
        pcall(vim.api.nvim_buf_del_keymap, prompt_buf(), "i", "<F6>")
    end

    -- 首行命令：接受
    reset()
    set_draft("")
    blink_cycle("/fi")
    check(draft() == "/fix-tests ", "blink 真实接受首行命令")
    check(#prompts() == 0, "blink 接受候选不发送提示")

    -- 内置命令：/ 与前缀都能选，接受只填草稿，回车走 RPC
    local job = reset()
    set_draft("")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    api.nvim_feedkeys(api.nvim_replace_termcodes("i/", true, false, true), "xt", false)
    vim.wait(40)
    local slash = context_module.new({ id = 3, trigger_kind = "manual", initial_trigger_kind = "manual", providers = { "pi" } })
    local slash_items
    provider:get_completions(slash, function(items) slash_items = items end)
    vim.wait(300, function() return slash_items ~= nil end)
    local slash_labels = {}
    for _, item in ipairs(slash_items or {}) do slash_labels[item.label] = true end
    check(slash_labels["/model"] == true and slash_labels["/new"] == true
        and slash_labels["/fork"] == true, "blink 里只输入 / 就能看到 /model /new /fork")
    check((slash_items or {})[1] ~= nil and slash_items[1].textEdit.range.start.character == 0,
        "blink 里 / 的替换范围从行首开始")
    api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "xt", false)

    set_draft("")
    blink_cycle("/mo")
    check(draft() == "/model ", "blink 真实接受内置 /model")
    check(#prompts() == 0, "blink 接受内置命令不发送提示")

    set_draft("")
    blink_cycle("/ne")
    check(draft() == "/new ", "blink 输入前缀后接受内置 /new")

    -- 接受后回车：走 RPC，不发提示
    set_draft("")
    blink_cycle("/mo")
    local before_state = #stub.of_type(S, job, "get_state")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    api.nvim_feedkeys(api.nvim_replace_termcodes("A<CR><Esc>", true, false, true), "xt", false)
    vim.wait(120)
    check(#prompts() == 0, "blink 接受内置命令后回车不发提示")
    check(#stub.of_type(S, job, "get_state") == before_state + 1, "回车走 picker 的状态 RPC")

    -- 取消：只弹菜单不接受，草稿保持原样
    set_draft("")
    blink_cycle("/fi", "cancel")
    check(draft() == "/fi", "blink 真实取消不改动草稿")
    check(#prompts() == 0, "blink 取消候选不发送提示")

    -- 快速改写：同一会话里换前缀重新接受
    set_draft("")
    blink_cycle("/skill:re")
    check(draft() == "/skill:review ", "快速改写后接受技能候选")
    set_draft("")
    blink_cycle("/fi")
    check(draft() == "/fix-tests ", "再次改写回命令前缀")
    check(#prompts() == 0, "快速改写不发送提示")

    -- 多行中文文件：在第二行接受，第一行不动
    set_draft("第一行\n看 @中文 文件")
    blink_cycle("", "accept", 2)
    check(draft() == "第一行\n看 @中文 文件.lua", "blink 真实接受多行中文文件候选")
    check(#prompts() == 0, "接受文件候选不发送提示")

    -- 双向都标不完整，退格与上限截断后 blink 会重新查询
    local flags
    source.new({}):get_completions({
        bufnr = prompt_buf(), pos = { row = 0, col = 0 }, line = "/",
    }, function(response) flags = response end)
    check(flags.is_incomplete_forward == true and flags.is_incomplete_backward == true,
        "候选结果标记双向不完整，避免缓存挡住退格与重新查询")
end

local function run()
    check_native_only()
    check_command_items()
    check_same_text()
    check_file_items()
    check_quick_rewrite()
    check_builtin_commands()
    check_no_submit()
    check_real_blink()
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
