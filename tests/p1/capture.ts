import { appendFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function capture(pi: ExtensionAPI) {
    pi.on("input", event => {
        appendFileSync("received.jsonl", JSON.stringify(event.text) + "\n");
        return { action: "handled" };
    });
}
