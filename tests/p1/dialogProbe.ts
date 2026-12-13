import { appendFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// 离线测试扩展：注册一个命令，用 ctx.ui 的 select 与 confirm 向客户端提问。
export default function dialogProbe(pi: ExtensionAPI) {
    const path = process.env.NVIM_PI_DIALOG_LOG;
    const log = (value: unknown) => {
        if (path) appendFileSync(path, JSON.stringify(value) + "\n");
    };

    pi.registerCommand("ask", {
        description: "弹窗提问",
        handler: async (_args: string, ctx) => {
            const choice = await ctx.ui.select("选一个", ["选项甲", "选项乙"]);
            if (choice === undefined) {
                log({ cancelled: true });
                return;
            }
            const ok = await ctx.ui.confirm("继续？", "确认继续测试。");
            log({ choice, ok });
        },
    });

    // 三个请求同时发出：A 无期限，B 500ms 到期，C 排在 B 后面
    pi.registerCommand("race", {
        description: "并发弹窗",
        handler: async (_args: string, ctx) => {
            const a = ctx.ui.select("A 选择", ["甲", "乙"]);
            const b = ctx.ui.confirm("B 确认", "这条会超时。", { timeout: 500 });
            const c = ctx.ui.select("C 选择", ["丙", "丁"]);
            const [va, vb, vc] = await Promise.all([a, b, c]);
            log({ a: va, b: vb, c: vc });
        },
    });

    // 选择 → 单行输入 → 多行编辑的问答序列
    pi.registerCommand("askmix", {
        description: "选择与输入序列",
        handler: async (_args: string, ctx) => {
            const choice = await ctx.ui.select("类型", ["甲型", "乙型"]);
            const name = await ctx.ui.input("姓名", "输入姓名");
            const text = await ctx.ui.editor("说明", "第一行\n第二行 中文");
            log({ stage: "mix", choice, name, text });
        },
    });

    // 文本问答的边界：空值、取消、超时
    pi.registerCommand("asktext", {
        description: "文本问答边界",
        handler: async (args: string, ctx) => {
            const mode = args.trim();
            if (mode === "empty") {
                const name = await ctx.ui.input("姓名", "输入姓名");
                const text = await ctx.ui.editor("说明", "预填");
                log({ stage: "empty", name, text });
                return;
            }
            if (mode === "cancel") {
                const name = await ctx.ui.input("姓名", "输入姓名");
                log({ stage: "cancel", name: name === undefined ? "undefined" : name });
                return;
            }
            if (mode === "timeout") {
                const name = await ctx.ui.input("限时姓名", "输入姓名", { timeout: 300 });
                log({ stage: "timeout", name: name === undefined ? "undefined" : name });
                return;
            }
            log({ stage: "unknown", mode });
        },
    });

    // 界面测试里在空编辑器上自动写入一次，验证不抢焦点也不自动发送
    pi.on("session_start", async (_event, ctx) => {
        if (process.env.NVIM_PI_UI_PROBE !== "1") return;
        setTimeout(() => {
            ctx.ui.setWidget("底部", ["底部组件"], { placement: "belowEditor" });
            ctx.ui.setEditorText("一\n二\n三");
            log({ stage: "auto" });
        }, 600);
    });

    // 通知、状态、组件、标题与编辑器写入；对话方法一个都不发
    pi.registerCommand("uimix", {
        description: "扩展界面更新",
        handler: async (args: string, ctx) => {
            const mode = args.trim();
            if (mode === "clear") {
                ctx.ui.notify("准备清空", "warning");
                ctx.ui.setStatus("演示", undefined);
                ctx.ui.setWidget("演示", undefined);
                ctx.ui.setWidget("底部", undefined);
                ctx.ui.setTitle("");
                log({ stage: "clear" });
                return;
            }
            ctx.ui.notify("扩展通知一行", "info");
            ctx.ui.setStatus("演示", "第一步");
            ctx.ui.setWidget("演示", ["组件甲", "组件乙"], { placement: "aboveEditor" });
            ctx.ui.setTitle("演示标题");
            ctx.ui.setEditorText("扩展写入的文字");
            log({ stage: "mix" });
        },
    });

    // 普通提示一律拦截，避免离线环境调用模型
    pi.on("input", () => ({ action: "handled" }));
}
