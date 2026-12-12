import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";

class OtherEditor extends CustomEditor {
    render(width: number) {
        return ["P0_OTHER_EDITOR", ...super.render(width)];
    }
}

export default function fixture(pi: ExtensionAPI) {
    pi.on("session_start", (_, ctx) => {
        ctx.ui.setWidget("probe", ["P0_WIDGET"]);
        if (process.env.NVIM_PI_OTHER) {
            ctx.ui.setEditorComponent((...args) => new OtherEditor(...args));
        }
    });
    pi.registerCommand("probe-menu", {
        description: "验证扩展菜单",
        handler: async (_, ctx) => {
            const picked = await ctx.ui.select("P0_SELECT", ["first", "second"]);
            ctx.ui.setWidget("probe", ["P0_RESULT_" + picked]);
        },
    });
}
