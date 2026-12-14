local api = vim.api
local config = require("neovimPi.config")
local M = {}

-- 边线只占一格：rails 画上下横线，rounded 再补四角；两侧在分屏窗口里不可画
local RULE = "─"
local EDGE = {
    rails = { top_left = "", top_right = "", bottom_left = "", bottom_right = "" },
    rounded = { top_left = "╭", top_right = "╮", bottom_left = "╰", bottom_right = "╯" },
}

--- 当前风格的边线；非法值按 rails 处理。
---@return table
local function edge()
    return EDGE[config.get().style] or EDGE.rails
end

--- 状态栏里的文字：百分号是状态栏转义符，正文里的要加倍。
---@param text string|nil
---@return string
local function escape(text)
    return (tostring(text or ""):gsub("%%", "%%%%"))
end

--- 顶部边线：横线与标签，右端交给填充字符补成整行；rounded 补右上角。
---@param label string 纯文本标签
---@param group string 标签的主题组
---@return string
local function top_edge(label, group)
    local shape = edge()
    local right = shape.top_right ~= "" and ("%=%#PiBorder#" .. shape.top_right .. "%*") or ""
    return "%#PiBorder#" .. shape.top_left .. RULE .. "%*%#" .. group .. "#" .. escape(" " .. label .. " ") .. "%*" .. right
end

