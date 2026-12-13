import { appendFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// 离线测试扩展：注册一个命令并记录收到的参数，同时拦截普通提示避免调用模型。
export default function commandProbe(pi: ExtensionAPI) {
    const path = process.env.NVIM_PI_COMMAND_LOG;

    pi.registerCommand("echo-args", {
        description: "回显收到的参数",
        handler: async (args: string) => {
            if (path) appendFileSync(path, JSON.stringify({ kind: "command", args: args ?? "" }) + "\n");
        },
    });

    // input 在技能与模板展开之前触发：这里记录原始文本并拦截，避免离线调用模型
    pi.on("input", event => {
        if (path) appendFileSync(path, JSON.stringify({ kind: "input", text: event.text }) + "\n");
        return { action: "handled" };
    });
}
