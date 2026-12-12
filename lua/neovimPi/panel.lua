local api = vim.api
local M = {}

local function window(buf)
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local win = vim.fn.bufwinid(buf)
    if win > 0 then return win end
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

local function create_view(session)
    local buf = api.nvim_create_buf(false, true)
    session.view = buf
    session.entries = {}
    session.streaming = nil
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "pioutput"
    vim.bo[buf].modifiable = false
    vim.b[buf].piRoot = session.root
    return buf
end

local function create_prompt(session, on_submit)
    local buf = api.nvim_create_buf(false, true)
    session.prompt = buf
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "piprompt"
    vim.b[buf].piRoot = session.root
    vim.keymap.set("i", "<CR>", function()
        on_submit(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    end, { buffer = buf })
    vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf })
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        buffer = buf,
        callback = function() resize(session) end,
    })
    return buf
end

local function show_prompt(session)
    vim.cmd("belowright 3split")
    api.nvim_win_set_buf(0, session.prompt)
    configure(0)
    vim.wo.statusline = " Pi ▸ 输入  %=%l:%c "
    vim.wo.winfixheight = true
    resize(session)
end

--- 显示当前项目的面板：上方输出区，下方唯一的提示输入框。
---@param on_submit fun(text: string) 提交草稿
function M.show(session, on_submit)
    local prompt, view = window(session.prompt), window(session.view)
    if prompt and view then
        api.nvim_set_current_win(prompt)
        return
    end
    if prompt or view then M.hide(session) end
    session.open = true
    session.origin = api.nvim_get_current_win()
    if not session.view or not api.nvim_buf_is_valid(session.view) then create_view(session) end
    if not session.prompt or not api.nvim_buf_is_valid(session.prompt) then
        create_prompt(session, on_submit)
    end
    local width = math.min(session.width or math.floor(vim.o.columns * 0.4), vim.o.columns - 2)
    vim.cmd("botright " .. width .. "vsplit")
    api.nvim_win_set_buf(0, session.view)
    configure(0)
    vim.wo.wrap = true
    vim.wo.statusline = " Pi · " .. (vim.fn.fnamemodify(session.root, ":t"):gsub("%%", "%%%%")) .. "  %=%l:%c "
    show_prompt(session)
end

function M.visible(session)
    return window(session.view) or window(session.prompt)
end

local function close_window(win)
    if #api.nvim_tabpage_list_wins(0) == 1 then
        api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
        return
    end
    api.nvim_win_hide(win)
end

--- 收起面板，保留进程、草稿和宽度。
function M.hide(session)
    session.open = false
    local view, prompt = window(session.view), window(session.prompt)
    if view then session.width = api.nvim_win_get_width(view) end
    for _, win in pairs({ prompt, view }) do
        if win then close_window(win) end
    end
    if session.origin and api.nvim_win_is_valid(session.origin) and
        api.nvim_win_get_tabpage(session.origin) == api.nvim_get_current_tabpage() then
        api.nvim_set_current_win(session.origin)
    end
end

return M
