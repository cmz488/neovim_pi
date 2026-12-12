local api = vim.api
local panel = require("neovimPi.panel")
local piSession = require("neovimPi.session")
local sessions = {}
local M = {}

local function project()
    if vim.b.piRoot then return vim.b.piRoot end
    local file = vim.bo.buftype == "" and api.nvim_buf_get_name(0) or ""
    local path = file ~= "" and file or vim.fn.getcwd()
    return vim.fs.root(path, ".git") or vim.fn.getcwd()
end

local function current()
    return sessions[project()]
end

local function submit(session)
    return function(text) piSession.send(session, text) end
end

function M.open()
    if vim.fn.executable("pi") ~= 1 then
        return vim.notify("PATH 中找不到 pi", vim.log.levels.ERROR)
    end
    local root = project()
    local session = sessions[root] or piSession.new(root)
    sessions[root] = session
    local ok, err = pcall(panel.show, session, submit(session))
    if not ok then
        vim.notify("pi: " .. tostring(err), vim.log.levels.ERROR)
        return
    end
    if not session.process then piSession.start(session) end
end

function M.hide()
    local session = current()
    if session and panel.visible(session) then panel.hide(session) end
end

function M.toggle()
    local session = current()
    if session and panel.visible(session) then return M.hide() end
    M.open()
end

function M.quit()
    local root = project()
    local session = sessions[root]
    if not session then return end
    M.hide()
    piSession.stop(session)
    for _, buf in ipairs({ session.view, session.prompt }) do
        if buf and api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    end
    sessions[root] = nil
end

function M.shutdown()
    for _, session in pairs(sessions) do piSession.stop(session) end
end

return M
