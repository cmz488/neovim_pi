import { createServer, type Socket } from "node:net";
import { createInterface } from "node:readline";
import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

class PromptEditor extends CustomEditor {
    render(): string[] {
        return [];
    }
}

// 每次连接只处理一份完整草稿。确认表示已交给 pi，不等待模型回复。
function submit(editor: PromptEditor, socket: Socket, line: string, report: (message: string) => void) {
    if (!editor.focused || !editor.onSubmit) {
        socket.end("busy\n");
        return;
    }
    try {
        const text = JSON.parse(line);
        if (typeof text !== "string" || !text.trim()) throw new Error("无效草稿");
        Promise.resolve(editor.onSubmit(text)).catch(error => report(String(error)));
        socket.end("ok\n");
    } catch {
        socket.end("error\n");
    }
}

export default function prompt_bridge(pi: ExtensionAPI) {
    const path = process.env.NVIM_PI_SOCKET;
    if (!path) return;
    let editor: PromptEditor;
    let report: (message: string) => void;
    const server = createServer(socket => {
        socket.on("error", () => socket.destroy());
        socket.setTimeout(5000, () => socket.destroy());
        const input = createInterface({ input: socket });
        input.once("line", line => submit(editor, socket, line, report));
    });

    server.on("error", error => report(error.message));
    pi.on("session_start", (_, ctx) => {
        report = message => ctx.ui.notify(message, "error");
        ctx.ui.setEditorComponent((tui, theme, keys) => {
            editor = new PromptEditor(tui, theme, keys);
            return editor;
        });
        server.listen(path);
    });
    pi.on("session_shutdown", () => { server.close(); });
}
