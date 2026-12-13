-- 面板状态栏：真实模型、思考级别、上下文与运行状态
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local api = vim.api
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

vim.fn.mkdir(PROJECT .. "/.git", "p")
local S = stub.install()
vim.uv.chdir(PROJECT)
vim.opt.runtimepath:prepend(ROOT)
vim.cmd("runtime plugin/neovimPi.lua")

local function record(value) return stub.record(value) end

local function prompt_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(win)].filetype == "piprompt" then return win end
    end
end

local function statusline()
    local win = prompt_win()
    if not win then return "" end
    -- 用真实的 statusline 展开结果，避免 %% 之类的转义骗过断言
    local ok, evaluated = pcall(api.nvim_eval_statusline, vim.wo[win].statusline, { maxwidth = 200 })
    if ok and evaluated and evaluated.str then
        -- %= 会补空格对齐，去掉首尾空白再比较
        return (vim.trim(evaluated.str))
    end
    return (vim.trim(vim.wo[win].statusline:gsub("%%=", "")))
end

--- 输入框顶栏展开后的文字：全局状态栏下状态写在这里。
---@return string
local function winbar()
    local win = prompt_win()
    if not win then return "" end
    local ok, evaluated = pcall(api.nvim_eval_statusline, vim.wo[win].winbar,
        { maxwidth = 400, winid = win, use_winbar = true })
    if ok and evaluated and evaluated.str then return vim.trim(evaluated.str) end
    return ""
end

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

local function reset()
    pcall(vim.cmd, "PiQuit")
    vim.cmd("PiChat")
    local job = #S.jobs
    stub.answer_history(S, job, {})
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

--- 在输入框里用真实按键提交草稿。
---@param text string
local function harness_submit(text)
    local win = prompt_win()
    api.nvim_set_current_win(win)
    local buf = api.nvim_win_get_buf(win)
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    api.nvim_feedkeys(api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)
    vim.wait(50)
end

--- 回应最近一次 prompt 请求。
---@param job integer
---@param data table|nil
local function answer_prompt(job, data, success)
    local list = stub.of_type(S, job, "prompt")
    local request = list[#list]
    assert(request, "没有发出 prompt 请求")
    stub.stdout(S, job, record({
        id = request.id, type = "response", command = "prompt",
        success = success ~= false, data = data or {},
        error = success == false and "agent is streaming" or vim.NIL,
    }))
    vim.wait(50)
end

-- 初始为未知，取到真实数据后才显示
local function check_initial()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    check(statusline():find("读取状态", 1, true) ~= nil, "启动后先显示读取状态")
    answer(job, "get_state", {
        model = { name = "Claude Sonnet 4" }, thinkingLevel = "medium", messageCount = 2,
    })
    answer(job, "get_session_stats", {
        contextUsage = { tokens = 60000, contextWindow = 200000, percent = 30 },
    })
    local text = statusline()
    check(text:find("等待输入", 1, true) ~= nil, "有消息且未运行时显示等待输入")
    check(text:find("Claude Sonnet 4", 1, true) ~= nil, "显示 pi 返回的模型名")
    check(text:find("思考 medium", 1, true) ~= nil, "显示 pi 返回的思考级别")
    -- 真实 statusline 展开后是一个百分号
    check(text:find("上下文 30%", 1, true) ~= nil, "显示 pi 返回的上下文占用")
end

-- 缺失字段不推算
local function check_missing()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { isStreaming = false, messageCount = 0 })
    answer(job, "get_session_stats", { contextUsage = { tokens = vim.NIL, percent = vim.NIL } })
    local text = statusline()
    check(text:find("空闲", 1, true) ~= nil, "没有消息时显示空闲")
    check(text:find("思考", 1, true) == nil, "缺思考级别时不写思考")
    check(text:find("上下文", 1, true) == nil, "缺上下文时不写上下文")
    check(count_of(text, "·") == 0, "没有内容时不留分隔符")
end

