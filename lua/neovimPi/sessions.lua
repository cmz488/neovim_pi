-- /new /resume /tree /fork /clone /compact：按 pi 返回的数据开菜单并管理会话
local rpc = require("neovimPi.rpc")
local transcript = require("neovimPi.transcript")
local draft = require("neovimPi.draft")
local M = {}

local SUPPORTED = {
    new = true, resume = true, session = true, tree = true,
    fork = true, clone = true, compact = true,
}
local UNKNOWN = "未知"
local SNIPPET = 48

--- 该内置命令是否由会话菜单处理。
---@param name string|nil
---@return boolean
function M.supports(name)
    return type(name) == "string" and SUPPORTED[name] == true
end

--- 回包仍属于当前进程、当前菜单且没有换过会话。
local function alive(session, process, token, epoch)
    return session.process == process
        and session.session_token == token
        and (session.epoch or 0) == epoch
end

local function say(session, text)
    transcript.add_session(session, text)
end

local function keep(session, snapshot, text)
    draft.restore(snapshot)
    say(session, text)
end

local function keep_error(session, snapshot, text)
    draft.restore(snapshot)
    transcript.add_error(session, text)
end

local function unknown_command(response)
    return type(response) == "table" and not response.success
        and type(response.error) == "string" and response.error:find("Unknown command", 1, true) ~= nil
end

local function snippet(text)
    local line = tostring(text or ""):gsub("%s+", " ")
    if vim.fn.strdisplaywidth(line) > SNIPPET then
        line = vim.fn.strcharpart(line, 0, SNIPPET) .. "…"
    end
    return line
end

--- 成功完成：去掉命令行并重读会话。
local function switched(session, snapshot, message)
    draft.consume(snapshot)
    require("neovimPi.session").reload(session)
    say(session, message)
end

--- 命令行第一行的参数部分，压缩时作为自定义说明；后面的草稿正文不算参数。
local function arguments(text)
    if type(text) ~= "string" then return "" end
    local line = text:match("^[^\n]*") or ""
    local rest = line:match("^%s*/[^%s]+%s*(.-)%s*$")
    return rest or ""
end

local function menu(items, opts, callback)
    vim.ui.select(items, opts, function(item)
        if item == nil then return callback(nil) end
        callback(item)
    end)
end

local function new_session(session, process, token, epoch, snapshot)
    rpc.command(process.rpc, { type = "new_session" }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持新建会话 RPC")
        end
        if not response.success then
            return keep_error(session, snapshot, ("新建会话失败：%s"):format(response.error or UNKNOWN))
        end
        if type(response.data) == "table" and response.data.cancelled == true then
            return keep(session, snapshot, "新建会话已取消，当前会话未变")
        end
        switched(session, snapshot, "已新建会话")
    end)
end

--- 当前会话文件所在目录里的其它会话；只读文件头，不改动会话数据。
local function session_files(current)
    local dir = vim.fn.fnamemodify(current, ":h")
    local paths = vim.fn.glob(dir .. "/*.jsonl", false, true)
    local current_path = vim.fn.fnamemodify(current, ":p")
    local items = {}
    for _, path in ipairs(paths) do
        if vim.fn.fnamemodify(path, ":p") ~= current_path then
            local first = vim.fn.readfile(path, "", 1)[1]
            local ok, head = pcall(vim.json.decode, first or "")
            if ok and type(head) == "table" and head.type == "session" then
                items[#items + 1] = {
                    path = path,
                    id = tostring(head.id or ""),
                    cwd = tostring(head.cwd or ""),
                    time = tostring(head.timestamp or ""),
                    mtime = vim.fn.getftime(path),
                }
            end
        end
    end
    table.sort(items, function(left, right) return left.mtime > right.mtime end)
    return items
end

local function label_session(item)
    local id = #item.id > 8 and item.id:sub(1, 8) or item.id
    local when = item.time:gsub("T", " "):sub(1, 16)
    local where = item.cwd ~= "" and vim.fn.fnamemodify(item.cwd, ":t") or ""
    return ("%s  %s  %s"):format(id, when, where):gsub("%s+$", "")
end

local function switch_to(session, process, token, epoch, snapshot, item)
    if not alive(session, process, token, epoch) then return end
    rpc.command(process.rpc, { type = "switch_session", sessionPath = item.path }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持切换会话 RPC")
        end
        if not response.success then
            return keep_error(session, snapshot, ("切换会话失败：%s"):format(response.error or UNKNOWN))
        end
        if type(response.data) == "table" and response.data.cancelled == true then
            return keep(session, snapshot, "切换会话已取消，当前会话未变")
        end
        switched(session, snapshot, ("已切换到会话 %s"):format(label_session(item)))
    end)
end