--- 一行同时放标签与状态：全局状态栏不会画进窗口时，状态只能写在顶栏里。
---@param label string|nil 纯文本标签，nil 表示让位给状态
---@param group string|nil 标签的主题组
---@param pieces { text: string, group: string }[]
---@return string
local function shared_edge(label, group, pieces)
    local shape = edge()
    local out = { "%#PiBorder#" .. shape.top_left .. RULE .. "%*" }
    if label and group then
        out[#out + 1] = ("%%#%s#%s%%*"):format(group, escape(" " .. label .. " "))
        out[#out + 1] = "%#PiBorder#" .. RULE .. "%*"
    end
    for _, piece in ipairs(pieces) do
        out[#out + 1] = ("%%#%s#%s%%*"):format(piece.group, escape(piece.text))
    end
    out[#out + 1] = "%#PiBorder# %*"
    if shape.top_right ~= "" then
        out[#out + 1] = "%=%#PiBorder#" .. shape.top_right .. "%*"
    end
    return table.concat(out)
end

--- 窗口自己的状态栏会不会被画出来：全局状态栏（3）与不画状态栏（0）都不算。
---@return boolean
local function own_statusline()
    local laststatus = vim.o.laststatus
    return laststatus ~= 0 and laststatus ~= 3
end

-- 面板写下的窗口局部选项：值还是自己写的那个才允许改写或收回。
-- 全局状态栏下局部 statusline 由用户的状态栏插件按 100ms 刷新，覆盖它就是抢别人的底栏。
local OWNED = { statusline = {}, winbar = {} }

--- 当前窗口局部选项的值。
---@param name string
---@param win integer
---@return string
local function option_value(name, win)
    return api.nvim_get_option_value(name, { scope = "local", win = win })
end

--- 写下面板自己的局部选项并登记。
---@param name string
---@param win integer
---@param value string
local function take_option(name, win, value)
    if option_value(name, win) ~= value then vim.wo[win][name] = value end
    OWNED[name][win] = value
end

--- 收回面板写下的局部选项：值已被第三方改写时原样保留。
---@param name string
---@param win integer
local function release_option(name, win)
    local value = OWNED[name][win]
    OWNED[name][win] = nil
    if not value or not api.nvim_win_is_valid(win) then return end
    if option_value(name, win) == value then vim.wo[win][name] = "" end
end

--- 底部边线：状态片段已含图标、空格与分隔符，右侧留一格再接圆角。
---@param pieces { text: string, group: string }[]
---@return string
local function bottom_edge(pieces)
    local shape = edge()
    local out = { "%#PiBorder#" .. shape.bottom_left .. RULE .. "%*" }
    for _, piece in ipairs(pieces) do
        out[#out + 1] = ("%%#%s#%s%%*"):format(piece.group, escape(piece.text))
    end
    out[#out + 1] = "%#PiBorder# %*"
    if shape.bottom_right ~= "" then
        out[#out + 1] = "%=%#PiBorder#" .. shape.bottom_right .. "%*"
    end
    return table.concat(out)
end

--- 边线占去的列数：左端横线加圆角、右端留一格，圆角样式再加右下角。
---@return integer
local function edge_width()
    local shape = edge()
    local left = vim.fn.strdisplaywidth(shape.bottom_left .. RULE)
    local right = shape.bottom_right ~= "" and vim.fn.strdisplaywidth(shape.bottom_right) or 0
    return left + 1 + right
end

--- 把窗口的填充字符换成横线，保留该窗口已有的其它项；只影响这个窗口。
---@param win integer
---@param with_status boolean 窗口自己画状态栏时连状态栏一起换
local function rail_fillchars(win, with_status)
    local order, items = {}, {}
    local function absorb(text)
        for entry in tostring(text or ""):gmatch("[^,]+") do
            local key, value = entry:match("^([%w]+):(.*)$")
            if key then
                if not items[key] then order[#order + 1] = key end
                items[key] = value
            end
        end
    end
    absorb(vim.o.fillchars)
    absorb(vim.wo[win].fillchars)
    -- 不再画状态栏时，自己写过的状态栏横线随之收走，顶栏始终要横线补满
    for _, key in ipairs({ "stl", "stlnc" }) do
        if not with_status and items[key] == RULE then items[key] = nil end
    end
    for _, key in ipairs({ "stl", "stlnc", "wbr" }) do
        if with_status or key == "wbr" then
            if not items[key] then order[#order + 1] = key end
            items[key] = RULE
        end
    end
    local pieces = {}
    for _, key in ipairs(order) do
        if items[key] then pieces[#pieces + 1] = key .. ":" .. items[key] end
    end
    vim.wo[win].fillchars = table.concat(pieces, ",")
end

local function window(buf)
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local win = vim.fn.bufwinid(buf)
    if win > 0 then return win end
end

--- 缓冲区在整个编辑器里的窗口：面板可能开在别的标签页，按标签页逐个找。
---@param buf integer|nil
---@return integer|nil
local function window_anywhere(buf)
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    for _, tab in ipairs(api.nvim_list_tabpages()) do
        for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
            if api.nvim_win_get_buf(win) == buf then return win end
        end
    end
end

local function configure(win)
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].foldcolumn = "0"
end

local function resize(session)
    local win = window(session.prompt)
    if not win then return end
    local lines = api.nvim_buf_line_count(session.prompt)
    local height = math.min(10, math.max(3, lines), math.floor(vim.o.lines / 2))
    if api.nvim_win_get_height(win) ~= height then
        api.nvim_win_set_height(win, height)
    end
end

--- 草稿与光标另存一份，输入框被关闭、删除或擦除后仍可还原。
local function save_draft(session)
    local buf = session.prompt
    if not buf or not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) then return end
    if vim.bo[buf].filetype ~= "piprompt" then return end
    session.draft = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    local win = window(buf)
    if win then session.cursor = api.nvim_win_get_cursor(win) end
end

--- 把光标放回上次位置，行长变化时贴到行尾。
local function place_cursor(session, win)
    local cursor = session.cursor
    if not cursor then return end
    local count = api.nvim_buf_line_count(session.prompt)
    local row = math.min(math.max(cursor[1], 1), count)
    local text = api.nvim_buf_get_lines(session.prompt, row - 1, row, false)[1] or ""
    api.nvim_win_set_cursor(win, { row, math.min(math.max(cursor[2], 0), #text) })
end

local lost -- 输入框消失后的恢复
local attach -- 给提示缓冲区装按键与监听

-- v:exiting 在退出前是 null，退出时是退出码；正常退出的 0 同样算退出
---@param value any 省略时读 v:exiting
---@return boolean
function M.exiting(value)
    local current = value
    if current == nil then current = vim.v.exiting end
    return current ~= nil and current ~= vim.NIL
end

--- 是否应该恢复输入框：面板可见、不在退出流程、也不在恢复中。
---@param session table
---@param value any 省略时读 v:exiting
---@return boolean
function M.wants_restore(session, value)
    return session.open == true and not session.restoring and not M.exiting(value)
end

--- 新建提示缓冲区，沿用已保存的草稿；旧的无窗口缓冲区一并丢弃。
local function new_prompt(session)
    local old = session.prompt
    session.prompt = nil
    if old and api.nvim_buf_is_valid(old) and vim.fn.bufwinid(old) < 0 then
        api.nvim_buf_delete(old, { force = true })
    end
    local buf = api.nvim_create_buf(false, true)
    attach(session, buf)
    if session.draft and session.draft ~= "" then
        api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(session.draft, "\n", { plain = true }))
    end
    return buf
end

attach = function(session, buf)
    session.prompt = buf
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "piprompt"
    vim.b[buf].piRoot = session.root
    -- 统一候选接口 + 原生 omnifunc；不覆盖任何补全按键
    require("neovimPi.candidates").register(buf, session)
    vim.keymap.set("i", "<CR>", function()
        local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        if session.on_submit then session.on_submit(text) end
    end, { buffer = buf })
    vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf })
    vim.keymap.set({ "i", "n" }, "<C-c>", function()
        if session.on_abort then session.on_abort() end
    end, { buffer = buf })
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        buffer = buf,
        callback = function()
            resize(session)
            save_draft(session)
        end,
    })
    -- 光标在离开窗口或缓冲区前也会变，不能只靠 CursorMoved 的时机
    api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "WinLeave", "BufLeave", "InsertLeave" }, {
        buffer = buf,
        callback = function() save_draft(session) end,
    })
    api.nvim_create_autocmd({ "BufUnload", "BufDelete", "BufWipeout" }, {
        buffer = buf,
        callback = function()
            require("neovimPi.candidates").unregister(buf)
            lost(session, buf)
        end,
    })
end

lost = function(session, buf)
    if session.prompt == buf then
        save_draft(session)
        session.prompt = nil
    end
    -- 恢复过程自己删旧缓冲区时不再排队，避免重复重建
    if not M.wants_restore(session) then return end
    vim.schedule(function() M.restore(session) end)
end

-- 窗口被单独关闭时没有缓冲区事件，按窗口编号监听一次
local function watch(session, win)
    api.nvim_create_autocmd("WinClosed", {
        pattern = tostring(win),
        once = true,
        callback = function()
            if session.prompt_win ~= win then return end
            session.prompt_win = nil
            save_draft(session)
            if not M.wants_restore(session) then return end
            vim.schedule(function() M.restore(session) end)
        end,
    })
end

--- 把草稿与光标放回唯一一个输入框。
local function build_prompt(session)
    local view = window(session.view)
    local buf = session.prompt
    if not buf or not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf)
        or vim.bo[buf].filetype ~= "piprompt" then
        buf = new_prompt(session)
    end
    local win = session.prompt_win
    if not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then
        api.nvim_set_current_win(view)
        vim.cmd("belowright 3split")
        win = api.nvim_get_current_win()
    end
    session.prompt_win = win
    api.nvim_win_set_buf(win, buf)
    configure(win)
    vim.wo[win].winfixheight = true
    api.nvim_set_current_win(win)
    place_cursor(session, win)
    resize(session)
    M.update_status(session)
end

--- 只恢复一个输入框，保留草稿与光标；面板不在屏幕上时不重建。
function M.restore(session)
    if not M.wants_restore(session) then return end
    if window(session.prompt) or not window(session.view) then return end
    session.restoring = true
    local ok, err = pcall(build_prompt, session)
    session.restoring = nil
    if not ok then vim.notify("pi: 恢复输入框失败：" .. tostring(err), vim.log.levels.ERROR) end
end

-- 输出区里用原生键折叠过程：回车、Tab 与鼠标单击折叠光标所在那一层
local function bind_folds(session, buf)
    local transcript = require("neovimPi.transcript")
    local function toggle()
        local row = api.nvim_win_get_cursor(0)[1]
        transcript.toggle(session, row)
    end
    vim.keymap.set("n", "<CR>", toggle, { buffer = buf, silent = true, desc = "pi: 展开/收起过程" })
    vim.keymap.set("n", "<Tab>", toggle, { buffer = buf, silent = true, desc = "pi: 展开/收起过程" })
    -- 单击松开时折叠；拖动选择时模式已是 Visual，原生处理不受影响
    vim.keymap.set("n", "<LeftRelease>", function()
        if api.nvim_get_mode().mode ~= "n" then return end
        toggle()
    end, { buffer = buf, silent = true, desc = "pi: 点击展开/收起过程" })
end

local function create_view(session)
    local buf = api.nvim_create_buf(false, true)
    session.view = buf
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "pioutput"
    vim.bo[buf].modifiable = false
    vim.b[buf].piRoot = session.root
    bind_folds(session, buf)
    return buf
end

local function show_prompt(session)
    local view = window(session.view)
    if view then api.nvim_set_current_win(view) end
    vim.cmd("belowright 3split")
    local win = api.nvim_get_current_win()
    session.prompt_win = win
    api.nvim_win_set_buf(win, session.prompt)
    configure(win)
    vim.wo[win].winfixheight = true
    watch(session, win)
    place_cursor(session, win)
    resize(session)
end

--- 监听输出区宽度变化并重排；关闭窗口时释放监听，反复开关不会累积。
local function watch_view(session, win)
    local transcript = require("neovimPi.transcript")
    if session.view_autocmds then
        pcall(api.nvim_del_autocmd, session.view_autocmds.resize)
        pcall(api.nvim_del_autocmd, session.view_autocmds.prompt)
        pcall(api.nvim_del_autocmd, session.view_autocmds.option)
        pcall(api.nvim_del_autocmd, session.view_autocmds.closed)
        session.view_autocmds = nil
    end
    -- 无 UI 的嵌入式环境不会触发 WinResized，回到面板时也按当前宽度重排一次
    local view_resize = api.nvim_create_autocmd({ "VimResized", "WinResized", "WinEnter", "BufEnter" }, {
        callback = function()
            if session.view_win ~= win or not api.nvim_win_is_valid(win) then return end
            pcall(transcript.reflow, session)
            pcall(M.update_status, session)
        end,
    })
    local prompt_resize = api.nvim_create_autocmd({ "VimResized", "WinResized", "WinEnter", "BufEnter" }, {
        callback = function()
            local prompt = window(session.prompt)
            if not prompt then return end
            pcall(M.update_status, session)
        end,
    })
    -- 用户或着色方案改了 laststatus，状态该在顶栏还是底栏要跟着走
    local option = api.nvim_create_autocmd("OptionSet", {
        pattern = "laststatus",
        callback = function()
            if session.view_win ~= win or not api.nvim_win_is_valid(win) then return end
            pcall(M.update_status, session)
        end,
    })
    local closed = api.nvim_create_autocmd("WinClosed", {
        pattern = tostring(win),
        once = true,
        callback = function()
            pcall(api.nvim_del_autocmd, prompt_resize)
            pcall(api.nvim_del_autocmd, option)
            if session.view_autocmds then
                pcall(api.nvim_del_autocmd, session.view_autocmds.resize)
                session.view_autocmds.resize = nil
            end
            if session.view_win == win then session.view_win = nil end
        end,
    })
    session.view_autocmds = { resize = view_resize, prompt = prompt_resize, option = option, closed = closed }
end

--- 输入框的边线与状态栏：风格、主题或宽度变化后重新调用。
--- 自己的状态栏会画出来时，状态放在底部边线；否则状态与标签一起写进顶栏。
---@param session table
---@param win integer
local function decorate_prompt(session, win)
    local status = require("neovimPi.status")
    local ui = require("neovimPi.ui")
    local icon = config.icon("user")
    local label = icon ~= "" and (icon .. " 输入") or "输入"
    -- 边线之外剩下的列
    local inside = math.max(6, api.nvim_win_get_width(win) - edge_width())
    local parts = ui.status_parts(session)
    if own_statusline() then
        vim.wo[win].winbar = top_edge(label, "PiPrompt")
        take_option("statusline", win, bottom_edge(status.segments(session.status, inside, parts)))
        rail_fillchars(win, true)
        return
    end
    -- 标签连同两侧空格、标签与状态之间的分隔各占几列
    local label_width = vim.fn.strdisplaywidth(label) + 2
    local gap = 1
    local limit, keep_label = status.shared_width(inside, label_width, gap, function(width)
        return status.field_count(session.status, width, parts)
    end)
    -- 标签只在不会逼着压缩真实字段时才留下
    if keep_label and status.compressed(session.status, limit, parts) then
        limit, keep_label = inside, false
    end
    local pieces = status.segments(session.status, limit, parts)
    vim.wo[win].winbar = shared_edge(keep_label and label or nil, "PiPrompt", pieces)
    -- 状态栏交回全局：全局底栏按当前窗口取值，用户的状态栏插件持有它，只收回自己写过的值
    release_option("statusline", win)
    rail_fillchars(win, false)
end

--- 输出区标题：项目名与扩展标题，阅读位置靠右；边线由输入框那条横线承担。
---@param session table
---@return string
local function view_title(session)
    local ui = require("neovimPi.ui")
    local pieces = { "%#PiMuted#" .. escape(" pi · " .. vim.fn.fnamemodify(session.root, ":t")) .. "%*" }
    local title = ui.title_text(session)
    if title then
        pieces[#pieces + 1] = "%#PiBorder# ▸ %*"
        pieces[#pieces + 1] = "%#PiAssistant#" .. escape(title) .. "%*"
    end
    pieces[#pieces + 1] = "%="
    pieces[#pieces + 1] = "%#PiMuted# %l:%c %*"
    return table.concat(pieces)
end

--- 输出区顶栏：项目名与扩展标题，按行内高亮摆好。
---@param session table
---@return string
local function view_bar(session)
    local ui = require("neovimPi.ui")
    local title = ui.title_text(session)
    if not title then return "" end
    local name = vim.fn.fnamemodify(session.root, ":t")
    return "%#PiMuted#" .. escape(" pi · " .. name) .. "%*"
        .. "%#PiBorder# ▸ %*%#PiAssistant#" .. escape(title) .. "%*"
end

--- 输出区标题：窗口自己画状态栏时挂在状态栏上；全局状态栏或隐藏状态栏时挂顶栏。
--- 全局底栏属于用户的状态栏插件，面板不往上写任何东西。
---@param session table
---@param win integer
local function decorate_view(session, win)
    if own_statusline() then
        take_option("statusline", win, view_title(session))
        release_option("winbar", win)
        return
    end
    release_option("statusline", win)
    local bar = view_bar(session)
    -- 没有标题时只收回自己写过的那一条，不碰别人的输出区顶栏
    if bar == "" then
        release_option("winbar", win)
        return
    end
    take_option("winbar", win, bar)
end

--- 把会话状态写进面板底部的边线；宽度不足时按优先级截断。
---@param session table
function M.update_status(session)
    local ui = require("neovimPi.ui")
    ui.refresh(session)
    local prompt = window(session.prompt)
    if prompt then decorate_prompt(session, prompt) end
    local view = window(session.view)
    if view then decorate_view(session, view) end
end

--- 显示当前项目的面板：上方输出区，下方唯一的提示输入框。
---@param on_submit fun(text: string) 提交草稿
---@param on_abort fun() 中断当前任务
function M.show(session, on_submit, on_abort)
    session.on_submit = on_submit
    session.on_abort = on_abort
    save_draft(session)
    local prompt, view = window(session.prompt), window(session.view)
    if prompt and view then
        session.open = true
        api.nvim_set_current_win(prompt)
        return
    end
    -- 面板可能已开在别的标签页：切到那一份，同项目不再开第二份窗口
    local elsewhere_prompt = window_anywhere(session.prompt)
    local elsewhere_view = window_anywhere(session.view)
    if elsewhere_prompt and elsewhere_view then
        session.open = true
        session.prompt_win, session.view_win = elsewhere_prompt, elsewhere_view
        api.nvim_set_current_win(elsewhere_prompt)
        M.update_status(session)
        return
    end
    if prompt or view or elsewhere_prompt or elsewhere_view then M.hide(session) end
    session.open = true
    session.origin = api.nvim_get_current_win()
    local recreate = not session.view or not api.nvim_buf_is_loaded(session.view)
    if recreate then create_view(session) end
    local prompt_buf = session.prompt
    if not prompt_buf or not api.nvim_buf_is_valid(prompt_buf) or not api.nvim_buf_is_loaded(prompt_buf)
        or vim.bo[prompt_buf].filetype ~= "piprompt" then
        new_prompt(session)
    end
    local width = math.min(session.width or math.floor(vim.o.columns * 0.4), vim.o.columns - 2)
    vim.cmd("botright " .. width .. "vsplit")
    api.nvim_win_set_buf(0, session.view)
    session.view_win = api.nvim_get_current_win()
    if recreate then require("neovimPi.transcript").redraw(session, 0) end
    watch_view(session, session.view_win)
    configure(0)
    vim.wo.wrap = true
    show_prompt(session)
    M.update_status(session)
end

function M.visible(session)
    return window(session.view) or window(session.prompt)
end

--- 面板在整个编辑器里可见时返回窗口：:PiHide、:PiToggle 与切项目都按它判断。
---@param session table
---@return integer|nil
function M.visible_anywhere(session)
    return window_anywhere(session.view) or window_anywhere(session.prompt)
end

local function close_window(win)
    if #api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win)) == 1 then
        api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
        return
    end
    api.nvim_win_hide(win)
end

--- 收起面板，保留进程、草稿、光标和宽度。
function M.hide(session)
    save_draft(session)
    -- 弹窗不跟着面板留在屏幕上，待处理请求等 :PiDialog 再打开
    local ok, dialog = pcall(require, "neovimPi.dialog")
    if ok then dialog.hide(session) end
    if session.view_autocmds then
        pcall(api.nvim_del_autocmd, session.view_autocmds.resize)
        pcall(api.nvim_del_autocmd, session.view_autocmds.prompt)
        pcall(api.nvim_del_autocmd, session.view_autocmds.option)
        pcall(api.nvim_del_autocmd, session.view_autocmds.closed)
        session.view_autocmds = nil
    end
    session.view_win = nil
    session.open = false
    -- 面板可能在别的标签页：那里也要收起，宽度从那里的输出区取
    local view, prompt = window_anywhere(session.view), window_anywhere(session.prompt)
    if view then session.width = api.nvim_win_get_width(view) end
    for _, win in pairs({ prompt, view }) do
        if win then close_window(win) end
    end
    -- 窗口编号不会复用：关掉的窗口不再登记
    for _, owned in pairs(OWNED) do
        for win in pairs(owned) do
            if not api.nvim_win_is_valid(win) then owned[win] = nil end
        end
    end
    session.prompt_win = nil
    if session.origin and api.nvim_win_is_valid(session.origin) and
        api.nvim_win_get_tabpage(session.origin) == api.nvim_get_current_tabpage() then
        api.nvim_set_current_win(session.origin)
    end
end

return M
