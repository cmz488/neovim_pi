-- 过程排版的配置与图标：取值与字形规则来自配置模块，这里只补过程视图的类别图标
local M = {}

-- 配置模块：默认值、取值归一化与角色字形都由它给出，本文件不复制这些定义
local config = require("neovimPi.config")

-- Nerd Font 字形按工具类别取，没有专属类别时退回通用工具图标
local CATEGORY_ICONS = {
    ["读取"] = "\u{f06e}",
    ["写入"] = "\u{f044}",
    ["命令"] = "\u{f018d}",
    ["搜索"] = "\u{f0ac}",
}

--- 本次渲染的配置：字段齐全，未知取值按默认处理。
---@return table { style, renderLatex, icons, glyph(key), category(name) }
function M.options()
    local value = config.get()
    return {
        style = value.style,
        renderLatex = value.renderLatex,
        icons = value.icons,
        glyph = function(key) return config.icon(key) end,
        -- 类别图标只在 Nerd Font 图标模式下给出，Unicode 模式留空
        category = function(name)
            if value.icons ~= "nerd" then return "" end
            return CATEGORY_ICONS[name or ""] or config.icon("tool")
        end,
    }
end

return M
