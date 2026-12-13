-- :restart 前后的面板交接：状态只经过环境变量与 pi 自己的会话文件，不写普通文件
local api = vim.api
local M = {}

-- 环境变量名：只在写会话到拉起新进程之间存在，新进程读完立即清空
local KEY = "NVIM_PI_RESTART_STATE"
-- 单条环境变量的上限；草稿超长时只保留面板与会话，避免 spawn 失败
local MAX = 60000

local suspended -- 写会话时收起的项目根，写完后据此还原窗口
local pending   -- 新进程里等待恢复的状态
local restored  -- 恢复只做一次

--- 当前 Neovim 是否支持 :restart；旧版只有 :mksession，两者共用 SessionWritePre。
---@return boolean
local function supported()
    return vim.fn.exists(":restart") == 2
end

--- 启动原因是 :restart；:restart! 不恢复会话，也就没有可恢复的状态。
---@return boolean
local function restarting()
    local ok, reason = pcall(function() return vim.v.startreason end)
    return ok and reason == "restart"
end

--- 采集可见面板的状态：项目、宽度、草稿与光标、pi 会话文件。
---@param root string
---@return table|nil state
local function capture(root)
    local init = require("neovimPi")
    local session = init.session_at(root)
    if not session then return end
    local state = { version = 1, root = root }
    local view = session.view and vim.fn.bufwinid(session.view) or -1
    if view > 0 then
        state.width = api.nvim_win_get_width(view)
    elseif type(session.width) == "number" then
        state.width = session.width
    end
    local prompt = session.prompt
    if prompt and api.nvim_buf_is_valid(prompt) and vim.bo[prompt].filetype == "piprompt" then
        state.draft = table.concat(api.nvim_buf_get_lines(prompt, 0, -1, false), "\n")
        local win = vim.fn.bufwinid(prompt)
        if win > 0 then state.cursor = api.nvim_win_get_cursor(win) end
    elseif type(session.draft) == "string" then
        state.draft = session.draft
        state.cursor = session.cursor
    end
    -- 没有写出会话文件时（还没聊过）不必切换，pi 也没东西可恢复
    if type(session.session_file) == "string" and vim.fn.filereadable(session.session_file) == 1 then
        state.session_file = session.session_file
    end
    return state
end

--- 把状态放进进程环境：新进程在插件加载时读取，随后清掉。
---@param state table
local function stash(state)
    local raw = vim.json.encode(state)
    if #raw > MAX then
        state.draft = nil
        state.cursor = nil
        raw = vim.json.encode(state)
        vim.notify("pi: 草稿过长，重启后只恢复面板与会话", vim.log.levels.WARN)
    end
    vim.env[KEY] = raw
end

--- SessionWritePre：把面板从布局里摘出去，并把恢复所需状态交给新进程。
--- 此时 v:exitreason 还是空的，:mksession 与 :restart 都会走到这里。
function M.suspend()
    if suspended then return end
    local root = require("neovimPi").visible_root()
    if not root then return end
    local ok, state = pcall(capture, root)
    if not ok then
        return vim.notify("pi: 面板状态无法收集：" .. tostring(state), vim.log.levels.WARN)
    end
    local saved, err = pcall(stash, state)
    if not saved then
        return vim.notify("pi: 面板状态无法保存：" .. tostring(err), vim.log.levels.WARN)
    end
    local saved_view = { root = root, focus = api.nvim_get_current_win() }
    suspended = saved_view
    -- 写入失败可能没有 SessionWritePost，下一轮事件循环补做清理。
    vim.schedule(function()
        if suspended == saved_view then M.settle() end
    end)
    local init = require("neovimPi")
    local session = init.session_at(root)
    if session and require("neovimPi.panel").visible(session) then
        require("neovimPi.panel").hide(session)
    end
end

--- SessionWritePost：写完会话后延迟清理，让新进程先继承环境。
function M.settle()
    local view = suspended
    if not view then return end
    suspended = nil
    vim.schedule(function()
        -- 新进程已经拿到环境，这里才清；清早了新进程就读不到状态
        vim.env[KEY] = nil
        -- :restart 正在退出时不必再把窗口摆回来
        if vim.v.exitreason ~= "" then return end
        local ok, err = pcall(require("neovimPi").open_root, view.root)
        if api.nvim_win_is_valid(view.focus) then api.nvim_set_current_win(view.focus) end
        if not ok then vim.notify("pi: 面板没有恢复：" .. tostring(err), vim.log.levels.WARN) end
    end)
end

--- 插件加载时读取 :restart 留下的状态；读过立刻清掉，子进程不会再继承。
---@return table|nil state
function M.pending()
    local raw = vim.env[KEY]
    vim.env[KEY] = nil
    if type(raw) ~= "string" or raw == "" then return end
    local ok, decoded = pcall(vim.json.decode, raw)
    if not ok or type(decoded) ~= "table" then return end
    if type(decoded.root) ~= "string" or decoded.root == "" then return end
    pending = decoded
    return pending
end

--- 会话载入后恢复面板；VimEnter 与 SessionLoadPost 都会调用，只生效一次。
function M.attach()
    if not pending or restored then return end
    if not restarting() then
        pending = nil
        return
    end
    restored = true
    local state = pending
    pending = nil
    local ok, err = pcall(require("neovimPi").restore, state)
    if not ok then vim.notify("pi: 重启后恢复失败：" .. tostring(err), vim.log.levels.ERROR) end
end

--- 在新的 pi 进程里切回原会话；旧版没有这个 RPC 时保留新会话。
---@param session table
---@param path string pi 会话文件
function M.resume_session(session, path)
    local process = session.process
    if not process then return end
    require("neovimPi.rpc").command(process.rpc, { type = "switch_session", sessionPath = path }, function(response)
        if session.process ~= process then return end
        if not response.success then
            return vim.notify("pi: 未能恢复原会话：" .. tostring(response.error or "未知错误"), vim.log.levels.WARN)
        end
        if type(response.data) == "table" and response.data.cancelled == true then return end
        require("neovimPi.session").reload(session)
    end)
end

--- 注册交接用的自动命令；旧版 Neovim 没有 :restart，只跳过。
function M.setup()
    if not supported() then return end
    api.nvim_create_autocmd("SessionWritePre", { callback = function() pcall(M.suspend) end })
    api.nvim_create_autocmd("SessionWritePost", { callback = function() pcall(M.settle) end })
    api.nvim_create_autocmd("SessionLoadPost", { callback = function() pcall(M.attach) end })
    api.nvim_create_autocmd("VimEnter", {
        callback = function()
            -- 只在确实带回了状态时兜底；正常 :restart 先由 SessionLoadPost 恢复
            if not pending then return end
            vim.defer_fn(function() pcall(M.attach) end, 200)
        end,
    })
end

return M
