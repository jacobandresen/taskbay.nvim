import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import extension from "../../agents/pi/extension.ts";

export default function (pi: ExtensionAPI) {
  type Handler = (event: unknown, ctx: unknown) => unknown;
  const handlers = new Map<string, Handler[]>();
  const tools = new Map<string, { execute: (...args: unknown[]) => Promise<{ isError?: boolean; content?: Array<{ text?: string }> }> }>();
  const record = (event: string, handler: Handler) => {
    const callbacks = handlers.get(event) ?? [];
    callbacks.push(handler);
    handlers.set(event, callbacks);
    return () => {};
  };
  extension({
    ...pi,
    on: record as ExtensionAPI["on"],
    registerTool(tool: unknown) {
      const t = tool as { name: string; execute: (...args: unknown[]) => Promise<{ isError?: boolean; content?: Array<{ text?: string }> }> };
      tools.set(t.name, t);
    },
    registerCommand() {},
    registerShortcut() { throw new Error("Inspector shortcuts must not be registered"); },
  });
  pi.on("session_start", async (event, ctx) => {
    const invoke = async (name: string, value: object = {}) => {
      const callback = handlers.get(name)?.[0];
      assert(callback, `Missing ${name}`);
      return callback(value, ctx);
    };
    const statusFile = process.env.NVIM_PI_STATUS;
    assert(statusFile, "NVIM_PI_STATUS must be set");
    const snapshot = () => JSON.parse(readFileSync(statusFile, "utf8"));
    const trust = (await invoke("project_trust", { type: "project_trust", cwd: ctx.cwd })) as { trusted?: string };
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
    // Live sync: tool_result publishes last_edit, paces steadily, aborts + reports on error, and tool_call holds while paused.
    const stateDir = dirname(statusFile);
    const controlFile = join(stateDir, "live.json");
    const checkFile = join(stateDir, "live-check.json");
    // 1. Non-edit tool does not set last_edit.
    await invoke("tool_result", { type: "tool_result", toolCallId: "t0", toolName: "read", input: { path: "a.ts" }, content: [] });
    assert.equal(snapshot().last_edit, undefined);
    // 2. Edit tool publishes last_edit and paces when live is enabled.
    writeFileSync(controlFile, JSON.stringify({ enabled: true, paused: false, delay_ms: 80 }));
    const tStart = Date.now();
    const okRes = await invoke("tool_result", { type: "tool_result", toolCallId: "t1", toolName: "edit", input: { path: "app.ts" }, content: [{ type: "text", text: "ok" }] });
    assert(Date.now() - tStart >= 50, "Live pacing must delay between edits");
    assert.equal(okRes, undefined);
    assert.equal(snapshot().last_edit.path, "app.ts");
    assert.equal(snapshot().last_edit.seq, 1);
    // 3. When Neovim reports an LSP/compile error for seq 2, tool_result aborts and returns error content.
    let aborted = 0;
    const abortCtx = { ...ctx, abort() { aborted++; } };
    writeFileSync(checkFile, JSON.stringify({ seq: 2, ok: false, errors: "app.ts:1: [ERROR] bad syntax" }));
    const errRes = (await handlers.get("tool_result")?.[0]?.(
      { type: "tool_result", toolCallId: "t2", toolName: "write", input: { path: "app.ts" }, content: [{ type: "text", text: "wrote" }] },
      abortCtx,
    )) as { isError?: boolean; content?: Array<{ text?: string }> };
    assert.equal(aborted, 1, "Live error must abort the agent turn");
    assert.equal(errRes?.isError, true);
    assert(errRes?.content?.some((c) => c.text?.includes("bad syntax")), "Error details must be returned to the agent");
    // 4. tool_call holds while paused and resumes when paused clears.
    writeFileSync(controlFile, JSON.stringify({ enabled: true, paused: true, delay_ms: 0 }));
    setTimeout(() => writeFileSync(controlFile, JSON.stringify({ enabled: true, paused: false, delay_ms: 0 })), 80);
    const pStart = Date.now();
    await invoke("tool_call", { type: "tool_call", toolCallId: "t3", toolName: "edit", input: { path: "app.ts" } });
    assert(Date.now() - pStart >= 50, "tool_call must hold while paused");
    writeFileSync(controlFile, JSON.stringify({ enabled: false, paused: false, delay_ms: 0 }));

    // 5. atomic_edit commits multiple files together and leaves all files untouched if any edit fails.
    const atomic = tools.get("atomic_edit");
    assert(atomic, "atomic_edit tool must be registered");
    writeFileSync(join(ctx.cwd, "a.ts"), "export function foo() { return 1; }\n");
    writeFileSync(join(ctx.cwd, "b.ts"), "import { foo } from './a';\nconsole.log(foo());\n");
    // Failing second file must NOT modify first file.
    const badRes = await atomic.execute("ae1", {
      feature: "rename foo",
      files: [
        { path: "a.ts", edits: [{ oldText: "foo", newText: "bar" }] },
        { path: "b.ts", edits: [{ oldText: "nonexistent", newText: "bar" }] },
      ],
    }, undefined, undefined, ctx);
    assert.equal(badRes.isError, true, "Invalid second file must fail atomically");
    assert(readFileSync(join(ctx.cwd, "a.ts"), "utf8").includes("foo"), "First file must stay untouched on failure");
    // Path escape must be rejected.
    const escRes = await atomic.execute("ae2", {
      feature: "escape",
      files: [{ path: "../outside.ts", content: "nope" }],
    }, undefined, undefined, ctx);
    assert.equal(escRes.isError, true, "Path escaping worktree must be rejected");
    // Valid multi-file atomic edit updates both files together.
    const goodRes = await atomic.execute("ae3", {
      feature: "rename foo to bar",
      files: [
        { path: "a.ts", edits: [{ oldText: "foo", newText: "bar" }] },
        { path: "b.ts", edits: [{ oldText: "{ foo }", newText: "{ bar }" }, { oldText: "foo()", newText: "bar()" }] },
      ],
    }, undefined, undefined, ctx);
    assert.notEqual(goodRes.isError, true, "Valid atomic_edit must succeed");
    assert(readFileSync(join(ctx.cwd, "a.ts"), "utf8").includes("bar"));
    assert(readFileSync(join(ctx.cwd, "b.ts"), "utf8").includes("bar()"));
    // tool_result for atomic_edit publishes all touched paths in last_edit.
    await invoke("tool_result", {
      type: "tool_result",
      toolCallId: "ae3",
      toolName: "atomic_edit",
      input: { feature: "rename foo to bar", files: [{ path: "a.ts" }, { path: "b.ts" }] },
      content: goodRes.content,
    });
    assert.equal(snapshot().last_edit.paths.length, 2);
    assert.equal(snapshot().last_edit.feature, "rename foo to bar");

    await invoke("session_shutdown", { reason: "quit" });
    assert.equal(snapshot().activity, "exited");
    for (const invalid of [-5, 0, Number.MAX_SAFE_INTEGER]) {
      writeFileSync(statusFile, JSON.stringify({ run: process.env.NVIM_PI_RUN, sequence: invalid }));
      const reHandlers = new Map<string, Handler[]>();
      extension({
        ...pi,
        on: ((name: string, fn: Handler) => {
          reHandlers.set(name, [fn]);
          return () => {};
        }) as ExtensionAPI["on"],
        registerTool() {},
        registerCommand() {},
        registerShortcut() {},
      });
      await reHandlers.get("project_trust")?.[0]?.({ type: "project_trust", cwd: ctx.cwd }, ctx);
      assert.equal(snapshot().sequence, 1, `Out-of-range sequence ${invalid} must reset numbering cleanly`);
    }
    writeFileSync(join(dirname(statusFile), "contract-ok"), "ok");
  });
}
