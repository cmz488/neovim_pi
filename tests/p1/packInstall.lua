-- 干净隔离环境验收 vim.pack 安装：从既有仓库 HEAD 安装，再覆盖当前未提交的工作区
local ROOT = vim.fn.getcwd()
local DIR = ("/tmp/neovim-pi-pack-%d-%d"):format(vim.fn.getpid(), math.floor(vim.uv.hrtime() / 1e6))
local PROJECT = DIR .. "/project"
local OTHER = DIR .. "/other"

--- 所有写入都必须落在 /tmp 内；失败时直接中止，避免碰到用户目录。
local function under_tmp(path)
    local real = vim.uv.fs_realpath(path) or vim.fn.fnamemodify(path, ":p")
    return real:sub(1, 5) == "/tmp/" or (real:sub(1, 9) == "/private/" and real:find("/tmp/", 1, true) ~= nil)
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

--- 只在本次测试自己新建的目录下工作；已存在的目录一律拒绝复用或删除。
if vim.uv.fs_stat(DIR) ~= nil then
    io.stderr:write("临时目录已存在，拒绝复用或删除：" .. DIR .. "\n")
    vim.cmd("cquit 1")
end

local created = false

--- 成功或失败都清理这次新建的目录，保留原始错误。
local function cleanup()
    if not created then return end
    if not under_tmp(DIR) then
        print("跳过非 /tmp 目录的清理：" .. DIR)
        return
    end
    local ok, err = pcall(vim.fn.delete, DIR, "rf")
    if not ok then print("清理临时目录失败：" .. tostring(err)) end
    if vim.uv.fs_stat(DIR) ~= nil then print("清理后仍有残留：" .. DIR) end
end

