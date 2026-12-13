-- blink.cmp 候选源：复用原生接口的查询与替换范围，只服务提示草稿
local api = vim.api
local candidates = require("neovimPi.candidates")
local commands = require("neovimPi.commands")

local M = {}

-- LSP CompletionItemKind：命令用 Text，文件用 File，目录用 Folder
local KIND = { command = 1, file = 17, directory = 19 }

--- 注册到 blink.cmp 的 sources.providers.<name>.module 时由 blink 调用。
---@param opts table|nil
---@return table
function M.new(opts)
    local self = setmetatable({}, { __index = M })
    self.opts = opts or {}
    return self
end

--- 只在提示草稿缓冲区里启用，普通文件不受影响。
---@return boolean
function M:enabled()
    local buf = api.nvim_get_current_buf()
    if vim.bo[buf].filetype ~= "piprompt" then return false end
    return candidates.session_for(buf) ~= nil
end

--- @ 与 / 都会触发查询。
---@return string[]
function M:get_trigger_characters() return { "@", "/" } end

--- 把统一候选映射成 blink 的 CompletionItem，替换范围与原生补全一致。
---@param suggestion table
---@return table[]
local function completion_items(suggestion)
    local items = {}
    -- 插入文本由各类型自己给出，与原生接受写进草稿的内容一致
    if suggestion.kind == "command" then
        local rest = suggestion.line:sub(suggestion.end_col + 1)
        for _, item in ipairs(suggestion.items) do
            local name = commands.display_name(item)
            items[#items + 1] = {
                label = "/" .. name,
                filterText = name,
                kind = KIND.command,
                labelDetails = { description = item.description },
                textEdit = {
                    newText = commands.insert_text(item, rest),
                    range = {
                        start = { line = suggestion.row - 1, character = suggestion.start_col },
                        ["end"] = { line = suggestion.row - 1, character = suggestion.end_col },
                    },
                },
            }
        end
        return items
    end
    for _, item in ipairs(suggestion.items) do
        items[#items + 1] = {
            label = "@" .. item.path,
            filterText = item.path,
            kind = item.kind == "directory" and KIND.directory or KIND.file,
            textEdit = {
                newText = candidates.insert_text(item),
                range = {
                    start = { line = suggestion.row - 1, character = suggestion.start_col },
                    ["end"] = { line = suggestion.row - 1, character = suggestion.end_col },
                },
            },
        }
    end
    return items
end

--- 统一取行列：blink v2 的 pos.row 从 0 起，旧版的 cursor 从 1 起。
---@param ctx table|nil
---@return integer row 1 起的行号
---@return integer col 0 起的列号
local function cursor_of(ctx)
    local pos = ctx and ctx.pos
    if type(pos) == "table" and type(pos.row) == "number" then
        return pos.row + 1, pos.col
    end
    local cursor = ctx and ctx.cursor
    if type(cursor) == "table" then
        return cursor[1], cursor[2]
    end
    local live = api.nvim_win_get_cursor(0)
    return live[1], live[2]
end

--- blink 的查询入口；没有候选时也要回调一次空结果。
---@param ctx table blink.cmp.Context
---@param callback fun(response: table)
---@return fun()|nil cancel
function M:get_completions(ctx, callback)
    local buf = (ctx and ctx.bufnr) or api.nvim_get_current_buf()
    local session = candidates.session_for(buf)
    if not session then
        callback({ items = {}, is_incomplete_forward = true, is_incomplete_backward = true })
        return
    end
    local row, col = cursor_of(ctx)
    -- blink 用 textEdit 覆盖整个命令词，光标在词中间也不会留下旧尾部
    local suggestion = candidates.suggestions(session, buf, row, col)
    local items = suggestion and completion_items(suggestion) or {}
    -- 替换范围固定在当前行；blink 会按 textEdit 精确替换
    -- 双向都标不完整：退格与结果被上限截断时 blink 会重新请求，不会复用旧缓存
    callback({ items = items, is_incomplete_forward = true, is_incomplete_backward = true })
end

return M
