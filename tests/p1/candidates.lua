-- 文件候选：@ 查询、接受替换、选区插入与补全按键
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/项目 甲"

vim.fn.mkdir(PROJECT .. "/.git", "p")
vim.fn.mkdir(PROJECT .. "/子目录", "p")
vim.fn.writefile({ "print(1)" }, PROJECT .. "/a.lua")
vim.fn.writefile({ "带空格" }, PROJECT .. "/带 空格.txt")
vim.fn.writefile({ "深层" }, PROJECT .. "/子目录/深.md")

local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local candidates = require("neovimPi.candidates")

local function prompt_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
    end
end

local function prompt_buf() return api.nvim_win_get_buf(prompt_win()) end
local function draft() return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n") end
local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end
local function keys(sequence)
    api.nvim_feedkeys(api.nvim_replace_termcodes(sequence, true, false, true), "xt", false)
end

local function set_draft(text)
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, vim.split(text, "\n", { plain = true }))
end

local function prompts(job)
    local list = {}
    for _, command in ipairs(stub.of_type(S, job or #S.jobs, "prompt")) do list[#list + 1] = command end
    return list
end

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    return job
end

-- 统一查询接口：@ 前缀、目录前缀、中文与空格路径
local function check_query()
    reset()
    local all = candidates.items(PROJECT, "")
    check(#all == 4, "默认列出项目内全部条目（含目录）")
    local found = {}
    for _, item in ipairs(all) do found[item.path] = item.kind end
    check(found["a.lua"] == "file", "列出普通文件")
    check(found["子目录/"] == "directory", "目录带结尾斜杠")
    check(found["子目录/深.md"] == "file", "递归列出子目录文件")
    check(found["带 空格.txt"] == "file", "列出带空格的文件")
    check(#candidates.items(PROJECT, "子") == 2, "中文目录前缀过滤生效")
    check(candidates.items(PROJECT, "带 空")[1].path == "带 空格.txt", "带空格前缀过滤生效")
    check(#candidates.items(PROJECT, "不存在") == 0, "无匹配时返回空表")
end

-- @ 引用边界：只认行首或空白之后的 @，邮箱之类的不是引用
local function check_context_boundary()
    reset()
    set_draft("联系 a@b 不要补全")
    local session = candidates.session_for(prompt_buf())
    local row = 1
    local col = #"联系 a@b"
    check(candidates.context(prompt_buf(), row, col) == nil, "非空白后的 @ 不算引用")

    set_draft("看 @子目录/深")
    local at = #"看 @子目录/深"
    local context = candidates.context(prompt_buf(), row, at)
    check(context ~= nil, "行中空白后的 @ 是引用")
    check(context.prefix == "子目录/深", "前缀取 @ 之后到光标的内容")
    check(context.start_col == #"看 ", "引用起点是 @ 的位置")

    -- 光标在引用中间时整条引用仍然完整，接受时替换整个引用
    local middle = candidates.context(prompt_buf(), 1, #"看 @子目录")
    check(middle.prefix == "子目录/深", "引用延伸到 token 末尾")
    check(middle.end_col == #"看 @子目录/深", "引用终点是本行 token 末尾")
    session = session
end

-- 接受目录候选时保留结尾斜杠，便于继续补全
local function check_accept_directory()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("@子")
    -- 光标列是字节列，中文占三字节
    api.nvim_win_set_cursor(prompt_win(), { 1, #"@子" })
    local request = candidates.begin(session)
    local items = candidates.query(session, request)
    local directory
    for _, item in ipairs(items) do
        if item.kind == "directory" then directory = item end
    end
    check(directory ~= nil, "候选中包含目录")
    check(candidates.accept(session, request, directory), "接受目录候选")
    check(draft() == "@子目录/", "目录候选保留结尾斜杠")
end

-- 光标处的 @ 引用与接受替换
local function check_accept()
    local job = reset()
    set_draft("请读 @a.lu 然后总结\n第二行保持")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"请读 @a.lu" })
    local request = candidates.begin(require("neovimPi.candidates").session_for(prompt_buf()))
    check(request ~= nil, "@ 引用处能发起查询")
    local session = candidates.session_for(prompt_buf())
    local items = candidates.query(session, request)
    check(#items > 0 and items[1].path == "a.lua", "查询按已输入前缀过滤")
    local ok = candidates.accept(session, request, items[1])
    check(ok, "接受候选成功")
    check(draft() == "请读 @a.lua 然后总结\n第二行保持", "只替换引用，草稿其他内容保留")
    check(#prompts(job) == 0, "接受候选不自动发送")
end

-- 过期结果：移动光标、取消、切换项目都要忽略
local function check_stale()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("@a\n第二行")
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    local request = candidates.begin(session)
    check(request ~= nil, "发起第一次查询")
    api.nvim_win_set_cursor(prompt_win(), { 2, 0 })
    check(not candidates.valid(session, request), "离开引用后请求失效")
    local ok, message = candidates.accept(session, request, { path = "a.lua" })
    check(not ok and message == "候选已过期", "过期请求被拒绝")
    check(draft() == "@a\n第二行", "过期请求不改动草稿")

    -- 取消：新请求让旧请求失效
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    local first = candidates.begin(session)
    candidates.begin(session)
    check(not candidates.valid(session, first), "取消或新查询让旧请求失效")

    -- 切换项目：root 不同即失效
    local other = candidates.begin(session)
    local saved = session.root
    session.root = DIR .. "/另一个项目"
    check(not candidates.valid(session, other), "切换项目后旧请求失效")
    session.root = saved
    check(#prompts(job) == 0, "这些操作都不发送提示")
end

-- 多行草稿 + 发送载荷只含路径
local function check_send_payload()
    local job = reset()
    set_draft("第一行 @a.lua\n第二行 带 空格.txt\n第三行")
    api.nvim_set_current_win(prompt_win())
    keys("i<CR><Esc>")
    vim.wait(60)
    local list = prompts(job)
    check(#list == 1, "一次发送只产生一条 prompt 请求")
    check(list[1].message == "第一行 @a.lua\n第二行 带 空格.txt\n第三行", "发送载荷是多行原文，只有路径")
    check(not list[1].message:find("print(1)", 1, true), "不读取文件内容")
end

-- 当前文件只插路径；未保存修改不进入草稿
local function check_add_file()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    -- 在普通窗口打开项目文件并写入未保存内容
    local editor_win
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor_win = win end
    end
    api.nvim_set_current_win(editor_win)
    vim.cmd("edit " .. vim.fn.fnameescape(PROJECT .. "/a.lua"))
    api.nvim_buf_set_lines(0, 0, -1, false, { "未保存的改动" })
    vim.cmd("PiAddFile")
    vim.wait(40)
    api.nvim_set_current_win(prompt_win())
    check(draft() == "@a.lua", "只插入相对路径")
    check(not draft():find("未保存", 1, true), "不自动加入未保存内容")
    check(#prompts(job) == 0, "插入路径不自动发送")
    session = session
end

-- 视觉选区只插所选文字
local function check_add_selection()
    local job = reset()
    local editor_win
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor_win = win end
    end
    api.nvim_set_current_win(editor_win)
    api.nvim_buf_set_lines(0, 0, -1, false, { "第一行选中的中文", "第二行也要", "第三行不要" })
    api.nvim_win_set_cursor(editor_win, { 1, 0 })
    keys("Vj<Esc>")
    vim.cmd("PiAddSelection")
    vim.wait(40)
    api.nvim_set_current_win(prompt_win())
    check(draft() == "第一行选中的中文\n第二行也要", "只插入所选文字")
    check(#prompts(job) == 0, "插入选区不自动发送")
end

-- 同一引用内移动光标也必须让旧请求失效
local function check_cursor_move_inside()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("@a.lua")
    api.nvim_win_set_cursor(prompt_win(), { 1, 4 })
    local request = candidates.begin(session)
    check(request ~= nil, "在引用内发起查询")
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    check(not candidates.valid(session, request), "同一引用内移动光标后请求失效")
    local ok = candidates.accept(session, request, { path = "a.lua" })
    check(not ok, "过期候选不能写入")
    check(draft() == "@a.lua", "过期候选不改动草稿")
end

-- @ 之后的说明文字不能被当成引用的一部分
local function check_trailing_text()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("@a.lua 说明文字")
    api.nvim_win_set_cursor(prompt_win(), { 1, 10 })
    check(candidates.context(prompt_buf(), 1, 10) == nil
        or candidates.context(prompt_buf(), 1, 10).end_col <= #"@a.lua",
        "说明文字不属于引用")
    -- 光标在说明中时不提供候选
    api.nvim_win_set_cursor(prompt_win(), { 1, #"@a.lua 说明" })
    check(candidates.begin(session) == nil, "光标在说明文字里不发起查询")

    -- 光标在路径末尾时，接受候选只替换路径，说明保留
    api.nvim_win_set_cursor(prompt_win(), { 1, #"@a.lua" })
    local request = candidates.begin(session)
    check(request ~= nil, "光标在路径末尾发起查询")
    check(request.end_col == #"@a.lua", "引用范围止于路径")
    check(candidates.accept(session, request, { path = "a.lua" }), "接受候选")
    check(draft() == "@a.lua 说明文字", "说明文字与前后缀都保留")
end

-- 带空格的路径仍然是完整引用
local function check_space_path()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("看 @带 空格.txt 谢谢")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"看 @带 空格.txt" })
    local context = candidates.context(prompt_buf(), 1, #"看 @带 空格.txt")
    check(context ~= nil and context.prefix == "带 空格.txt", "带空格的路径整体是引用")
    local request = candidates.begin(session)
    local items = candidates.query(session, request)
    check(#items == 1 and items[1].path == "带 空格.txt", "空格路径能被精确匹配")
    check(candidates.accept(session, request, items[1]), "接受空格路径候选")
    check(draft() == "看 @带 空格.txt 谢谢", "空格路径与前后缀都保留")
end

-- 靠前文件很多时，精确查询仍然能找到靠后的匹配
local function check_many_files()
    reset()
    local many = DIR .. "/多文件"
    vim.fn.mkdir(many .. "/.git", "p")
    vim.fn.mkdir(many .. "/子目录", "p")
    vim.fn.writefile({ "x" }, many .. "/子目录/深.md")
    for index = 1, 205 do
        vim.fn.writefile({ "x" }, ("%s/a%03d.txt"):format(many, index))
    end
    local found = candidates.items(many, "子目录/深")
    check(#found == 1 and found[1].path == "子目录/深.md", "先过滤再限制数量")
    check(#candidates.items(many, "") <= 200, "无前缀时仍限制数量")
end

-- 文件名带换行：写不进单行的 @ 引用，候选里不出现，也就不会在接受时报错
local function check_newline_name()
    reset()
    local weird = PROJECT .. "/换行\n名字.txt"
    vim.fn.writefile({ "x" }, weird)
    check(#candidates.items(PROJECT, "换行") == 0, "文件名带换行不进候选")
    check(#vim.b[prompt_buf()].pi_candidates("换行") == 0, "统一接口同样过滤换行名")
    vim.fn.delete(weird)
end

-- PiHide 之后插入多行内容不报错
local function check_hidden_insert()
    local job = reset()
    local editor_win
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor_win = win end
    end
    api.nvim_set_current_win(editor_win)
    api.nvim_buf_set_lines(0, 0, -1, false, { "行一", "行二" })
    api.nvim_win_set_cursor(editor_win, { 1, 0 })
    keys("Vj<Esc>")
    vim.cmd("PiHide")
    local ok, err = pcall(vim.cmd, "PiAddSelection")
    if not ok then print("PiAddSelection 失败: " .. tostring(err)) end
    check(ok, "PiHide 后插入多行选区不报错")
    vim.cmd("PiChat")
    vim.wait(40)
    check(draft():find("行一", 1, true) ~= nil and draft():find("行二", 1, true) ~= nil, "隐藏期间的多行插入保留")
    job = job
end

-- 引用内部：输入后把光标退到 @ 引用中间再补全，旧尾部不会被重复
local function check_native_inside_reference()
    reset()
    -- 真实输入：从空草稿输入 text，左移 back 个字符后触发补全并接受
    local function typed(text, back, label, expected)
        api.nvim_set_current_win(prompt_win())
        api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, { "" })
        api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
        keys("i" .. text .. string.rep("<Left>", back) .. "\24\15\25<Esc>")
        vim.wait(80)
        check(draft() == expected, label)
    end

    -- 旧实现只替换到光标，旧尾部留在原处（得到 @a.luaa）
    typed("@a.lua", 1, "光标在引用内部时原生补全不改动草稿", "@a.lua")
    typed("看 @a.lua 说明", 4, "带说明时引用内部的原生补全不改动草稿", "看 @a.lua 说明")
    -- 中文路径：旧实现把残余的最后一个字符当前缀，得到 @子目录/子
    typed("@子", 1, "中文引用内部的原生补全不改动草稿", "@子")
    -- 词尾仍可用：接受后写完整路径
    typed("@子", 0, "引用末尾仍能接受候选", "@子目录/")
end

-- 真实 <C-x><C-o>：补全接受与取消，路径前后缀都保留
local function check_ctrl_x_ctrl_o()
    local job = reset()
    local function burst(mode_keys)
        api.nvim_set_current_win(prompt_win())
        api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, { "" })
        api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
        keys(mode_keys)
        vim.wait(80)
        return draft()
    end

    -- 接受第一条候选
    check(burst("i@a\24\15\25<Esc>") == "@a.lua", "Ctrl-X Ctrl-O 加 Ctrl-Y 接受候选")
    -- 取消：Ctrl-E 关掉菜单，草稿保持已输入内容
    check(burst("i@a\24\15\5<Esc>") == "@a", "Ctrl-X Ctrl-O 加 Ctrl-E 取消不写入")
    -- 带空格与中文的路径同样能补全
    check(burst("i看 @带 空\24\15\25<Esc>") == "看 @带 空格.txt", "空格与中文路径可补全")
    -- 前后缀保留：说明文字不进入引用
    api.nvim_set_current_win(prompt_win())
    api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, { "前缀 @a.lu 后缀" })
    -- 普通模式光标先停在最后一个字符上，a 之后正好处在引用末尾
    api.nvim_win_set_cursor(prompt_win(), { 1, #"前缀 @a.lu" - 1 })
    keys("a\24\15\25<Esc>")
    vim.wait(80)
    check(draft() == "前缀 @a.lua 后缀", "补全只改引用，前后缀与说明保留")
    check(#prompts(job) == 0, "补全过程不发送提示")
end

-- 项目切换后旧候选不可用
local function check_project_switch()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("@a")
    api.nvim_win_set_cursor(prompt_win(), { 1, 2 })
    local request = candidates.begin(session)
    check(request ~= nil, "项目甲里发起查询")

    -- 切到另一个项目并打开面板
    local other = DIR .. "/项目 乙"
    vim.fn.mkdir(other .. "/.git", "p")
    vim.fn.writefile({ "x" }, other .. "/b.lua")
    local editor_win
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor_win = win end
    end
    api.nvim_set_current_win(editor_win)
    vim.cmd("edit " .. vim.fn.fnameescape(other .. "/b.lua"))
    vim.cmd("PiChat")
    vim.wait(60)
    local other_session = candidates.session_for(prompt_buf())
    check(other_session ~= session, "切换项目后是另一个会话")
    check(not candidates.valid(session, request), "切换项目后旧请求失效")
    local ok = candidates.accept(session, request, { path = "a.lua" })
    check(not ok, "切换项目后旧候选不可写入")
    check(draft() ~= "@a.lua", "切换项目后不把旧候选写进草稿")

    -- 切回项目甲，后续用例仍在原项目里
    api.nvim_set_current_win(editor_win)
    vim.cmd("edit " .. vim.fn.fnameescape(PROJECT .. "/a.lua"))
    vim.cmd("PiChat")
    vim.wait(60)
end

-- 不在草稿窗口时不给候选
local function check_other_window()
    reset()
    local session = candidates.session_for(prompt_buf())
    local editor_win
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor_win = win end
    end
    api.nvim_set_current_win(editor_win)
    api.nvim_buf_set_lines(0, 0, -1, false, { "@子" })
    api.nvim_win_set_cursor(editor_win, { 1, 4 })
    check(candidates.begin(session) == nil, "不在草稿窗口时不发起候选查询")
end

-- 部分多行选区只插所选字节
local function check_partial_selection()
    local job = reset()
    local editor_win
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor_win = win end
    end
    api.nvim_set_current_win(editor_win)
    api.nvim_buf_set_lines(0, 0, -1, false, { "第一行选中的中文", "第二行也要", "第三行不要" })
    -- 从第一行第 4 个字节选到第二行第 4 个字节（'v' 模式，按字符）
    api.nvim_win_set_cursor(editor_win, { 1, 3 })
    keys("vj<Esc>")
    vim.cmd("PiAddSelection")
    vim.wait(40)
    api.nvim_set_current_win(prompt_win())
    check(draft() == "一行选中的中文\n第二", "部分多行选区只插所选字节")
    check(#prompts(job) == 0, "部分选区插入不自动发送")
end

-- 原生补全入口可用，且不覆盖用户补全按键
local function check_completion()
    reset()
    local buf = prompt_buf()
    check(vim.bo[buf].omnifunc:find("neovimPi.candidates", 1, true) ~= nil, "提示缓冲区注册了 omnifunc")
    check(type(vim.b[buf].pi_candidates) == "function", "提供统一候选查询函数")
    local listed = vim.b[buf].pi_candidates("带 空")
    check(#listed == 1 and listed[1].path == "带 空格.txt", "候选函数支持空格前缀")

    set_draft("@子")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"@子" })
    local start = candidates.omnifunc(1, "")
    check(start == 1, "omnifunc 从 @ 之后开始补全")
    local items = candidates.omnifunc(0, "子")
    check(#items == 2, "omnifunc 返回目录与子文件")

    -- 用户自己配置了 omnifunc 时不被替换
    local probe = api.nvim_create_buf(false, true)
    vim.bo[probe].omnifunc = "UserOmni"
    candidates.register(probe, candidates.session_for(buf))
    check(vim.bo[probe].omnifunc == "UserOmni", "不覆盖用户已有的 omnifunc")
    candidates.unregister(probe)
    api.nvim_buf_delete(probe, { force = true })

    -- 插件不在提示缓冲区里建任何补全相关按键映射，用户自己的补全键保持可用
    for _, key in ipairs({ "<C-x>", "<C-n>", "<C-p>", "<Tab>" }) do
        local mapping = vim.fn.maparg(key, "i", false, true)
        local local_to_prompt = type(mapping) == "table" and mapping.buffer == buf
        check(not local_to_prompt, "不在提示缓冲区覆盖按键 " .. key)
    end
end

-- 同一位置重复接受：第二次必须被拒绝，草稿不重复写入
local function check_repeat_accept()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("请读 @a")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"请读 @a" })
    local request = candidates.begin(session)
    local items = candidates.query(session, request)
    check(#items == 1 and items[1].path == "a.lua", "查询得到 a.lua")
    check(candidates.accept(session, request, items[1]), "第一次接受候选")
    check(draft() == "请读 @a.lua", "第一次接受写入完整路径")
    -- 普通模式光标最远停在行末字符上，接受后光标贴到替换文本末尾
    check(api.nvim_win_get_cursor(0)[2] == #"请读 @a.lua" - 1, "接受后光标停在路径末尾")
    check(not candidates.valid(session, request), "接受后请求失效")
    local ok, message = candidates.accept(session, request, items[1])
    check(not ok and message == "候选已过期", "重复接受被拒绝")
    check(draft() == "请读 @a.lua", "重复接受不重复写入路径")
end

-- 光标移动：移开失效，回到同一列按快照重新可用，草稿改动后失效
local function check_cursor_snapshot()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("@a.lu 之后")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"@a.lu" })
    local request = candidates.begin(session)
    check(request ~= nil, "引用末尾发起查询")
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    check(not candidates.valid(session, request), "光标移开后请求失效")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"@a.lu" })
    check(candidates.valid(session, request), "光标回到同一列时快照仍然匹配")
    api.nvim_buf_set_lines(prompt_buf(), 0, 1, false, { "@a.lu 之后改" })
    check(not candidates.valid(session, request), "草稿改动后请求失效")
    check(not candidates.accept(session, request, { path = "a.lua" }), "失效请求不能写入")
    check(draft() == "@a.lu 之后改", "失效请求不改动草稿")
end

-- 跨类型过期：任一类型的查询都让另一类型先前的请求失效
local function check_cross_type_stale()
    local job = reset()
    local session = candidates.session_for(prompt_buf())
    local commands = require("neovimPi.commands")
    set_draft("/fi @a")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    local command_request = commands.begin(session)
    check(command_request ~= nil, "命令词末尾发起命令查询")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi @a" })
    local file_request = candidates.begin(session)
    check(file_request ~= nil, "引用末尾发起文件查询")
    check(candidates.valid(session, file_request), "新的文件查询自身有效")
    check(not commands.valid(session, command_request), "文件查询让先前的命令请求失效")
    check(not candidates.valid(session, command_request), "命令请求不能当成文件请求使用")
    -- 光标回到原位也不能复活被更晚查询取代的请求
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/fi" })
    check(not commands.valid(session, command_request), "回到原位不复活旧请求")
    local ok, message = commands.accept(session, command_request, { name = "fix-tests" })
    check(not ok and message == "候选已过期", "跨类型过期后命令候选被拒绝")
    check(draft() == "/fi @a", "跨类型过期不改动草稿")

    -- 反向：新的命令查询让先前的文件请求失效
    local next_command = commands.begin(session)
    check(next_command ~= nil, "再次发起命令查询")
    check(not candidates.valid(session, file_request), "命令查询让先前的文件请求失效")
    check(not candidates.accept(session, file_request, { path = "a.lua" }), "文件候选同样被拒绝")
    check(draft() == "/fi @a", "反向跨类型过期也不改动草稿")
    check(#prompts(job) == 0, "跨类型过期不发送提示")
end

-- 中文路径：替换范围与光标位置都按字节计算
local function check_chinese_columns()
    reset()
    local session = candidates.session_for(prompt_buf())
    set_draft("第一行\n看 @子目")
    api.nvim_win_set_cursor(prompt_win(), { 2, #"看 @子目" })
    local request = candidates.begin(session)
    check(request ~= nil, "多行草稿的中文引用能发起查询")
    check(request.start_col == #"看 " and request.end_col == #"看 @子目", "中文引用范围按字节计算")
    local items = candidates.query(session, request)
    local directory
    for _, item in ipairs(items) do
        if item.kind == "directory" then directory = item end
    end
    check(directory ~= nil, "中文前缀能匹配目录")
    check(candidates.accept(session, request, directory), "接受中文目录候选")
    check(draft() == "第一行\n看 @子目录/", "第二行的中文目录被替换")
    local cursor = api.nvim_win_get_cursor(0)
    check(cursor[1] == 2 and cursor[2] == #"看 @子目录/" - 1, "光标按字节停在中文路径末尾")

    -- 继续补全到中文文件名
    set_draft("看 @子目录/深")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"看 @子目录/深" })
    local deep = candidates.begin(session)
    local found = candidates.query(session, deep)
    check(#found == 1 and found[1].path == "子目录/深.md", "中文目录下的文件可精确匹配")
    check(candidates.accept(session, deep, found[1]), "接受中文文件名候选")
    check(draft() == "看 @子目录/深.md", "中文文件名写入草稿")
    check(api.nvim_win_get_cursor(0)[2] == #"看 @子目录/深.md" - 1, "光标停在中文文件名末尾")
end

-- 原生补全里的内置命令：get_commands 未回包也能选，接受只填草稿、回车走 RPC
local function check_builtin_completion()
    -- reset 不回应 get_commands：只剩插件自己并进来的内置命令
    local job = reset()
    local buf = prompt_buf()
    set_draft("/mo ")
    api.nvim_win_set_cursor(prompt_win(), { 1, #"/mo" })
    check(candidates.omnifunc(1, "") == 1, "内置命令的原生补全从斜杠之后开始")
    local items = candidates.omnifunc(0, "mo")
    check(#items == 1 and items[1].word == "model", "未回包时 /model 仍可原生补全")
    check(items[1].menu ~= nil and items[1].menu:find("builtin", 1, true) ~= nil,
        "内置命令的菜单标明来源")

    local narrow = vim.b[buf].pi_commands("/new")
    check(#narrow == 1 and narrow[1].name == "new", "统一接口能查内置 /new 与 /fork")
    check(#vim.b[buf].pi_commands("/sk") == 0, "内置命令不污染技能前缀")

    -- 真实按键：Ctrl-X Ctrl-O 接受后只写草稿，不发送
    set_draft("")
    api.nvim_set_current_win(prompt_win())
    api.nvim_win_set_cursor(prompt_win(), { 1, 0 })
    keys("i/mo\24\15\25<Esc>")
    vim.wait(120)
    check(draft() == "/model ", "真实补全接受内置命令后只填草稿")
    check(#prompts(job) == 0, "接受内置命令不发送提示")

    -- 回车走 picker 的状态 RPC，不发提示
    local before = #stub.of_type(S, job, "get_state")
    keys("i<CR><Esc>")
    vim.wait(80)
    check(#prompts(job) == 0, "内置命令回车不发提示")
    check(#stub.of_type(S, job, "get_state") == before + 1, "内置命令回车先读状态")
end

local function run()
    check_query()
    check_context_boundary()
    check_accept_directory()
    check_accept()
    check_stale()
    check_send_payload()
    check_add_file()
    check_add_selection()
    check_cursor_move_inside()
    check_trailing_text()
    check_space_path()
    check_many_files()
    check_newline_name()
    check_hidden_insert()
    check_ctrl_x_ctrl_o()
    check_project_switch()
    check_other_window()
    check_partial_selection()
    check_completion()
    check_repeat_accept()
    check_cursor_snapshot()
    check_cross_type_stale()
    check_native_inside_reference()
    check_chinese_columns()
    check_builtin_completion()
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
