-- /model 与 /thinking：按 pi 的真实状态打开原生选择菜单并完成切换
local rpc = require("neovimPi.rpc")
local transcript = require("neovimPi.transcript")
local draft = require("neovimPi.draft")
local M = {}

local SUPPORTED = { model = true, thinking = true }
local LABEL = { model = "模型", thinking = "思考级别" }
local UNKNOWN = "未知"

--- 该内置命令是否已经接到 RPC。
---@param name string|nil
---@return boolean
function M.supports(name)
    return type(name) == "string" and SUPPORTED[name] == true
end

--- 回包是否仍属于当前进程与当前这次菜单。
local function alive(session, process, token, epoch)
    return session.process == process
        and session.picker_token == token
        and (session.epoch or 0) == epoch
end

local function model_label(model)
    if type(model) ~= "table" then return UNKNOWN end
    local name = model.name
    if type(name) == "string" and name ~= "" then return name end
    return tostring(model.id or UNKNOWN)
end

local function model_key(model)
    if type(model) ~= "table" or model.provider == nil or model.id == nil then return nil end
    return tostring(model.provider) .. "/" .. tostring(model.id)
end

local function current_of(kind, state)
    if kind == "model" then return model_key(state.model) end
    local level = state.thinkingLevel
    if level == nil then return nil end
    return tostring(level)
end

--- 最新有效的当前项：优先用状态栏已生效的值，其次才是这次快照里的值。
---@param session table
---@param kind string
---@param state table|nil
---@return string|nil
local function latest_current(session, kind, state)
    local status = session.status or {}
    if kind == "model" then
        if type(status.model_key) == "string" and status.model_key ~= "" then return status.model_key end
        return state and current_of(kind, state) or nil
    end
    if status.thinking ~= nil then return tostring(status.thinking) end
    return state and current_of(kind, state) or nil
end

--- 选择菜单里的标记：当前项带圆点与“当前”，其余只写名字。
local function format_item(kind, item, current)
    local key = kind == "model" and model_key(item) or tostring(item)
    local text = kind == "model" and ("%s (%s)"):format(model_label(item), key) or tostring(item)
    if current ~= nil and key == current then return "• " .. text .. " (当前)" end
    return "  " .. text
end

local function show_menu(session, process, token, epoch, kind, items, state, snapshot)
    local current = latest_current(session, kind, state)
    local prompt = ("选择%s · 当前 %s"):format(LABEL[kind], current or UNKNOWN)
    local function say(text)
        if kind == "model" then return transcript.add_model(session, text) end
        return transcript.add_thinking(session, text)
    end
    -- 菜单显示后会收到后台状态更新，标记与判断都在使用时再取最新值
    local function active_current()
        return latest_current(session, kind, state)
    end
    vim.ui.select(items, {
        prompt = prompt,
        kind = kind == "model" and "pi_model" or "pi_thinking",
        format_item = function(item) return format_item(kind, item, active_current()) end,
    }, function(item)
        -- 菜单开着时重启或又开了一次菜单，这次选择不再生效
        if not alive(session, process, token, epoch) then return end
        if item == nil then
            draft.restore(snapshot)
            return say(("已取消，%s未变"):format(LABEL[kind]))
        end
        local key = kind == "model" and model_key(item) or tostring(item)
        local active = active_current()
        if active ~= nil and key == active then
            draft.consume(snapshot)
            return say(("当前已是 %s，未改动"):format(key))
        end
        if kind == "model" then return M.apply_model(session, item, snapshot, epoch) end
        return M.apply_thinking(session, item, snapshot, epoch)
    end)
end

--- 切换后重新读一次状态，只有 pi 报告的实际值与请求一致才宣布成功。
function M.confirm(session, process, token, epoch, kind, want, snapshot)
    if not alive(session, process, token, epoch) then return end
    require("neovimPi.session").request_state(session, function(response)
        if not alive(session, process, token, epoch) then return end
        if not response.success or type(response.data) ~= "table" then
            draft.restore(snapshot)
            return transcript.add_error(session,
                ("无法确认%s：%s"):format(LABEL[kind], response.error or "pi 未返回状态"))
        end
        local actual = current_of(kind, response.data)
        if actual == want then
            draft.consume(snapshot)
            if kind == "thinking" then
                return transcript.add_thinking(session, ("已切换到 %s"):format(want))
            end
            return transcript.add_model(session, ("已切换到 %s"):format(model_label(response.data.model)))
        end
        draft.restore(snapshot)
        transcript.add_error(session, ("pi 报告的当前%s是 %s，与请求的 %s 不同"):format(
            LABEL[kind], actual or UNKNOWN, want))
    end)
