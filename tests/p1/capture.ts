import { appendFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// 记录 pi 收到的提示，拦截后续模型请求，供离线的真实宿主验证。
export default function capture(pi: ExtensionAPI) {
    const path = process.env.NVIM_PI_CAPTURE;
    if (!path) return;
    pi.on("input", event => {
        appendFileSync(path, JSON.stringify(event.text) + "\n");
        return { action: "handled" };
    });
}
