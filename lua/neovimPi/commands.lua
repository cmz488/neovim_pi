-- 提示草稿里的命令候选：扩展命令、提示模板与技能
local api = vim.api
local completion = require("neovimPi.completion")
local M = {}

-- 命令候选除共用快照外，还要随命令列表重载失效
local KIND = {
    name = "command",
    --- 记下发起时的命令序号：重载后序号推进，旧请求随之作废
    stamp = function(session, request) request.generation = session.commands_seq or 0 end,
    stale = function(session, request) return request.generation ~= (session.commands_seq or 0) end,
}

-- 内置操作需要 RPC 映射，直接当聊天发出去不会执行。
-- 表里带 description 的项已由 picker/sessions 接到 RPC，会并入命令候选；
-- true 只表示需要拦截，仍然没有映射，不能出现在候选里。
local BUILTIN = {
    model = { description = "选择模型并切换" },
    thinking = { description = "设置思考级别" },
    new = { description = "开一个新会话" },
    resume = { description = "恢复另一个会话" },
    session = { description = "恢复另一个会话（同 /resume）" },
    tree = { description = "浏览会话树并切换分支" },
    fork = { description = "从之前的用户消息新建分支" },
    clone = { description = "在当前位置复制当前会话" },
    compact = { description = "手动压缩会话上下文" },
    settings = true, ["scoped-models"] = true,
    login = true, logout = true, llama = true,
    name = true, import = true,
    copy = true, export = true, share = true, bug = true,
    trust = true, mcp = true, reload = true, hotkeys = true, changelog = true, quit = true,
}

-- 内置命令在候选里的来源标签，与 pi 自己的说法一致
local BUILTIN_SOURCE = "builtin"

--- 判断某个斜杠命令是否是插件识别的内置操作。
---@param name string|nil
---@return boolean
function M.is_builtin(name)
    return type(name) == "string" and BUILTIN[name] ~= nil
end

--- 插件已接到 RPC 的内置命令条目；get_commands 只返回扩展命令、提示模板与技能。
---@return table[]
function M.builtin_items()
    local items = {}
    for name, spec in pairs(BUILTIN) do
        if type(spec) == "table" then
            items[#items + 1] = {
                name = name, description = spec.description, source = BUILTIN_SOURCE,
            }
        end
    end
    return items
end

--- 判断一条草稿是否是以内置操作为开头的斜杠命令。
---@param text string|nil
---@return string|nil name
function M.builtin_of(text)
    if type(text) ~= "string" then return nil end
    -- 按整段命令词判断：/model:inspect、/new/path 都不是内置操作本身
    local name = text:match("^[ \t]*/([^%s]+)")
    if name and M.is_builtin(name) then return name end
    return nil
end

--- 命令名后面是否需要补一个分隔空格：已有空白就保持原样。
---@param rest string|nil 命令名之后的原文
---@return string
function M.separator(rest)
    local text = rest or ""
    if text == "" then return " " end
    if text:sub(1, 1):find("%s") ~= nil then return "" end
    return " "
end

--- 命令条目的插入名：技能名不重复添加 skill: 前缀。
---@param item table
---@return string
function M.display_name(item)
    local name = item.name or ""
    if item.source == "skill" and name:sub(1, 6) ~= "skill:" then return "skill:" .. name end
    return name
end

--- 从 get_commands 的响应里取出可用命令，保留来源与描述。
---@param data table|nil
---@return table[]
function M.parse(data)
    local list = type(data) == "table" and data.commands or nil
    if type(list) ~= "table" then return {} end
    local items = {}
    for _, command in ipairs(list) do
        if type(command) == "table" and type(command.name) == "string" then
            local info = type(command.sourceInfo) == "table" and command.sourceInfo or {}
            items[#items + 1] = {
                name = command.name,
                description = command.description,
                source = command.source or "extension",
                scope = info.scope,
                origin = info.origin,
                path = info.path,
            }
        end
    end
    table.sort(items, function(left, right) return M.display_name(left) < M.display_name(right) end)
    return items
end

