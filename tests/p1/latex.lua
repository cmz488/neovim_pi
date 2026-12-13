-- LaTeX 数学排版：对照本机 pi-tui 1.8.0 renderLatex 的实测输出
-- 期望值由 dist/latex.js 的 renderLatex(source, { display }) 直接生成后逐条抄录
local ROOT = vim.fn.getcwd()
vim.opt.runtimepath:prepend(ROOT)

local latex = require("neovimPi.latex")
local markdown = require("neovimPi.markdown")
local config = require("neovimPi.config")

--- 用真实配置模块；用例只改内存里的取值，不写用户配置。
local function use_config(opts)
    if opts then config.setup(opts) else config.reset() end
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function render(text, width)
    return markdown.render(text, width or 60)
end

local function joined(result)
    return table.concat(result.lines, "\n")
end

local function groups(result)
    local found = {}
    for _, mark in ipairs(result.marks or {}) do found[mark.group] = true end
    return found
end

-- 与真实 renderLatex 逐字对齐的样例：二次根式、积分、求和、上下分式、矩阵与环境
local REFERENCE = {
    { source = "\\frac{a}{b}", display = false, expected = "a/b" },
    { source = "\\sqrt{x}", display = false, expected = "√x" },
    { source = "\\sqrt{x^2 + y^2}", display = false, expected = "√(x² + y²)" },
    { source = "\\sqrt[3]{x}", display = false, expected = "∛x" },
    { source = "\\int_0^1 x^2 \\, dx", display = false, expected = "∫₀¹ x² dx" },
    { source = "\\sum_{i=1}^{n} i", display = false, expected = "∑ᵢ₌₁ⁿ i" },
    { source = "\\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}", display = false, expected = "(-b ± √(b² - 4ac))/(2a)" },
    { source = "\\lim_{x \\to 0} \\frac{\\sin x}{x}", display = false, expected = "lim[x→0] (sin x)/x" },
    { source = "\\mathbb{R}^n", display = false, expected = "ℝⁿ" },
    { source = "\\text{速度} = \\frac{s}{t}", display = false, expected = "速度 = s/t" },
    { source = "e^{i\\pi} + 1 = 0", display = false, expected = "e^(iπ) + 1 = 0" },
    { source = "\\frac{a}{b}", display = true, expected = "a\n─\nb" },
    { source = "\\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}", display = true,
      expected = "-b ± √(b² - 4ac)\n────────────────\n       2a" },
    { source = "\\int_0^1 x^2 \\, dx", display = true, expected = "1\n∫ x² dx\n0" },
    { source = "\\int_{-\\infty}^{\\infty} e^{-x^2} dx = \\sqrt{\\pi}", display = true,
      expected = "      2\n∞   -x\n∫  e   dx = √π\n-∞" },
    { source = "\\sum_{i=1}^{n} i^2 = \\frac{n(n+1)(2n+1)}{6}", display = true,
      expected = " n       n(n+1)(2n+1)\n ∑  i² = ────────────\ni=1           6" },
    { source = "\\prod_{k=1}^{n} k", display = true, expected = " n\n ∏  k\nk=1" },
    { source = "\\frac{\\partial^2 f}{\\partial x^2}", display = true, expected = "∂² f\n────\n∂ x²" },
    { source = "\\sqrt{\\frac{a}{b}}", display = true, expected = "   a\n√( ─ )\n   b" },
    { source = "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}", display = true,
      expected = "⎛ a │ b ⎞\n⎝ c │ d ⎠" },
    { source = "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}", display = false,
      expected = "⎛ a │ b ⎞\n⎝ c │ d ⎠" },
    { source = "\\begin{bmatrix} 1 & 2 \\\\ 3 & 4 \\end{bmatrix}", display = true,
      expected = "⎡ 1 │ 2 ⎤\n⎣ 3 │ 4 ⎦" },
    { source = "\\begin{cases} x^2 & x > 0 \\\\ 0 & x \\le 0 \\end{cases}", display = true,
      expected = "⎧ x² if x > 0\n⎨\n⎩ 0  if x ≤ 0" },
    { source = "\\begin{cases} 1 & x > 0 \\\\ 2 & x = 0 \\\\ 3 & x < 0 \\end{cases}", display = true,
      expected = "⎧ 1 if x > 0\n⎨ 2 if x = 0\n⎩ 3 if x < 0" },
    { source = "\\begin{align} a &= b + c \\\\ d &= e \\end{align}", display = true, expected = "a = b + c\nd = e" },
    { source = "\\begin{equation} E = mc^2 \\end{equation}", display = true, expected = "E = mc²" },
    { source = "\\lim_{n \\to \\infty} \\left(1 + \\frac{1}{n}\\right)^n = e", display = true,
      expected = "         1\nlim (1 + ─ )ⁿ = e\nn→∞      n" },
    { source = "\\operatorname*{argmax}_{x} f(x)", display = true, expected = "argmax f(x)\n  x" },
    { source = "\\pmod{7}", display = false, expected = "(mod 7)" },
    { source = "\\boxed{x^2}", display = false, expected = "[x²]" },
    { source = "\\binom{n}{k}", display = false, expected = "(n choose k)" },
    { source = "\\not\\in", display = false, expected = "∉" },
    { source = "\\underbrace{x}_{y}", display = false, expected = "x_y" },
    { source = "\\begin{alignedat}{2} a &= b & c &= d \\end{alignedat}", display = true, expected = "a = b c = d" },
    { source = "\\begin{pmatrix} a \\end{pmatrix} .", display = true, expected = "⎛ a ⎞ ." },
    { source = "\\begin{matrix} a \\\\ c \\end{matrix}", display = true, expected = "a\nc" },
}