local function resume(session, process, token, epoch, snapshot)
    rpc.command(process.rpc, { type = "get_state" }, function(state)
        if not alive(session, process, token, epoch) then return end
        local file = state.success and type(state.data) == "table" and state.data.sessionFile or nil
        if type(file) ~= "string" or file == "" then
            return keep(session, snapshot, "当前会话没有落盘（--no-session），无法列出已保存的会话")
        end
        local items = session_files(file)
        if #items == 0 then
            return keep(session, snapshot, "没有找到其它已保存的会话")
        end
        menu(items, {
            prompt = "选择会话",
            kind = "pi_session",
            format_item = label_session,
        }, function(item)
            if not alive(session, process, token, epoch) then return end
            if item == nil then return keep(session, snapshot, "已取消，当前会话未变") end
            switch_to(session, process, token, epoch, snapshot, item)
        end)
    end)
end

local function message_text(message)
    local content = type(message) == "table" and message.content or nil
    if type(content) == "string" then return content end
    if type(content) ~= "table" then return "" end
    for _, block in ipairs(content) do
        if type(block) == "table" and block.type == "text" and type(block.text) == "string" then
            return block.text
        end
    end
    return ""
end

--- 把会话树压成带缩进的菜单项；当前分支上的节点带标记。
local function tree_items(tree, leafId)
    local parents = {}
    local function walk(nodes, depth)
        for _, node in ipairs(nodes or {}) do
            local entry = type(node) == "table" and node.entry or nil
            if type(entry) == "table" and entry.id ~= nil then
                parents[entry.id] = entry.parentId
                walk(node.children, depth + 1)
            end
        end
    end
    walk(tree, 0)

    local on_leaf, cursor = {}, leafId
    -- 父链可能成环：自环节点 pi 仍会当根节点原样返回，互指的两个节点也可能作为根出现
    while cursor ~= nil and not on_leaf[cursor] do
        on_leaf[cursor] = true
        cursor = parents[cursor]
    end

    local items = {}
    local function collect(nodes, depth)
        for _, node in ipairs(nodes or {}) do
            local entry = type(node) == "table" and node.entry or nil
            if type(entry) == "table" and entry.id ~= nil then
                local role = entry.type
                local text = ""
                if entry.type == "message" and type(entry.message) == "table" then
                    role = tostring(entry.message.role or "message")
                    text = snippet(message_text(entry.message))
                elseif entry.type == "model_change" then
                    text = ("%s/%s"):format(tostring(entry.provider or ""), tostring(entry.modelId or ""))
                elseif entry.type == "thinking_level_change" then
                    text = tostring(entry.thinkingLevel or "")
                end
                local marker = on_leaf[entry.id] and "• " or "  "
                items[#items + 1] = {
                    id = entry.id,
                    role = role,
                    user_message = entry.type == "message" and type(entry.message) == "table"
                        and entry.message.role == "user",
                    label = ("%s%s%s %s"):format(string.rep("  ", depth), marker, role, text):gsub("%s+$", ""),
                }
                collect(node.children, depth + 1)
            end
        end
    end
    collect(tree, 0)
    return items
end

local function navigate_entry(session, process, token, epoch, snapshot, item)
    if not alive(session, process, token, epoch) then return end
    rpc.command(process.rpc, { type = "navigate_tree", entryId = item.id, summarize = false }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            -- 旧版没有树导航：先向用户说明，再由用户决定是否 fork
            if not item.user_message then
                return keep(session, snapshot, "该 pi 版本没有树导航 RPC，只能从用户消息 fork 分支")
            end
            return menu({ "创建分支", "取消" }, {
                prompt = "该 pi 版本不支持树导航，要从这条消息 fork 新分支吗？",
                kind = "pi_tree_fallback",
            }, function(choice)
                if not alive(session, process, token, epoch) then return end
                if choice ~= "创建分支" then
                    return keep(session, snapshot, "已取消，未创建分支")
                end
                M.fork_entry(session, process, token, epoch, snapshot, item)
            end)
        end
        if not response.success then
            return keep_error(session, snapshot, ("导航失败：%s"):format(response.error or UNKNOWN))
        end
        if type(response.data) == "table" and response.data.cancelled == true then
            return keep(session, snapshot, "导航已取消，当前分支未变")
        end
        switched(session, snapshot, "已导航到所选条目")
    end)
end

