-- 扩展弹窗的浮窗：绘制标题、选项与占位，绑定键位，收起时保留已输入内容
local api = vim.api
local M = {}

local PLACEHOLDER_NS = api.nvim_create_namespace("neovimPiDialog")
local METHOD_TEXT = { select = "选择", confirm = "确认", input = "输入", editor = "编辑" }
local TEXT_METHODS = { input = true, editor = true }

--- 方法的中文名；队列的通知与浮窗标题共用。
---@param method string
---@return string
function M.method_text(method)
    return METHOD_TEXT[method] or "回应"
end

--- 输入类请求用普通缓冲区编辑，按键选择只用于选择与确认。
---@param method string
---@return boolean
local function is_text(method)
    return TEXT_METHODS[method] == true
end

--- 记下打开前的窗口、光标与草稿；答复后按它恢复焦点。
---@param session table
---@param request table
local function capture_origin(session, request)
    local origin = api.nvim_get_current_win()
    request.origin = origin
    request.prompt_win = session.prompt_win
    request.cursor = session.cursor
    -- 从提示框打开时直接记下窗口光标，不必等 WinLeave 的草稿保存
    local on_prompt = origin and session.prompt and api.nvim_win_is_valid(origin)
        and api.nvim_win_get_buf(origin) == session.prompt
    if on_prompt then request.cursor = api.nvim_win_get_cursor(origin) end
end

--- 输入框与编辑器的缓冲区内容：编辑器保留预填文字，输入框从空行开始。
---@param request table
---@return string[]
local function content_lines(request)
    if request.lines then return request.lines end
    if request.method == "editor" then
        local prefill = type(request.prefill) == "string" and request.prefill or ""
        if prefill == "" then return { "" } end
        return vim.split(prefill, "\n", { plain = true })
    end
    return { "" }
end

--- 弹窗缓冲区不接受内嵌换行：标题与选项先拆成多行，非字符串先转成文本。
---@param value any
---@return string[]
local function text_lines(value)
    local text = type(value) == "string" and value or (value ~= nil and tostring(value) or "")
    return vim.split(text, "\n", { plain = true })
end