--- 逐字对齐真实 renderLatex：分式、根式、积分、求和、矩阵与环境。
local function check_reference()
    for _, case in ipairs(REFERENCE) do
        local rendered = latex.render(case.source, { display = case.display })
        local label = (case.display and "独立 " or "行内 ") .. case.source
        assert(rendered == case.expected,
            string.format("%s\nwant: %q\ngot : %q", label, case.expected, rendered))
        print("PASS 与 renderLatex 一致：" .. label)
    end
end

--- 排版细节：分式横线宽度、矩阵列对齐与根号包裹。
local function check_layout()
    local fraction = latex.render("\\frac{a_1}{b_1} + \\frac{a_2}{b_2}", { display = true })
    check(fraction == "a₁   a₂\n── + ──\nb₁   b₂", "两个上下分式并排对齐")

    local root = latex.render("\\sqrt{\\frac{a}{b}}", { display = true }) or ""
    check(root:find("√( ─ )", 1, true) ~= nil, "根号包裹分式时用括号收边")

    local matrix = latex.render("\\begin{matrix} a & 1 \\\\ ccc & 22 \\end{matrix}", { display = true })
    check(matrix == "a   │ 1 \nccc │ 22", "矩阵列宽按最宽单元格对齐")
    local padded = latex.render("\\begin{matrix} a & bb \\\\ cc & d \\end{matrix}", { display = true })
    check(padded == "a  │ bb\ncc │ d ", "矩阵窄列用空格补齐")

    local cases = latex.render("\\begin{cases} x^2 & x > 0 \\\\ 0 & x \\le 0 \\end{cases}", { display = true }) or ""
    check(cases:find("⎨", 1, true) ~= nil, "两行的 cases 用中间花括号")

    local integral = latex.render("\\int_0^1 x^2 \\, dx", { display = true })
    check(integral == "1\n∫ x² dx\n0", "积分上下限分别排在上方与下方")

    local sum = latex.render("\\sum_{i=1}^{n} i", { display = true })
    check(sum == " n\n ∑  i\ni=1", "求和上下限分别排在上方与下方")
end

--- 语法不成立时返回 nil，由调用方保留原文。
local function check_unsupported()
    check(latex.render("\\unknowncommand{x}") == nil, "未知命令返回 nil")
    check(latex.render("\\frac{a}") == nil, "缺少参数的分式返回 nil")
    check(latex.render("\\begin{foo} x \\end{foo}", { display = true }) == nil, "未知环境返回 nil")
    check(latex.render("x^2 + y^2") == "x² + y²", "纯上下标仍然可渲染")
    check(latex.render("a } b") == nil, "多余的右花括号返回 nil")
    check(latex.render("中文 $") == "中文 $", "不在数学环境里的字符按字面输出")
end

--- 宽度：CJK 两列、组合符零宽，排版按可见宽度对齐。
local function check_width()
    check(latex.width("abc") == 3, "ASCII 宽度按字符数")
    check(latex.width("中文") == 4, "CJK 按两列")
    check(latex.width("x\u{0304}") == 1, "组合符不占列")
    local accent = latex.render("\\bar{x}", { display = true })
    check(accent == "x\u{0305}", "单字符重音用组合符叠加")
    for _, sample in ipairs({ "abc", "中文混排", "x\u{0304}y", "a∫b", "∑ 上限" }) do
        assert(markdown.width(sample) == latex.width(sample),
            string.format("宽度实现一致：%q %d vs %d", sample, markdown.width(sample), latex.width(sample)))
    end
    print("PASS markdown 与 latex 的宽度实现一致")
