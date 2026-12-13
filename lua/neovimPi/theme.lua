--- 面板主题：约定的高亮组、亮暗配色、用户覆盖与切换。
---
--- 只设前景、不设背景，面板底色始终透明。基础配色用 `default = true` 写入，
--- 用户的 `:highlight` 与着色方案优先；显式切换主题或给出 `highlights` 时才强制写入。
local api = vim.api
local M = {}

local AUGROUP_NAME = "neovimPiTheme"

--- 约定的主题组，顺序即文档与测试顺序。
M.GROUPS = {
    "PiUser",
    "PiAssistant",
    "PiBorder",
    "PiMuted",
    "PiError",
    "PiWarning",
    "PiTool",
    "PiThinking",
    "PiDiffAdd",
    "PiDiffDelete",
    "PiMath",
    "PiCode",
    "PiPrompt",
}

-- 暗色：用户蓝、助手绿、边线灰，其余按语义分色；不含背景色即透明
local DARK = {
    PiUser = { fg = "#7cc4ff", bold = true },
    PiAssistant = { fg = "#8fd3a6", bold = true },
    PiBorder = { fg = "#5b6472" },
    PiMuted = { fg = "#8a93a3" },
    PiError = { fg = "#f7768e" },
    PiWarning = { fg = "#e0af68" },
    PiTool = { fg = "#c6cee0" },
    PiThinking = { fg = "#bb9af7", italic = true },
    PiDiffAdd = { fg = "#9ece6a" },
    PiDiffDelete = { fg = "#f7768e" },
    PiMath = { fg = "#7dcfff" },
    PiCode = { fg = "#8fd3a6" },
    PiPrompt = { fg = "#7cc4ff", bold = true },
}

-- 亮色：同样的角色，换成白底上可读的深色
local LIGHT = {
    PiUser = { fg = "#005f9e", bold = true },
    PiAssistant = { fg = "#1a7f4b", bold = true },
    PiBorder = { fg = "#9aa3ad" },
    PiMuted = { fg = "#6b7280" },
    PiError = { fg = "#b3261e" },
    PiWarning = { fg = "#8a6100" },
    PiTool = { fg = "#3b4252" },
    PiThinking = { fg = "#6c4bb6", italic = true },
    PiDiffAdd = { fg = "#2e7d32" },
    PiDiffDelete = { fg = "#b3261e" },
    PiMath = { fg = "#0a6b8a" },
    PiCode = { fg = "#12684a" },
    PiPrompt = { fg = "#005f9e", bold = true },
}

local PALETTES = { dark = DARK, light = LIGHT }

-- 显式主题、用户覆盖与监听者：只记录配置，配色由 apply 落盘
local state = { theme = nil, highlights = {}, listeners = {} }
local rendered -- 上次实际写入的配色名

local function known(value)
    if value == nil or value == vim.NIL then return end
    return value
end

--- 归一化主题名；auto 与非法值按当前 background 决定。
---@param value string|nil
---@return string|nil 显式指定的 dark 或 light
local function requested_theme(value)
    local name = known(value)
    if name == "dark" or name == "light" then return name end
    return nil
end

--- 当前生效的配色名：显式主题优先，否则跟随 background。
---@return string
local function resolved()
    return state.theme or (vim.o.background == "light" and "light" or "dark")
end

--- 合并写入一组高亮；force 时覆盖已有定义，否则只补缺省。
---@param spec table<string, table>
---@param force boolean
local function define(spec, force)
    for name, value in pairs(spec) do
        local attributes = vim.deepcopy(value)
        if force then
            api.nvim_set_hl(0, name, attributes)
        else
            attributes.default = true
            api.nvim_set_hl(0, name, attributes)
        end
    end
end

--- 注册主题变化后的回调；用于刷新已开面板。
---@param callback fun()
function M.on_change(callback)
    if type(callback) == "function" then state.listeners[#state.listeners + 1] = callback end
end

--- 应用主题与覆盖；已开面板由 on_change 的监听者刷新。
--- 覆盖表按组名合并，值为 table 时替换该组，为非 table（如 false）时清掉该组的覆盖。
---@param opts { theme: string|nil, highlights: table|nil, force: boolean|nil }|nil
function M.apply(opts)
    opts = type(opts) == "table" and opts or {}
    if opts.theme ~= nil then state.theme = requested_theme(opts.theme) end
    local overrides = known(opts.highlights)
    if type(overrides) == "table" then
        for name, value in pairs(overrides) do
            if type(name) == "string" and type(value) == "table" then
                state.highlights[name] = vim.deepcopy(value)
            elseif type(name) == "string" then
                state.highlights[name] = nil
            end
        end
    end
    local name = resolved()
    -- 显式主题、reset 或配色变化时才强制写入，普通刷新让用户与着色方案优先
    local force = opts.force == true or requested_theme(opts.theme) ~= nil
        or (rendered ~= nil and rendered ~= name)
    define(PALETTES[name], force)
    define(state.highlights, true)
    rendered = name
    for _, callback in ipairs(state.listeners) do pcall(callback) end
end

--- 当前主题快照：配色名、组名与用户覆盖。
---@return { theme: string, groups: string[], highlights: table }
function M.current()
    return {
        theme = resolved(),
        groups = vim.deepcopy(M.GROUPS),
        highlights = vim.deepcopy(state.highlights),
    }
end

--- 回到默认配色并清掉用户覆盖。
function M.reset()
    state.theme = nil
    state.highlights = {}
    M.apply({ force = true })
end

--- 装载：先写基础配色，再在换色方案后补回缺省组。
local function setup()
    M.apply({})
    local group = api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
    api.nvim_create_autocmd("ColorScheme", {
        group = group,
        callback = function()
            -- 换色方案会清空高亮，这里只补缺省，不覆盖方案自身的定义
            define(PALETTES[resolved()], false)
            define(state.highlights, true)
        end,
    })
end

setup()

return M
