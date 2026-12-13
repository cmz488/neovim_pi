// :restart 交接替身：记录启动、会话文件、switch_session 与会话历史
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const ROOT = process.argv[2] ?? process.cwd(); // 由包装脚本传入，供进程统计与会话归属
const LAUNCH = process.env.NVIM_PI_LAUNCH;
const RPC = process.env.NVIM_PI_RPC_LOG;
const SESSION = process.env.NVIM_PI_SESSION ?? "";

const record = value => JSON.stringify(value) + "\n";
const note = (kind, detail) => {
    if (RPC) appendFileSync(RPC, `${ROOT}\t${kind}\t${detail ?? ""}\n`);
};

if (LAUNCH) appendFileSync(LAUNCH, `${ROOT}\t${process.pid}\n`);
note("start", process.ppid);

// 只有切回原会话后才给出历史：输出区里出现这段文字就说明会话真的恢复了
const RESUMED = [{
    type: "message",
    id: "entry-resumed",
    message: {
        role: "assistant",
        timestamp: 1700000000000,
        content: [{ type: "text", text: "原会话的回复" }],
        stopReason: "stop",
    },
}];

let switched = false;

function answer(command, data) {
    process.stdout.write(record({ id: command.id, type: "response", command: command.type, success: true, data }));
}

createInterface({ input: process.stdin }).on("line", line => {
    note("line", line);
    let command;
    try {
        command = JSON.parse(line);
    } catch {
        return;
    }
    switch (command.type) {
        case "get_state":
            // NVIM_PI_NO_STATE=1 时保持沉默，模拟还没拿到会话标识的 pi
            if (process.env.NVIM_PI_NO_STATE !== "1") {
                answer(command, { sessionId: `session-${process.pid}`, sessionFile: SESSION, model: { name: switched ? "M2" : "M1" }, thinkingLevel: "high" });
            }
            return;
        case "get_session_stats":
            answer(command, { contextUsage: { percent: switched ? 42 : 10 } });
            return;
        case "get_commands":
            answer(command, { commands: [] });
            return;
        case "switch_session":
            switched = true;
            note("switch_session", command.sessionPath);
            answer(command, { cancelled: false });
            return;
        case "get_entries":
            note("get_entries", switched ? "resumed" : "empty");
            answer(command, { entries: switched ? RESUMED : [] });
            return;
        default:
            return;
    }
});