-- 状态片段：主题组与图标由运行状态决定，宽度不够时先缩装饰、再压文本，最后才丢字段
local function check_segments()
    local status = require("neovimPi.status")
    local config = require("neovimPi.config")
    config.reset()

    --- 拼接后的纯文本，与面板拼装方式一致。
    ---@param pieces { text: string }[]
    ---@return string
    local function joined(pieces)
        local texts = {}
        for _, piece in ipairs(pieces) do texts[#texts + 1] = piece.text end
        return table.concat(texts)
    end

    local idle = status.segments({ state = "idle" }, 80, {})
    check(#idle == 1 and idle[1].group == "PiMuted", "空闲用次要色")
    check(status.segments({ state = "running" }, 80, {})[1].group == "PiPrompt", "生成中用面板强调色")
    check(status.segments({ state = "waiting" }, 80, {})[1].group == "PiAssistant", "等待输入用助手色")
    check(status.segments({ state = "loading" }, 80, {})[1].group == "PiMuted", "读取状态用次要色")

    local exited = status.segments({ state = "exited", code = 3 }, 80, {})
    check(exited[1].group == "PiError", "异常退出用错误色")
    check(exited[1].text:find("异常退出 3", 1, true) ~= nil, "异常退出带状态码")
    check(exited[1].text:find(config.icon("error"), 1, true) ~= nil, "异常退出用配置里的错误图标")
    check(status.segments({ state = "未知状态" }, 80, {})[1].group == "PiMuted", "未知状态退回次要色")

    local full = { state = "waiting", model = "模型乙", thinking = "high", context = { percent = 30 } }
    local groups = {}
    for _, piece in ipairs(status.segments(full, 80, {})) do
        groups[#groups + 1] = piece.group
    end
    check(vim.tbl_contains(groups, "PiThinking"), "思考用思考色")
    check(vim.tbl_contains(groups, "PiMuted"), "模型与上下文用次要色")
    check(vim.tbl_contains(groups, "PiBorder"), "分隔符用边线色")

    -- 31 列：先缩装饰与空格，再压缩标签；四个字段都还在
    local narrow_pieces = status.segments(full, 31, {})
    local narrow = joined(narrow_pieces)
    check(narrow:find("等待输入", 1, true) ~= nil, "31 列保住运行状态")
    check(narrow:find("模型乙", 1, true) ~= nil, "31 列保住模型")
    check(narrow:find("思考 high", 1, true) ~= nil, "31 列保住思考级别")
    check(narrow:find("30%", 1, true) ~= nil, "31 列把上下文压成百分比")
    check(narrow:find("上下文", 1, true) == nil, "压缩时先去掉上下文标签")
    check(narrow:find("●", 1, true) == nil, "缩装饰时先去掉状态字形")
    check(vim.fn.strdisplaywidth(narrow) <= 31, "31 列的片段不超宽")
    check(narrow == status.format(full, 31, {}), "片段与纯文本一致")
    check(#status.segments(full, 12, {}) == 1, "极窄时只留运行状态")

    -- 扩展设置的状态排在后面，同样带主题组
    local extra = status.segments({ state = "idle" }, 60, { { text = "扩展状态", priority = 5 } })
    local last = extra[#extra]
    check(#extra == 3 and last.text:find("扩展状态", 1, true) ~= nil and last.group == "PiMuted",
        "扩展状态跟在状态后面")

    -- 控制码：扩展状态常带 ANSI 颜色，直接写进状态栏会画成 ^[[38;5;2m
    check(status.sanitize("\27[38;5;2mLSP Active: cpp\27[39m") == "LSP Active: cpp", "清掉 ANSI 颜色码")
    check(status.sanitize("\27]0;标题\7正文") == "正文", "清掉终端标题序列")

    -- 长模型名与 ANSI 扩展：宽窗保全文，窄窗压模型而不丢核心字段
    local long = { state = "waiting", model = "claude-sonnet-4-5-20250929", thinking = "high",
        context = { percent = 42 } }
    local ansi_extra = { { text = "\27[38;5;2mLSP Active: cpp\27[39m", priority = 5 } }

    local wide = status.format(long, 120, ansi_extra)
    check(wide:find("claude-sonnet-4-5-20250929", 1, true) ~= nil, "宽窗用 pi 返回的完整模型名")
    check(wide:find("LSP Active: cpp", 1, true) ~= nil, "宽窗保留扩展状态")
    check(wide:find("\27", 1, true) == nil and wide:find("^[", 1, true) == nil, "状态栏里没有控制码")

    local packed = status.format(long, 68, ansi_extra)
    for _, item in ipairs({ { text = ansi_extra[1].text }, { text = ansi_extra[1].text, priority = 2 } }) do
        check(status.format(long, 68, { item }) == packed, "未指定或旧版扩展优先级不挤掉核心信息")
    end
    check(packed:find("claude-sonnet-4-5-20250929", 1, true) ~= nil, "68 列仍用完整模型名")
    check(packed:find("思考 high", 1, true) ~= nil, "68 列仍有思考级别")
    check(packed:find("上下文 42%", 1, true) ~= nil, "68 列仍有上下文")
    check(packed:find("LSP", 1, true) == nil, "扩展不挤占核心字段")

    local tight = status.format(long, 48, ansi_extra)
    check(tight:find("claude-sonnet-4", 1, true) ~= nil, "48 列压缩长模型名")
    check(tight:find("20250929", 1, true) == nil, "压缩后去掉日期尾巴")
    check(tight:find("思考 high", 1, true) ~= nil, "压缩后仍保留思考级别")
    check(tight:find("42%", 1, true) ~= nil, "压缩后仍保留上下文")
    check(status.field_count(long, 48, ansi_extra) == 4, "48 列四个核心字段一个不少")
    check(vim.fn.strdisplaywidth(tight) <= 48, "48 列不超宽")

    -- 标签与状态共用一行：只有不会挤掉真实字段时才并排
    local full_bar = { state = "waiting", model = "模型乙", thinking = "high", context = { percent = 30 } }
    local function fields(limit) return status.field_count(full_bar, limit, {}) end
    local roomy_limit, roomy_keep = status.shared_width(80, 10, 1, fields)
    check(roomy_keep and roomy_limit == 69, "够宽时标签与状态并排")
    check(fields(roomy_limit) == 4 and fields(80) == 4, "并排时字段一个不少")
    -- 39 列：并排后只剩 28 列，放不下全部四个字段，标签让位
    local tight_limit, tight_keep = status.shared_width(39, 10, 1, fields)
    check(not tight_keep and tight_limit == 39, "标签会挤掉字段时让位")
    check(fields(tight_limit) > fields(28), "让位后多留下真实字段")
    local zero_limit, zero_keep = status.shared_width(6, 10, 1, fields)
    check(not zero_keep and zero_limit == 6, "没有列数给标签时也不算出负值")
end

-- 全局状态栏（laststatus=3/0）：状态写在输入框顶栏，局部状态栏交回全局
local function check_global_bar()
    local job = reset()
    local win = prompt_win()
    api.nvim_win_set_width(win, 100)
    vim.wait(40)
    answer(job, "get_state", { model = { name = "顶栏模型" }, thinkingLevel = "high", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { percent = 42 } })
    local original = vim.o.laststatus
    vim.o.laststatus = 3
    vim.wait(60)
    local bar = winbar()
    check(bar:find("等待输入", 1, true) ~= nil, "全局状态栏下顶栏写运行状态")
    check(bar:find("顶栏模型", 1, true) ~= nil, "全局状态栏下顶栏写模型")
    check(bar:find("思考 high", 1, true) ~= nil, "全局状态栏下顶栏写思考级别")
    check(bar:find("上下文 42%", 1, true) ~= nil, "全局状态栏下顶栏写上下文")
    check(bar:find("输入", 1, true) ~= nil, "顶栏仍带输入标签")
    check(api.nvim_get_option_value("statusline", { scope = "local", win = win }) == "",
        "全局状态栏下局部状态栏交回全局")
    check(vim.wo[win].fillchars:find("wbr:─", 1, true) ~= nil, "顶栏仍用横线补满")
    check(vim.wo[win].fillchars:find("stl:─", 1, true) == nil, "不抢状态栏的填充字符")

    -- 窄窗：状态不溢出，也不捏造
    api.nvim_win_set_width(win, 32)
    vim.wait(40)
    -- 无 UI 的环境不会触发 WinResized，用公开的 setup 刷新已开面板
    require("neovimPi").setup({})
    vim.wait(40)
    local narrow = winbar()
    check(narrow:find("等待输入", 1, true) ~= nil, "32 列顶栏仍有运行状态")
    check(vim.fn.strdisplaywidth(narrow) <= 32, "32 列顶栏不溢出")

    -- laststatus=0 同样把状态留在顶栏
    vim.o.laststatus = 0
    vim.wait(60)
    check(winbar():find("等待输入", 1, true) ~= nil, "laststatus=0 时顶栏仍有运行状态")

    -- 回到窗口自己的状态栏：状态回到底线，顶栏只留标签
    vim.o.laststatus = original
    vim.wait(60)
    check(statusline():find("顶栏模型", 1, true) ~= nil, "回到窗口状态栏后状态在底线")
    check(winbar():find("顶栏模型", 1, true) == nil, "顶栏不再重复状态")
    check(vim.wo[win].fillchars:find("stl:─", 1, true) ~= nil, "底线恢复横线补满")
end

-- 运行状态切换：生成中、等待输入、异常退出
local function check_states()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { model = { name = "模型甲" }, thinkingLevel = "low", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { tokens = 1000, contextWindow = 100000, percent = 1 } })
    check(statusline():find("等待输入", 1, true) ~= nil, "初始为等待输入")

    event(job, { type = "agent_start" })
    check(statusline():find("生成中", 1, true) ~= nil, "agent_start 后显示生成中")

    event(job, { type = "thinking_level_changed", level = "high" })
    check(statusline():find("思考 high", 1, true) ~= nil, "思考级别随事件更新")

    event(job, { type = "agent_settled", aborted = false })
    check(statusline():find("等待输入", 1, true) ~= nil, "settled 后回到等待输入")

    -- 异常退出：状态与失效信息一并更新
    stub.exit(S, job, 3)
    vim.wait(60)
    local text = statusline()
    check(text:find("异常退出 3", 1, true) ~= nil, "异常退出带状态码")
    check(text:find("模型甲", 1, true) == nil, "退出后不残留模型")
    check(text:find("上下文", 1, true) == nil, "退出后不残留上下文")
    check(text:find("生成中", 1, true) == nil, "退出后不残留生成中")
end

-- 迟到的 get_state 不能把生成中改回空闲
local function check_stale_snapshot()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    -- 启动时的快照请求在途
    event(job, { type = "agent_start" })
    check(statusline():find("生成中", 1, true) ~= nil, "agent_start 后显示生成中")
    answer(job, "get_state", { isStreaming = false, messageCount = 0 })
    check(statusline():find("生成中", 1, true) ~= nil, "迟到的 isStreaming=false 不把生成中改回空闲")
    event(job, { type = "agent_settled", aborted = false })
    check(statusline():find("等待输入", 1, true) ~= nil, "settled 后等待输入")
end

-- 乱序快照：两次刷新同时在途时，旧响应不能覆盖新数据
local function check_stale_fields()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 110)
    vim.wait(40)
    -- 启动时的请求先不回答，制造两条同时在途
    local older_state = stub.of_type(S, job, "get_state")[1]
    local older_stats = stub.of_type(S, job, "get_session_stats")[1]
    assert(older_state and older_stats, "启动时应请求状态")
    -- settled 触发第二次刷新
    event(job, { type = "agent_settled", aborted = false })
    local latest_state = stub.of_type(S, job, "get_state")
    local latest_stats = stub.of_type(S, job, "get_session_stats")
    check(#latest_state == 2 and #latest_stats == 2, "settled 后重新请求状态")

    stub.stdout(S, job, record({
        id = latest_state[#latest_state].id, type = "response", command = "get_state", success = true,
        data = { model = { name = "新模型" }, thinkingLevel = "high", messageCount = 2 },
    }))
    stub.stdout(S, job, record({
        id = latest_stats[#latest_stats].id, type = "response", command = "get_session_stats", success = true,
        data = { contextUsage = { percent = 55 } },
    }))
    vim.wait(40)
    -- 旧请求的响应迟到
    stub.stdout(S, job, record({
        id = older_state.id, type = "response", command = "get_state", success = true,
        data = { model = { name = "旧模型" }, thinkingLevel = "low", messageCount = 0 },
    }))
    stub.stdout(S, job, record({
        id = older_stats.id, type = "response", command = "get_session_stats", success = true,
        data = { contextUsage = { percent = 5 } },
    }))
    vim.wait(60)
    local text = statusline()
    check(text:find("新模型", 1, true) ~= nil and text:find("旧模型", 1, true) == nil, "旧 get_state 不覆盖新模型")
    check(text:find("思考 high", 1, true) ~= nil, "旧 get_state 不覆盖新思考级别")
    check(text:find("上下文 55%", 1, true) ~= nil and text:find("上下文 5%", 1, true) == nil, "旧 stats 不覆盖新上下文")
end

-- 首次快照真实报告 isStreaming=true 时显示生成中
local function check_initial_streaming()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    check(statusline():find("读取状态", 1, true) ~= nil, "拿到快照前是读取状态")
    answer(job, "get_state", { isStreaming = true, messageCount = 1 })
    check(statusline():find("生成中", 1, true) ~= nil, "首次快照 isStreaming=true 显示生成中")
    -- 之后的事件仍以事件为准
    event(job, { type = "agent_settled", aborted = false })
    check(statusline():find("等待输入", 1, true) ~= nil, "事件之后以事件为准")
end

-- 已结束轮次的迟到确认只处理草稿，不倒退回生成中
local function check_late_ack_no_regress()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    harness_submit("先提交")
    -- 事件先走完一轮
    event(job, { type = "agent_start" })
    event(job, { type = "agent_settled", aborted = false })
    check(statusline():find("等待输入", 1, true) ~= nil, "轮次结束后等待输入")
    -- 迟到的 prompt 成功响应
    answer_prompt(job, { disposition = "started" })
    check(statusline():find("生成中", 1, true) == nil, "迟到确认不倒退回生成中")
    check(statusline():find("等待输入", 1, true) ~= nil, "迟到确认后仍是等待输入")
    -- 草稿照常清空
    check(vim.trim(table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(prompt_win()), 0, -1, false), "\n")) == "",
        "迟到确认仍正常清空草稿")
end

-- agent_start 先到、首次 get_state 后到：补模型与会话标识，不把生成中退回空闲
local function check_snapshot_after_event()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 110)
    vim.wait(40)
    event(job, { type = "agent_start" })
    check(statusline():find("生成中", 1, true) ~= nil, "agent_start 先到显示生成中")
    answer(job, "get_state", {
        model = { name = "后到模型", id = "late" }, isStreaming = false, messageCount = 0,
        sessionId = "late-session",
    })
    local text = statusline()
    check(text:find("后到模型", 1, true) ~= nil, "后到的快照补上模型")
    check(text:find("生成中", 1, true) ~= nil, "快照 isStreaming=false 不退回空闲")
    check(text:find("空闲", 1, true) == nil, "不会显示空闲")
    check(vim.b[api.nvim_win_get_buf(prompt_win())].piSessionId == "late-session", "后到的快照补上会话标识")
end

-- thinking_level_changed 先到、首次快照后到：保留事件的新级别，补模型并按 isStreaming 定状态
local function check_thinking_before_snapshot()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 110)
    vim.wait(40)
    event(job, { type = "thinking_level_changed", level = "high", thinkingLevel = "high" })
    check(statusline():find("思考 high", 1, true) ~= nil, "思考事件先到立即显示")
    answer(job, "get_state", {
        model = { name = "思考后模型", id = "t" }, thinkingLevel = "low", isStreaming = true, messageCount = 1,
    })
    local text = statusline()
    check(text:find("思考 high", 1, true) ~= nil and text:find("思考 low", 1, true) == nil, "快照不覆盖更新的思考级别")
    check(text:find("思考后模型", 1, true) ~= nil, "快照仍补模型")
    check(text:find("生成中", 1, true) ~= nil, "首次快照 isStreaming=true 显示生成中")
    check(text:find("读取状态", 1, true) == nil, "不会卡在读取状态")
end

-- 思考变化不应阻止 started 确认推进运行阶段
local function check_thinking_then_started()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 110)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    check(statusline():find("等待输入", 1, true) ~= nil, "初始为等待输入")
    harness_submit("思考后开始")
    event(job, { type = "thinking_level_changed", level = "high", thinkingLevel = "high" })
    answer_prompt(job, { disposition = "started" })
    check(statusline():find("生成中", 1, true) ~= nil, "思考变化不阻止 started 进入生成中")
end

-- handled 没有 run：不显示生成中
local function check_handled()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    check(statusline():find("等待输入", 1, true) ~= nil, "初始为等待输入")
    harness_submit("交给扩展")
    answer_prompt(job, { disposition = "handled" })
    check(statusline():find("生成中", 1, true) == nil, "handled 不显示生成中")
    check(statusline():find("等待输入", 1, true) ~= nil, "handled 后仍是等待输入")
end

-- disposition=started 才进入生成中，settled 后回到等待输入
local function check_started()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    harness_submit("真的生成")
    answer_prompt(job, { disposition = "started" })
    check(statusline():find("生成中", 1, true) ~= nil, "started 进入生成中")
    event(job, { type = "agent_settled", aborted = false })
    check(statusline():find("等待输入", 1, true) ~= nil, "settled 后等待输入")
end

-- 拒绝：保持原状态，不回退成奇怪的值
local function check_rejected()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    harness_submit("被拒绝")
    local list = stub.of_type(S, job, "prompt")
    stub.stdout(S, job, record({
        id = list[#list].id, type = "response", command = "prompt", success = false, error = "agent is streaming",
    }))
    vim.wait(50)
    check(statusline():find("生成中", 1, true) == nil, "拒绝后不显示生成中")
    check(statusline():find("等待输入", 1, true) ~= nil, "拒绝后保持等待输入")
end

-- 已有任务仍在生成时再提交，仍然显示生成中
local function check_busy_running()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    event(job, { type = "agent_start" })
    harness_submit("排队一条")
    local list = stub.of_type(S, job, "prompt")
    stub.stdout(S, job, record({
        id = list[#list].id, type = "response", command = "prompt", success = true, data = { disposition = "queued" },
    }))
    vim.wait(50)
    check(statusline():find("生成中", 1, true) ~= nil, "已有任务仍在生成时保持生成中")
end

-- 中断写失败只结束中断请求，原提示继续等待自己的确认。
local function check_abort_write_failure()
    local job = reset()
    harness_submit("只执行一次")
    local send = vim.fn.chansend
    vim.fn.chansend = function() return 0 end
    vim.cmd("PiAbort")
    vim.fn.chansend = send
    vim.wait(50)
    api.nvim_feedkeys(api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)
    check(#stub.of_type(S, job, "prompt") == 1, "中断写失败后回车不重发在途提示")
    answer(job, "prompt", { disposition = "started" })
    check(api.nvim_get_current_line() == "", "原提示确认仍能清空草稿")
end

-- 写失败不应停留在生成中
local function check_write_fail()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    local real = vim.fn.chansend
    vim.fn.chansend = function() return 0 end
    harness_submit("写失败")
    vim.fn.chansend = real
    vim.wait(50)
    check(api.nvim_get_current_line() == "写失败", "写失败保留草稿")
    for _, win in ipairs(api.nvim_list_wins()) do
        local buf = api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == "pioutput" then
            local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
            check(not text:find("> 写失败", 1, true), "未写出的提示从对话中撤回")
        end
    end
    check(statusline():find("生成中", 1, true) == nil, "写失败不显示生成中")
    check(statusline():find("等待输入", 1, true) ~= nil, "写失败后仍是等待输入")
end

-- 超时（没有 agent_start）不应停留在生成中
local function check_timeout()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { messageCount = 1 })
    vim.g.pi_ack_timeout_ms = 200
    harness_submit("没有确认")
    vim.wait(1200, function() return statusline():find("生成中", 1, true) == nil end)
    check(statusline():find("生成中", 1, true) == nil, "超时且没有 agent_start 时不显示生成中")
    vim.g.pi_ack_timeout_ms = 60000
end

-- 窄窗仍可读，且不遮挡草稿、不改动其他窗口
local function check_narrow()
    local job = reset()
    local win = prompt_win()
    -- 先缩窗口再回状态，确保面板按 20 列重新排版
    api.nvim_win_set_width(win, 20)
    vim.wait(80)
    answer(job, "get_state", { model = { name = "一个很长很长的模型名称" }, thinkingLevel = "medium", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { tokens = 60000, contextWindow = 200000, percent = 30 } })
    local before_lines = api.nvim_buf_line_count(api.nvim_win_get_buf(win))
    local editor_win
    for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "" then editor_win = candidate end
    end
    local editor_status = vim.wo[editor_win].statusline
    local text = statusline()
    check(text:find("等待输入", 1, true) ~= nil, "窄窗仍保留运行状态")
    check(vim.fn.strdisplaywidth(text) <= 20, "窄窗状态栏不超宽")
    check(api.nvim_buf_line_count(api.nvim_win_get_buf(win)) == before_lines, "状态栏不占用草稿行")
    check(vim.wo[editor_win].statusline == editor_status, "不改动其他窗口的状态栏")
    check(vim.wo[win].winfixheight == true, "输入框保持固定高度")
end

-- 隐藏重开保留状态；滚动输出不影响状态栏
local function check_hidden_and_scroll()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { model = { name = "模型乙" }, thinkingLevel = "medium", messageCount = 1 })
    answer(job, "get_session_stats", { contextUsage = { percent = 42 } })
    local before = statusline()
    vim.cmd("PiHide")
    vim.cmd("PiChat")
    check(statusline() == before, "隐藏重开后状态不变")
    check(statusline():find("模型乙", 1, true) ~= nil, "重开后仍显示模型")

    -- 输出区滚到顶部后状态栏仍固定
    local view_win
    for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
        if vim.bo[api.nvim_win_get_buf(candidate)].filetype == "pioutput" then view_win = candidate end
    end
    if view_win then
        api.nvim_set_current_win(view_win)
        vim.fn.winrestview({ topline = 1 })
        vim.wait(40)
        check(statusline() == before, "滚动输出后状态栏不变")
        check(prompt_win() ~= nil, "滚动时输入框仍在")
    end
    job = job
end

-- 重启隔离：新进程状态从未知重新取，不残留旧数据
local function check_restart()
    local job = reset()
    api.nvim_win_set_width(prompt_win(), 100)
    vim.wait(40)
    answer(job, "get_state", { model = { name = "旧模型" }, thinkingLevel = "high", messageCount = 3 })
    answer(job, "get_session_stats", { contextUsage = { percent = 77 } })
    check(statusline():find("旧模型", 1, true) ~= nil, "重启前显示旧模型")
    stub.exit(S, job, 0)
    vim.wait(60)
    vim.cmd("PiChat")
    local next_job = #S.jobs
    stub.answer_history(S, next_job, {})
    vim.wait(40)
    check(statusline():find("读取状态", 1, true) ~= nil, "重启后回到未知状态")
    check(statusline():find("旧模型", 1, true) == nil, "重启后不残留旧模型")
    check(statusline():find("上下文", 1, true) == nil, "重启后不残留旧上下文")
end

local function run()
    check_initial()
    check_missing()
    check_segments()
    check_global_bar()
    check_states()
    check_stale_snapshot()
    check_stale_fields()
    check_initial_streaming()
    check_late_ack_no_regress()
    check_handled()
    check_started()
    check_snapshot_after_event()
    check_thinking_before_snapshot()
    check_thinking_then_started()
    check_rejected()
    check_busy_running()
    check_abort_write_failure()
    check_write_fail()
    check_timeout()
    check_narrow()
    check_hidden_and_scroll()
    check_restart()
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
