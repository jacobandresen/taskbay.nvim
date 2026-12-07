import { existsSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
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
      if (
        previous &&
        typeof previous === "object" &&
        previous.run === run &&
        Number.isSafeInteger(previous.sequence) &&
        previous.sequence > 0 &&
        previous.sequence < Number.MAX_SAFE_INTEGER
      ) {
        sequence = previous.sequence;
      }
    } catch {}
  }
  let activity = "idle";
  let outcome = "unknown";
  let waiting = 0;

  // Best effort: a full disk, a removed state directory or a context without a session must not
  // break the agent (Neovim reports missing lifecycle status itself).
  function write(fields: () => Record<string, unknown>) {
    if (!file || !run) return;
    const temporary = `${file}.${process.pid}.tmp`;
    try {
      const snapshot = { version: 1, run, sequence: sequence + 1, outcome, ...fields() };
      sequence++;
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
      writeFileSync(temporary, JSON.stringify(snapshot), { mode: 0o600 });
      renameSync(temporary, file);
    } catch {
      try { unlinkSync(temporary); } catch {}
    }
  }

  function publish(ctx: ExtensionContext, model?: ExtensionContext["model"]) {
    write(() => {
      const current = model ?? ctx.model;
      return {
        activity: waiting ? "waiting" : activity, cwd: ctx.cwd, session: ctx.sessionManager.getSessionId(),
        session_file: ctx.sessionManager.getSessionFile(),
        model: current ? `${current.provider}/${current.id}` : undefined, // omitted while pi has no model yet
      };
    });
  }

  // Before any session: pi may ask whether to trust the folder (each task worktree is a new one).
  // Reporting "starting" tells Neovim the extension works; the decision stays pi's and the user's.
  pi.on("project_trust", (event) => {
    write(() => ({ activity: "starting", cwd: event.cwd }));
    return { trusted: "undecided" as const };
  });

  pi.on("session_start", (_event, ctx) => {
    // Also after /new, /resume or /fork: the previous session's outcome is not this one's.
    activity = "idle";
    outcome = "unknown";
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
