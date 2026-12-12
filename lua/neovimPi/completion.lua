local api = vim.api
local M = {}

local function cancel(session)
    local query = session.query
    session.query = nil
    if query and query.channel then pcall(vim.fn.chanclose, query.channel) end
end

local request

local function retry(session, query)
    if query.retries <= 0 or not session.job then return cancel(session) end
    query.retries = query.retries - 1
    query.reply = ""
    vim.defer_fn(function() request(session, query) end, 100)
end

local function show(session, query, data)
    if session.query ~= query then return end
    query.reply = query.reply .. table.concat(data, "\n")
    if not query.reply:find("\n", 1, true) then return end
    if query.reply == "null\n" then return retry(session, query) end
    cancel(session)
    if api.nvim_get_current_buf() ~= query.buf or vim.fn.mode() ~= "i" then return end
    if vim.fn.line(".") ~= query.row or vim.fn.col(".") ~= query.col then return end
    if api.nvim_buf_get_changedtick(query.buf) ~= query.tick then return end
    local ok, items = pcall(vim.json.decode, query.reply)
    if ok and type(items) == "table" and #items > 0 then
        vim.fn.complete(query.col - #query.prefix, items)
    end
end

request = function(session, query)
    if session.query ~= query then return end
    -- pi 首次启动时，扩展可能还没有建立套接字。
    if not vim.uv.fs_stat(session.socket) then return retry(session, query) end
    local ok, channel = pcall(vim.fn.sockconnect, "pipe", session.socket, {
        on_data = function(_, data) show(session, query, data) end,
    })
    if not ok or channel <= 0 then return retry(session, query) end
    query.channel = channel
    local sent, count = pcall(vim.fn.chansend, channel, vim.json.encode({prefix = query.prefix}) .. "\n")
    if not sent or count == 0 then cancel(session) end
end

local function update(session)
    cancel(session)
    if vim.fn.mode() ~= "i" or vim.fn.complete_info().selected >= 0 then return end
    local col = vim.fn.col(".")
    local before = api.nvim_get_current_line():sub(1, col - 1)
    local prefix = (" " .. before):match('%s(@"[^"]*)$') or (" " .. before):match("%s(@%S*)$")
    if vim.fn.line(".") == 1 then prefix = prefix or before:match("^%s*(/%S*)$") end
    if not prefix then return end
    local query = { buf = session.prompt, row = vim.fn.line("."), col = col, prefix = prefix, reply = "", retries = 40,
        tick = api.nvim_buf_get_changedtick(session.prompt) }
    session.query = query
    vim.defer_fn(function() request(session, query) end, 50)
end

local function accept()
    if vim.fn.pumvisible() == 0 then return "<Tab>" end
    return vim.fn.complete_info().selected == -1 and "<C-n><C-y>" or "<C-y>"
end

function M.attach(session)
    local buf = session.prompt
    vim.bo[buf].completeopt = "menuone,noinsert,noselect"
    vim.keymap.set("i", "<Tab>", accept, { buffer = buf, expr = true })
    api.nvim_create_autocmd({"TextChangedI", "TextChangedP"}, {
        buffer = buf, callback = function() update(session) end,
    })
    api.nvim_create_autocmd({"InsertLeave", "BufLeave", "BufUnload"}, {
        buffer = buf, callback = function() cancel(session) end,
    })
end

return M
