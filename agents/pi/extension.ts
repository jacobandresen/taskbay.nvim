import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
  const file = process.env.NVIM_PI_STATUS;
  const run = process.env.NVIM_PI_RUN;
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

  function publish(ctx: ExtensionContext, model = ctx.model) {
    if (!file || !run) return;
    const snapshot = {
      version: 1, run, sequence: ++sequence, activity: waiting ? "waiting" : activity,
      outcome, cwd: ctx.cwd, session: ctx.sessionManager.getSessionId(),
      session_file: ctx.sessionManager.getSessionFile(),
      model: model ? `${model.provider}/${model.id}` : undefined, // omitted while pi has no model yet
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
    if (event.reason === "quit") activity = "exited";
    publish(ctx);
  });
}
