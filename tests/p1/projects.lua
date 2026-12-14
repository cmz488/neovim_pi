-- 两个隔离项目：根目录选择、进程复用、切换与隐藏、退出清理、崩溃后重启
local ROOT = vim.fn.getcwd()
local harness = dofile(ROOT .. "/tests/p1/harness.lua")
local DIR = vim.fn.tempname()
local A = DIR .. "/app 甲"
local B = DIR .. "/app 乙"
local LOOSE = DIR .. "/无仓库"
local LAUNCH = DIR .. "/launch.log"
local LOG = DIR .. "/stdin.log"

for _, dir in ipairs({ A, B }) do
    vim.fn.mkdir(dir .. "/.git", "p")
    vim.fn.writefile({ "x" }, dir .. "/f.txt")
end
vim.fn.mkdir(LOOSE, "p")
vim.fn.writefile({ "y" }, LOOSE .. "/f.txt")
vim.fn.mkdir(DIR .. "/bin", "p")
vim.fn.writefile({
    "#!/bin/sh",
    "exec " .. vim.fn.shellescape(vim.fn.exepath("node")) .. " "
        .. vim.fn.shellescape(ROOT .. "/tests/p1/projectPi.js") .. ' "$(pwd)" "$@"',
}, DIR .. "/bin/pi")
vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")

local pi = harness.start({
    root = ROOT,
    cwd = DIR,
    columns = 140,
    lines = 42,
    env = {
        PATH = DIR .. "/bin:" .. vim.env.PATH,
        HOME = DIR,
        PI_CODING_AGENT_DIR = DIR .. "/agent",
        NVIM_PI_LAUNCH = LAUNCH,
        NVIM_PI_FAKE_LOG = LOG,
        LANG = "en_US.UTF-8",
        TERM = "xterm-256color",
    },
    timeout = 15000,
})

local function real(path) return assert(vim.uv.fs_realpath(path)) end
local A_ROOT, B_ROOT, DIR_ROOT = real(A), real(B), real(DIR)

local function wait_for(label, condition) return harness.wait_for(pi, label, condition) end
local function window_count() return #harness.windows(pi) end
local function panels(root, kind) return harness.of_root(pi, kind, root) end
local function output_text(root) return harness.output_text(pi, root) end

local function launches()
    if vim.fn.filereadable(LAUNCH) == 0 then return {} end
    return vim.fn.readfile(LAUNCH)
end

local function launched(root)
    local count = 0
    for _, line in ipairs(launches()) do
        if line == root then count = count + 1 end
    end
    return count
end

-- 统计真实存活的项目进程，命令由包装脚本把项目目录作为第一个参数传入
local function processes(root)
    local listing = vim.fn.system({ "ps", "-A", "-ww", "-o", "command" })
    local count = 0
    for line in listing:gmatch("[^\n]+") do
        if line:find("projectPi.js", 1, true) and line:find(root, 1, true) then
            count = count + 1
        end
    end
    return count
end

