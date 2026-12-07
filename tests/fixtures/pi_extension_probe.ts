import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import extension from "../../agents/pi/extension.ts";

export default async function (pi: ExtensionAPI) {
  const handlers = new Map<string, Function[]>();
  await extension({
    ...pi,
    on(event, handler) {
      const callbacks = handlers.get(event) ?? [];
      callbacks.push(handler);
      handlers.set(event, callbacks);
    },
    registerTool() {},
    registerCommand() {},
    registerShortcut() { throw new Error("Inspector shortcuts must not be registered"); },
  });
  pi.on("session_start", async (event, ctx) => {
    const invoke = async (name: string, value: object = {}) => {
      const callback = handlers.get(name)?.[0];
      assert(callback, `Missing ${name}`);
      return callback(value, ctx);
    };
    const snapshot = () => JSON.parse(readFileSync(process.env.NVIM_PI_STATUS!, "utf8"));
    const trust = await invoke("project_trust", { type: "project_trust", cwd: ctx.cwd });
    assert.equal(trust.trusted, "undecided", "Trust stays the user's decision");
    assert.equal(snapshot().activity, "starting");
    assert.equal(snapshot().session, undefined);
    await invoke("session_start", event);
    assert(ctx.model, "The configured default model must be available");
    await invoke("agent_start");
    assert.equal(snapshot().activity, "working");
    await invoke("ui_prompt_start");
    assert.equal(snapshot().activity, "waiting");
    await invoke("ui_prompt_end");
    assert.equal(snapshot().activity, "working");
    await invoke("agent_before_settle", { outcome: "error" });
    await invoke("agent_settled", { aborted: false });
    assert.equal(snapshot().activity, "idle");
    assert.equal(snapshot().outcome, "error");
    await invoke("model_select", { model: { provider: "changed", id: "actual-model" } });
    assert.equal(snapshot().model, "changed/actual-model");
    await invoke("session_shutdown", { reason: "reload" });
    assert.notEqual(snapshot().activity, "exited");
    await invoke("session_start", event);
    await invoke("session_shutdown", { reason: "quit" });
    assert.equal(snapshot().activity, "exited");
    writeFileSync(join(dirname(process.env.NVIM_PI_STATUS!), "contract-ok"), "ok");
  });
}
