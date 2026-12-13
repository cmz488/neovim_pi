-- 旧进程回调隔离：捕获 jobstart 的回调，退出并重启后手动投递旧记录
local ROOT = vim.fn.getcwd()
local stub = dofile(ROOT .. "/tests/p1/stub.lua")
local DIR = vim.fn.tempname()
local PROJECT = DIR .. "/project"

vim.fn.mkdir(PROJECT .. "/.git", "p")

local S = stub.install()
local jobs, writes, stopped = S.jobs, S.writes, S.stopped

local function stdout(job, text) stub.stdout(S, job, text) end
local function stderr(job, text) stub.stderr(S, job, text) end
local function exited(job, code) stub.exit(S, job, code) end
local function record(value) return stub.record(value) end

local function lines_of(filetype)
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[buf].filetype == filetype then
            return vim.api.nvim_buf_get_lines(buf, 0, -1, false), buf
        end
    end
    return {}, nil
end

local function output() return table.concat((lines_of("pioutput")), "\n") end
local function draft() return table.concat((lines_of("piprompt")), "\n") end

local function last_prompt_id(job) return stub.last_prompt_id(S, job) end

local function submit(text)
    local _, buf = lines_of("piprompt")
    assert(buf, "未找到提示缓冲区")
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    local keys = "i<CR><Esc>"
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
end

-- 一条完整回复：开始、增量、最终正文、命令响应
local function reply(job, text, id, delta)
    stdout(job, record({
        type = "message_start",
        message = { role = "assistant", timestamp = 1, content = {}, stopReason = "pending" },
    }))
    stdout(job, record({
        type = "message_update",
        assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = delta or text },
    }))
    stdout(job, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { { type = "text", text = text } }, stopReason = "stop" },
    }))
    stdout(job, record({ id = id, type = "response", command = "prompt", success = true }))
    vim.wait(20)
end

local function check(condition, message)
    assert(condition, message)
    print("PASS " .. message)
end

local function start()
    vim.uv.chdir(PROJECT)
    vim.opt.runtimepath:prepend(ROOT)
    vim.cmd("runtime plugin/neovimPi.lua")
    vim.cmd("PiChat")
    check(#jobs == 1, "首次 PiChat 只启动一个进程")
    stub.answer_history(S, 1, {})
    vim.wait(20)
end

local function first_round()
    submit("第一条")
    reply(1, "第一段正文", last_prompt_id(1))
    check(output():find("第一段正文", 1, true) ~= nil, "新进程的回复写进输出区")
    check(draft() == "", "命令被接受后清空草稿")
end

-- 回复到一半时崩溃：一条完整记录只差换行，留在旧 rpc 的分片缓冲里，请求仍未响应
local function crash_mid_stream()
    submit("第二条")
    local id = last_prompt_id(1)
    stdout(1, '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"旧进程半条"}}')
    stderr(1, "旧进程半行")
    exited(1, 3)
    check(output():find("[退出] pi 退出，状态码 3", 1, true) ~= nil, "崩溃后追加退出原因")
    check(draft() == "第二条", "崩溃后保留草稿")
    return id
end

local function restart()
    vim.cmd("PiChat")
    check(#jobs == 2, "重启后启动第二个进程")
    check(select(2, output():gsub("pi 已连接", "")) == 2, "重启后重新写连接行")
end

-- 重启后手动投递旧进程的全部回调：新会话的内容、草稿和进程都不能变
local function deliver_stale(pending)
    local before, draft_before = output(), draft()
    stdout(1, "\n")
    stdout(1, record({
        type = "message_update",
        assistantMessageEvent = { type = "text_delta", contentIndex = 0, delta = "旧进程迟到" },
    }))
    stdout(1, record({
        type = "message_end",
        message = { role = "assistant", timestamp = 1, content = { { type = "text", text = "旧进程的正文" } }, stopReason = "stop" },
    }))
    stdout(1, record({ id = pending, type = "response", command = "prompt", success = false, error = "旧进程的错误" }))
    stdout(1, record({ id = pending, type = "response", command = "prompt", success = true }))
    stdout(1, "不是 JSON 的旧记录\n")
    stderr(1, "旧进程半行的后半段\n")
    exited(1, 0)
    vim.wait(50)
    local after = output()
    assert(after == before, "旧 stdout 与退出回调改动了新会话内容\n" .. after)
    assert(not after:find("旧进程", 1, true), "旧进程的正文出现在新会话\n" .. after)
    assert(select(2, after:gsub("%[退出%]", "")) == 1, "旧退出回调追加了第二次退出\n" .. after)
    assert(draft() == draft_before, "旧响应清空或改动了新会话草稿")
    assert(stopped[2] == nil, "旧进程退出把新进程停掉了")
    print("PASS 旧 stdout、stderr 与退出回调不影响新会话")
end

local function new_process_works()
    submit("重启后继续")
    -- 新进程还会收到状态查询，这里只数 prompt 请求
    local prompts = 0
    for _, line in ipairs(writes[2] or {}) do
        local ok, command = pcall(vim.json.decode, line)
        if ok and type(command) == "table" and command.type == "prompt" then prompts = prompts + 1 end
    end
    check(prompts == 1, "重启后的提示写到新进程")
    reply(2, "新会话正常", last_prompt_id(2))
    check(output():find("新会话正常", 1, true) ~= nil, "新进程仍能处理消息")
    check(draft() == "", "新进程的响应照常清空草稿")
end

local function run()
    start()
    first_round()
    local pending = crash_mid_stream()
    restart()
    deliver_stale(pending)
    new_process_works()
end

local ok, err = xpcall(run, debug.traceback)
vim.uv.chdir(ROOT)
vim.fn.delete(DIR, "rf")
if not ok then
    print(err)
    vim.cmd("cquit 1")
end
vim.cmd("qa!")