-- 按项目根取替身收到的 prompt 原文，验证崩溃后不自动重发
local function prompts(root)
    if vim.fn.filereadable(LOG) == 0 then return {} end
    local found = {}
    for _, line in ipairs(vim.fn.readfile(LOG)) do
        local owner, payload = line:match("^(.-)\t(.*)$")
        local ok, record = pcall(vim.json.decode, payload or "")
        if ok and owner == root and type(record) == "table" and record.type == "prompt" then
            found[#found + 1] = record.message
        end
    end
    return found
end

local function count_of(list, value)
    local count = 0
    for _, item in ipairs(list) do
        if item == value then count = count + 1 end
    end
    return count
end

local function check_root_and_reuse()
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    wait_for("从 Git 仓库根启动 pi", function() return launched(A_ROOT) == 1 end)
    assert(window_count() == 3, "打开面板后的窗口数不是 3：" .. window_count())
    pi.command("PiChat")
    pi.command("PiChat")
    assert(launched(A_ROOT) == 1, "重复打开同一项目启动了多个进程")
    assert(window_count() == 3, "重复打开同一项目多开了窗口：" .. window_count())
    print("PASS 同一项目反复打开复用一个进程")

    harness.edit(pi, LOOSE .. "/f.txt")
    pi.command("PiChat")
    wait_for("无仓库时用当前工作目录启动", function() return launched(DIR_ROOT) == 1 end)
    assert(launched(A_ROOT) == 1, "切到无仓库目录后丢掉了项目甲的进程")
    assert(window_count() == 3, "切换项目后窗口数不是 3：" .. window_count())
    assert(#panels(A_ROOT, "pioutput") == 0, "切换项目后旧项目的面板没有收起")
    assert(#panels(DIR_ROOT, "pioutput") == 1, "新项目的输出区没有打开")
    print("PASS 仓库根优先，无仓库时回退到工作目录")
end

local function check_switch_keeps_state()
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    assert(window_count() == 3, "切回项目甲后窗口数不是 3：" .. window_count())
    assert(#panels(DIR_ROOT, "pioutput") == 0, "切回后无仓库目录的面板没有收起")
    local text = output_text(A_ROOT)
    local banners = select(2, text:gsub("pi 已连接", ""))
    assert(banners == 1, "切回项目甲重启了进程或重复插入连接行：" .. banners)
    assert(launched(A_ROOT) == 1, "切回项目甲重启了进程")
    print("PASS 切换项目保留对话且只显示一个面板")
end

local function check_hide_keeps_running()
    harness.submit(pi, "慢一点")
    wait_for("慢流开始", function() return output_text(A_ROOT):find("慢", 1, true) ~= nil end)
    local view = panels(A_ROOT, "pioutput")[1]
    pi.live("vim.api.nvim_win_set_width((...), 44)", { view.win })
    pi.command("PiHide")
    assert(window_count() == 1, "PiHide 后仍有面板窗口：" .. window_count())
    wait_for("隐藏期间仍收到输出", function()
        return output_text(A_ROOT):find("慢流一二三", 1, true) ~= nil
    end)
    harness.set_draft(pi, "隐藏期间的草稿", A_ROOT)
    pi.command("PiToggle")
    local view_again = panels(A_ROOT, "pioutput")[1]
    assert(view_again, "PiToggle 没有重新打开输出区")
    assert(view_again.width == 44, "重开后宽度没有恢复：" .. view_again.width)
    local prompt = panels(A_ROOT, "piprompt")[1]
    assert(prompt.text == "隐藏期间的草稿", "重开后丢失草稿：" .. prompt.text)
    local text = output_text(A_ROOT)
    assert(select(2, text:gsub("慢流一二三", "")) == 1, "重开重复插入隐藏期间的输出\n" .. text)
    print("PASS 隐藏不结束任务，重开恢复宽度、草稿和隐藏期间的输出")
end

local function check_quit_only_current()
    harness.edit(pi, B .. "/f.txt")
    pi.command("PiChat")
    wait_for("项目乙启动自己的进程", function() return launched(B_ROOT) == 1 end)
    harness.submit(pi, "乙收到吗")
    wait_for("项目乙的回复", function() return output_text(B_ROOT):find("收到：乙收到吗", 1, true) ~= nil end)
    assert(processes(A_ROOT) == 1 and processes(B_ROOT) == 1, "两个项目应各有一个进程")
    pi.command("PiQuit")
    vim.wait(3000, function() return processes(B_ROOT) == 0 end)
    assert(processes(B_ROOT) == 0, "PiQuit 没有结束项目乙的进程")
    assert(processes(A_ROOT) == 1, "PiQuit 结束了别的项目的进程")
    assert(#panels(B_ROOT, "pioutput") == 0 and #panels(B_ROOT, "piprompt") == 0, "PiQuit 没有关闭项目乙的面板")
    print("PASS PiQuit 只结束当前项目")

    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    assert(window_count() == 3, "切回项目甲后窗口数不是 3：" .. window_count())
    local text = output_text(A_ROOT)
    assert(text:find("慢流一二三", 1, true), "项目甲的对话没有保留\n" .. text)
    assert(launched(A_ROOT) == 1 and processes(A_ROOT) == 1, "项目甲的进程被重启")
    print("PASS 项目甲进程与对话在项目乙退出后仍在")
end

local function check_crash_and_late_events()
    harness.submit(pi, "崩溃一次")
    wait_for("崩溃后追加退出原因", function()
        return output_text(A_ROOT):find("[退出] pi 退出，状态码 3", 1, true) ~= nil
    end)
    assert(panels(A_ROOT, "piprompt")[1].text == "崩溃一次", "崩溃后丢失草稿")
    local before = output_text(A_ROOT)
    assert(before:find("崩前片段", 1, true), "崩溃前的正文没有保留\n" .. before)
    assert(count_of(prompts(A_ROOT), "崩溃一次") == 1, "崩溃提示被发送了多次")

    pi.command("PiChat")
    wait_for("崩溃后重启进程", function() return launched(A_ROOT) == 2 end)
    local after = output_text(A_ROOT)
    local added = after:sub(#before + 1)
    assert(not added:find("旧进程尾音", 1, true), "旧进程的迟到事件写进了新会话\n" .. added)
    assert(not added:find("崩前片段", 1, true), "旧进程的迟到事件写进了新会话\n" .. added)
    assert(select(2, after:gsub("pi 已连接", "")) == 2, "重启后连接行数量不对\n" .. after)
    assert(panels(A_ROOT, "piprompt")[1].text == "崩溃一次", "重启后丢失草稿")
    vim.wait(500)
    assert(count_of(prompts(A_ROOT), "崩溃一次") == 1, "重启后自动重发了崩溃的提示")
    print("PASS 崩溃保留草稿，重开后迟到事件不影响新会话且不自动重发")

    harness.submit(pi, "重启后再来一次")
    wait_for("重启后继续对话", function()
        return output_text(A_ROOT):find("收到：重启后再来一次", 1, true) ~= nil
    end)
    assert(processes(A_ROOT) == 1, "重启后的进程数不对：" .. processes(A_ROOT))
    print("PASS 崩溃重启后可以继续对话")
end

-- 整个编辑器里的面板窗口：标签页、输出区与输入框数量
local SUMMARY = [[
    local api = vim.api
    local out, prompt, windows, tabs = 0, 0, 0, #api.nvim_list_tabpages()
    for _, tab in ipairs(api.nvim_list_tabpages()) do
        for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
            windows = windows + 1
            local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
            if filetype == "pioutput" then out = out + 1 elseif filetype == "piprompt" then prompt = prompt + 1 end
        end
    end
    return { output = out, prompt = prompt, windows = windows, tabs = tabs }
]]

local function summary() return pi.live(SUMMARY) end

local function check_tabs_keep_one_panel()
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    wait_for("切标签前的面板", function() return summary().output == 1 and summary().prompt == 1 end)
    harness.set_draft(pi, "跨标签页草稿", A_ROOT)
    pi.live("vim.api.nvim_win_set_width((...), 46)", { panels(A_ROOT, "pioutput")[1].win })
    local started = launched(A_ROOT)

    -- 在另一个标签页打开同一项目：切到已有的输入框，不再开第二份
    pi.command("tabnew")
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    vim.wait(400)
    local state = summary()
    assert(state.tabs == 2, "临时标签页数量不对：" .. state.tabs)
    assert(state.output == 1 and state.prompt == 1,
        ("从别的标签页 PiChat 又开了一份面板（输出区 %d，输入框 %d）"):format(state.output, state.prompt))
    assert(panels(A_ROOT, "piprompt")[1].current, "PiChat 没有把焦点放到已有的输入框")
    assert(launched(A_ROOT) == started, "聚焦已有面板时又启动了一个进程")
    print("PASS 从别的标签页 PiChat 聚焦已有输入框，不开第二份面板")

    -- 在不显示面板的标签页隐藏：面板不管在哪个标签页都要收起，且不抢焦点
    pi.command("tabnew")
    harness.edit(pi, A .. "/f.txt")
    local here = pi.live("return { vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win() }")
    pi.command("PiHide")
    vim.wait(400)
    local hidden = summary()
    assert(hidden.output == 0 and hidden.prompt == 0,
        ("不显示面板的标签页里 :PiHide 没有收起面板（输出区 %d，输入框 %d）"):format(hidden.output, hidden.prompt))
    local after = pi.live("return { vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win() }")
    assert(after[1] == here[1] and after[2] == here[2], ":PiHide 抢走了当前标签页或焦点")
    print("PASS 任何标签页都能收起面板且不抢焦点")

    -- PiToggle 按同一可见性：没有可见面板时在当前标签页打开，再切一次收起
    pi.command("PiToggle")
    wait_for("PiToggle 在当前标签页打开面板", function()
        local open = summary()
        return open.output == 1 and open.prompt == 1 and #panels(A_ROOT, "pioutput") == 1
    end)
    pi.command("PiToggle")
    wait_for("PiToggle 收起刚打开的面板", function()
        local closed = summary()
        return closed.output == 0 and closed.prompt == 0
    end)
    print("PASS PiToggle 按同一可见性开关面板")

    -- 收掉临时标签页后重新打开：宽度、草稿与进程都沿用隐藏时的值
    pcall(pi.command, "tabonly")
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    wait_for("收掉临时标签页后重新打开面板", function()
        local open = summary()
        return open.tabs == 1 and open.output == 1 and open.prompt == 1
    end)
    assert(panels(A_ROOT, "pioutput")[1].width == 46, "重开后宽度没有沿用隐藏时的值")
    assert(panels(A_ROOT, "piprompt")[1].text == "跨标签页草稿", "重开后草稿没有保留")
    assert(launched(A_ROOT) == started and processes(A_ROOT) == 1, "反复开关标签页重启了项目进程")
    print("PASS 跨标签页隐藏保留宽度、草稿与唯一进程")
end

-- 面板独自占一个标签页时，从别处收起或换项目不能毁掉那个标签页的最后一个窗口
local function check_tab_last_window_and_other_project()
    local start_a = processes(A_ROOT)
    pi.live([[
        local api = vim.api
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
            local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
            if filetype ~= "pioutput" and filetype ~= "piprompt" then
                api.nvim_set_current_win(win)
                api.nvim_win_close(win, true)
                return
            end
        end
    ]])
    wait_for("面板独占当前标签页", function()
        local only = summary()
        return only.tabs == 1 and only.windows == 2 and only.output == 1 and only.prompt == 1
    end)

    -- 面板占满整标签页时宽度随窗口形状变化，这里只核对记住的宽度不被切换清掉
    local remembered = pi.live([[
        local root = ...
        return require("neovimPi").session_at(root).width or 0
    ]], { A_ROOT })
    pi.command("tabnew")
    harness.edit(pi, B .. "/f.txt")
    pi.command("PiChat")
    wait_for("在第二个标签页开另一个项目", function() return #panels(B_ROOT, "pioutput") == 1 end)
    vim.wait(300)
    local layout = pi.live([[
        local api = vim.api
        local tabs = {}
        for _, tab in ipairs(api.nvim_list_tabpages()) do
            local names = {}
            for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
                local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
                names[#names + 1] = filetype == "" and "plain" or filetype
            end
            tabs[#tabs + 1] = table.concat(names, ",")
        end
        return tabs
    ]])
    assert(#layout == 2, "临时标签页数量不对：" .. #layout)
    assert(layout[1] == "plain", "收起面板毁掉了原标签页：" .. tostring(layout[1]))
    assert(layout[2]:match("^[%w]+,pioutput,piprompt$"), "第二个标签页的面板不对：" .. tostring(layout[2]))
    assert(processes(A_ROOT) == start_a, "切项目时结束了项目甲的进程")
    print("PASS 面板独占标签页时切项目保留那个标签页的最后一个窗口")

    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    wait_for("切回项目甲的面板", function()
        return #panels(A_ROOT, "pioutput") == 1 and summary().output == 1
    end)
    assert(#panels(B_ROOT, "pioutput") == 0, "切回项目甲后项目乙的面板没有收起")
    local kept = pi.live([[
        local root = ...
        return require("neovimPi").session_at(root).width or 0
    ]], { A_ROOT })
    assert(kept > 0, ("切项目清掉了记住的面板宽度：%s → %s"):format(remembered, kept))
    assert(panels(A_ROOT, "piprompt")[1].text == "跨标签页草稿", "切回项目甲后草稿没有保留")
    assert(processes(A_ROOT) == start_a, "切回项目甲重启了它的进程")
    print("PASS 跨标签页切换项目保留宽度、草稿与各自唯一的进程")

    pcall(pi.command, "tabonly")
    harness.edit(pi, A .. "/f.txt")
    pi.command("PiChat")
    wait_for("收尾后只剩一个标签页与项目甲的面板", function()
        local finish = summary()
        return finish.tabs == 1 and finish.output == 1 and finish.prompt == 1
    end)
    assert(processes(B_ROOT) == 1, "项目乙的进程应仍在运行：" .. processes(B_ROOT))
end

local function check_window_close_and_reopen()
    local prompt = panels(A_ROOT, "piprompt")[1]
    assert(prompt, "没有输入框窗口")
    pi.live("vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf((...)), 0, -1, false, { '关窗前草稿' })", { prompt.win })
    pi.live("vim.api.nvim_win_close((...), false)", { prompt.win })
    wait_for("真实关闭输入框后恢复一个输入框", function()
        local state = summary()
        return state.prompt == 1 and state.output == 1
    end)
    assert(panels(A_ROOT, "piprompt")[1].text == "关窗前草稿", "关闭输入框后草稿没有还原")
    print("PASS 用 :close 关掉输入框只恢复一个，草稿还在")

    -- 手动关掉半边（输出区）后 :PiChat 重建双窗，内容与进程都不变
    local before = output_text(A_ROOT)
    local started = launched(A_ROOT)
    local view = panels(A_ROOT, "pioutput")[1]
    pi.live("vim.api.nvim_win_close((...), false)", { view.win })
    assert(summary().output == 0, "关掉输出区窗口后仍有输出区窗口")
    pi.command("PiChat")
    wait_for("关掉输出区后重新打开面板", function()
        local state = summary()
        return state.output == 1 and state.prompt == 1
    end)
    local after = output_text(A_ROOT)
    assert(after:sub(1, #before) == before, "重开输出区后原有内容被改动\n" .. after)
    assert(select(2, after:gsub("pi 已连接", "")) == select(2, before:gsub("pi 已连接", "")), "重开输出区后重复插入内容")
    assert(launched(A_ROOT) == started, "关掉半边后 :PiChat 重启了进程")
    print("PASS 关掉输出区后 :PiChat 重建双窗，内容不丢也不重启进程")
end

-- 视觉模式下按 : 会被 Vim 补上可视范围；只 PiAddSelection 接受它
local SELECTION = [[
    local api = vim.api
    local termcodes = function(keys) return api.nvim_replace_termcodes(keys, true, false, true) end
    local function prompt_buf()
        for _, buf in ipairs(api.nvim_list_bufs()) do
            if vim.bo[buf].filetype == "piprompt" then return buf end
        end
    end
    local function draft()
        return table.concat(api.nvim_buf_get_lines(prompt_buf(), 0, -1, false), "\n")
    end
    local function editor_window()
        for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
            local filetype = vim.bo[api.nvim_win_get_buf(win)].filetype
            if filetype ~= "pioutput" and filetype ~= "piprompt" then return win end
        end
    end
    local function case(keys, command)
        local win = editor_window()
        api.nvim_set_current_win(win)
        api.nvim_buf_set_lines(api.nvim_win_get_buf(win), 0, -1, false,
            { "第一行中文内容", "第二行内容", "第三行 target" })
        api.nvim_buf_set_lines(prompt_buf(), 0, -1, false, {})
        api.nvim_feedkeys(termcodes(keys), "xt", false)
        local ok, err = pcall(vim.cmd, command)
        api.nvim_feedkeys(termcodes("<Esc>"), "xt", false)
        return { ok = ok, err = ok and "" or tostring(err), draft = draft() }
    end
    return {
        characters = case("gg0v8l<Esc>", "'<,'>PiAddSelection"),
        lines = case("ggVj<Esc>", "'<,'>PiAddSelection"),
        block = case("gg0<C-v>j4l<Esc>", "'<,'>PiAddSelection"),
        recent = case("ggVj<Esc>", "PiAddSelection"),
        ranged_match = case("ggVj<Esc>", "1,2PiAddSelection"),
        ranged_other = case("ggVj<Esc>", "2,3PiAddSelection"),
        other_command = case("ggVj<Esc>", "'<,'>PiChat"),
    }
]]

local function check_selection_insert()
    local result = pi.live(SELECTION)
    for _, name in ipairs({ "characters", "lines", "block", "recent", "ranged_match" }) do
        assert(result[name].ok, "视觉范围下 " .. name .. " 执行 :PiAddSelection 报错：" .. result[name].err)
    end
    assert(result.characters.draft == "第一行中文内容", "字符选区没有按字符取：" .. result.characters.draft)
    assert(result.lines.draft == "第一行中文内容\n第二行内容", "行选区没有整行取：" .. result.lines.draft)
    assert(result.block.draft ~= result.lines.draft and result.block.draft:find("第一行中文", 1, true),
        "块选区没有按块取：" .. result.block.draft)
    assert(result.recent.draft == result.lines.draft,
        "无范围的 :PiAddSelection 没有取最近一次视觉选区：" .. result.recent.draft)
    assert(result.ranged_match.draft == result.lines.draft,
        "范围与视觉标记一致时没有按视觉类型取：" .. result.ranged_match.draft)
    assert(result.ranged_other.ok, "显式行范围没有按指定行处理：" .. result.ranged_other.err)
    assert(result.ranged_other.draft == "第二行内容\n第三行 target",
        "范围与视觉标记不一致时插入了旧选区：" .. result.ranged_other.draft)
    assert(not result.other_command.ok, "其它命令不应接受范围，却静默执行了")
    print("PASS 视觉范围按字符、行、块精确插入，显式行范围不插旧选区")
end

local function check_leave_cleanup()
    harness.edit(pi, B .. "/f.txt")
    pi.command("PiChat")
    wait_for("退出前两个项目各有进程", function()
        return processes(A_ROOT) == 1 and processes(B_ROOT) == 1
    end)
    pcall(pi.command, "qa!")
    vim.fn.jobwait({ pi.child }, 5000)
    vim.wait(3000, function() return processes(A_ROOT) == 0 and processes(B_ROOT) == 0 end)
    assert(processes(A_ROOT) == 0, "退出 Neovim 后项目甲的进程仍在")
    assert(processes(B_ROOT) == 0, "退出 Neovim 后项目乙的进程仍在")
    print("PASS 退出 Neovim 清理所有子进程")
end

local function run()
    check_root_and_reuse()
    check_switch_keeps_state()
    check_hide_keeps_running()
    check_quit_only_current()
    check_crash_and_late_events()
    check_tabs_keep_one_panel()
    check_tab_last_window_and_other_project()
    check_window_close_and_reopen()
    check_selection_insert()
    check_leave_cleanup()
end

local ok, err = xpcall(run, debug.traceback)
if ok then pcall(harness.stop, pi) end
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
