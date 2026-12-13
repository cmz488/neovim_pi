-- 进程边界替身：接管 jobstart 与 stdin，回调和写出的命令交给用例检查
local M = {}

--- 装上替身并返回句柄；jobs 按启动顺序编号。
function M.install()
    local stub = { jobs = {}, writes = {}, stopped = {} }
    vim.fn.executable = function() return 1 end
    vim.fn.jobstart = function(command, opts)
        local job = #stub.jobs + 1
        stub.jobs[job] = { command = command, opts = opts }
        stub.writes[job] = {}
        return job
    end
    vim.fn.chansend = function(job, line)
        stub.writes[job][#stub.writes[job] + 1] = line
        return #line
    end
    vim.fn.jobstop = function(job)
        stub.stopped[job] = true
        return 1
    end
    return stub
end

function M.stdout(stub, job, text)
    stub.jobs[job].opts.on_stdout(job, vim.split(text, "\n", { plain = true }))
end

function M.stderr(stub, job, text)
    stub.jobs[job].opts.on_stderr(job, vim.split(text, "\n", { plain = true }))
end

function M.exit(stub, job, code)
    stub.jobs[job].opts.on_exit(job, code)
end

--- 一行协议记录。
function M.record(value) return vim.json.encode(value) .. "\n" end

--- 某个 job 收到的命令列表。
function M.commands(stub, job)
    local list = {}
    for _, line in ipairs(stub.writes[job] or {}) do
        list[#list + 1] = vim.json.decode(line)
    end
    return list
end

--- 某个 job 收到的第 type 类命令。
function M.of_type(stub, job, kind)
    local list = {}
    for _, command in ipairs(M.commands(stub, job)) do
        if command.type == kind then list[#list + 1] = command end
    end
    return list
end

--- 回应最近一次历史请求；entries 省略时回空历史。
function M.answer_history(stub, job, entries)
    local list = M.of_type(stub, job, "get_entries")
    local request = list[#list]
    if not request then return end
    M.stdout(stub, job, M.record({
        id = request.id,
        type = "response",
        command = "get_entries",
        success = true,
        data = { entries = entries or {}, leafId = "leaf" },
    }))
end

--- 最后一条 prompt 的 id。
function M.last_prompt_id(stub, job)
    local list = M.of_type(stub, job, "prompt")
    assert(#list > 0, "没有向 job " .. job .. " 写入 prompt")
    return list[#list].id
end

return M