--- 请求当前会话的命令列表；切会话后旧响应不会再落到新会话。
---@param session table
---@param process table
---@param rpc table
function M.load(session, process, rpc)
    session.commands_seq = (session.commands_seq or 0) + 1
    local token = session.commands_seq
    rpc.command(process.rpc, { type = "get_commands" }, function(response)
        if session.process ~= process then return end
        if token ~= session.commands_seq then return end
        if not response.success then
            session.commands = {}
            return
        end
        session.commands = M.parse(response.data)
    end)
end

--- 当前会话的命令列表：已映射的内置命令与 RPC 命令按显示名去重后合并。
--- get_commands 还没有回包或失败时，内置命令照样可补全。
---@param session table
---@return table[]
function M.items(session)
    if not session then return {} end
    local list = {}
    local seen = {}
    -- 同名时内置命令优先：草稿提交后由插件自己执行，RPC 那条不会跑
    for _, item in ipairs(M.builtin_items()) do
        if not seen[item.name] then
            seen[item.name] = true
            list[#list + 1] = item
        end
    end
    for _, item in ipairs(session.commands or {}) do
        local name = M.display_name(item)
        if not seen[name] then
            seen[name] = true
            list[#list + 1] = item
        end
    end
    table.sort(list, function(left, right) return M.display_name(left) < M.display_name(right) end)
    return list
end

--- 按已输入的前缀过滤：/ 列出全部，/skill: 只列技能。
--- 前缀按完整命令名比较，技能名本身就带 skill:，不需要再拆开。
---@param session table
---@param prefix string|nil
---@return table[]
function M.filter(session, prefix)
    local wanted = (prefix or ""):gsub("^/", "")
    local matches = {}
    for _, item in ipairs(M.items(session)) do
        local name = M.display_name(item)
        if wanted == "" or name:sub(1, #wanted) == wanted then
            matches[#matches + 1] = item
        end
    end
    return matches
end

--- 光标处的斜杠命令引用；只认首行开头的 /。
---@param buf integer
---@param row integer
---@param col integer
---@return table|nil { row, start_col, end_col, prefix }
function M.context(buf, row, col)
    -- pi 只在整段草稿以 / 开头时分发命令，草稿中部不触发补全
    if row ~= 1 then return end
    local line = api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    if not line or line:sub(1, 1) ~= "/" then return end
    -- 引用只覆盖命令名本身，空格之后的参数不参与
    local word = line:match("^/[^%s]*") or ""
    local end_col = #word
    -- 不能越过命令词：空格之后是参数，不属于引用
    if col > end_col then return end
    return {
        row = 1,
        start_col = 0,
        end_col = end_col,
        prefix = word,
    }
end

--- 发起一次命令候选查询；光标或草稿变了就失效。
---@param session table
---@return table|nil request
function M.begin(session)
    return completion.begin(session, M.context, KIND)
end

--- 请求是否仍然有效。
---@param session table
---@param request table|nil
---@return boolean
function M.valid(session, request)
    return completion.valid(session, request, KIND)
end

--- 查询这次请求的候选。
---@param session table
---@param request table
---@return table[]
function M.query(session, request)
    if not M.valid(session, request) then return {} end
    return M.filter(session, completion.text(request))
end

--- 接受后写进草稿的文本；命令词后面已有空白时保持原样。
---@param item table
---@param rest string|nil 命令名之后的原文
---@return string
function M.insert_text(item, rest)
    return "/" .. M.display_name(item) .. M.separator(rest)
end

--- 接受候选：只把命令名写进草稿，保留参数位置。
---@param session table
---@param request table
---@param item table
---@return boolean ok
---@return string|nil message
function M.accept(session, request, item)
    if not M.valid(session, request) then return false, "候选已过期" end
    if type(item) ~= "table" then return false, "候选没有命令名" end
    if M.display_name(item) == "" then return false, "候选没有命令名" end
    completion.replace(session, request, M.insert_text(item, completion.rest(request)))
    return true
end

--- 供补全插件使用的统一查询。
---@param session table
---@param prefix string|nil
---@return table[]
function M.candidates(session, prefix)
    return M.filter(session, prefix)
end

return M
