-- 驱动带 UI 的嵌入式子 Neovim：加载插件、附加界面并读写面板
local M = {}

-- 返回所有窗口的类型、尺寸、位置、文本，以及可见列数
local OBSERVE = [[
    local api = vim.api
    local windows = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local buf = api.nvim_win_get_buf(win)
        local position = api.nvim_win_get_position(win)
        windows[#windows + 1] = {
            win = win,
            filetype = vim.bo[buf].filetype,
            buftype = vim.bo[buf].buftype,
            width = api.nvim_win_get_width(win),
            height = api.nvim_win_get_height(win),
            row = position[1],
            col = position[2],
            current = api.nvim_get_current_win() == win,
            piRoot = vim.b[buf].piRoot,
            text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"),
        }
    end
    return { windows = windows, columns = vim.o.columns }
]]

-- 参数是草稿文本与回车次数；键位在子进程里按真实终端方式解码
local SUBMIT = [[
    local text, times = ...
    local api = vim.api
    local target
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local buf = api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == "piprompt" then target = { win = win, buf = buf } end
    end
    assert(target, "未找到提示缓冲区")
    api.nvim_set_current_win(target.win)
    api.nvim_buf_set_lines(target.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    local keys = "i" .. string.rep("<CR>", times or 1) .. "<Esc>"
    api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
]]

--- 启动带 UI 的子 Neovim 并加载插件。
---@param opts { root: string, cwd: string, env: table, columns: integer, lines: integer, timeout: integer|nil }
---@return table handle
function M.start(opts)
    local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "-i", "NONE",
        "-u", opts.root .. "/tests/minimal.lua" }, {
        rpc = true,
        cwd = opts.cwd,
        clear_env = true,
        env = opts.env,
    })
    assert(child > 0, "无法启动子 Neovim")
    local handle = { child = child, timeout = opts.timeout or 10000 }
    handle.call = function(method, ...) return vim.rpcrequest(child, method, ...) end
    handle.live = function(chunk, args) return handle.call("nvim_exec_lua", chunk, args or {}) end
    handle.command = function(name) return handle.call("nvim_command", name) end
    handle.call("nvim_ui_attach", opts.columns, opts.lines, { rgb = true })
    handle.live([[
        vim.opt.runtimepath:prepend((...))
        vim.cmd("runtime plugin/neovimPi.lua")
    ]], { opts.root })
    return handle
end

--- 列出窗口；filetype 为 nil 时列出全部。
---@return table[]
function M.windows(handle, filetype)
    local found = {}
    for _, win in ipairs(handle.live(OBSERVE).windows) do
        if filetype == nil or win.filetype == filetype then found[#found + 1] = win end
    end
    return found
end

function M.output(handle)
    return M.windows(handle, "pioutput")[1] or error("未找到 pi 输出缓冲区")
end

--- 列出某个项目根的面板窗口；root 为 nil 时列出全部。
---@return table[]
function M.of_root(handle, filetype, root)
    local found = {}
    for _, win in ipairs(handle.live(OBSERVE).windows) do
        if win.filetype == filetype and (root == nil or win.piRoot == root) then
            found[#found + 1] = win
        end
    end
    return found
end

--- 读取某个项目输出区的内容，面板隐藏时同样可用。
function M.output_text(handle, root)
    local lines = handle.live([[
        local root = ...
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            if vim.bo[buf].filetype == "pioutput" and vim.b[buf].piRoot == root then
                return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
            end
        end
        return {}
    ]], { root })
    return table.concat(lines, "\n")
end

--- 在普通编辑窗口打开文件，不占用面板窗口。
function M.edit(handle, path)
    handle.live([[
        local path = ...
        local api = vim.api
        local target
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
            local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
            if not target and filetype ~= "pioutput" and filetype ~= "piprompt" then target = win end
        end
        api.nvim_set_current_win(target)
        vim.cmd("edit " .. vim.fn.fnameescape(path))
    ]], { path })
end

--- 不经按键直接写入草稿，root 给定时只写该项目的输入框。
function M.set_draft(handle, text, root)
    handle.live([[
        local text, root = ...
        local api = vim.api
        for _, buf in ipairs(api.nvim_list_bufs()) do
            if vim.bo[buf].filetype == "piprompt" and (root == nil or vim.b[buf].piRoot == root) then
                api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
                return
            end
        end
    ]], { text, root })
end

function M.draft(handle)
    return M.windows(handle, "piprompt")[1] or error("未找到提示缓冲区")
end

--- 写入草稿并按 <CR> 提交；times 用于验证重复提交。
function M.submit(handle, text, times)
    handle.live(SUBMIT, { text, times or 1 })
end

--- 输出区原文；面板隐藏时返回空串，便于失败信息不再次报错。
local function snapshot(handle)
    local ok, view = pcall(M.output, handle)
    return ok and view.text or ""
end

--- 在超时时间内等待界面状态，失败时打印输出区原文。
function M.wait_for(handle, label, condition)
    assert(vim.wait(handle.timeout, condition, 20), label .. "\n" .. snapshot(handle))
    print("PASS " .. label)
end

--- 结束子进程并返回它的消息记录，便于失败时排查。
function M.stop(handle)
    local collected, logged = pcall(function() return handle.live("return vim.fn.execute('messages')") end)
    pcall(handle.live, "require('neovimPi').shutdown()")
    pcall(handle.command, "qa!")
    vim.fn.jobstop(handle.child)
    vim.fn.jobwait({ handle.child }, 3000)
    return collected and logged or nil
end

return M