local function main()
    check(DIR:sub(1, 5) == "/tmp/", "临时目录位于 /tmp")
    check(vim.uv.fs_stat(DIR) == nil, "临时目录使用唯一路径")
    -- 目录已确认不存在，从这里开始的创建都由本次测试负责清理
    created = true
    vim.fn.mkdir(PROJECT .. "/.git", "p")
    vim.fn.mkdir(OTHER .. "/.git", "p")
    vim.fn.mkdir(DIR .. "/bin", "p")
    vim.fn.mkdir(DIR .. "/config/nvim", "p")
    vim.fn.mkdir(DIR .. "/home", "p")
    vim.fn.mkdir(DIR .. "/agent", "p")
    check(under_tmp(DIR), "创建前确认临时目录在 /tmp 内")
    vim.fn.writefile({ "示例内容" }, PROJECT .. "/示例.txt")

    local node = vim.fn.exepath("node")
    assert(node ~= "", "PATH 中找不到 node")
    vim.fn.writefile({
        "#!/bin/sh",
        "exec " .. vim.fn.shellescape(node) .. " "
            .. vim.fn.shellescape(ROOT .. "/tests/p1/acceptancePi.js") .. ' "$@"',
    }, DIR .. "/bin/pi")
    vim.fn.setfperm(DIR .. "/bin/pi", "rwx------")

    -- 安装初始化：只安装 HEAD，不加载；同步工作区未提交的 lua/plugin/doc；
    -- 再用 :packadd 走正常自动加载路径，避免手工 runtime plugin 绕过。
    local init = string.format([[
    local function tmp(path)
        return path:sub(1, 5) == "/tmp/"
    end

    local repo, work = %q, %q
    local specs = { { src = repo, name = "neovim-pi" } }
    -- load 回调为空：先把 HEAD 装到隔离目录，此时不加载旧实现
    vim.pack.add(specs, { load = function() end })

    local installed
    for _, plugin in ipairs(vim.pack.get()) do
        if plugin.spec and plugin.spec.name == "neovim-pi" then installed = plugin.path end
    end
    assert(installed ~= nil, "vim.pack 没有记录安装路径")
    assert(tmp(installed), "安装路径不在 /tmp 内：" .. installed)
    assert(installed:find(vim.env.XDG_DATA_HOME, 1, true) == 1, "安装路径不在隔离数据目录")

    -- 把当前工作区（未提交）内容覆盖到安装目录；只写隔离安装路径
    for _, dir in ipairs({ "lua", "plugin", "doc" }) do
        local result = vim.system({ "rsync", "-a", "--delete", work .. "/" .. dir .. "/", installed .. "/" .. dir .. "/" }, { text = true }):wait()
        assert(result.code == 0, "同步工作区目录失败：" .. dir .. " " .. tostring(result.stderr))
    end

    -- 正常加载路径：packadd 会按运行时规则 source plugin/ 文件
    vim.cmd("packadd neovim-pi")
    vim.cmd("helptags " .. vim.fn.fnameescape(installed .. "/doc"))
    ]], ROOT, ROOT)

    vim.fn.writefile(vim.split(init, "\n", { plain = true }), DIR .. "/config/nvim/init.lua")

    local check_script = DIR .. "/check.lua"
    vim.fn.writefile({
        "local function check(condition, message)",
        "    assert(condition, message)",
        '    print("PASS " .. message)',
        "end",
        "",
        "local installed, repo = vim.env.PI_PACK_INSTALLED, vim.env.PI_PACK_REPO",
        "local entry",
        "for _, plugin in ipairs(vim.pack.get()) do",
        '    if plugin.spec and plugin.spec.name == "neovim-pi" then entry = plugin end',
        "end",
        'check(entry ~= nil, "vim.pack 记录了安装项")',
        'check(entry.path == installed, "安装路径与隔离目录一致")',
        'check(entry.path:find(vim.env.XDG_DATA_HOME, 1, true) == 1, "装在隔离的 XDG_DATA_HOME 下")',
        'check(entry.spec.src == repo, "安装来源是既有仓库 HEAD，而不是临时快照")',
        "",
        "local runtime = vim.o.runtimepath",
        'check(runtime:find(installed, 1, true) ~= nil, "安装目录进入 runtimepath")',
        'check(runtime:find(repo, 1, true) == nil, "工作区源码不在 runtimepath")',
        'local source = debug.getinfo(require("neovimPi").open).source:gsub("^@", "")',
        'check(source:sub(1, #installed) == installed, "运行时代码来自安装目录")',
        'check(installed:sub(1, 5) == "/tmp/", "安装目录位于 /tmp")',
        "",
        "for _, command in ipairs({ \":PiChat\", \":PiHide\", \":PiToggle\", \":PiQuit\" }) do",
        "    check(vim.fn.exists(command) == 2, \"公开命令 \" .. command .. \" 已注册\")",
        "end",
        'pcall(vim.cmd, "silent help pi-scope")',
        'check(vim.bo.filetype == "help", "帮助文档来自安装目录")',
        'vim.cmd("helpclose")',
        "",
        "local function output()",
        "    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do",
        "        local buf = vim.api.nvim_win_get_buf(win)",
        '        if vim.bo[buf].filetype == "pioutput" then',
        '            return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\\n"), buf, win',
        "        end",
        "    end",
        "end",
        "local function prompt()",
        "    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do",
        "        local buf = vim.api.nvim_win_get_buf(win)",
        '        if vim.bo[buf].filetype == "piprompt" then return buf, win end',
        "    end",
        "end",
        "local function draft()",
        "    local buf = prompt()",
        '    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\\n")',
        "end",
        "local function wait_for(condition, label)",
        "    assert(vim.wait(8000, condition, 40), label)",
        '    print("PASS " .. label)',
        "end",
        "",
        'vim.cmd("PiChat")',
        "wait_for(function()",
        "    local text = output()",
        '    return text and text:find("历史回复", 1, true) ~= nil',
        'end, "已安装版本载入会话历史")',
        "local text, view_buf = output()",
        'check(vim.tbl_contains(vim.split(text, string.char(10)), "历史提问"), "历史提问可见")',
        "local prompt_buf, prompt_win = prompt()",
        'check(vim.bo[view_buf].buftype == "nofile" and vim.bo[prompt_buf].buftype == "nofile", "面板使用普通缓冲区，不进入 Terminal")',
        'check(vim.wo[prompt_win].statusline ~= "", "输入框有状态栏")',
        "",
        "-- 提交一次提示：流式正文、过程摘要、真实按键折叠",
        'vim.api.nvim_set_current_win(prompt_win)',
        'vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { "安装后验收问题" })',
        'vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("i<CR><Esc>", true, false, true), "xt", false)',
        "wait_for(function()",
        '    local body = output()',
        '    return body and body:find("验收回复", 1, true) ~= nil and body:find("过程", 1, true) ~= nil',
        'end, "已安装版本流式显示正文与过程摘要")',
        "",
        "-- 连续弹窗：选择与输入由 pi 发起，答复写到 stdin",
        "wait_for(function()",
        "    return #vim.tbl_filter(function(win)",
        '        return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "pidialog"',
        "    end, vim.api.nvim_tabpage_list_wins(0)) == 1",
        'end, "已安装版本弹出选择菜单")',
        'vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("j<CR>", true, false, true), "xt", false)',
        "wait_for(function()",
        "    return #vim.tbl_filter(function(win)",
        '        return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "piinput"',
        "    end, vim.api.nvim_tabpage_list_wins(0)) == 1",
        'end, "已安装版本弹出输入框")',
        'vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("i备注<CR><Esc>", true, false, true), "xt", false)',
        "vim.wait(200)",
        'local log = table.concat(vim.fn.readfile(vim.env.NVIM_PI_ACCEPT_LOG), "\\n")',
        'check(log:find(\'"value":"停止"\', 1, true) ~= nil, "选择答复回传所选原文")',
        'check(log:find(\'"value":"备注"\', 1, true) ~= nil, "输入答复回传完整值")',
        "",
        "-- 折叠只用真实按键；失败就让测试失败，不做程序化兜底",
        "vim.wait(200)",
        "local function row_of(pattern)",
        "    for index, line in ipairs(vim.split(output(), \"\\n\", { plain = true })) do",
        "        if line:find(pattern, 1, true) then return index end",
        "    end",
        "end",
        "local function toggle(pattern)",
        "    local row = row_of(pattern)",
        '    assert(row ~= nil, "找不到可折叠的行：" .. pattern)',
        "    local _, _, win = output()",
        '    vim.api.nvim_set_current_win(win)',
        '    vim.api.nvim_win_set_cursor(win, { row, 0 })',
        '    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)',
        "    vim.wait(150)",
        "end",
        'toggle("过程")',
        'check(output():find("读取 × 1", 1, true) ~= nil, "按键展开过程后可见工具组")',
        'toggle("读取 × 1")',
        'check(output():find("read", 1, true) ~= nil, "按键展开工具组后可见工具调用")',
        "",
        "-- 项目切换：A 的草稿、PiToggle、切到 B、退出 B 不影响 A、回到 A 恢复",
        "local root_a = vim.fn.getcwd()",
        'check(vim.b[prompt()].piRoot == root_a, "A 面板使用自己的项目根")',
        'vim.api.nvim_buf_set_lines(prompt(), 0, -1, false, { "A 项目草稿" })',
        "vim.wait(80)",
        'vim.cmd("PiHide")',
        'check(#vim.tbl_filter(function(win) return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "pioutput" end, vim.api.nvim_tabpage_list_wins(0)) == 0, "PiHide 收起 A 的面板")',
        'vim.cmd("PiToggle")',
        'wait_for(function() return output() ~= nil end, "PiToggle 重新显示 A 的面板")',
        'check(draft() == "A 项目草稿", "A 的草稿保留")',
        "",
        "local root_b = vim.uv.fs_realpath(vim.env.PI_PACK_OTHER) or vim.env.PI_PACK_OTHER",
        "vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))",
        'vim.cmd("cd " .. vim.fn.fnameescape(vim.env.PI_PACK_OTHER))',
        'vim.cmd("PiChat")',
        'wait_for(function()',
        "    local buf = prompt()",
        '    return buf ~= nil and vim.b[buf].piRoot == vim.fn.getcwd()',
        'end, "切到 B 后使用 B 的项目根")',
        'check(vim.b[prompt()].piRoot == root_b, "B 的面板根目录是 B")',
        'check(draft() == "", "B 有独立草稿")',
        'vim.api.nvim_buf_set_lines(prompt(), 0, -1, false, { "B 项目草稿" })',
        "vim.wait(80)",
        'vim.cmd("PiQuit")',
        "vim.wait(200)",
        'check(#vim.tbl_filter(function(win)',
        '    local ft = vim.bo[vim.api.nvim_win_get_buf(win)].filetype',
        '    return ft == "pioutput" or ft == "piprompt"',
        "end, vim.api.nvim_tabpage_list_wins(0)) == 0, \"退出 B 只关闭 B 的面板\")",
        "",
        "vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))",
        'vim.cmd("cd " .. vim.fn.fnameescape(vim.env.PI_PACK_PROJECT))',
        'vim.cmd("PiChat")',
        'wait_for(function()',
        "    local buf = prompt()",
        '    return buf ~= nil and vim.b[buf].piRoot == vim.fn.getcwd()',
        'end, "回到 A 使用 A 的项目根")',
        'check(vim.b[prompt()].piRoot == vim.env.PI_PACK_PROJECT or vim.b[prompt()].piRoot == vim.uv.fs_realpath(vim.env.PI_PACK_PROJECT), "A 的项目根恢复")',
        'check(draft() == "A 项目草稿", "A 的草稿恢复")',
        "local banners = 0",
        "for _, line in ipairs(vim.split(output(), \"\\n\", { plain = true })) do",
        '    if line:find("pi 已连接", 1, true) then banners = banners + 1 end',
        "end",
        'check(banners == 1, "退出 B 没有重启或影响 A 的进程")',
        "",
        'vim.cmd("PiQuit")',
        "vim.wait(200)",
        'check(#vim.tbl_filter(function(win)',
        '    local ft = vim.bo[vim.api.nvim_win_get_buf(win)].filetype',
        '    return ft == "pioutput" or ft == "piprompt"',
        "end, vim.api.nvim_tabpage_list_wins(0)) == 0, \"退出 A 后当前面板关闭\")",
        'vim.cmd("qa!")',
    }, check_script)

    local child = vim.system({
        vim.v.progpath, "--headless", "-i", "NONE",
        "-u", DIR .. "/config/nvim/init.lua",
        "-l", check_script,
    }, {
        cwd = PROJECT,
        text = true,
        env = {
            XDG_CONFIG_HOME = DIR .. "/config",
            XDG_DATA_HOME = DIR .. "/data",
            XDG_STATE_HOME = DIR .. "/state",
            XDG_CACHE_HOME = DIR .. "/cache",
            HOME = DIR .. "/home",
            PATH = DIR .. "/bin:" .. vim.env.PATH,
            PI_CODING_AGENT_DIR = DIR .. "/agent",
            NVIM_PI_ACCEPT_LOG = DIR .. "/accept.jsonl",
            PI_PACK_REPO = ROOT,
            PI_PACK_INSTALLED = DIR .. "/data/nvim/site/pack/core/opt/neovim-pi",
            PI_PACK_PROJECT = PROJECT,
            PI_PACK_OTHER = OTHER,
            LANG = "en_US.UTF-8",
            TERM = "xterm-256color",
        },
    }):wait()

    local output = (child.stdout or "") .. (child.stderr or "")
    local passed = 0
    for line in output:gmatch("[^\n]+") do
        if line:match("^PASS ") then
            passed = passed + 1
            print(line)
        end
    end
    if child.code ~= 0 then print("CHILD OUTPUT:\n" .. output) end
    check(child.code == 0, "已安装插件在隔离环境完成验收")
    check(passed >= 37, ("安装验收共 %d 项断言"):format(passed))
end

local ok, err = xpcall(main, debug.traceback)
cleanup()
if not ok then
    io.stderr:write("FAILED: " .. tostring(err) .. "\n")
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