end

--- 行内公式：$…$ 与 \(…\) 渲染成 Unicode 并获得数学高亮。
local function check_inline()
    use_config({ renderLatex = true })
    local result = render("公式 $E = mc^2$ 与 \\(a^2 + b^2\\) 并列。")
    check(joined(result):find("E = mc²", 1, true) ~= nil, "行内 $…$ 渲染成 Unicode")
    check(joined(result):find("a² + b²", 1, true) ~= nil, "行内 \\(…\\) 渲染成 Unicode")
    check(joined(result):find("$", 1, true) == nil, "行内公式的分隔符不进入正文")
    local found = groups(result)
    check(found.PiMath, "行内公式使用 PiMath 高亮")
    local math_marks = 0
    for _, mark in ipairs(result.marks) do
        if mark.group == "PiMath" then math_marks = math_marks + 1 end
    end
    check(math_marks == 2, "两段行内公式各一条高亮")

    local mixed = render("**加粗 $a^2$ 收尾** 与 `x = $y$` 代码")
    check(joined(mixed):find("加粗 a² 收尾", 1, true) ~= nil, "强调里的公式照常渲染")
    check(joined(mixed):find("x = $y$", 1, true) ~= nil, "行内代码里的 $ 保持原样")
end

--- 独立公式：$$…$$ 与 \[…\]，含多行排版与后续正文。
local function check_display()
    use_config({ renderLatex = true })
    local result = render("看图：\n\n$$\n\\frac{a}{b}\n$$\n\n结束。")
    local text = joined(result)
    check(text:find("a\n─\nb", 1, true) ~= nil, "$$…$$ 渲染成上下分式")
    check(text:find("结束。", 1, true) ~= nil, "独立公式之后的正文继续渲染")
    check(text:find("$$", 1, true) == nil, "独立公式的分隔符不进入正文")
    check(groups(result).PiMath, "独立公式使用 PiMath 高亮")

    local bracket = render("\\[\n\\sum_{i=1}^{n} i\n\\]")
    check(joined(bracket) == " n\n ∑  i\ni=1", "\\[…\\] 渲染成上下限求和")

    local same_line = render("$$ \\sqrt{x^2 + y^2} $$")
    check(joined(same_line) == "√(x² + y²)", "同一行闭合的 $$…$$ 也能识别")
end

--- 裸环境：equation、align、cases 与矩阵行不需要 $$ 包裹。
local function check_environments()
    use_config({ renderLatex = true })
    local equation = render("\\begin{equation}\nE = mc^2\n\\end{equation}")
    check(joined(equation) == "E = mc²", "裸 equation 环境渲染成 Unicode")

    local align = render("\\begin{align}\n a &= b + c \\\\\n d &= e\n\\end{align}")
    check(joined(align) == "a = b + c\nd = e", "裸 align 环境按行渲染")

    local cases = render("\\begin{cases}\n x^2 & x > 0 \\\\\n 0 & x \\le 0\n\\end{cases}")
    check(joined(cases):find("⎧ x² if x > 0", 1, true) ~= nil, "裸 cases 环境画花括号")

    local matrix = render("\\begin{pmatrix}\n a & b \\\\\n c & d\n\\end{pmatrix}")
    check(joined(matrix) == "⎛ a │ b ⎞\n⎝ c │ d ⎠", "裸矩阵环境带定界符")
end

--- 代码围栏：latex/math 围栏按公式渲染，普通围栏只美化框线。
local function check_fences()
    use_config({ renderLatex = true })
    local math_fence = render("```latex\n\\frac{a}{b}\n```")
    check(joined(math_fence) == "a\n─\nb", "latex 围栏按独立公式渲染")

    local math_alias = render("```math\n\\sqrt{x}\n```")
    check(joined(math_alias) == "√x", "math 围栏同样按公式渲染")

    local broken = render("```latex\n\\unknowncommand{x}\n```")
    check(joined(broken):find("\\unknowncommand{x}", 1, true) ~= nil, "无法渲染的公式围栏保留原文")
    check(groups(broken).PiCode ~= nil, "公式围栏降级后仍是代码高亮")
end

