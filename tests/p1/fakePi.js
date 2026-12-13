// 本地 pi RPC 替身：记录收到的命令，按脚本回放分片、同批多记录、CRLF、乱序与失败。
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const LOG = process.env.NVIM_PI_FAKE_LOG;
const TEXT = "第一段🙂中文\n第二段收尾。";

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

function note(line) {
    if (LOG) appendFileSync(LOG, line + "\n");
}

// 按字节切块写出，块间让出事件循环，制造跨分片甚至跨码点的记录。
async function spill(text, size = 5) {
    const bytes = Buffer.from(text, "utf8");
    for (let at = 0; at < bytes.length; at += size) {
        process.stdout.write(bytes.subarray(at, at + size));
        await sleep(1);
    }
}

const record = value => JSON.stringify(value) + "\n";

async function stream(id) {
    // 未知 id 的失败响应必须被丢弃：既不能清空草稿，也不能报命令失败。
    await spill(record({ id: "stale", type: "response", command: "prompt", success: false, error: "过期响应" }), 6);
    await spill(record({ type: "message_start", message: { role: "assistant", timestamp: 1, content: [], stopReason: "pending" } }), 9);
    // 同批两条记录，其中一条以 CRLF 结尾；正文里带 U+2028，不能当作记录边界。
    process.stdout.write(
        JSON.stringify({
            type: "message_update",
            assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "第一\u2028" },
        }) + "\r\n"
        + JSON.stringify({
            type: "message_update",
            assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "段🙂" },
        }) + "\n",
    );
    await sleep(20);
    // 形似失败响应的 stderr 行不能被当成协议记录。
    process.stderr.write(
        JSON.stringify({ id, type: "response", command: "prompt", success: false, error: "stderr 行不应被解析" }) + "\n",
    );
    await sleep(20);
    await spill(record({
        type: "message_update",
        assistantMessageEvent: { type: "text_end", contentIndex: 0, content: TEXT },
    }), 4);
    await spill(record({
        type: "message_end",
        message: { role: "assistant", timestamp: 1, content: [{ type: "text", text: TEXT }], stopReason: "stop" },
    }), 7);
    // 同一批里先过期失败响应、后真正的成功响应：丢弃前者、处理后后者
    process.stdout.write(
        record({ id: "stale-2", type: "response", command: "prompt", success: false, error: "过期响应" })
        + record({ id, type: "response", command: "prompt", success: true, data: { disposition: "started" } }),
    );
}

const MESSAGE_START = {
    type: "message_start",
    message: { role: "assistant", timestamp: 1, content: [], stopReason: "pending" },
};

const textUpdate = (type, contentIndex, fields) => record({
    type: "message_update",
    assistantMessageEvent: { type, contentIndex, ...fields },
});

const messageEnd = text => record({
    type: "message_end",
    message: { role: "assistant", timestamp: 1, content: [{ type: "text", text }], stopReason: "stop" },
});

const accepted = id => record({ id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });

// 记录以 CRLF 结尾，CR 落在上一段末尾、LF 开下一段，跨分片后仍是一条记录。
async function crlfSplit(line) {
    process.stdout.write(line.slice(0, -1) + "\r");
    await sleep(20);
    process.stdout.write("\n");
}

process.stdout.write("不是 JSON 的协议噪声\n");
process.stderr.write("启动日志：替身已就绪\n");

createInterface({ input: process.stdin }).on("line", async line => {
    note(line);
    let command;
    try {
        command = JSON.parse(line);
    } catch {
        return;
    }
    if (command.type === "get_entries") {
        process.stdout.write(record({ id: command.id, type: "response", command: "get_entries", success: true, data: { entries: [] } }));
        return;
    }
    if (command.type !== "prompt") return;
    if (String(command.message).includes("拒绝")) {
        process.stdout.write(
            record({ id: command.id, type: "response", command: "prompt", success: false, error: "agent is streaming" }),
        );
        return;
    }
    // 流式途中崩溃：留下半条回复后以非零状态退出，验证重启与内容保留。
    if (String(command.message).includes("崩溃")) {
        process.stdout.write(record({
            type: "message_start",
            message: { role: "assistant", timestamp: 1, content: [], stopReason: "pending" },
        }));
        await spill(record({
            type: "message_update",
            assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: "崩前片段" },
        }), 5);
        setTimeout(() => process.exit(3), 80);
        return;
    }
    // 增量先于 message_start 到达：同一条回复不能留下重复的半截正文。
    if (String(command.message).includes("乱序")) {
        await spill(textUpdate("text_delta", 0, { delta: "先到" }), 3);
        await spill(record(MESSAGE_START), 4);
        await spill(textUpdate("text_delta", 0, { delta: "后到" }), 3);
        await spill(textUpdate("text_end", 0, { content: "先到后到" }), 4);
        await spill(messageEnd("先到后到"), 5);
        process.stdout.write(accepted(command.id));
        return;
    }
    // CRLF 被分到两个分片：CR 结束上一段，LF 开始下一段。
    if (String(command.message).includes("跨分片换行")) {
        await spill(record(MESSAGE_START), 5);
        await crlfSplit(textUpdate("text_start", 0, {}));
        await crlfSplit(textUpdate("text_delta", 0, { delta: "换行" }));
        await spill(textUpdate("text_end", 0, { content: "换行正常" }), 3);
        await spill(messageEnd("换行正常"), 5);
        process.stdout.write(accepted(command.id));
        return;
    }
    // 同一批里先一条完整记录、后半条记录，剩下的字节由下一段拼回。
    if (String(command.message).includes("同批半条")) {
        await spill(record(MESSAGE_START), 5);
        const half = textUpdate("text_end", 0, { content: "半条拼回" });
        process.stdout.write(textUpdate("text_delta", 0, { delta: "半条" }) + half.slice(0, 16));
        await sleep(30);
        process.stdout.write(half.slice(16));
        await spill(messageEnd("半条拼回"), 6);
        process.stdout.write(accepted(command.id));
        return;
    }
    await stream(command.id);
});