local function tree(session, process, token, epoch, snapshot)
    rpc.command(process.rpc, { type = "get_tree" }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持读取会话树")
        end
        if not response.success then
            return keep_error(session, snapshot, ("读取会话树失败：%s"):format(response.error or UNKNOWN))
        end
        local data = type(response.data) == "table" and response.data or {}
        local items = tree_items(data.tree, data.leafId)
        if #items == 0 then
            return keep(session, snapshot, "当前会话还没有可导航的条目")
        end
        menu(items, {
            prompt = "会话树",
            kind = "pi_tree",
            format_item = function(item) return item.label end,
        }, function(item)
            if not alive(session, process, token, epoch) then return end
            if item == nil then return keep(session, snapshot, "已取消，当前分支未变") end
            navigate_entry(session, process, token, epoch, snapshot, item)
        end)
    end)
end

--- 从某条用户消息创建分支；树导航不支持时的回退路径也用它。
function M.fork_entry(session, process, token, epoch, snapshot, item)
    if not alive(session, process, token, epoch) then return end
    rpc.command(process.rpc, { type = "fork", entryId = item.id }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持 fork")
        end
        if not response.success then
            return keep_error(session, snapshot, ("分支失败：%s"):format(response.error or UNKNOWN))
        end
        if type(response.data) == "table" and response.data.cancelled == true then
            return keep(session, snapshot, "分支已取消，当前会话未变")
        end
        switched(session, snapshot, ("已从消息创建分支：%s"):format(snippet(item.text or item.label)))
    end)
end

local function fork(session, process, token, epoch, snapshot)
    rpc.command(process.rpc, { type = "get_fork_messages" }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持列出可分支的消息")
        end
        if not response.success then
            return keep_error(session, snapshot, ("读取可分支消息失败：%s"):format(response.error or UNKNOWN))
        end
        local messages = type(response.data) == "table" and response.data.messages or {}
        local items = {}
        for _, message in ipairs(type(messages) == "table" and messages or {}) do
            if type(message) == "table" and type(message.entryId) == "string" then
                items[#items + 1] = { id = message.entryId, text = tostring(message.text or ""), label = snippet(message.text or "") }
            end
        end
        if #items == 0 then
            return keep(session, snapshot, "当前会话没有可分支的用户消息")
        end
        menu(items, {
            prompt = "从哪条消息分支",
            kind = "pi_fork",
            format_item = function(item) return item.label end,
        }, function(item)
            if not alive(session, process, token, epoch) then return end
            if item == nil then return keep(session, snapshot, "已取消，当前会话未变") end
            M.fork_entry(session, process, token, epoch, snapshot, item)
        end)
    end)
end

local function clone(session, process, token, epoch, snapshot)
    rpc.command(process.rpc, { type = "clone" }, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持克隆会话")
        end
        if not response.success then
            return keep_error(session, snapshot, ("克隆会话失败：%s"):format(response.error or UNKNOWN))
        end
        if type(response.data) == "table" and response.data.cancelled == true then
            return keep(session, snapshot, "克隆已取消，当前会话未变")
        end
        switched(session, snapshot, "已克隆当前分支")
    end)
end

local function compact(session, process, token, epoch, snapshot, args)
    local record = { type = "compact" }
    if args ~= "" then record.customInstructions = args end
    rpc.command(process.rpc, record, function(response)
        if not alive(session, process, token, epoch) then return end
        if unknown_command(response) then
            return keep(session, snapshot, "该 pi 版本不支持压缩上下文")
        end
        if not response.success then
            return keep_error(session, snapshot, ("压缩失败：%s"):format(response.error or UNKNOWN))
        end
        local data = type(response.data) == "table" and response.data or {}
        local detail = ""
        if tonumber(data.tokensBefore) ~= nil then
            detail = ("（%s → %s tokens）"):format(
                tostring(data.tokensBefore), tostring(data.estimatedTokensAfter or UNKNOWN))
        end
        switched(session, snapshot, "已压缩上下文" .. detail)
    end)
end

--- 打开某个会话类内置命令的菜单；能力缺失只说明限制，不发成提示。
---@param session table
---@param name string
---@param snapshot table|nil
---@param text string|nil 完整命令行，压缩时会取后面的说明
function M.open(session, name, snapshot, text)
    local process = session.process
    if not process then
        return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试")
    end
    local token = (session.session_token or 0) + 1
    session.session_token = token
    local epoch = session.epoch or 0
    local args = arguments(text)
    if name == "new" then return new_session(session, process, token, epoch, snapshot) end
    if name == "resume" or name == "session" then return resume(session, process, token, epoch, snapshot) end
    if name == "tree" then return tree(session, process, token, epoch, snapshot) end
    if name == "fork" then return fork(session, process, token, epoch, snapshot) end
    if name == "clone" then return clone(session, process, token, epoch, snapshot) end
    if name == "compact" then return compact(session, process, token, epoch, snapshot, args) end
end

--- 进程重启或会话切换后让旧的菜单回包失效。
---@param session table
function M.reset(session)
    session.session_token = (session.session_token or 0) + 1
end

return M
