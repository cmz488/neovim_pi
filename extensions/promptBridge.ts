import { createServer, type Socket } from "node:net";
import { createInterface } from "node:readline";
import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

type Provider = Parameters<CustomEditor["setAutocompleteProvider"]>[0];

class PromptEditor extends CustomEditor {
    private m_provider?: Provider;

    setAutocompleteProvider(provider: Provider) {
        super.setAutocompleteProvider(provider);
        this.m_provider = provider;
    }

    async suggest(prefix: string, signal: AbortSignal) {
        const provider = this.m_provider;
        if (!provider || !this.focused) return null;
        const result = await provider.getSuggestions([prefix], 0, prefix.length, {signal});
        if (!result || result.prefix !== prefix) return [];
        return result.items.map(item => ({
            word: provider.applyCompletion([prefix], 0, prefix.length, item, prefix).lines[0],
            abbr: prefix.startsWith("/") ? "/" + item.label : item.value,
            menu: item.description?.split("\n")[0],
        }));
    }

    render(): string[] {
        return [];
    }
}

// 查询与提交走不同分支，候选请求不会进入对话。
async function suggest(editor: PromptEditor, socket: Socket, prefix: string) {
    const controller = new AbortController();
    socket.once("close", () => controller.abort());
    const items = await editor.suggest(prefix, controller.signal).catch(() => []);
    if (!socket.destroyed) socket.end(JSON.stringify(items) + "\n");
}

function dispatch(editor: PromptEditor, socket: Socket, line: string, report: (message: string) => void) {
    try {
        const text = JSON.parse(line);
        if (typeof text?.prefix === "string" && /^[/@]/.test(text.prefix)) {
            return suggest(editor, socket, text.prefix);
        }
        if (!editor.focused || !editor.onSubmit) return socket.end("busy\n");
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
        input.once("line", line => dispatch(editor, socket, line, report));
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
