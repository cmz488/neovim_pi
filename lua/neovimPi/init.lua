local api = vim.api
local panel = require("neovimPi.panel")
local sessions = {}
local M = {}

local function project()
    if vim.b.piRoot then return vim.b.piRoot end
    local file = vim.bo.buftype == "" and api.nvim_buf_get_name(0) or ""
    local path = file ~= "" and file or vim.fn.getcwd()
    return vim.fs.root(path, ".git") or vim.fn.getcwd()
end

local function cleanup(dir)
    vim.fn.delete(dir .. "/input")
    vim.fn.delete(dir, "d")
end

local function exited(session, id, code, dir)
    cleanup(dir)
    if session.job ~= id then return end
    session.job = nil
    if code ~= 0 then
        vim.notify("pi 退出，状态码 " .. code .. "。使用 :PiChat 重启", vim.log.levels.WARN)
    end
end

local function start(session)
    local ext = api.nvim_get_runtime_file("extensions/promptBridge.ts", false)[1]
    assert(ext, "找不到 pi 输入桥接扩展")
    local dir = assert(vim.uv.fs_mkdtemp("/tmp/neovimPi-XXXXXX"))
    session.dir = dir
    session.socket = dir .. "/input"
    local opts = {
        cwd = session.root,
        env = { NVIM_PI_SOCKET = session.socket },
        on_exit = function(id, code) exited(session, id, code, dir) end,
    }
    local cmd = {"pi", "--extension", vim.fn.fnamemodify(ext, ":p")}
    local launch = vim.fn.termopen
    if vim.fn.has("nvim-0.11") == 1 then
        opts.term = true
        launch = vim.fn.jobstart
    end
    local ok, job = pcall(launch, cmd, opts)
    if not ok or job <= 0 then
        cleanup(dir)
        error("无法启动 pi: " .. tostring(job))
    end
    session.job = job
end

function M.open()
    if vim.fn.executable("pi") ~= 1 then
        return vim.notify("PATH 中找不到 pi", vim.log.levels.ERROR)
    end
    local root = project()
    local session = sessions[root] or { root = root }
    sessions[root] = session
    if not session.job and session.view and api.nvim_buf_is_valid(session.view) then
        panel.hide(session)
        api.nvim_buf_delete(session.view, {force = true})
    end
    local ok, err = pcall(panel.show, session, start)
    if not ok then
        if panel.visible(session) then panel.hide(session) end
        vim.notify("pi: " .. tostring(err), vim.log.levels.ERROR)
    end
end

function M.hide()
    local session = sessions[project()]
    if session and panel.visible(session) then panel.hide(session) end
end

function M.toggle()
    local session = sessions[project()]
    if session and panel.visible(session) then return M.hide() end
    M.open()
end

local function stop(session)
    if session.job then
        vim.fn.jobstop(session.job)
        session.job = nil
    end
    if session.dir then cleanup(session.dir) end
end

function M.quit()
    local root = project()
    local session = sessions[root]
    if not session then return end
    M.hide()
    stop(session)
    for _, buf in ipairs({session.view, session.prompt}) do
        if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, {force = true}) end
    end
    sessions[root] = nil
end

function M.shutdown()
    for _, session in pairs(sessions) do stop(session) end
end

return M
