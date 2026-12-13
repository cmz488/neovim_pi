--- 面板外观配置：视觉风格、图标集与公式渲染开关。
---
--- 零配置即可用：默认 rails 横线样式、Unicode 图标、开启公式排版。`setup()` 只改
--- 传入的字段，未传的字段保持原值；不读写任何用户配置文件，也不写磁盘。
---
--- 本模块是默认值、取值归一化与角色字形的唯一定义处：取值在 `setup()` 写入时归一化
--- 一次，读取一律返回独立副本。全插件只看 `get()` 与 `icon()` 两个入口。
local M = {}

-- 可选风格：rails 只画上下横线，rounded 补齐四角。
local STYLES = { "rails", "rounded" }
-- 可选图标集：unicode 用字符本身，nerd 用 Nerd Font 字形。
local ICON_SETS = { "unicode", "nerd" }

local DEFAULTS = {
    style = "rails",
    renderLatex = true,
    icons = "unicode",
}

-- 角色图标：只给字形，间距由调用方补；unicode 与 nerd 一一对应
local GLYPHS = {
    unicode = {
        user = "❯",
        assistant = "✻",
        tool = "⚙",
        thinking = "✎",
        error = "✗",
        warning = "▲",
    },
    nerd = {
        user = "\u{f007}", -- fa-user
        assistant = "\u{f0d0}", -- fa-magic
        tool = "\u{f0ad}", -- fa-wrench
        thinking = "\u{f0eb}", -- fa-lightbulb-o
        error = "\u{f00d}", -- fa-times
        warning = "\u{f071}", -- fa-warning
    },
}

local current = vim.deepcopy(DEFAULTS)

local function pick(value, allowed, fallback)
    for _, candidate in ipairs(allowed) do
        if value == candidate then return value end
    end
    return fallback
end

--- 当前配置的独立副本；调用方改它不会影响已生效的配置。
---@return { style: string, renderLatex: boolean, icons: string }
function M.get()
    return vim.deepcopy(current)
end

--- 当前的角色字形；未知 key 返回空串，调用方无需再判空分支。
---@param key string user、assistant、tool、thinking、error 或 warning
---@return string
function M.icon(key)
    local set = GLYPHS[current.icons] or GLYPHS.unicode
    return set[key] or ""
end

--- 合并一次配置：取值在这里归一化后写入，未知取值回落到默认值，布尔字段只认真正的布尔。
---@param opts table|nil 只含需要改动的字段
---@return { style: string, renderLatex: boolean, icons: string }
function M.setup(opts)
    if type(opts) ~= "table" then return M.get() end
    local next_value = vim.deepcopy(current)
    if opts.style ~= nil then next_value.style = pick(opts.style, STYLES, DEFAULTS.style) end
    if opts.renderLatex ~= nil then next_value.renderLatex = opts.renderLatex == true end
    if opts.icons ~= nil then next_value.icons = pick(opts.icons, ICON_SETS, DEFAULTS.icons) end
    current = next_value
    return M.get()
end

--- 回到零配置默认值；测试与重载用。
---@return { style: string, renderLatex: boolean, icons: string }
function M.reset()
    current = vim.deepcopy(DEFAULTS)
    return M.get()
end

return M