--- 选择与确认的正文：标题、消息、选项与键位提示。
---@param request table
---@return string[] lines
---@return table option_rows 每个选项首行的行号
local function dialog_lines(request)
    local lines = {}
    local option_rows = {}
    for _, line in ipairs(text_lines(request.title)) do lines[#lines + 1] = line end
    if request.method == "confirm" then
        if type(request.message) == "string" and request.message ~= "" then
            lines[#lines + 1] = ""
            for _, line in ipairs(text_lines(request.message)) do lines[#lines + 1] = line end
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "y 确认 · n 拒绝 · q 取消"
        return lines, option_rows
    end
    lines[#lines + 1] = ""
    for index, option in ipairs(request.options) do
        local parts = text_lines(option)
        lines[#lines + 1] = ("%d. %s"):format(index, parts[1])
        option_rows[index] = #lines
        for part = 2, #parts do lines[#lines + 1] = parts[part] end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "j/k 移动 · 回车确认 · q 取消"
    return lines, option_rows
end

--- 浮窗尺寸：按内容宽度居中，编辑类限宽，高度按行数限高。
---@param request table
---@param lines string[]
---@return integer width
---@return integer height
local function geometry(request, lines)
    local width = 20
    for _, line in ipairs(lines) do
        width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
    end
    if is_text(request.method) then width = math.min(width, 60) end
    width = math.max(1, math.min(width, vim.o.columns - 4))
    local height
    if request.method == "input" then
        height = 1
    elseif request.method == "editor" then
        height = math.max(3, math.min(#lines, 12))
    else
        height = #lines
    end
    height = math.max(1, math.min(height, vim.o.lines - 4))
    return width, height
end

--- 空输入框的占位文字：overlay 垫在空白行上，用户开始输入即撤掉。
---@param request table
---@param buf integer
---@param lines string[]
local function show_placeholder(request, buf, lines)
    if request.method ~= "input" then return end
    local placeholder = type(request.placeholder) == "string" and request.placeholder or ""
    if placeholder == "" then return end
    for _, line in ipairs(lines) do
        if line ~= "" then return end
    end
    vim.b[buf].pi_placeholder = placeholder
    local mark = api.nvim_buf_set_extmark(buf, PLACEHOLDER_NS, 0, 0, {
        virt_text = { { placeholder, "Comment" } },
        virt_text_pos = "overlay",
    })
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        buffer = buf,
        once = true,
        callback = function() pcall(api.nvim_buf_del_extmark, buf, PLACEHOLDER_NS, mark) end,
    })
end

--- 用户关窗或擦除缓冲区时交给队列判定；队列自己收起的那次不再算取消。
---@param request table
---@param buf integer
---@param handlers table
local function watch_close(request, buf, handlers)
    local listener
    local function closed(event)
        if event.event ~= "WinClosed" then pcall(api.nvim_del_autocmd, listener) end
        if request.buf ~= buf then return end
        -- 外部已接管关窗或换缓冲区，队列只负责取消，不再删除正在擦除的缓冲区。
        request.win, request.buf = nil, nil
        handlers.closed()
    end
    listener = api.nvim_create_autocmd("WinClosed", {
        pattern = tostring(request.win),
        once = true,
        callback = closed,
    })
    api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
        buffer = buf,
        once = true,
        callback = closed,
    })
end

--- 键位：文本类提交与取消，选择类移动与直选，确认类 y/n；出口只有两个。
---@param request table
---@param buf integer
---@param handlers table
local function bind(request, buf, handlers)
    local function map(mode, lhs, callback)
        vim.keymap.set(mode, lhs, function()
            if request.buf == buf then callback() end
        end, { buffer = buf, silent = true, nowait = true })
    end
    local function choose(index)
        local value = request.options[index]
        if value == nil then return end
        handlers.answer({ value = value })
    end
    if is_text(request.method) then
        local function submit()
            if not api.nvim_buf_is_valid(buf) then return end
            local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
            handlers.answer({ value = table.concat(lines, "\n") })
        end
        local function cancel() handlers.cancel() end
        map("n", "<C-s>", submit)
        map("n", "<C-c>", cancel)
        map("n", "<Esc>", cancel)
        map("i", "<C-s>", submit)
        map("i", "<C-c>", cancel)
        -- 单行输入：回车提交；多行编辑：回车照常换行，只有 Ctrl+S 提交
        if request.method == "input" then
            map("n", "<CR>", submit)
            map("i", "<CR>", submit)
        end
        return
    end
    map("n", "q", function() handlers.cancel() end)
    map("n", "<Esc>", function() handlers.cancel() end)
    if request.method == "confirm" then
        map("n", "y", function() handlers.answer({ confirmed = true }) end)
        map("n", "n", function() handlers.answer({ confirmed = false }) end)
        map("n", "<CR>", function() handlers.answer({ confirmed = true }) end)
        return
    end
    map("n", "<CR>", function() choose(request.index or 1) end)
    local function move(step)
        local count = math.max(#request.options, 1)
        request.index = math.max(1, math.min((request.index or 1) + step, count))
        -- 多行选项占多个行号，光标按当前选项的首行定位
        local row = request.option_rows and request.option_rows[request.index]
        if row then pcall(api.nvim_win_set_cursor, request.win, { row, 0 }) end
    end
    map("n", "j", function() move(1) end)
    map("n", "<Down>", function() move(1) end)
    map("n", "k", function() move(-1) end)
    map("n", "<Up>", function() move(-1) end)
    for index = 1, math.min(#request.options, 9) do
        map("n", tostring(index), function() choose(index) end)
    end
end

--- 浮窗外观：标题、位置与页脚；选择与确认只读，输入与编辑可写。
---@param request table
---@param width integer
---@param height integer
---@return table config
local function window_config(request, width, height)
    local config = {
        relative = "editor",
        width = width,
        height = height,
        row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1),
        col = math.max(1, math.floor((vim.o.columns - width) / 2)),
        style = "minimal",
        border = "rounded",
        title = M.method_text(request.method),
        title_pos = "center",
    }
    if not is_text(request.method) then return config end
    if type(request.title) == "string" and request.title ~= "" then config.title = request.title end
    config.footer = { {
        request.method == "input" and "i 输入 · 回车确认 · Esc 取消"
            or "回车换行 · Ctrl+S 提交 · Esc 取消",
        "Comment",
    } }
    config.footer_pos = "center"
    return config
end

--- 显示一个请求；handlers 是队列给出的答复、取消与关窗出口。
---@param session table
---@param request table
---@param handlers { answer: fun(payload: table), cancel: fun(), closed: fun() }
---@return table request
function M.present(session, request, handlers)
    capture_origin(session, request)
    local editable = is_text(request.method)
    local lines, option_rows
    if editable then
        lines = content_lines(request)
    else
        lines, option_rows = dialog_lines(request)
    end
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    if editable then
        vim.bo[buf].filetype = request.method == "input" and "piinput" or "pieditor"
    else
        vim.bo[buf].filetype = "pidialog"
    end
    vim.b[buf].pi_dialog_method = request.method
    -- 命令按缓冲区所在项目找会话，弹窗属于发起请求的那个项目
    vim.b[buf].piRoot = session.root
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    -- 选择与确认只读，输入与编辑直接用 Vim 改
    vim.bo[buf].modifiable = editable
    local width, height = geometry(request, lines)
    request.buf = buf
    request.option_rows = option_rows
    request.win = api.nvim_open_win(buf, true, window_config(request, width, height))
    bind(request, buf, handlers)
    if editable then
        show_placeholder(request, buf, lines)
    end
    watch_close(request, buf, handlers)
    local row, col = 1, 0
    if request.method == "editor" then
        row = math.max(#lines, 1)
        col = #lines[#lines]
    end
    pcall(api.nvim_win_set_cursor, request.win, { row, col })
    return request
end

--- 关掉浮窗；编辑类请求保留用户已输入的内容，重新打开接着编辑。
---@param request table
---@param preserve boolean 收起后仍可继续编辑
function M.close(request, preserve)
    local win, buf = request.win, request.buf
    request.win, request.buf = nil, nil
    if preserve and is_text(request.method) and buf and api.nvim_buf_is_loaded(buf) then
        request.lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    end
    if win and api.nvim_win_is_valid(win) then pcall(api.nvim_win_close, win, true) end
    -- 缓冲区已经在被擦除时不重复删除，否则会打断 BufWipeout
    if buf and api.nvim_buf_is_valid(buf) and vim.fn.bufloaded(buf) == 1 then
        pcall(api.nvim_buf_delete, buf, { force = true })
    end
end

--- 焦点、光标回到打开前的位置；放在按键处理之后执行，插入模式收尾不会盖掉它。
---@param session table
---@param request table
function M.restore_focus(session, request)
    local origin = request.origin
    if not origin or not api.nvim_win_is_valid(origin) then return end
    if api.nvim_win_get_tabpage(origin) ~= api.nvim_get_current_tabpage() then return end
    api.nvim_set_current_win(origin)
    if request.cursor and request.prompt_win and api.nvim_win_is_valid(request.prompt_win)
        and api.nvim_win_get_buf(request.prompt_win) == session.prompt then
        pcall(api.nvim_win_set_cursor, request.prompt_win, request.cursor)
    end
end

return M
