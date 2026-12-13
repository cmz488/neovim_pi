-- 配置、主题与输入区：零配置默认、覆盖与切换、已开面板刷新、鼠标单击折叠与全局隔离
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

vim.fn.mkdir(PROJECT .. "/.git", "p")

-- 真实子进程要用原生 jobstart，替身只管本进程的面板
local real = {
    jobstart = vim.fn.jobstart,
    chansend = vim.fn.chansend,
    jobstop = vim.fn.jobstop,
    executable = vim.fn.executable,
}

local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local config = require("neovimPi.config")
local theme = require("neovimPi.theme")

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function record(value) return stub.record(value) end

local function prompt_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
    end
end

local function view_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "pioutput" then return win end
    end
end

local function view_lines()
    local win = view_win()
    if not win then return {} end
    return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
end

--- 用真实 statusline 展开结果比较，避免 %% 之类的转义骗过断言。
---@param text string
---@param opts table|nil
---@return string
local function evaluated(text, opts)
    local options = vim.tbl_extend("force", { maxwidth = 160 }, opts or {})
    local ok, result = pcall(api.nvim_eval_statusline, text, options)
    if ok and result and result.str then return vim.trim(result.str) end
    return (vim.trim((text or ""):gsub("%%=", "")))
end

local function prompt_statusline()
    local win = prompt_win()
    if not win then return "" end
    return evaluated(vim.wo[win].statusline)
end

local function prompt_winbar()
    local win = prompt_win()
    if not win then return "" end
    return evaluated(vim.wo[win].winbar, { winid = win, use_winbar = true })
end

local function highlight(name) return api.nvim_get_hl(0, { name = name }) end

--- 把 nvim_get_hl 的整数颜色拆成三通道。
---@param value integer
---@return integer, integer, integer
local function channels(value)
    return math.floor(value / 65536) % 256, math.floor(value / 256) % 256, value % 256
end

local function reset_panel()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
    vim.wait(40)
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    return job
end

