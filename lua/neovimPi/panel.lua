local api = vim.api
local M = {}

local function window(buf)
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local win = vim.fn.bufwinid(buf)
    if win > 0 then return win end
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

local function forward(session, key)
    if session.job then vim.fn.chansend(session.job, key) end
end

local function configure(win)
    local opts = vim.wo[win]
    opts.number = false
    opts.relativenumber = false
    opts.signcolumn = "no"
    opts.foldcolumn = "0"
end

local function show_prompt(session)
    vim.cmd("belowright 3split")
    api.nvim_win_set_buf(0, session.prompt)
    configure(0)
    vim.wo.statusline = " Pi ▸ 输入  %=%l:%c "
    vim.wo.winfixheight = true
    resize(session)
end

local create_prompt

local function restore_prompt(session, buf, lines, cursor)
    if not session.open or session.prompt ~= buf or window(buf) then return end
    local view = window(session.view)
    if not view or vim.v.exiting ~= vim.NIL then return end
    if not api.nvim_buf_is_loaded(buf) then
        create_prompt(session)
        api.nvim_buf_set_lines(session.prompt, 0, -1, false, lines)
    end
    api.nvim_set_current_win(view)
    show_prompt(session)
    if cursor then api.nvim_win_set_cursor(0, cursor) end
end

local function protect_prompt(session, buf)
    if not session.open then return end
    local win = window(buf)
    local cursor = win and api.nvim_win_get_cursor(win)
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.schedule(function() restore_prompt(session, buf, lines, cursor) end)
end

create_prompt = function(session)
    local buf = api.nvim_create_buf(false, true)
    session.prompt = buf
    vim.bo[buf].bufhidden = "hide"
    vim.b[buf].completion = false
    vim.bo[buf].filetype = "piprompt"
    vim.bo[buf].undofile = false
    require("neovimPi.completion").attach(session)
    vim.b[buf].piRoot = session.root
    api.nvim_create_autocmd("BufWinLeave", {
        buffer = buf, callback = function() protect_prompt(session, buf) end,
    })
    vim.keymap.set("i", "<CR>", function()
        if vim.fn.pumvisible() == 1 and vim.fn.complete_info().selected >= 0 then
            api.nvim_feedkeys(api.nvim_replace_termcodes("<C-y>", true, false, true), "n", false)
            return
        end
        require("neovimPi.bridge").send(session)
    end, { buffer = buf })
    vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf })
    vim.keymap.set("i", "<C-c>", function() forward(session, "\027") end, { buffer = buf })
    api.nvim_create_autocmd({"TextChanged", "TextChangedI"}, {
        buffer = buf, callback = function() resize(session) end,
    })
end

function M.visible(session)
    return window(session.view) or window(session.prompt)
end

function M.hide(session)
    session.open = false
    local view, prompt = window(session.view), window(session.prompt)
    if view then session.width = api.nvim_win_get_width(view) end
    for _, win in pairs({prompt, view}) do
        if #api.nvim_tabpage_list_wins(0) == 1 then
            api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
        else
            api.nvim_win_hide(win)
        end
    end
    if session.origin and api.nvim_win_is_valid(session.origin) and
        api.nvim_win_get_tabpage(session.origin) == api.nvim_get_current_tabpage() then
        api.nvim_set_current_win(session.origin)
    end
end

local function create_view(session)
    session.view = api.nvim_create_buf(false, false)
    vim.b[session.view].piRoot = session.root
    -- 在输出窗口操作启动确认和菜单，按键直接发给 pi。
    local keys = { ["<Up>"] = "\027[A", ["<Down>"] = "\027[B", ["<CR>"] = "\r", ["<Esc>"] = "\027" }
    for lhs, key in pairs(keys) do
        vim.keymap.set("n", lhs, function() forward(session, key) end, { buffer = session.view })
    end
end

function M.show(session, start)
    local prompt, view = window(session.prompt), window(session.view)
    if prompt and view then
        api.nvim_set_current_win(prompt)
        return
    end
    if prompt or view then M.hide(session) end
    session.open = true
    session.origin = api.nvim_get_current_win()
    if not session.prompt or not api.nvim_buf_is_valid(session.prompt) then create_prompt(session) end
    if not session.job then create_view(session) end
    local width = math.min(session.width or math.floor(vim.o.columns * 0.4), vim.o.columns - 2)
    vim.cmd("botright " .. width .. "vsplit")
    api.nvim_win_set_buf(0, session.view)
    configure(0)
    if not session.job then start(session) end
    vim.bo[session.view].bufhidden = "hide"
    show_prompt(session)
end

return M