--- 代码框：rails 只画横线，rounded 补四角，窄窗整套退回横线。
local function check_code_frame()
    use_config({ style = "rails", renderLatex = true })
    local rails = render("```lua\nlocal x = 1\nprint(x)\n```")
    local rails_text = joined(rails)
    check(rails_text:find("── lua ", 1, true) ~= nil, "rails 用横线加语言标记")
    check(rails_text:find("  local x = 1", 1, true) ~= nil, "rails 正文缩进两列、不画侧边")
    check(rails_text:find("╭", 1, true) == nil and rails_text:find("╰", 1, true) == nil, "rails 不出现圆角")
    check(rails_text:find("|", 1, true) == nil and rails_text:find("│", 1, true) == nil, "rails 不出现侧边线")
    check(rails_text:find("```", 1, true) == nil, "围栏标记不进入正文")
    check(groups(rails).PiCode ~= nil, "代码内容使用 PiCode 高亮")
    check(groups(rails).PiBorder ~= nil, "框线使用 PiBorder 高亮")

    use_config({ style = "rounded" })
    local rounded = render("```lua\nlocal x = 1\nprint(x)\n```")
    local rounded_text = joined(rounded)
    check(rounded_text:find("╭─ lua ", 1, true) ~= nil, "rounded 顶线用圆角")
    check(rounded_text:find("│ local x = 1", 1, true) ~= nil, "rounded 正文带侧边线")
    check(rounded_text:find("╰", 1, true) ~= nil, "rounded 收尾线用圆角")

    local narrow = render("```lua\nlocal x = 1\nprint(x)\n```", 14)
    local narrow_text = joined(narrow)
    check(narrow_text:find("── lua ", 1, true) ~= nil, "窄窗放不下盒子时退回横线")
    check(narrow_text:find("╭", 1, true) == nil and narrow_text:find("│", 1, true) == nil, "窄窗不混用圆角与侧边")
    check(narrow_text:find("  local x = 1", 1, true) ~= nil, "窄窗仍保留代码内容")

    use_config({ style = "bogus" })
    check(config.get().style == "rails", "非法样式退回 rails")
    check(joined(render("```lua\nx\n```")):find("── lua ", 1, true) ~= nil, "非法样式下代码框按 rails 画")
end

--- 未闭合的公式围栏不提前排版：保留围栏内的原文，闭合后才排版。
local function check_fence_stream()
    use_config({ style = "rails", renderLatex = true })
    local open = render("```latex\n\\frac{a}{b}")
    check(open.open == true, "未闭合的公式围栏标记为流式")
    check(joined(open) == "\\frac{a}{b}", "未闭合时逐字保留公式原文")
    check(joined(open):find("─", 1, true) == nil, "未闭合时不画排版横线")

    local closed = render("```latex\n\\frac{a}{b}\n```")
    check(closed.open == false, "闭合后不再是流式")
    check(joined(closed) == "a\n─\nb", "闭合后排版成上下分式")
end

