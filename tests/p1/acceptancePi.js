// 统一验收用的 RPC 替身：历史、流式正文、工具过程、状态与连续弹窗
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const LOG = process.env.NVIM_PI_ACCEPT_LOG;
const note = line => { if (LOG) appendFileSync(LOG, line + "\n"); };
const record = value => JSON.stringify(value) + "\n";
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

function response(id, command, data) {
    return record({ id, type: "response", command, success: true, data });
}

const ENTRIES = [
    {
        type: "message", id: "hist-u1", parentId: null, timestamp: "2026-01-01T00:00:00.000Z",
        message: { role: "user", content: "历史提问", timestamp: 1 },
    },
    {
        type: "message", id: "hist-a1", parentId: "hist-u1", timestamp: "2026-01-01T00:00:01.000Z",
        message: {
            role: "assistant", content: [{ type: "text", text: "历史回复" }],
            stopReason: "stop", timestamp: 2,
        },
    },
];

const STATE = {
    model: { id: "accept-model", provider: "p", name: "验收模型" },
    thinkingLevel: "low",
    isStreaming: false,
    messageCount: 2,
    sessionId: "accept-session",
    sessionFile: "/tmp/accept-session.jsonl",
};

let settlePrompt = null;
let dialogStep = 0;

function afterDialogs(id) {
    process.stdout.write(record({
        type: "message_start",
        message: { role: "assistant", timestamp: 3, content: [], stopReason: "pending" },
    }));
    setTimeout(() => {
        process.stdout.write(record({
            type: "message_update",
            assistantMessageEvent: { type: "text_end", contentIndex: 0, content: "流程完成" },
        }));
        process.stdout.write(record({
            type: "message_end",
            message: { role: "assistant", timestamp: 3, content: [{ type: "text", text: "流程完成" }], stopReason: "stop" },
        }));
        process.stdout.write(record({ type: "agent_settled", aborted: false }));
        process.stdout.write(response(id, "prompt", { disposition: "started" }));
    }, 20);
}

function nextDialog() {
    if (dialogStep === 0) {
        dialogStep = 1;
        process.stdout.write(record({
            type: "extension_ui_request", id: "acc-select", method: "select",
            title: "验收选择", options: ["继续", "停止"],
        }));
        return;
    }
    if (dialogStep === 1) {
        dialogStep = 2;
        process.stdout.write(record({
            type: "extension_ui_request", id: "acc-input", method: "input",
            title: "验收备注", placeholder: "写点什么",
        }));
        return;
    }
    if (settlePrompt) {
        const id = settlePrompt;
        settlePrompt = null;
        afterDialogs(id);
    }
}

createInterface({ input: process.stdin }).on("line", line => {
    note(line);
    let command;
    try { command = JSON.parse(line); } catch { return; }
    if (command.type === "extension_ui_response") {
        nextDialog();
        return;
    }
    if (command.type === "get_entries") {
        process.stdout.write(response(command.id, "get_entries", { entries: ENTRIES, leafId: "hist-a1" }));
        return;
    }
    if (command.type === "get_state") {
        process.stdout.write(response(command.id, "get_state", STATE));
        return;
    }
    if (command.type === "get_session_stats") {
        process.stdout.write(response(command.id, "get_session_stats", {
            contextUsage: { tokens: 1200, percent: 3, contextWindow: 40000 },
        }));
        return;
    }
    if (command.type === "get_commands") {
        process.stdout.write(response(command.id, "get_commands", { commands: [] }));
        return;
    }
    if (command.type !== "prompt") return;

    settlePrompt = command.id;
    process.stdout.write(record({ type: "message_start", message: { role: "assistant", timestamp: 4, content: [], stopReason: "pending" } }));
    process.stdout.write(record({ type: "tool_execution_start", toolCallId: "t1", toolName: "read" }));
    process.stdout.write(record({
        type: "tool_execution_end", toolCallId: "t1", toolName: "read", durationMs: 90, isError: false,
    }));
    process.stdout.write(record({
        type: "message_update",
        assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "验收回复" },
    }));
    process.stdout.write(record({
        type: "message_end",
        message: { role: "assistant", timestamp: 4, content: [{ type: "text", text: "验收回复" }], stopReason: "stop" },
    }));
    process.stdout.write(record({ type: "agent_settled", aborted: false }));
    process.stdout.write(response(command.id, "prompt", { disposition: "started" }));
    settlePrompt = null;
    void sleep(10).then(() => {
        dialogStep = 0;
        nextDialog();
    });
});
