import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import subagents from "pi-subagents";
import { registerRequiredChildExtensions } from "pi-subagents/required-child-extensions";

export default async function (pi: ExtensionAPI) {
  const file = process.env.NVIM_PI_STATUS;
  const run = process.env.NVIM_PI_RUN;
  let expectedModel: string | undefined;
  let sequence = 0;
  if (file && existsSync(file)) {
    // An unreadable snapshot only means numbering restarts; it must not keep the extension from loading.
    try {
      const previous = JSON.parse(readFileSync(file, "utf8"));
      if (previous.run === run && Number.isSafeInteger(previous.sequence)) sequence = previous.sequence;
    } catch {}
  }
  let activity = "idle";
  let outcome = "unknown";
  let waiting = 0;
  let registration: { dispose(): void } | undefined;

  function publish(ctx: ExtensionContext, model = ctx.model) {
    expectedModel = model ? `${model.provider}/${model.id}` : undefined;
    if (!file || !run) return;
    const snapshot = {
      version: 1, run, sequence: ++sequence, activity: waiting ? "waiting" : activity,
      outcome, cwd: ctx.cwd, session: ctx.sessionManager.getSessionId(),
      session_file: ctx.sessionManager.getSessionFile(),
      model: expectedModel, // omitted while pi has no model yet
    };
    const temporary = `${file}.${process.pid}.tmp`;
    // Best effort: a full disk or removed state directory must not break the agent (Neovim reports
    // missing lifecycle status itself).
    try {
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
      writeFileSync(temporary, JSON.stringify(snapshot), { mode: 0o600 });
      renameSync(temporary, file);
    } catch {}
  }

  pi.on("session_start", (_event, ctx) => {
    activity = "idle";
    waiting = 0;
    registration?.dispose();
    registration = registerRequiredChildExtensions({
      sessionId: ctx.sessionManager.getSessionId(),
      extensions: [{ id: "nvim-issue-model", path: join(dirname(fileURLToPath(import.meta.url)), "child-policy.ts") }],
      requireForAllRunners: true,
    });
    publish(ctx);
  });
  pi.on("agent_start", (_event, ctx) => {
    activity = "working";
    outcome = "unknown";
    publish(ctx);
  });
  pi.on("agent_before_settle", (event, ctx) => {
    outcome = event.outcome;
    publish(ctx);
  });
  pi.on("agent_settled", (event, ctx) => {
    activity = "idle";
    if (event.aborted) outcome = "aborted";
    publish(ctx);
  });
  pi.on("ui_prompt_start", (_event, ctx) => { waiting++; publish(ctx); });
  pi.on("ui_prompt_end", (_event, ctx) => { waiting = Math.max(0, waiting - 1); publish(ctx); });
  pi.on("model_select", (event, ctx) => publish(ctx, event.model));
  pi.on("session_shutdown", (event, ctx) => {
    registration?.dispose();
    registration = undefined;
    if (event.reason === "quit") activity = "exited";
    publish(ctx);
  });

  // Only the foreground, single-child entry point belongs to this UI: these are the only fields a
  // subagent call may set. Everything else (workflow, action, options, ...) is blocked.
  const ALLOWED_FIELDS = new Set(["agent", "task", "async", "model", "cwd", "worktree"]);
  pi.on("tool_call", (event, ctx) => {
    if (event.toolName !== "subagent" && event.toolName !== "subagent_launch") return;
    const input = event.input as Record<string, unknown>;
    // An allowlist, so fields pi-subagents adds later are blocked until someone decides to allow them.
    // Unset values count as absent: some models send every optional field as null or "null".
    const isSet = (value: unknown) => value !== undefined && value !== null && value !== "null";
    const unknown = Object.entries(input)
      .filter(([key, value]) => isSet(value) && !ALLOWED_FIELDS.has(key));
    if (
      event.toolName === "subagent_launch" ||
      unknown.length > 0 ||
      typeof input.agent !== "string" ||
      input.async !== false ||
      (isSet(input.worktree) && input.worktree !== false) ||
      (isSet(input.cwd) && input.cwd !== ctx.cwd)
    ) {
      return {
        block: true,
        reason:
          "Issue tabs support one foreground subagent per call: set agent, async: false, " +
          "the current cwd, and an explicit model. No workflow scripts, background jobs, " +
          "nested launches, or managed worktrees.",
      };
    }
    if (!expectedModel) {
      return { block: true, reason: "No active session model is available; select a model before delegating." };
    }
    if (input.model !== expectedModel) {
      return { block: true, reason: `Set model explicitly to ${expectedModel} for this issue's subagent.` };
    }
  });
  const informational = new Set(["subagents-guide", "subagents-doctor", "subagent-cost"]);
  await subagents({
    ...pi,
    registerCommand(name, command) {
      if (informational.has(name)) pi.registerCommand(name, command);
    },
    // The extension's launch/detach shortcuts are for external inspectors.
    registerShortcut() {},
  });
}