--- 表格单元格：复用行内解析，先渲染再算列宽；表头与正文同规则。
local function check_table_cells()
    use_config({ style = "rails", renderLatex = true })

    -- 单列最小样例：单元格里的 $…$ 渲染成 Unicode，列宽按渲染后文本算
    local min = render("| a |\n| --- |\n| $x^2$ |")
    check(joined(min) == "a\n───\nx²", "表格单元格渲染 $…$：got " .. vim.inspect(min.lines))
    check(joined(min):find("$", 1, true) == nil, "单元格公式的分隔符不进入正文")

    -- 表头同样渲染；中文与公式混排按可见宽度对齐
    local header = render("| $E$ | 公式 |\n| --- | --- |\n| 1 | $\\sqrt{2}$ |")
    check(header.lines[1] == "E   │ 公式", "表头单元格渲染公式")
    check(header.lines[2] == "────┼─────",
        "列宽按渲染后的可见宽度分配：got " .. vim.inspect(header.lines[2]))
    check(header.lines[3] == "1   │ √2", "正文单元格渲染根式")

    -- $$、\(…\)、\[…\] 三种定界在单元格里同样识别
    for _, sample in ipairs({ "$$x^2$$", "\\(x^2\\)", "\\[x^2\\]" }) do
        local cell = render("| " .. sample .. " |\n| --- |")
        check(cell.lines[1] == "x²", "单元格识别定界符 " .. sample .. "：got " .. vim.inspect(cell.lines[1]))
    end

    -- 转义竖线不是列分隔；公式内部的竖线也不是
    local escaped = render("| a \\| b | c |\n| --- | --- |\n| 1 | 2 |")
    check(escaped.lines[1] == "a | b │ c", "转义竖线留在单元格内：got " .. vim.inspect(escaped.lines[1]))
    check(escaped.lines[2] == "──────┼────",
        "转义竖线不产生额外列：got " .. vim.inspect(escaped.lines[2]))
    local inside = render("| $\\left|x\\right|$ | c |\n| --- | --- |\n| 1 | 2 |")
    check(inside.lines[1] == "|x| │ c", "公式内部的竖线不切列：got " .. vim.inspect(inside.lines[1]))

    -- 行高取单元格渲染后的最大行数，矩阵两半各占一行
    local matrix = "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}"
    local tall = render("| a | 矩阵 |\n| --- | --- |\n| 1 | $" .. matrix .. "$ |")
    check(#tall.lines == 4, "多行单元格按渲染行数撑高表格：got " .. vim.inspect(tall.lines))
    check(tall.lines[3] == "1   │ ⎛ a │ b ⎞", "矩阵首行落在表格首行")
    check(tall.lines[4] == "    │ ⎝ c │ d ⎠", "矩阵续行落在表格续行，空闲列留空")
    for _, line in ipairs(tall.lines) do
        check(line:find("\n", 1, true) == nil, "表格行不含内部换行")
    end

    -- 字节高亮：每段公式的 PiMath 片段正好覆盖该行的渲染文字
    local function math_texts(result)
        local found = {}
        for _, mark in ipairs(result.marks or {}) do
            if mark.group == "PiMath" then
                local line = result.lines[mark.row + 1] or ""
                found[#found + 1] = { row = mark.row, text = line:sub(mark.col + 1, mark.end_col) }
            end
        end
        return found
    end
    local tall_parts = math_texts(tall)
    check(#tall_parts == 2, "矩阵两行各有一条 PiMath 高亮：got " .. #tall_parts)
    check(tall_parts[1].row == 2 and tall_parts[1].text == "⎛ a │ b ⎞", "矩阵首行高亮贴合该行")
    check(tall_parts[2].row == 3 and tall_parts[2].text == "⎝ c │ d ⎠", "矩阵续行高亮贴合该行")
    local header_parts = math_texts(header)
    check(#header_parts == 2, "表头与正文的公式各一条高亮")
    check(header_parts[1].row == 0 and header_parts[1].text == "E", "表头公式高亮落在表头行")

    -- 窄窗：单元格按列宽折行，折出来的每行都不超宽
    local narrow = render("| $aaaa + bbbb$ |\n| --- |\n| 尾 |", 10)
    check(narrow.lines[1] == "aaaa + " and narrow.lines[2] == "bbbb",
        "窄窗下单元格内容折行：got " .. vim.inspect(narrow.lines))
    check(narrow.lines[3] == "──────────" and narrow.lines[4] == "尾",
        "折行后分隔线与后续行照常输出：got " .. vim.inspect(narrow.lines))
    for _, line in ipairs(narrow.lines) do
        check(markdown.width(line) <= 10, "折行后的表格行不超宽：" .. line)
    end
    check(narrow.lines[1] .. narrow.lines[2] == "aaaa + bbbb", "折行不丢字符")
    local narrow_marks = math_texts(narrow)
    check(#narrow_marks == 2, "折行后的公式每行各一段高亮：got " .. #narrow_marks)
    -- 保护：金额与行内代码不进入数学
    local protected = render("| 花费 $5 与 $10 | `$x$` |\n| --- | --- |\n| 1 | 2 |")
    check(protected.lines[1] == "花费 $5 与 $10 │ $x$",
        "单元格里的金额与行内代码保持原样：got " .. vim.inspect(protected.lines[1]))

    -- 关闭渲染：单元格逐字保留
    use_config({ renderLatex = false })
    local off = render("| 公式 |\n| --- |\n| $x^2$ |")
    check(joined(off):find("$x^2$", 1, true) ~= nil, "关闭渲染时单元格保留公式原文")
    check(groups(off).PiMath == nil, "关闭渲染时单元格不产出数学高亮")

    -- 失败降级：单元格回到原文，仍带表格高亮
    use_config({ renderLatex = true })
    local failed = render("| 公式 |\n| --- |\n| $\\unknowncommand{x}$ |")
    check(joined(failed):find("$\\unknowncommand{x}$", 1, true) ~= nil, "渲染失败时单元格保留原文")
    check(groups(failed).PiMath == nil, "降级的单元格不产出数学高亮")
    check(groups(failed).PiMarkdownTable ~= nil, "降级的单元格仍在表格里")

    -- 流式：未闭合的单元格公式不提前排版
    local streaming = render("| 公式 |\n| --- |\n| $x^2")
    check(joined(streaming):find("$x^2", 1, true) ~= nil, "未闭合的单元格公式保留原文")
end

--- 一行里首个 │ 之前的显示宽度；没有 │ 时返回 nil。
---@param line string
---@return integer|nil
local function separator_column(line)
    local at = line:find("│", 1, true)
    if not at then return nil end
    return markdown.width(line:sub(1, at - 1))
end

--- 所有带 │ 的行，首个 │ 必须落在同一显示列。
---@param result table markdown.render 的结果
---@param label string
local function check_aligned(result, label)
    local expected
    for index, line in ipairs(result.lines) do
        local column = separator_column(line)
        if column then
            expected = expected or column
            check(column == expected, ("%s：第 %d 行的 │ 落在第 %d 显示列，期望第 %d 列：%q")
                :format(label, index, column, expected, line))
        end
    end
    check(expected ~= nil, label .. "：至少有一行带列分隔")
end

--- 表格列宽补齐：非末列按显示宽度补空格，末列不补，矩阵续行的空闲列也补齐。
local function check_table_padding()
    use_config({ style = "rails", renderLatex = true })

    -- 表头宽、正文短：短格补到列宽，首个 │ 对齐
    local short = render("| Header | B |\n| --- | --- |\n| a | c |")
    check(short.lines[1] == "Header │ B", "宽表头本身不补：got " .. vim.inspect(short.lines[1]))
    check(short.lines[3] == "a" .. string.rep(" ", 6) .. "│ c",
        "短格按显示宽度补齐：got " .. vim.inspect(short.lines[3]))
    check(short.lines[3]:find(" ", #short.lines[3], true) == nil, "末列不补空格")
    check_aligned(short, "两列")

    -- 三列混排：中文、英文、两行单列矩阵，行高按矩阵拿两行
    local mixed = render(table.concat({
        "| 名称 name | 值 | 备注 |",
        "| --- | --- | --- |",
        "| 中文 | ok | 说明 |",
        "| x | $\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}$ | 尾 |",
    }, "\n"), 60)
    check_aligned(mixed, "三列混排")
    check(#mixed.lines == 5, "矩阵单元格把表格撑成两行：got " .. vim.inspect(mixed.lines))
    local tail = mixed.lines[5]
    check(tail:sub(1, 2) ~= " │" and separator_column(tail) == separator_column(mixed.lines[1]),
        "矩阵续行的空闲列也用空格补齐：got " .. vim.inspect(tail))
    for _, line in ipairs(mixed.lines) do
        check(line:sub(-1) ~= " ", "表格行不以空格收尾：" .. line)
    end

    -- 补齐后的字节列：PiMath 片段仍只盖住矩阵文字
    local covered = {}
    for _, mark in ipairs(mixed.marks or {}) do
        if mark.group == "PiMath" then
            local line = mixed.lines[mark.row + 1] or ""
            covered[#covered + 1] = line:sub(mark.col + 1, mark.end_col)
        end
    end
    check(#covered == 2 and covered[1] == "⎛ a │ b ⎞" and covered[2] == "⎝ c │ d ⎠",
        "补齐后后列公式的字节范围仍贴合文字：got " .. vim.inspect(covered))

    -- 窄窗：补齐不把表格撑出可用宽度
    local narrow = render(table.concat({
        "| 名称 name | 值 | 备注 |",
        "| --- | --- | --- |",
        "| 中文 | ok | 说明 |",
    }, "\n"), 24)
    check_aligned(narrow, "窄窗三列")
    for _, line in ipairs(narrow.lines) do
        check(markdown.width(line) <= 24, "窄窗补齐后不超宽：" .. line)
    end

    -- 单列表格的唯一列是末列，不补空格
    local single = render("| a |\n| --- |\n| $x^2$ |")
    check(joined(single) == "a\n───\nx²", "单列表格不补末列：got " .. vim.inspect(single.lines))
end

--- 保护：金额、shell 变量、转义、行内代码与流式未完成都不进入数学。
local function check_protection()
    use_config({ renderLatex = true })
    local money = "花费 $5 和 $10，共 $15。"
    check(joined(render(money)) == money, "金额保持原样")

    local shell = "变量 $HOME 与 $PATH 保持不变"
    check(joined(render(shell)) == shell, "shell 变量保持原样")

    local escaped = "价格 \\$5 不是公式"
    check(joined(render(escaped)) == "价格 $5 不是公式", "转义的美元符按字面输出")

    local code = "代码 `$x$` 与公式 $y$ 不同"
    local code_text = joined(render(code))
    check(code_text:find("$x$", 1, true) ~= nil, "行内代码里的公式不渲染")
    check(code_text:find(" 与公式 y 不同", 1, true) ~= nil, "行内代码之外的公式照常渲染")

    local streaming = "计算 $x^2 +"
    check(joined(render(streaming)) == streaming, "流式未闭合的行内公式保留原文")

    local open_display = "$$\n\\frac{a}{b}"
    local open_text = joined(render(open_display))
    check(open_text:find("\\frac{a}{b}", 1, true) ~= nil, "流式未闭合的独立公式保留原文")
    check(open_text:find("─", 1, true) == nil, "未闭合的独立公式不做排版")

    local table_inside = "$$\n| a | b |\n| --- | --- |\n| 1 | 2 |\n$$"
    local table_text = joined(render(table_inside))
    check(table_text:find("a   │ b", 1, true) ~= nil, "数学块里的表格按表格渲染")
    check(table_text:find("────┼────", 1, true) ~= nil, "表格分隔线不被公式吞掉")
end

--- 窄窗：二维排版放不下时按原始行退回，定界符与缩进逐字保留。
local function check_narrow()
    use_config({ renderLatex = true })
    local source = "$$\n  \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}\n$$"
    local wide = joined(render(source, 60))
    check(wide:find("─", 1, true) ~= nil, "宽窗下排版成分式")

    local narrow = joined(render(source, 12))
    check(narrow == source, "窄窗下逐字退回原文，含 $$ 与缩进")
    check(narrow:find("─", 1, true) == nil, "窄窗下不画排版横线")
end

--- 关闭渲染时按原始行保留，定界符与空白都不改写。
local function check_disabled()
    use_config({ renderLatex = false })
    local block = "$$\n  \\frac{a}{b}\n$$"
    local result = render("公式 $E = mc^2$\n\n" .. block .. "\n\n```latex\n\\sqrt{x}\n```")
    local text = joined(result)
    check(text:find("$E = mc^2$", 1, true) ~= nil, "关闭后行内公式保留原文")
    check(text:find(block, 1, true) ~= nil, "关闭后独立公式连 $$ 与缩进逐字保留")
    check(text:find("\\sqrt{x}", 1, true) ~= nil, "关闭后公式围栏保留原文")
    check(groups(result).PiMath == nil, "关闭后不产出数学高亮")

    local bracket = "\\[\n  a = b\n\\]"
    check(joined(render(bracket)) == bracket, "关闭后 \\[…\\] 连定界符逐字保留")

    use_config({ renderLatex = true })
    check(joined(render("公式 $E = mc^2$")) == "公式 E = mc²", "重新开启后恢复排版")
end

--- 渲染失败时同样按原始行退回，不丢定界符、空行与缩进。
local function check_fallback_verbatim()
    use_config({ style = "rails", renderLatex = true })
    local block = "$$\n  \\unknowncommand{x}\n\n  y = 1\n$$"
    local text = joined(render(block))
    check(text == block, "语法不支持时逐字退回原文，含 $$、空行与缩进")

    local bracket = "\\[\n\\frac{a}{b} + \\unknowncommand{c}\n\\]"
    check(joined(render(bracket)) == bracket, "\\[…\\] 失败时同样逐字保留")

    local environment = "\\begin{align}\n a &= \\unknowncommand{b} \\\\\n\\end{align}"
    check(joined(render(environment)) == environment, "裸环境失败时逐字保留环境行")

    -- 表格里的 $$ 不是公式块：表格照常渲染，原文留空行
    local table_math = "$$\n| a | b |\n| --- | --- |\n$$"
    local table_text = joined(render(table_math))
    check(table_text:find("a   │ b", 1, true) ~= nil, "数学块里的表格仍按表格渲染")
end

--- 行内接口：M.inline 保留字节列与样式片段。
--- 行内多行结果：矩阵与 cases 会打出多行，必须按真实行拆开且保留前后文字。
local function check_inline_multiline()
    use_config({ style = "rails", renderLatex = true })
    local matrix = "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}"

    -- 单独 $矩阵$：与 pi-tui 的 renderLatex 输出逐行一致
    local alone = render("$" .. matrix .. "$")
    local expected_alone = vim.split(latex.render(matrix, { display = false }) or "", "\n", { plain = true })
    check(#alone.lines == #expected_alone, "单独矩阵的行数与 renderLatex 一致")
    for index, line in ipairs(expected_alone) do
        check(alone.lines[index] == line, "单独矩阵第 " .. index .. " 行与 renderLatex 一致")
    end

    -- 前后文字：前文留在首行，后文留在末行
    local paragraph = render("矩阵 $" .. matrix .. "$ 结束")
    check(#paragraph.lines == 2, "段落里的矩阵拆成两行")
    check(paragraph.lines[1] == "矩阵 ⎛ a │ b ⎞", "前文留在矩阵首行")
    check(paragraph.lines[2] == "⎝ c │ d ⎠ 结束", "后文留在矩阵末行")

    -- 缓冲区能直接写入：任何一行都不带内部换行
    local buf = vim.api.nvim_create_buf(false, true)
    local ok, err = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, paragraph.lines)
    check(ok, "行内矩阵结果可以直接写入缓冲区" .. (ok and "" or ("：" .. tostring(err))))
    for _, line in ipairs(paragraph.lines) do
        check(line:find("\n", 1, true) == nil, "行内矩阵拆出的行不含内部换行")
    end
    vim.api.nvim_buf_delete(buf, { force = true })

    -- 引用与列表：续行沿用引用边线与列表缩进
    local quote = render("> 引用 $" .. matrix .. "$ 收尾")
    check(quote.lines[1] == "│ 引用 ⎛ a │ b ⎞" and quote.lines[2] == "│ ⎝ c │ d ⎠ 收尾", "引用里的矩阵续行带边线")
    local list = render("- 项目 $" .. matrix .. "$ 收尾")
    check(list.lines[1] == "• 项目 ⎛ a │ b ⎞" and list.lines[2] == "  ⎝ c │ d ⎠ 收尾", "列表里的矩阵续行按项目符号缩进")

    -- 字节高亮：每行的 PiMath 片段正好覆盖该行的矩阵文字
    local function math_texts(result)
        local found = {}
        for _, mark in ipairs(result.marks) do
            if mark.group == "PiMath" then
                local line = result.lines[mark.row + 1] or ""
                found[#found + 1] = { row = mark.row, text = line:sub(mark.col + 1, mark.end_col) }
            end
        end
        return found
    end
    local parts = math_texts(paragraph)
    check(#parts == 2, "段落里的矩阵两行各有一条 PiMath 高亮")
    check(parts[1].row == 0 and parts[1].text == "⎛ a │ b ⎞", "首行高亮范围贴合矩阵首行")
    check(parts[2].row == 1 and parts[2].text == "⎝ c │ d ⎠", "续行高亮范围贴合矩阵续行")

    -- 强调跨行：加粗覆盖拆开后的两行
    local bold = render("**粗 $" .. matrix .. "$ 尾**")
    local bold_rows, math_rows = {}, {}
    for _, mark in ipairs(bold.marks) do
        if mark.group == "PiMarkdownBold" then bold_rows[mark.row] = true end
        if mark.group == "PiMath" then math_rows[mark.row] = true end
    end
    check(bold_rows[0] and bold_rows[1], "强调跨行后两行都带加粗")
    check(math_rows[0] and math_rows[1], "强调里的矩阵两行都带数学高亮")

    -- 后续行号：紧跟其后的标题行号按拆行后的真实行数计算
    local grown = render("段前\n\n$" .. matrix .. "$\n\n## 标题")
    check(#grown.lines == 6, "矩阵之后的正文行号按真实行递增")
    local heading
    for _, mark in ipairs(grown.marks) do
        if mark.group == "PiMarkdownHeading2" then heading = mark end
    end
    check(heading ~= nil and heading.row == 5, "标题高亮落在拆行后的真实行号上")

    -- cases 同样是多行结果
    local cases = render("值 $\\begin{cases} 1 & x > 0 \\\\ 2 & x < 0 \\end{cases}$ 结束")
    check(#cases.lines == 3, "行内 cases 拆成三行")
    check(cases.lines[1]:find("值 ⎧", 1, true) ~= nil and cases.lines[3]:find("结束", 1, true) ~= nil,
        "cases 的首尾文字各留在自己的行")
end

local function check_inline_api()
    local plain, marks = markdown.inline("前 **粗体** 后 $a^2$")
    check(plain == "前 粗体 后 a²", "M.inline 返回纯文本")
    local found = {}
    for _, mark in ipairs(marks) do found[mark.group] = plain:sub(mark.col + 1, mark.end_col) end
    check(found.PiMarkdownBold == "粗体", "加粗片段按字节定位")
    check(found.PiMath == "a²", "数学片段按字节定位")
end

local function run()
    check_reference()
    check_layout()
    check_unsupported()
    check_width()
    check_inline()
    check_display()
    check_environments()
    check_fences()
    check_code_frame()
    check_fence_stream()
    check_inline_multiline()
    check_table_cells()
    check_table_padding()
    check_protection()
    check_narrow()
    check_disabled()
    check_fallback_verbatim()
    check_inline_api()
end

local ok, err = xpcall(run, debug.traceback)
local messages = vim.fn.execute("messages")
config.reset()
if not ok then
    print(err)
    print("=== messages ===")
    print(messages)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
