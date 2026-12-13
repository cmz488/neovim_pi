import { appendFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// 统一验收扩展：选择 → 单行输入 → 多行编辑的连续问答。
export default function acceptProbe(pi: ExtensionAPI) {
    const path = process.env.NVIM_PI_ACCEPT_LOG;
    const log = (value: unknown) => {
        if (path) appendFileSync(path, JSON.stringify(value) + "\n");
    };

    pi.registerCommand("accept", {
        description: "验收问答",
        handler: async (_args: string, ctx) => {
            const choice = await ctx.ui.select("验收选择", ["继续", "停止"]);
            const note = await ctx.ui.input("验收备注", "写点什么");
            const text = await ctx.ui.editor("验收说明", "第一行\n第二行");
            log({ stage: "accept", choice, note, text });
        },
    });

    // 普通提示一律拦截，避免离线环境调用模型
    pi.on("input", () => ({ action: "handled" }));
}
