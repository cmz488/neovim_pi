-- 提示草稿里的文件候选：查询、接受与原生补全入口
local api = vim.api
local completion = require("neovimPi.completion")
local M = {}

-- 文件候选的失效条件就是共用快照本身：没有额外条件
local KIND = { name = "file" }

local MAX_ITEMS = 200

--- 面板把缓冲区对应的会话登记在这里，供 omnifunc 与引用边界使用。
local by_buffer = {}

--- 项目内相对路径；目录保留结尾斜杠。
--- 边走边按前缀过滤，只对命中的结果计数，避免靠前文件挤占上限。
---@param directory string
---@param prefix string
---@param wanted string
local function matching_entries(directory, prefix, wanted)
    local ok, entries = pcall(vim.fs.dir, directory)
    if not ok or not entries then return {} end
    local matches = {}
    for name, kind in entries do
        -- 换行写不进单行的 @ 引用，这类名字既不展示也不能接受
        local usable = name ~= ".git" and name ~= "node_modules" and name:find("\n", 1, true) == nil
        if usable then
            local label = prefix .. name .. (kind == "directory" and "/" or "")
            -- 目录是目标的祖先时只下探，不把它作为命中项返回。
            local hit = vim.startswith(label, wanted)
            if hit or (kind == "directory" and vim.startswith(wanted, label)) then
                matches[#matches + 1] = { name = name, kind = kind, label = label, hit = hit }
            end
        end
    end
    table.sort(matches, function(a, b) return a.name < b.name end)
    return matches
end

local function scan(root, wanted)
    local items = {}
    local function walk(prefix)
        for _, entry in ipairs(matching_entries(root .. "/" .. prefix, prefix, wanted)) do
            if entry.hit then
                items[#items + 1] = { label = entry.label, path = entry.label, kind = entry.kind }
            end
            if entry.kind == "directory" and #items < MAX_ITEMS then walk(entry.label) end
            if #items >= MAX_ITEMS then return end
        end
    end
    walk("")
    return items
end

--- 统一候选查询：按前缀过滤项目内文件与目录。
---@param root string 项目根目录
---@param prefix string|nil 已输入的部分路径
---@return table[] { label, path, kind }
function M.items(root, prefix)
    if type(root) ~= "string" or root == "" then return {} end
    return scan(root, prefix or "")
end

--- 已输入文本是否仍是项目内某个路径的前缀。
--- 只读一层目录，避免每次判定都重扫整棵项目树。
---@param root string
---@param text string
---@return boolean
local function is_path_prefix(root, text)
    if text == "" then return true end
    local directory, base = text:match("^(.*/)([^/]*)$")
    if not directory then directory, base = "", text end
    if base == "" then
        -- 以斜杠结尾：目录本身存在即算前缀
        return vim.fn.isdirectory(root .. "/" .. directory:sub(1, -2)) == 1
    end
    local path = root .. "/" .. directory
    if vim.fn.isdirectory(path) ~= 1 then return false end
    local ok, entries = pcall(vim.fs.dir, path)
    if not ok or not entries then return false end
    for name in entries do
        if name:sub(1, #base) == base then return true end
    end
    return false
end

--- 收窄到真实路径前缀：先去掉不是路径的尾部，再向前吞入仍是路径的下一段。
---@param line string
---@param start_at integer @ 在行内的 1 起位置
---@param end_col integer 候选结束列（0 起）
---@param root string
---@return integer 引用结束列（0 起）
local function reference_end(line, start_at, end_col, root)
    local text = line:sub(start_at + 1, end_col)
    while not is_path_prefix(root, text) do
        local cut = text:match(".*()%s")
        if not cut then break end
        text = text:sub(1, cut - 1)
        end_col = start_at + #text
    end
    -- 光标之后若还有空格，累计文本仍是真实路径时才把下一段算进引用
    while true do
        local extra = line:sub(end_col + 1):match("^%s*[^%s@]+")
        if not extra then break end
        if not is_path_prefix(root, text .. extra) then break end
        text = text .. extra
        end_col = end_col + #extra
    end
    return end_col
end

--- 光标处的 @ 引用；返回起止列（0 起）与已输入的前缀。
--- 有项目根时按项目内的真实路径判定边界：@ 之后的说明文字不算引用。
---@param buf integer
---@param row integer 1 起的行号
---@param col integer 0 起的列
---@param root string|nil 项目根目录；省略时取缓冲区登记的会话
---@return table|nil { row, start_col, end_col, prefix }
function M.context(buf, row, col, root)
    local line = api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
    if not line then return end
    local before = line:sub(1, col)
    -- 取光标前最后一个 @；它必须在行首或空白之后，邮箱之类的写法不算引用
    local start_at = before:match(".*()@")
    if not start_at then return end
    if start_at > 1 and before:sub(start_at - 1, start_at - 1):find("%s") == nil then return end
    local after = line:sub(col + 1)
    local tail = after:match("^[^%s@]*") or ""
    local end_col = col + #tail
    local session = by_buffer[buf]
    local project = root or (session and session.root)
    if project then
        end_col = reference_end(line, start_at, end_col, project)
        -- 光标落在引用之后就是在说明文字里，不算引用
        if col > end_col then return end
    end
    return {
        row = row,
        start_col = start_at - 1,
        end_col = end_col,
        prefix = line:sub(start_at + 1, end_col),
    }
end

--- 发起一次候选查询；后续结果只在草稿与光标没变时采用。
---@param session table
---@return table|nil request
function M.begin(session)
    return completion.begin(session, M.context, KIND)
end

--- 查询这次请求对应的候选；请求已过期时返回空表。
---@param session table
---@param request table
---@return table[]
function M.query(session, request)
    if not M.valid(session, request) then return {} end
    local prefix = completion.text(request):gsub("^@", "")
    return M.items(request.root, prefix)
end

--- 请求是否仍然有效：同一项目、同一草稿内容与同一光标行列，且没有更新的请求。
---@param session table
---@param request table|nil
---@return boolean
function M.valid(session, request)
    return completion.valid(session, request, KIND)
end

--- 接受后写进草稿的文本；目录的 path 已带结尾斜杠。
---@param item table
---@return string
function M.insert_text(item)
    return "@" .. item.path
end

--- 接受一个候选：只替换光标处的引用，其余草稿不动。
---@param session table
---@param request table
---@param item table { path }
---@return boolean ok
---@return string|nil message
function M.accept(session, request, item)
    if not M.valid(session, request) then return false, "候选已过期" end
    if type(item) ~= "table" or type(item.path) ~= "string" then return false, "候选没有路径" end
    completion.replace(session, request, M.insert_text(item))
    return true
end

--- 供补全插件使用的统一查询：传入已输入的前缀，返回带 label 的候选。
---@param session table
---@param prefix string|nil
---@return table[]
function M.candidates(session, prefix)
    if not session then return {} end
    return M.items(session.root, prefix)
end

--- 原生补全先定位再查询，blink 一次取齐。定位阶段不遍历候选树。
local function locate(buf, row, col)
    local context = require("neovimPi.commands").context(buf, row, col)
    if context then
        context.kind = "command"
        return context
    end
    context = M.context(buf, row, col)
    if context then context.kind = "file" end
    return context
end

local function populate(session, buf, context)
    if context.kind == "command" then
        context.items = require("neovimPi.commands").filter(session, context.prefix)
    else
        context.items = M.items(session.root, context.prefix)
    end
    context.line = api.nvim_buf_get_lines(buf, context.row - 1, context.row, false)[1] or ""
    return context
end

function M.suggestions(session, buf, row, col)
    local context = locate(buf, row, col)
    if not context then return end
    context.cursor_col = col
    return populate(session, buf, context)
end

--- 光标是否停在引用末尾：插入模式停在词尾之后，普通模式只能停在最后一个字符上。
--- Vim 在两次回调之间会先删掉光标之后的引用，那时 end_col 自然等于光标列。
---@param line string
---@param cursor_col integer 0 起的列
---@param end_col integer 引用结束列（0 起）
---@param insert boolean 是否处于插入模式
---@return boolean
local function at_reference_end(line, cursor_col, end_col, insert)
    if cursor_col >= end_col then return true end
    -- 插入模式光标落在引用中间：Vim 只替换到光标，尾部旧内容会留在原处
    if insert then return false end
    -- 普通模式光标最多停在最后一个字符上，此时剩余部分正好是一个字符
    local tail = line:sub(cursor_col + 1, end_col)
    local lead = tail:byte(1)
    if not lead then return true end
    local width = 1
    if lead >= 0xF0 then width = 4 elseif lead >= 0xE0 then width = 3 elseif lead >= 0xC0 then width = 2 end
    return #tail == width
end

--- 草稿的原生补全只接管文件引用与首行命令。
---@param findstart integer
---@param base string
---@return integer|table
function M.omnifunc(findstart, base)
    local buf = api.nvim_get_current_buf()
    local session = M.session_for(buf)
    if not session then return findstart == 1 and -3 or {} end
    local cursor = api.nvim_win_get_cursor(0)
    local suggestion = locate(buf, cursor[1], cursor[2])
    if not suggestion then return findstart == 1 and -3 or {} end
    -- 原生补全只能从引用起点替换到光标：光标之后还有引用内容时，
    -- 旧尾部会留在原处（路径重复），或在重新查询时被当成前缀（查不到候选）。
    local line = api.nvim_buf_get_lines(buf, cursor[1] - 1, cursor[1], false)[1] or ""
    local insert = api.nvim_get_mode().mode == "i"
    if not at_reference_end(line, cursor[2], suggestion.end_col, insert) then
        return findstart == 1 and -3 or {}
    end
    if findstart == 1 then return suggestion.start_col + 1 end
    populate(session, buf, suggestion)
    -- Vim 传进来的 base 是引用符号之后的已输入内容，用它再收窄一次
    local typed = type(base) == "string" and base or ""
    local matches = {}
    if suggestion.kind == "command" then
        local commands = require("neovimPi.commands")
        -- 命令词后面已经有空白时不再追加空格，避免改动已有参数
        local suffix = commands.separator(suggestion.line:sub(suggestion.end_col + 1))
        for _, item in ipairs(suggestion.items) do
            local name = commands.display_name(item)
            if typed == "" or name:sub(1, #typed) == typed then
                matches[#matches + 1] = {
                    word = name .. suffix, kind = "c", abbr = "/" .. name,
                    menu = item.description and ("[" .. (item.source or "extension") .. "] " .. item.description) or nil,
                }
            end
        end
        return matches
    end
    for _, item in ipairs(suggestion.items) do
        if typed == "" or item.path:sub(1, #typed) == typed then
            matches[#matches + 1] = {
                word = item.path, kind = item.kind == "directory" and "d" or "f", abbr = item.label,
            }
        end
    end
    return matches
end

---@param buf integer
---@param session table
function M.register(buf, session)
    -- 0 表示当前缓冲区，登记与查询都要用真实编号
    if buf == 0 then buf = api.nvim_get_current_buf() end
    by_buffer[buf] = session
    vim.b[buf].pi_candidates = function(prefix) return M.candidates(session, prefix) end
    -- 命令候选走同一套统一接口，供补全插件直接取用
    vim.b[buf].pi_commands = function(prefix)
        return require("neovimPi.commands").filter(session, prefix)
    end
    -- 只在用户没有配置 omnifunc 时挂上原生补全入口，不覆盖用户的选择
    if vim.bo[buf].omnifunc == "" then
        vim.bo[buf].omnifunc = "v:lua.require'neovimPi.candidates'.omnifunc"
    end
end

--- 缓冲区消失时解除登记，避免留下对旧会话的引用。
---@param buf integer
function M.unregister(buf)
    if buf == 0 then buf = api.nvim_get_current_buf() end
    by_buffer[buf] = nil
end

---@param buf integer
---@return table|nil
function M.session_for(buf)
    return by_buffer[buf]
end

--- 在提示草稿的光标处插入一段文字，不发送。
--- 命令通常在编辑窗口里执行，因此按草稿自己记录的窗口与光标定位。
---@param session table
---@param text string
---@return boolean ok
function M.insert(session, text)
    local buf = session.prompt
    if not buf or not api.nvim_buf_is_valid(buf) then return false end
    if type(text) ~= "string" or text == "" then return false end
    local win = session.prompt_win
    if not win or not api.nvim_win_is_valid(win) then win = vim.fn.bufwinid(buf) end
    -- 草稿不可见时追加到末尾，保证内容不丢；多行内容要拆成多行写入
    if win <= 0 then
        local count = api.nvim_buf_line_count(buf)
        local last = api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
        local appended = vim.split(text, "\n", { plain = true })
        appended[1] = last .. appended[1]
        api.nvim_buf_set_lines(buf, count - 1, count, false, appended)
        return true
    end
    local cursor = api.nvim_win_get_cursor(win)
    local row = cursor[1]
    local line = api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
    local col = math.min(cursor[2], #line)
    local pieces = vim.split(text, "\n", { plain = true })
    -- 多行内容要拆成多行写入，首尾两行与原有内容拼接
    pieces[1] = line:sub(1, col) .. pieces[1]
    pieces[#pieces] = pieces[#pieces] .. line:sub(col + 1)
    api.nvim_buf_set_lines(buf, row - 1, row, false, pieces)
    api.nvim_win_set_cursor(win, { row + #pieces - 1, #pieces[#pieces] - #line + col })
    return true
end

return M
