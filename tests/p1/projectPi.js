// 多项目替身：按项目目录记录启动，回显提示，并回放慢流与崩溃。
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const ROOT = process.argv[2] ?? process.cwd(); // 由包装脚本传入，供 ps 统计进程
const LAUNCH = process.env.NVIM_PI_LAUNCH;
const LOG = process.env.NVIM_PI_FAKE_LOG;

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const record = value => JSON.stringify(value) + "\n";
const note = value => {
    if (LOG) appendFileSync(LOG, value + "\n");
};

if (LAUNCH) appendFileSync(LAUNCH, process.cwd() + "\n");
process.stderr.write(`替身就绪 ${ROOT}\n`);

const start = record({
    type: "message_start",
    message: { role: "assistant", timestamp: 1, content: [], stopReason: "pending" },
});

const delta = text => record({
    type: "message_update",
    assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: text },
});

const end = text => record({
    type: "message_end",
    message: { role: "assistant", timestamp: 1, content: [{ type: "text", text }], stopReason: "stop" },
});

const accepted = id => record({ id, type: "response", command: "prompt", success: true, data: { disposition: "started" } });

createInterface({ input: process.stdin }).on("line", async line => {
    note(`${ROOT}\t${line}`);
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
    const text = String(command.message);
    // 崩溃：留下半条正文与大量 stderr，不回成功响应，验证草稿保留与重启后不重发
    if (text.includes("崩溃")) {
        process.stdout.write(start + delta("崩前片段"));
        for (let index = 1; index <= 300; index += 1) process.stderr.write(`旧进程尾音 ${index}\n`);
        await sleep(40);
        process.exit(3);
        return;
    }
    // 慢流：跨越 :PiHide 继续产出，验证隐藏期间的输出落到缓冲区
    if (text.includes("慢")) {
        process.stdout.write(start);
        for (const piece of ["慢", "流", "一", "二", "三"]) {
            process.stdout.write(delta(piece));
            await sleep(120);
        }
        process.stdout.write(end("慢流一二三"));
        process.stdout.write(accepted(command.id));
        return;
    }
    process.stdout.write(start + end(`收到：${text}`));
    process.stdout.write(accepted(command.id));
});