end

--- 切换模型：只有 set_model 成功后才重新确认状态。
---@param session table
---@param item table
function M.apply_model(session, item, snapshot, epoch)
    local process = session.process
    if not process then return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试") end
    local token = session.picker_token
    if not alive(session, process, token, epoch) then return end
    rpc.command(process.rpc, {
        type = "set_model", provider = item.provider, modelId = item.id,
    }, function(response)
        if session.process ~= process or (session.epoch or 0) ~= epoch then return end
        if not response.success then
            draft.restore(snapshot)
            return transcript.add_error(session, ("切换模型失败：%s"):format(response.error or UNKNOWN))
        end
        M.confirm(session, process, token, epoch, "model", model_key(item), snapshot)
    end)
end

--- 切换思考级别：只有 set_thinking_level 成功后才重新确认状态。
---@param session table
---@param level string
function M.apply_thinking(session, level, snapshot, epoch)
    local process = session.process
    if not process then return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试") end
    local token = session.picker_token
    if not alive(session, process, token, epoch) then return end
    rpc.command(process.rpc, { type = "set_thinking_level", level = level }, function(response)
        if session.process ~= process or (session.epoch or 0) ~= epoch then return end
        if not response.success then
            draft.restore(snapshot)
            return transcript.add_error(session, ("切换思考级别失败：%s"):format(response.error or UNKNOWN))
        end
        M.confirm(session, process, token, epoch, "thinking", tostring(level), snapshot)
    end)
end

local function missing(session, kind, what, response, snapshot)
    draft.restore(snapshot)
    local detail = response and not response.success and response.error or nil
    local text = ("pi 未返回%s（当前会话或模型可能不支持）"):format(what)
    if detail then text = ("pi 未返回%s：%s"):format(what, tostring(detail)) end
    if kind == "model" then
        transcript.add_model(session, text)
    else
        transcript.add_thinking(session, text)
    end
end

local function fetch_models(session, process, token, epoch, state, snapshot)
    rpc.command(process.rpc, { type = "get_available_models" }, function(response)
        if not alive(session, process, token, epoch) then return end
        local models = response.success and type(response.data) == "table" and response.data.models or nil
        local items = {}
        for _, model in ipairs(type(models) == "table" and models or {}) do
            if type(model) == "table" and model.provider ~= nil and model.id ~= nil then
                items[#items + 1] = {
                    provider = tostring(model.provider),
                    id = tostring(model.id),
                    name = model.name,
                    reasoning = model.reasoning,
                }
            end
        end
        if #items == 0 then return missing(session, "model", "可用模型", response, snapshot) end
        show_menu(session, process, token, epoch, "model", items, state, snapshot)
    end)
end

local function fetch_levels(session, process, token, epoch, state, snapshot)
    rpc.command(process.rpc, { type = "get_available_thinking_levels" }, function(response)
        if not alive(session, process, token, epoch) then return end
        local levels = response.success and type(response.data) == "table" and response.data.levels or nil
        local items = {}
        for _, level in ipairs(type(levels) == "table" and levels or {}) do
            if level ~= nil and level ~= vim.NIL then items[#items + 1] = tostring(level) end
        end
        if #items == 0 then return missing(session, "thinking", "可用思考级别", response, snapshot) end
        show_menu(session, process, token, epoch, "thinking", items, state, snapshot)
    end)
end

--- 打开某个内置命令的选择菜单；pi 未启动或状态读不到时只提示限制。
---@param session table
---@param kind string "model" 或 "thinking"
function M.open(session, kind, snapshot)
    local process = session.process
    if not process then
        return transcript.add_error(session, "pi 尚未启动，使用 :PiChat 重试")
    end
    local token = (session.picker_token or 0) + 1
    session.picker_token = token
    local epoch = session.epoch or 0
    require("neovimPi.session").request_state(session, function(response)
        if not alive(session, process, token, epoch) then return end
        if not response.success or type(response.data) ~= "table" then
            draft.restore(snapshot)
            return transcript.add_error(session,
                ("无法读取当前%s：%s"):format(LABEL[kind], response.error or "pi 未返回状态"))
        end
        if kind == "model" then
            fetch_models(session, process, token, epoch, response.data, snapshot)
        else
            fetch_levels(session, process, token, epoch, response.data, snapshot)
        end
    end)
end

--- 清空一次性的菜单标记；进程重启或会话切换后旧回包不再生效。
---@param session table
function M.reset(session)
    session.picker_token = (session.picker_token or 0) + 1
end

return M