local function answer(job, kind, data)
    local list = stub.of_type(S, job, kind)
    local request = list[#list]
    assert(request, "没有向 job " .. job .. " 请求 " .. kind)
    stub.stdout(S, job, record({
        id = request.id, type = "response", command = kind, success = true, data = data,
    }))
    vim.wait(40)
end

local function event(job, value)
    stub.stdout(S, job, record(value))
    vim.wait(40)
end

-- 唯一入口：非法字段在写入时归一化，缺省字段保持原值，字形只有一套规则
local function check_unified()
    config.reset()
    config.setup({ style = "斜线", renderLatex = "也许", icons = "emoji" })
    local sanitized = config.get()
    check(sanitized.style == "rails" and sanitized.icons == "unicode" and sanitized.renderLatex == false,
        "非法字段在 setup 写入时归一化")
    config.reset()
    config.setup({ style = "rounded" })
    local partial = config.get()
    check(partial.style == "rounded" and partial.renderLatex == true and partial.icons == "unicode",
        "缺省字段保持零配置默认值")
    config.setup({ icons = "nerd" })
    local both = config.get()
    check(both.style == "rounded" and both.icons == "nerd", "后续 setup 不冲掉已写入的字段")
    config.reset()
    local unicode_user, unicode_tool = config.icon("user"), config.icon("tool")
    config.setup({ icons = "nerd" })
    check(config.icon("user") ~= unicode_user and config.icon("tool") ~= unicode_tool, "两种图标集字形不同")
    config.reset()
    local icons = require("neovimPi.processIcons")
    local unicode = icons.options()
    check(unicode.style == config.get().style and unicode.icons == config.get().icons, "过程排版读同一份配置")
    check(unicode.glyph("user") == config.icon("user"), "过程排版取同一份字形")
    check(unicode.category("读取") == "", "Unicode 模式不给类别图标")
    config.setup({ icons = "nerd" })
    local nerd = icons.options()
    check(nerd.category("读取") ~= "", "Nerd 模式给出类别图标")
    check(nerd.category("未知类别") == nerd.glyph("tool"), "未如类别回退到工具字形")
    check(nerd.glyph("user") == config.icon("user"), "Nerd 模式仍取配置模块的字形")
    config.reset()
end

-- 配置接口：零配置默认、图标键、非法取值与副本语义
local function check_config()
    config.reset()
    local defaults = config.get()
    check(defaults.style == "rails" and defaults.icons == "unicode" and defaults.renderLatex == true,
        "零配置默认 rails、Unicode、公式开启")
    for _, key in ipairs({ "user", "assistant", "tool", "thinking", "error", "warning" }) do
        check(config.icon(key) ~= "", "icon 支持 " .. key)
    end
    check(config.icon("unknown") == "", "未知图标键返回空串")
    local unicode_tool = config.icon("tool")
    config.setup({ icons = "nerd" })
    check(config.get().icons == "nerd" and config.icon("tool") ~= unicode_tool, "setup 换到 nerd 图标集")
    config.setup({ style = "rounded", renderLatex = false })
    local changed = config.get()
    check(changed.style == "rounded" and changed.renderLatex == false and changed.icons == "nerd",
        "setup 只改传入字段")
    config.setup({ style = "bogus", renderLatex = "yes" })
    local fallback = config.get()
    check(fallback.style == "rails" and fallback.renderLatex == false, "非法取值退回默认")
    local copy = config.get()
    copy.style = "rounded"
    check(config.get().style == "rails", "get 返回副本，改动不回写")
    check_unified()
    config.reset()
    check(config.get().style == "rails" and config.get().icons == "unicode", "reset 回到默认")
end

-- 主题组：约定的 13 组都在、都透明，角色角色与边线颜色符合约定
local function check_groups()
    theme.reset()
    for _, name in ipairs(theme.GROUPS) do
        local hl = highlight(name)
        assert(hl.fg ~= nil, name .. " 有前景色")
        assert(hl.bg == nil, name .. " 背景透明")
        print("PASS " .. name .. " 有前景色且背景透明")
    end
    check(#theme.GROUPS == 13, "主题组是约定的 13 组")
    local r, g, b = channels(highlight("PiUser").fg)
    check(b > r and b > g, "PiUser 用蓝色")
    local ar, ag, ab = channels(highlight("PiAssistant").fg)
    check(ag > ar and ag > ab, "PiAssistant 用绿色")
    local br, bg, bb = channels(highlight("PiBorder").fg)
    check(math.max(br, bg, bb) - math.min(br, bg, bb) <= 0x20, "PiBorder 用灰色")
end

-- 覆盖、切换与撤销：显式 theme 与 highlights 生效，普通 setup 不覆盖用户定义
local function check_override()
    theme.reset()
    local dark_assistant = highlight("PiAssistant").fg
    local user = highlight("PiUser").fg
    api.nvim_set_hl(0, "PiTestUser", { fg = "#010203" })
    local normal = highlight("Normal")

    require("neovimPi").setup({ highlights = { PiUser = { fg = "#ff00ff" } } })
    check(highlight("PiUser").fg == 0xff00ff, "highlights 覆盖主题组")
    check(highlight("PiTestUser").fg == 0x010203, "不改用户自己定义的高亮组")
    theme.reset()
    check(highlight("PiUser").fg == user, "reset 撤销高亮覆盖")

    require("neovimPi").setup({ theme = "light" })
    check(theme.current().theme == "light", "setup 切到亮色主题")
    check(highlight("PiAssistant").fg ~= dark_assistant, "亮色主题换成另一套配色")
    local light_user = highlight("PiUser").fg
    local lr, lg, lb = channels(light_user)
    check(lb > lr and lb > lg, "亮色主题下 PiUser 仍是蓝色")

    require("neovimPi").setup({ theme = "dark" })
    check(theme.current().theme == "dark", "切回暗色主题")
    check(highlight("PiAssistant").fg == dark_assistant, "切回后配色复原")

    -- 普通 setup 只补缺省，用户自己的定义优先
    api.nvim_set_hl(0, "PiUser", { fg = "#00aa00" })
    require("neovimPi").setup({})
    check(highlight("PiUser").fg == 0x00aa00, "普通 setup 不覆盖用户定义的主题组")
    check(highlight("Normal").fg == normal.fg, "主题不动 Normal")
    theme.reset()
end

-- 输入区边界与状态栏：横线、标签、主题组与状态切换
local function check_prompt_edges()
    config.reset()
    local job = reset_panel()
    local win = prompt_win()
    local bar = prompt_winbar()
    check(bar:find("输入", 1, true) ~= nil, "输入框顶线带标签")
    check(bar:sub(1, 3) == "─", "rails 顶线从横线开始")
    check(bar:find("╭", 1, true) == nil, "rails 不出现圆角")
    local line = prompt_statusline()
    check(line:find("读取状态", 1, true) ~= nil, "状态栏在边线里显示读取状态")
    check(line:sub(1, 3) == "─", "rails 底线从横线开始")
    check(vim.wo[win].statusline:find("%#PiMuted#", 1, true) ~= nil, "读取状态用次要色")
    check(vim.wo[win].fillchars:find("stl:─", 1, true) ~= nil, "状态栏用横线补满")
    check(vim.wo[win].fillchars:find("wbr:─", 1, true) ~= nil, "顶栏用横线补满")

    -- 草稿正文不带任何装饰，边线只在窗口上
    local prompt_buf = api.nvim_win_get_buf(win)
    api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { "草稿第一行", "草稿第二行" })
    vim.wait(40)
    local draft = api.nvim_buf_get_lines(prompt_buf, 0, -1, false)
    check(#draft == 2 and draft[1] == "草稿第一行", "装饰不写进草稿缓冲区")
    check(not table.concat(draft, "\n"):find("─", 1, true), "草稿里没有边线字符")

    answer(job, "get_state", { model = { name = "模型甲" }, thinkingLevel = "high", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { percent = 42 } })
    line = prompt_statusline()
    check(line:find("等待输入", 1, true) ~= nil, "状态栏显示等待输入")
    check(line:find("模型甲", 1, true) ~= nil, "状态栏显示模型")
    check(line:find("上下文 42%", 1, true) ~= nil, "状态栏显示上下文")
    check(vim.wo[win].statusline:find("%#PiAssistant#", 1, true) ~= nil, "等待输入用助手色")
    check(vim.wo[win].statusline:find("%#PiThinking#", 1, true) ~= nil, "思考用思考色")

    event(job, { type = "agent_start" })
    check(prompt_statusline():find("生成中", 1, true) ~= nil, "生成中写进边线")
    check(vim.wo[win].statusline:find("%#PiPrompt#", 1, true) ~= nil, "生成中用面板强调色")

    stub.exit(S, job, 3)
    vim.wait(60)
    local exited = prompt_statusline()
    check(exited:find("异常退出 3", 1, true) ~= nil, "异常退出带状态码")
    check(vim.wo[win].statusline:find("%#PiError#", 1, true) ~= nil, "异常退出用错误色")
end

-- 风格切换：已开面板立刻换成圆角，切回 rails 去掉圆角
local function check_switch_style()
    local job = reset_panel()
    answer(job, "get_state", { messageCount = 1 })
    require("neovimPi").setup({ style = "rounded" })
    check(prompt_winbar():find("╭", 1, true) ~= nil, "rounded 顶栏补左上角")
    check(prompt_winbar():find("╮", 1, true) ~= nil, "rounded 顶栏补右上角")
    check(prompt_statusline():find("╰", 1, true) ~= nil, "rounded 状态栏补左下角")
    check(prompt_statusline():find("╯", 1, true) ~= nil, "rounded 状态栏补右下角")
    require("neovimPi").setup({ style = "rails" })
    check(prompt_winbar():find("╭", 1, true) == nil, "切回 rails 去掉圆角")
    check(prompt_statusline():find("╰", 1, true) == nil, "切回 rails 状态栏不带圆角")
    check(config.get().style == "rails", "配置与外观一致")
end

-- 窄窗：边线不溢出，状态仍可读
local function check_narrow()
    local job = reset_panel()
    local win = prompt_win()
    -- 先缩窗口，再让状态回包触发重排；无 UI 的环境不会触发 WinResized
    api.nvim_win_set_width(win, 22)
    vim.wait(40)
    answer(job, "get_state", { model = { name = "很长的模型名称" }, thinkingLevel = "high", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { percent = 42 } })
    local line = prompt_statusline()
    check(line:find("等待输入", 1, true) ~= nil, "窄窗仍显示运行状态")
    check(vim.fn.strdisplaywidth(line) <= 24, "窄窗边线不溢出")
    check(line:find("模型", 1, true) == nil, "窄窗先丢模型")
    local bar = prompt_winbar()
    check(vim.fn.strdisplaywidth(bar) <= 22, "窄窗顶线不溢出")
end

-- 渲染宽度：算上边线后正好铺满窗口，窄窗也不截断
local function check_render()
    local job = reset_panel()
    answer(job, "get_state", { model = { name = "GPT-5.1 Codex" }, thinkingLevel = "high", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { percent = 42 } })
    local win = prompt_win()

    --- 按窗口宽度实际展开状态栏；填充分量使用真渲染时的横线。
    ---@param text string
    ---@param opts table|nil
    ---@param width integer
    ---@return string
    local function rendered(text, opts, width)
        local options = vim.tbl_extend("force", { winid = win, maxwidth = width, fillchar = "─" }, opts or {})
        return api.nvim_eval_statusline(text, options).str
    end

    for _, width in ipairs({ 72, 32, 22 }) do
        api.nvim_win_set_width(win, width)
        vim.wait(40)
        -- 无 UI 的环境不会触发 WinResized，用公开的 setup 刷新已开面板
        require("neovimPi").setup({})
        vim.wait(40)
        local actual = api.nvim_win_get_width(win)
        local line = rendered(vim.wo[win].statusline, {}, actual)
        local bar = rendered(vim.wo[win].winbar, { use_winbar = true }, actual)
        check(vim.fn.strdisplaywidth(line) <= actual, actual .. " 列状态栏不超宽")
        check(line:find("<", 1, true) == nil, actual .. " 列状态栏不被截断")
        check(vim.fn.strdisplaywidth(bar) <= actual, actual .. " 列顶栏不超宽")
        check(bar:find("<", 1, true) == nil, actual .. " 列顶栏不被截断")
        check(line:sub(1, 3) == "─", actual .. " 列状态栏从横线开始")
        check(bar:sub(1, 3) == "─", actual .. " 列顶栏从横线开始")
    end

    require("neovimPi").setup({ style = "rounded" })
    vim.wait(60)
    local actual = api.nvim_win_get_width(win)
    local line = rendered(vim.wo[win].statusline, {}, actual)
    check(vim.fn.strdisplaywidth(line) <= actual, "rounded 状态栏不超宽")
    check(line:sub(1, 3) == "╰", "rounded 状态栏从圆角开始")
    check(line:sub(-3) == "╯", "rounded 状态栏以圆角收尾")
    check(line:find("<", 1, true) == nil, "rounded 状态栏不被截断")
    require("neovimPi").setup({ style = "rails" })
end

-- 全局隔离：面板只改自己的窗口与自己的高亮组
local function check_purity()
    reset_panel()
    -- statusline、winbar 与 fillchars 是 global-local，要分开看全局值与别的窗口的局部值
    local function global(name) return api.nvim_get_option_value(name, { scope = "global" }) end
    local function local_of(name, win) return api.nvim_get_option_value(name, { scope = "local", win = win }) end
    local globals = {
        fillchars = global("fillchars"),
        mouse = global("mouse"),
        winbar = global("winbar"),
        laststatus = global("laststatus"),
        background = global("background"),
        statusline = global("statusline"),
    }
    local editor
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
        if filetype ~= "pioutput" and filetype ~= "piprompt" then editor = win end
    end
    local saved = {}
    for _, name in ipairs({ "statusline", "winbar", "fillchars" }) do saved[name] = local_of(name, editor) end
    require("neovimPi").setup({ style = "rounded", theme = "light" })
    for name, value in pairs(globals) do
        check(global(name) == value, "不改全局 " .. name)
    end
    for name, value in pairs(saved) do
        check(local_of(name, editor) == value, "不改其他窗口的 " .. name)
    end
    check(vim.fn.maparg("<LeftRelease>", "n") == "", "不建全局鼠标映射")
    check(#api.nvim_get_autocmds({ group = "neovimPiTheme" }) == 1, "主题自动命令集中在自己的组")
    require("neovimPi").setup({ style = "rails", theme = "dark" })
end

-- 输出区折叠：一次带工具的过程
local function build_process(job)
    local function send(value)
        stub.stdout(S, job, record(value))
    end
    send({ type = "message_start", message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" } })
    send({ type = "tool_execution_start", toolCallId = "c1", toolName = "read" })
    send({ type = "tool_execution_end", toolCallId = "c1", toolName = "read", durationMs = 120, isError = false })
    send({ type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "正文回复" } })
    send({
        type = "message_end",
        message = {
            role = "assistant", timestamp = 1, content = { { type = "text", text = "正文回复" } }, stopReason = "stop",
        },
    })
    send({ type = "agent_settled", aborted = false })
    vim.wait(80)
end

local function row_of(pattern)
    local found
    for index, line in ipairs(view_lines()) do
        if line:find(pattern, 1, true) then found = index end
    end
    return found
end

--- 过程摘要行：展开后行号会变，每次都按内容重找。
local function summary_text()
    local row = row_of("过程")
    return row and view_lines()[row] or ""
end

--- 把光标放到摘要行，供按键折叠。
---@return integer|nil
local function place_on_summary()
    local win = view_win()
    local row = row_of("过程")
    if not win or not row then return end
    api.nvim_set_current_win(win)
    api.nvim_win_set_cursor(win, { row, 0 })
    return row
end

local function feed(keys)
    api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
    vim.wait(60)
end

-- 鼠标与键盘：缓冲区本地的单击映射，回车与 Tab 保持原样
local function check_keys()
    local job = reset_panel()
    build_process(job)
    local buffer = api.nvim_win_get_buf(view_win())
    local mapped = {}
    for _, map in ipairs(api.nvim_buf_get_keymap(buffer, "n")) do mapped[map.lhs] = true end
    check(mapped["<LeftRelease>"] == true, "输出区有鼠标松开映射")
    check(mapped["<CR>"] == true and mapped["<Tab>"] == true, "回车与 Tab 映射仍在")

    place_on_summary()
    local before = summary_text()
    feed("<LeftRelease>")
    local clicked = summary_text()
    check(clicked ~= before and clicked:find("▾", 1, true) ~= nil, "鼠标松开折叠光标所在过程")
    place_on_summary()
    feed("<CR>")
    check(summary_text():find("▸", 1, true) ~= nil, "回车仍能收起过程")
    place_on_summary()
    feed("<Tab>")
    check(summary_text():find("▾", 1, true) ~= nil, "Tab 仍能展开过程")
end

-- 真实鼠标：带界面子进程里单击折叠、拖动仍然选择
local function check_real_mouse()    vim.fn.jobstart, vim.fn.chansend, vim.fn.jobstop, vim.fn.executable =
        real.jobstart, real.chansend, real.jobstop, real.executable
    local env = {
        HOME = DIR .. "/home",
        XDG_CONFIG_HOME = DIR .. "/config",
        XDG_DATA_HOME = DIR .. "/data",
        XDG_STATE_HOME = DIR .. "/state",
        XDG_CACHE_HOME = DIR .. "/cache",
        PI_CODING_AGENT_DIR = DIR .. "/pi",
    }
    vim.fn.mkdir(env.HOME, "p")
    local h = harness.start({ root = ROOT, cwd = PROJECT, env = env, columns = 100, lines = 40, timeout = 5000 })
    local ok, err = pcall(function()
        h.live([[
            local root = ...
            _G.PI_STUB = dofile(root .. "/tests/p1/stub.lua").install()
            vim.o.mouse = "a"
            vim.cmd("PiChat")
            dofile(root .. "/tests/p1/stub.lua").answer_history(_G.PI_STUB, #_G.PI_STUB.jobs, {})
            vim.wait(60)
        ]], { ROOT })

        local function send(value)
            h.live([[
                local root, json = ...
                dofile(root .. "/tests/p1/stub.lua").stdout(_G.PI_STUB, #_G.PI_STUB.jobs, json)
                vim.wait(30)
            ]], { ROOT, record(value) })
        end
        send({ type = "message_start", message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" } })
        send({ type = "tool_execution_start", toolCallId = "c1", toolName = "read" })
        send({ type = "tool_execution_end", toolCallId = "c1", toolName = "read", durationMs = 120, isError = false })
        send({ type = "message_update", assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "子进程回复" } })
        send({
            type = "message_end",
            message = {
                role = "assistant", timestamp = 1, content = { { type = "text", text = "子进程回复" } }, stopReason = "stop",
            },
        })
        send({ type = "agent_settled", aborted = false })

        local spot = h.live([[
            local api = vim.api
            local win
            for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
                if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "pioutput" then win = candidate end
            end
            assert(win, "子进程里没有输出区")
            local lines = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
            local row
            for index, line in ipairs(lines) do
                if line:find("过程", 1, true) then row = index end
            end
            assert(row, "子进程里没有过程摘要行")
            api.nvim_set_current_win(win)
            api.nvim_win_set_cursor(win, { row, 0 })
            vim.wait(40)
            -- 软折行后屏幕行不等于缓冲区行，按真实屏幕坐标算
            local screen = vim.fn.screenpos(win, row, 1)
            return { row = row, srow = screen.row - 1, scol = screen.col - 1, text = lines[row] }
        ]])
        local function text_at(row)
            return h.live([[
                local row = ...
                local api = vim.api
                for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
                    if vim.bo[api.nvim_win_get_buf(win)].filetype == "pioutput" then
                        return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), row - 1, row, false)[1]
                    end
                end
            ]], { row })
        end

        h.call("nvim_input_mouse", "left", "press", "", 0, spot.srow, spot.scol)
        vim.wait(200)
        h.call("nvim_input_mouse", "left", "release", "", 0, spot.srow, spot.scol)
        vim.wait(300)
        local clicked = text_at(spot.row)
        check(clicked ~= spot.text and clicked:find("▾", 1, true) ~= nil, "真实单击折叠过程")

        -- 拖动：屏幕上按下的行属于折叠后的一轮，用同一滚动状态下的屏幕坐标
        local spots = h.live([[
            local api = vim.api
            local row = ...
            local win
            for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
                if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "pioutput" then win = candidate end
            end
            api.nvim_set_current_win(win)
            api.nvim_win_set_cursor(win, { row, 0 })
            vim.wait(40)
            local first = vim.fn.screenpos(win, row, 1)
            local second = vim.fn.screenpos(win, row + 1, 1)
            return {
                row = row,
                srow = first.row - 1,
                scol = first.col - 1,
                target = { row = row + 1, srow = second.row - 1, scol = second.col - 1 },
            }
        ]], { spot.row })

        h.call("nvim_input_mouse", "left", "press", "", 0, spots.srow, spots.scol)
        vim.wait(200)
        h.call("nvim_input_mouse", "left", "drag", "", 0, spots.target.srow, spots.target.scol + 2)
        vim.wait(250)
        local visual = h.live([[
            local api = vim.api
            local win
            for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
                if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "pioutput" then win = candidate end
            end
            return { mode = vim.fn.mode(), anchor = vim.fn.getpos("v"), cursor = api.nvim_win_get_cursor(win) }
        ]])
        check(visual.mode == "v", "拖动时进入视觉模式")
        check(visual.anchor[2] == spots.row, "视觉起点就是按下的那一行")
        check(visual.cursor[1] == spots.target.row, "光标跟到拖动的目标行")

        h.call("nvim_input_mouse", "left", "release", "", 0, spots.target.srow, spots.target.scol + 2)
        vim.wait(250)
        -- 退出视觉模式才写入选区标记，用 Esc 结束选择后再核选区内容
        h.live([[ vim.api.nvim_input("<Esc>") ]])
        vim.wait(200)
        local picked = h.live([[
            local start, stop = vim.fn.getpos("'<"), vim.fn.getpos("'>")
            local mode = vim.fn.visualmode()
            local ok, region = pcall(vim.fn.getregion, start, stop, { type = mode == "" and "v" or mode })
            return { mode = vim.fn.mode(), start = start, stop = stop,
                     text = ok and table.concat(region, "\n") or "" }
        ]])
        check(picked.start[2] == spots.row and picked.stop[2] == spots.target.row, "拖动选区覆盖按下的两行")
        check(picked.text:find("过程", 1, true) ~= nil, "选区里是按下的那行原文")
        check(text_at(spots.row) == clicked, "拖动不改折叠状态")

        -- 真实界面上的边线：铺满窗口宽度，不起截断，两端是横线或圆角
        local function screen_edges()
            return h.live([[
                local api = vim.api
                local win
                for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
                    if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "piprompt" then win = candidate end
                end
                local width = api.nvim_win_get_width(win)
                local pos = api.nvim_win_get_position(win)
                local height = api.nvim_win_get_height(win)
                -- screenstring 的行列都从 1 起，窗口位置从 0 起
                local function row_at(row)
                    local cells = {}
                    for column = pos[2] + 1, pos[2] + width do
                        cells[#cells + 1] = vim.fn.screenstring(row, column)
                    end
                    return table.concat(cells)
                end
                -- 窗高含顶栏那一行，状态栏正好在它后面
                local bar_row = pos[1] + 1
                return {
                    width = width,
                    bar = row_at(bar_row),
                    status = row_at(bar_row + height),
                }
            ]])
        end

        local rails = screen_edges()
        check(rails.status and vim.fn.strdisplaywidth(rails.status) == rails.width, "状态栏在界面上铺满窗口")
        check(rails.status and rails.status:sub(1, 3) == "─" and rails.status:sub(-3) == "─",
            "状态栏两端都是横线")
        check(rails.bar and vim.fn.strdisplaywidth(rails.bar) == rails.width, "顶栏在界面上铺满窗口")
        check(rails.bar and rails.bar:sub(1, 3) == "─" and rails.bar:sub(-3) == "─", "顶栏两端都是横线")

        h.live([[ require("neovimPi").setup({ style = "rounded" }) ]])
        vim.wait(200)
        local rounded = screen_edges()
        check(rounded.status and rounded.status:sub(1, 3) == "╰" and rounded.status:sub(-3) == "╯",
            "rounded 状态栏两端是圆角")
        check(rounded.bar and rounded.bar:sub(1, 3) == "╭" and rounded.bar:sub(-3) == "╮", "rounded 顶栏两端是圆角")
        check(rounded.status and vim.fn.strdisplaywidth(rounded.status) == rounded.width,
            "rounded 状态栏仍铺满窗口")
        h.live([[ require("neovimPi").setup({ style = "rails" }) ]])
        vim.wait(200)
    end)
    harness.stop(h)
    if not ok then error(err) end
end

-- 全局状态栏（lualine 常用 laststatus=3）：状态必须留在输入框自己身上
local function check_global_statusline()
    local env = {
        HOME = DIR .. "/home",
        XDG_CONFIG_HOME = DIR .. "/config",
        XDG_DATA_HOME = DIR .. "/data",
        XDG_STATE_HOME = DIR .. "/state",
        XDG_CACHE_HOME = DIR .. "/cache",
        PI_CODING_AGENT_DIR = DIR .. "/pi",
    }
    vim.fn.mkdir(env.HOME, "p")
    local h = harness.start({ root = ROOT, cwd = PROJECT, env = env, columns = 100, lines = 30, timeout = 8000 })
    local ok, err = pcall(function()
        -- 子进程里的读屏与应答工具：逐格读回输入框占据的屏幕区域与全局底栏
        h.live([[
            local root = ...
            local api = vim.api
            local module = dofile(root .. "/tests/p1/stub.lua")
            _G.PI_MODULE = module
            _G.PI_STUB = module.install()
            _G.PI_SCREEN = function(filetype)
                local function win_of(name)
                    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
                        if vim.bo[api.nvim_win_get_buf(win)].filetype == name then return win end
                    end
                end
                local win = win_of(filetype)
                assert(win, "没有 " .. filetype .. " 窗口")
                local pos, height, width = api.nvim_win_get_position(win), api.nvim_win_get_height(win),
                    api.nvim_win_get_width(win)
                local function cells(row, from, to)
                    local out = {}
                    for column = from, to do out[#out + 1] = vim.fn.screenstring(row, column) end
                    return table.concat(out)
                end
                local rows = {}
                for row = pos[1] + 1, pos[1] + height do
                    rows[#rows + 1] = cells(row, pos[2] + 1, pos[2] + width)
                end
                -- 全局状态栏固定画在最后一行之上
                local bottom = cells(vim.o.lines - vim.o.cmdheight, 1, vim.o.columns)
                return {
                    rows = rows,
                    text = table.concat(rows, "\n"),
                    bottom = bottom,
                    width = width,
                    -- 局部值：空串表示交回全局状态栏
                    statusline = api.nvim_get_option_value("statusline", { scope = "local", win = win }),
                    winbar = vim.wo[win].winbar,
                }
            end
            _G.PI_ANSWER = function(kind, data)
                local module, stub = _G.PI_MODULE, _G.PI_STUB
                local list = module.of_type(stub, #stub.jobs, kind)
                local request = list[#list]
                assert(request, "没有向 pi 请求 " .. kind)
                module.stdout(stub, #stub.jobs, module.record({
                    id = request.id, type = "response", command = kind, success = true, data = data,
                }))
                vim.wait(60)
            end
            _G.PI_EVENT = function(value)
                _G.PI_MODULE.stdout(_G.PI_STUB, #_G.PI_STUB.jobs, _G.PI_MODULE.record(value))
                vim.wait(60)
            end
            _G.PI_EDITOR = function()
                for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
                    local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
                    if filetype ~= "pioutput" and filetype ~= "piprompt" then return win end
                end
            end
        ]], { ROOT })

        h.live([[
            vim.o.laststatus = 3
            vim.cmd("PiChat")
            dofile((... .. "/tests/p1/stub.lua")).answer_history(_G.PI_STUB, #_G.PI_STUB.jobs, {})
            vim.wait(80)
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "piprompt" then
                    vim.api.nvim_win_set_width(win, 60)
                end
            end
            vim.wait(80)
        ]], { ROOT })
        h.live([[ _G.PI_ANSWER("get_state", { model = { name = "模型甲" }, thinkingLevel = "high", messageCount = 1 }) ]])
        h.live([[ _G.PI_ANSWER("get_session_stats", { contextUsage = { percent = 42 } }) ]])

        local wide = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(wide.rows[1]:find("等待输入", 1, true) ~= nil, "全局状态栏下顶栏显示运行状态")
        check(wide.text:find("模型甲", 1, true) ~= nil, "全局状态栏下输入框显示模型")
        check(wide.text:find("思考 high", 1, true) ~= nil, "全局状态栏下输入框显示思考级别")
        check(wide.text:find("上下文 42%", 1, true) ~= nil, "全局状态栏下输入框显示上下文")
        check(wide.text:find("输入", 1, true) ~= nil, "顶栏仍带输入标签")
        check(wide.statusline == "", "局部状态栏交回全局，不抢 lualine")
        check(wide.bottom:find("模型甲", 1, true) == nil, "全局底栏不被面板状态占用")
        check(wide.bottom:find("─ ● 等待输入", 1, true) == nil, "全局底栏不铺面板边线")
        check(wide.rows[1]:sub(1, 3) == "─", "顶栏从横线开始")
        check(vim.fn.strdisplaywidth(wide.rows[1]) == wide.width, "顶栏在界面上铺满窗口")

        -- 焦点离开输入框：状态仍在输入框上
        h.live([[
            vim.api.nvim_set_current_win(_G.PI_EDITOR())
            vim.wait(60)
            vim.cmd("redraw!")
        ]])
        local blurred = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(blurred.text:find("模型甲", 1, true) ~= nil, "切到编辑窗口后输入框仍显示模型")
        check(blurred.text:find("上下文 42%", 1, true) ~= nil, "切到编辑窗口后仍显示上下文")
        check(blurred.bottom:find("模型甲", 1, true) == nil, "切焦点后全局底栏仍无面板状态")
        h.live([[
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "piprompt" then vim.api.nvim_set_current_win(win) end
            end
            vim.wait(60)
            vim.cmd("redraw!")
        ]])

        -- 窄窗：状态在自己的列数内换行，不溢出也不被截断
        h.live([[
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "piprompt" then
                    vim.api.nvim_win_set_width(win, 32)
                end
            end
            vim.wait(80)
            vim.cmd("redraw!")
        ]])
        local narrow = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(narrow.width == 32, "窄窗真的只有 32 列")
        check(narrow.rows[1]:find("等待输入", 1, true) ~= nil, "32 列顶栏显示运行状态")
        check(narrow.text:find("模型甲", 1, true) ~= nil, "32 列仍显示模型")
        check(vim.fn.strdisplaywidth(narrow.rows[1]) <= 32, "32 列顶栏不溢出")
        check(narrow.rows[1]:find("<", 1, true) == nil, "32 列顶栏不被截断")
        check(narrow.bottom:find("模型甲", 1, true) == nil, "32 列也不把状态推给全局底栏")

        -- 模拟 lualine：全局状态栏文字 + 每次进窗口重写该窗口的局部状态栏
        h.live([[
            local api = vim.api
            vim.o.statusline = "%#PiFake#lualine 全局%*"
            api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
                callback = function()
                    local win = api.nvim_get_current_win()
                    if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then
                        vim.wo[win].statusline = "%#PiFake#lualine 面板%*"
                    end
                end,
            })
            api.nvim_set_current_win(_G.PI_EDITOR())
            vim.wait(60)
            for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
                if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then api.nvim_set_current_win(win) end
            end
            vim.wait(60)
            vim.cmd("redraw!")
        ]])
        local covered = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(covered.text:find("模型甲", 1, true) ~= nil, "局部状态栏被改走后输入框仍显示模型")
        check(covered.bottom:find("lualine", 1, true) ~= nil, "全局底栏仍是用户自己的状态栏")
        check(covered.bottom:find("─ ●", 1, true) == nil, "全局底栏没有被面板边线接管")

        -- laststatus=0：窗口也不画状态栏，状态同样要留在输入框上
        h.live([[
            vim.o.laststatus = 0
            vim.wait(80)
            vim.cmd("redraw!")
        ]])
        local zero = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(zero.text:find("等待输入", 1, true) ~= nil, "laststatus=0 时顶栏仍显示运行状态")
        check(zero.text:find("模型甲", 1, true) ~= nil, "laststatus=0 时仍显示模型")

        -- 缺数据：只写 pi 真的给过的字段
        h.live([[
            vim.o.laststatus = 3
            vim.o.statusline = ""
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "piprompt" then
                    vim.api.nvim_win_set_width(win, 60)
                end
            end
            vim.wait(80)
            _G.PI_EVENT({ type = "agent_settled", aborted = false })
        ]])
        h.live([[ _G.PI_ANSWER("get_state", { messageCount = 0 }) ]])
        h.live([[ _G.PI_ANSWER("get_session_stats", { contextUsage = { tokens = vim.NIL, percent = vim.NIL } }) ]])
        local missing = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(missing.text:find("等待输入", 1, true) ~= nil, "缺数据时仍显示真实运行状态")
        check(missing.text:find("模型甲", 1, true) == nil, "缺模型时不残留旧模型")
        check(missing.text:find("思考", 1, true) == nil, "缺思考级别时不写思考")
        check(missing.text:find("上下文", 1, true) == nil, "缺上下文时不写上下文")
        check(missing.text:find("·", 1, true) == nil, "没有字段时不留分隔符")

        -- 隐藏重开：状态仍在输入框上
        h.live([[
            vim.cmd("PiHide")
            vim.wait(20)
            vim.cmd("PiChat")
            dofile((... .. "/tests/p1/stub.lua")).answer_history(_G.PI_STUB, #_G.PI_STUB.jobs, {})
            vim.wait(80)
            vim.cmd("redraw!")
        ]], { ROOT })
        local reopened = h.live([[ return _G.PI_SCREEN("piprompt") ]])
        check(reopened.text:find("等待输入", 1, true) ~= nil, "隐藏重开后顶栏仍有运行状态")
    end)
    pcall(harness.stop, h)
    if not ok then error(err) end
end

-- 长模型名、真实 ANSI 扩展状态与多个扩展：32/48/68/宽窗逐格读屏，刷新后仍正确
local function check_status_overflow()
    local env = {
        HOME = DIR .. "/home",
        XDG_CONFIG_HOME = DIR .. "/config",
        XDG_DATA_HOME = DIR .. "/data",
        XDG_STATE_HOME = DIR .. "/state",
        XDG_CACHE_HOME = DIR .. "/cache",
        PI_CODING_AGENT_DIR = DIR .. "/pi",
    }
    vim.fn.mkdir(env.HOME, "p")
    local h = harness.start({ root = ROOT, cwd = PROJECT, env = env, columns = 160, lines = 30, timeout = 8000 })
    local ok, err = pcall(function()
        -- 子进程里的读屏、应答与扩展请求工具
        h.live([[
            local root = ...
            local api = vim.api
            local module = dofile(root .. "/tests/p1/stub.lua")
            _G.PI_MODULE = module
            _G.PI_STUB = module.install()
            _G.PI_PROMPT = function()
                for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
                    if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
                end
            end
            _G.PI_SCREEN = function()
                local win = _G.PI_PROMPT()
                local pos, height, width = api.nvim_win_get_position(win), api.nvim_win_get_height(win),
                    api.nvim_win_get_width(win)
                local rows = {}
                for row = pos[1] + 1, pos[1] + height do
                    local cells = {}
                    for column = pos[2] + 1, pos[2] + width do
                        cells[#cells + 1] = vim.fn.screenstring(row, column)
                    end
                    rows[#rows + 1] = table.concat(cells)
                end
                return {
                    rows = rows,
                    text = table.concat(rows, "\n"),
                    width = width,
                    winbar = vim.wo[win].winbar,
                }
            end
            _G.PI_ANSWER = function(kind, data)
                local module, stub = _G.PI_MODULE, _G.PI_STUB
                local list = module.of_type(stub, #stub.jobs, kind)
                local request = list[#list]
                assert(request, "没有向 pi 请求 " .. kind)
                module.stdout(stub, #stub.jobs, module.record({
                    id = request.id, type = "response", command = kind, success = true, data = data,
                }))
                vim.wait(80)
            end
            _G.PI_REQUEST = function(value)
                _G.PI_MODULE.stdout(_G.PI_STUB, #_G.PI_STUB.jobs, _G.PI_MODULE.record(value))
                vim.wait(80)
            end
        ]], { ROOT })

        h.live([[
            vim.o.laststatus = 3
            vim.cmd("PiChat")
            dofile((... .. "/tests/p1/stub.lua")).answer_history(_G.PI_STUB, #_G.PI_STUB.jobs, {})
            vim.wait(80)
        ]], { ROOT })

        --- 按给定列数排版并逐格读屏。
        ---@param width integer
        ---@return table
        local function screen_at(width)
            h.live([[
                local width = ...
                vim.api.nvim_win_set_width(_G.PI_PROMPT(), width)
                vim.wait(80)
                vim.cmd("redraw!")
            ]], { width })
            local screen = h.live([[ return _G.PI_SCREEN() ]])
            check(screen.width == width, ("%d 列窗口真的只有 %d 列"):format(width, width))
            check(screen.text:find("\27", 1, true) == nil, ("%d 列没有 ESC 控制码"):format(width))
            check(screen.text:find("^[", 1, true) == nil, ("%d 列没有 ^[ 乱码"):format(width))
            check(screen.winbar:find("\27", 1, true) == nil, ("%d 列顶栏原文没有控制码"):format(width))
            check(vim.fn.strdisplaywidth(screen.rows[1]) == width, ("%d 列顶栏铺满窗口"):format(width))
            check(screen.rows[1]:find("<", 1, true) == nil, ("%d 列顶栏不被截断"):format(width))
            check(screen.rows[1]:find("等待输入", 1, true) ~= nil, ("%d 列顶栏显示运行状态"):format(width))
            return screen
        end

        -- 真实扩展常见的长模型名与 ANSI 彩色状态，外加两个普通扩展
        h.live([[ _G.PI_ANSWER("get_state", { model = { name = "claude-sonnet-4-5-20250929" },
            thinkingLevel = "high", messageCount = 1 }) ]])
        h.live([[ _G.PI_ANSWER("get_session_stats", { contextUsage = { percent = 42 } }) ]])
        h.live([[ _G.PI_REQUEST({ type = "extension_ui_request", id = "o1", method = "setStatus",
            statusKey = "lsp", statusText = "\27[38;5;2mLSP Active: cpp\27[39m" }) ]])
        h.live([[ _G.PI_REQUEST({ type = "extension_ui_request", id = "o2", method = "setStatus",
            statusKey = "build", statusText = "编译中 3/8" }) ]])
        h.live([[ _G.PI_REQUEST({ type = "extension_ui_request", id = "o3", method = "setStatus",
            statusKey = "lint", statusText = "零告警" }) ]])

        local wide = screen_at(120)
        check(wide.text:find("claude-sonnet-4-5-20250929", 1, true) ~= nil, "宽窗显示完整模型名")
        check(wide.text:find("思考 high", 1, true) ~= nil, "宽窗显示思考级别")
        check(wide.text:find("上下文 42%", 1, true) ~= nil, "宽窗显示上下文")
        check(wide.text:find("LSP Active: cpp", 1, true) ~= nil, "宽窗保留 ANSI 扩展的纯文本")
        check(wide.text:find("编译中 3/8", 1, true) ~= nil, "宽窗保留第二个扩展")
        check(wide.text:find("零告警", 1, true) ~= nil, "宽窗保留第三个扩展")

        local mid = screen_at(68)
        check(mid.text:find("claude-sonnet-4-5-20250929", 1, true) ~= nil, "68 列仍是完整模型名")
        check(mid.text:find("思考 high", 1, true) ~= nil, "68 列仍显示思考级别")
        check(mid.text:find("上下文 42%", 1, true) ~= nil, "68 列仍显示上下文")
        check(mid.text:find("LSP", 1, true) == nil, "68 列扩展先让位，不挤掉核心字段")

        local small = screen_at(48)
        check(small.text:find("claude-sonnet-4", 1, true) ~= nil, "48 列压缩长模型名")
        check(small.text:find("20250929", 1, true) == nil, "48 列压缩后不再显示日期尾巴")
        check(small.text:find("思考 high", 1, true) ~= nil, "48 列仍显示思考级别")
        check(small.text:find("42%", 1, true) ~= nil, "48 列上下文压成百分比")

        local tiny = screen_at(32)
        check(tiny.text:find("claude-sonnet-4", 1, true) ~= nil, "32 列仍压缩保留模型")

        -- 刷新：一轮结束后重新取状态，新模型、新思考级别、新上下文，清掉的扩展不再出现
        h.live([[ _G.PI_REQUEST({ type = "agent_settled", aborted = false }) ]])
        h.live([[ _G.PI_ANSWER("get_state", { model = { name = "gpt-5-2025-08-07" },
            thinkingLevel = "medium", messageCount = 2 }) ]])
        h.live([[ _G.PI_ANSWER("get_session_stats", { contextUsage = { percent = 71 } }) ]])
        h.live([[ _G.PI_REQUEST({ type = "extension_ui_request", id = "o4", method = "setStatus",
            statusKey = "lsp" }) ]])
        local refreshed = screen_at(68)
        check(refreshed.text:find("gpt-5", 1, true) ~= nil, "刷新后显示新模型")
        check(refreshed.text:find("claude", 1, true) == nil, "刷新后不残留旧模型")
        check(refreshed.text:find("思考 medium", 1, true) ~= nil, "刷新后显示新的思考级别")
        check(refreshed.text:find("上下文 71%", 1, true) ~= nil, "刷新后显示新的上下文")
        check(refreshed.text:find("LSP", 1, true) == nil, "清除的扩展状态不再出现")
        check(refreshed.text:find("编译中 3/8", 1, true) ~= nil, "未清除的扩展仍在")
    end)
    pcall(harness.stop, h)
    if not ok then error(err) end
end

local function run()
    check_config()
    check_groups()
    check_override()
    check_prompt_edges()
    check_switch_style()
    check_narrow()
    check_render()
    check_purity()
    check_keys()
    check_real_mouse()
    check_global_statusline()
    check_status_overflow()
end

local ok, err = xpcall(run, debug.traceback)
local messages = vim.fn.execute("messages")
pcall(vim.cmd, "PiQuit")
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
