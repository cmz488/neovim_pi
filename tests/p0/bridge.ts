import { createServer } from "node:net";
import { createInterface } from "node:readline";
import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

type Draft = { text: string; line: number; col: number };

class PromptEditor extends CustomEditor {
    // 在 pi 绘制的底边框处截断，只保留下方的原生候选列表。
    protected renderBottomBorder(): string {
        return "\0";
    }

    render(width: number): string[] {
        if (!this.isShowingAutocomplete()) return [];
        const rows = super.render(width);
        const border = rows.indexOf("\0");
        return border < 0 ? [] : rows.slice(border + 1);
    }

    sync(draft: Draft) {
        const lines = draft.text.split("\n");
        const prefix = lines[draft.line].slice(0, draft.col);
        const suffix = [lines[draft.line].slice(draft.col), ...lines.slice(draft.line + 1)].join("\n");
        const before = [...lines.slice(0, draft.line), prefix].join("\n");
        // setText 会关闭候选。重放末尾的普通字符，让 pi 自己触发候选。
        const replay = /(?:^\/|(?:^|\s)@)\S*$/u.test(prefix) && /[\p{L}\p{N}_./@-]$/u.test(prefix);
        const last = replay ? Array.from(prefix).pop()! : "";
        this.setText(before.slice(0, before.length - last.length) + suffix);
        const segments = new Intl.Segmenter().segment(suffix);
        for (const _ of segments) this.handleInput("\x1b[D");
        if (last) this.handleInput(last);
    }
}

export default function bridge(pi: ExtensionAPI) {
    const socketPath = process.env.NVIM_PI_PROBE;
    if (!socketPath) return;
    let editor: PromptEditor;
    let redraw: () => void;
    const submissions: string[] = [];

    // 测试输入仅在本地计数，终止后续模型请求。
    pi.on("input", event => {
        submissions.push(event.text);
        return { action: "handled" };
    });

    function dispatch(draft?: Draft) {
        if (draft && editor.focused) {
            editor.sync(draft);
            redraw();
        }
        return {
            text: editor.getText(), cursor: editor.getCursor(), focused: editor.focused,
            candidates: editor.isShowingAutocomplete(), submissions,
        };
    }

    const server = createServer(socket => {
        const lines = createInterface({ input: socket });
        lines.on("line", line => {
            const result = dispatch(JSON.parse(line).draft);
            socket.write(JSON.stringify(result) + "\n");
        });
    });

    pi.on("session_start", (_, ctx) => {
        ctx.ui.setEditorComponent((tui, theme, keys) => {
            redraw = () => tui.requestRender();
            editor = new PromptEditor(tui, theme, keys);
            return editor;
        });
        server.listen(socketPath);
    });
    pi.on("session_shutdown", () => { server.close(); });
}
