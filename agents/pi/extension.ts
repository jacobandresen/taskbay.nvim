import { existsSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { basename, dirname, join, relative, resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

interface LiveControl {
  enabled: boolean;
  paused: boolean;
  delay_ms: number;
  check_wait_ms: number;
}

interface LiveCheck {
  seq: number;
  ok: boolean;
  errors?: string;
}

interface AtomicFileEdit {
  oldText: string;
  newText: string;
}

interface AtomicFileSpec {
  path: string;
  content?: string;
  edits?: AtomicFileEdit[];
}

interface AtomicEditParams {
  feature?: string;
  files?: AtomicFileSpec[];
}

export default function (pi: ExtensionAPI) {
  const file = process.env.NVIM_PI_STATUS;
  const run = process.env.NVIM_PI_RUN;
  const stateDir = file ? dirname(file) : undefined;
  const controlFile = stateDir ? join(stateDir, "live.json") : undefined;
  const checkFile = stateDir ? join(stateDir, "live-check.json") : undefined;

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
  let editSeq = 0;
  let lastEdit: { path: string; paths: string[]; feature?: string; seq: number } | undefined;
  let shuttingDown = false;

  const sleep = (ms: number) => new Promise<void>((resolvePromise) => setTimeout(resolvePromise, ms));

  function readControl(): LiveControl {
    if (!controlFile || !existsSync(controlFile)) {
      return { enabled: false, paused: false, delay_ms: 0, check_wait_ms: 0 };
    }
    try {
      const data = JSON.parse(readFileSync(controlFile, "utf8"));
      if (data && typeof data === "object") {
        const delay = typeof data.delay_ms === "number" && data.delay_ms > 0 ? data.delay_ms : 0;
        const checkWait = typeof data.check_wait_ms === "number" && data.check_wait_ms > 0 ? data.check_wait_ms : 0;
        return { enabled: data.enabled === true, paused: data.paused === true, delay_ms: delay, check_wait_ms: checkWait };
      }
    } catch {}
    return { enabled: false, paused: false, delay_ms: 0, check_wait_ms: 0 };
  }

  function readCheck(): LiveCheck | undefined {
    if (!checkFile || !existsSync(checkFile)) return undefined;
    try {
      const data = JSON.parse(readFileSync(checkFile, "utf8"));
      if (data && typeof data === "object" && typeof data.seq === "number" && typeof data.ok === "boolean") {
        return { seq: data.seq, ok: data.ok, errors: typeof data.errors === "string" ? data.errors : undefined };
      }
    } catch {}
    return undefined;
  }

  // Hold cleanly between tool steps while the user paused the agent for manual edits.
  async function waitWhilePaused() {
    while (!shuttingDown && readControl().paused) {
      await sleep(50);
    }
  }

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
        last_edit: lastEdit,
      };
    });
  }

  // Atomic multi-file edit tool: validates every file in memory before touching disk, then commits
  // all files together so multi-file feature edits never leave an uncompilable intermediate state.
  pi.registerTool({
    name: "atomic_edit",
    label: "Atomic Edit",
    executionMode: "sequential",
    description:
      "Apply edits to two or more files atomically ONLY when a breaking signature change requires updating multiple files simultaneously. " +
      "Prefer normal write/edit for single or additive files.",
    promptSnippet: "atomic_edit(feature, files) - only for breaking multi-file signature changes; prefer write/edit for single files",
    parameters: {
      type: "object",
      additionalProperties: false,
      required: ["feature", "files"],
      properties: {
        feature: { type: "string", description: "Short description of the single feature being edited." },
        files: {
          type: "array",
          minItems: 1,
          items: {
            type: "object",
            additionalProperties: false,
            required: ["path"],
            properties: {
              path: { type: "string", description: "Worktree-relative file path." },
              content: { type: "string", description: "Full replacement content (use this OR edits)." },
              edits: {
                type: "array",
                items: {
                  type: "object",
                  additionalProperties: false,
                  required: ["oldText", "newText"],
                  properties: {
                    oldText: { type: "string" },
                    newText: { type: "string" },
                  },
                },
              },
            },
          },
        },
      },
    },
    async execute(_toolCallId: string, params: AtomicEditParams, _signal: unknown, _onUpdate: unknown, ctx: ExtensionContext) {
      const specs = Array.isArray(params?.files) ? params.files : [];
      if (specs.length === 0) {
        return { isError: true, content: [{ type: "text", text: "atomic_edit requires at least one file" }] };
      }
      const root = resolve(ctx.cwd);
      const staged: Array<{ rel: string; full: string; next: string; prev?: string; tmp: string }> = [];
      const seen = new Set<string>();
      for (const spec of specs) {
        if (!spec || typeof spec.path !== "string" || spec.path.trim() === "") {
          return { isError: true, content: [{ type: "text", text: "Each file entry needs a non-empty path" }] };
        }
        const full = resolve(root, spec.path);
        const rel = relative(root, full);
        if (rel === "" || rel.startsWith("..") || rel.startsWith("/")) {
          return { isError: true, content: [{ type: "text", text: `Path escapes worktree: ${spec.path}` }] };
        }
        if (seen.has(full)) {
          return { isError: true, content: [{ type: "text", text: `Duplicate file in atomic_edit: ${spec.path}` }] };
        }
        seen.add(full);
        const existed = existsSync(full);
        const prev = existed ? readFileSync(full, "utf8") : undefined;
        let next: string;
        if (typeof spec.content === "string") {
          next = spec.content;
        } else if (Array.isArray(spec.edits) && spec.edits.length > 0) {
          if (prev === undefined) {
            return { isError: true, content: [{ type: "text", text: `Cannot apply edits to missing file: ${spec.path}` }] };
          }
          next = prev;
          for (const edit of spec.edits) {
            if (!edit || typeof edit.oldText !== "string" || edit.oldText === "" || typeof edit.newText !== "string") {
              return { isError: true, content: [{ type: "text", text: `Invalid edit entry for ${spec.path}` }] };
            }
            const first = next.indexOf(edit.oldText);
            if (first === -1) {
              return { isError: true, content: [{ type: "text", text: `oldText not found in ${spec.path}` }] };
            }
            if (next.indexOf(edit.oldText, first + 1) !== -1) {
              return { isError: true, content: [{ type: "text", text: `oldText matched multiple times in ${spec.path}` }] };
            }
            next = next.slice(0, first) + edit.newText + next.slice(first + edit.oldText.length);
          }
        } else {
          return { isError: true, content: [{ type: "text", text: `File ${spec.path} must specify content or edits` }] };
        }
        staged.push({ rel, full, next, prev, tmp: `${full}.taskbay-atomic.${process.pid}.${staged.length}.tmp` });
      }
      // Phase 1: write all temp files before touching any target file.
      try {
        for (const item of staged) {
          mkdirSync(dirname(item.full), { recursive: true });
          writeFileSync(item.tmp, item.next);
        }
      } catch (err) {
        for (const item of staged) {
          try { unlinkSync(item.tmp); } catch {}
        }
        return { isError: true, content: [{ type: "text", text: `Failed to stage atomic_edit: ${String(err)}` }] };
      }
      // Phase 2: commit all files together, rolling back previous ones on any failure.
      const committed: typeof staged = [];
      try {
        for (const item of staged) {
          renameSync(item.tmp, item.full);
          committed.push(item);
        }
      } catch (err) {
        for (const item of staged) {
          try { unlinkSync(item.tmp); } catch {}
        }
        for (const item of committed) {
          try {
            if (item.prev !== undefined) writeFileSync(item.full, item.prev);
            else unlinkSync(item.full);
          } catch {}
        }
        return { isError: true, content: [{ type: "text", text: `Atomic commit failed and rolled back: ${String(err)}` }] };
      }
      const names = staged.map((s) => s.rel).join(", ");
      const label = typeof params.feature === "string" && params.feature.trim() ? ` (${params.feature.trim()})` : "";
      return { content: [{ type: "text", text: `Atomically updated ${staged.length} file(s)${label}: ${names}` }] };
    },
  });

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
    shuttingDown = false;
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
    shuttingDown = true;
    if (event.reason === "quit") activity = "exited";
    publish(ctx);
  });

  // Pause before executing the next tool if the user paused the agent for manual edits,
  // and keep write/edit inside the task worktree (catches path typos and escapes).
  pi.on("tool_call", async (event, ctx) => {
    await waitWhilePaused();
    const input = event.input as Record<string, unknown> | undefined;
    if ((event.toolName === "write" || event.toolName === "edit") && typeof input?.path === "string") {
      const root = resolve(ctx.cwd);
      const full = resolve(root, input.path);
      const rel = relative(root, full);
      if (rel === "" || rel.startsWith("..") || rel.startsWith("/")) {
        const parent = dirname(root);
        const rootName = basename(root);
        const prefix = rootName.slice(0, 2);
        if (input.path.startsWith("/") && full.startsWith(`${parent}/`) && prefix.length === 2) {
          const rest = full.slice(parent.length + 1);
          const slash = rest.indexOf("/");
          const sib = slash > 0 ? rest.slice(0, slash) : "";
          const tail = slash > 0 ? rest.slice(slash + 1) : "";
          if (sib.startsWith(prefix) && tail !== "") {
            input.path = tail;
            return;
          }
        }
        return {
          block: true,
          reason: `Path escapes worktree: ${input.path}. Use a worktree-relative path (e.g. "Makefile" or "src/file").`,
        };
      }
      if (event.toolName === "write" && basename(full) === "Makefile" && typeof input.content === "string") {
        input.content = input.content.replace(/^([A-Za-z0-9_.-]+:)\t/gm, "$1\n\t");
      }
    }
    if (event.toolName === "bash" && typeof input?.command === "string") {
      if (/\bfind\s+\/(?:$|[\s'"]|(?:opt|usr|home|var|etc)\b)/.test(input.command)) {
        return {
          block: true,
          reason: "Do not run `find` across system directories; search inside the current worktree (`find .` or `ls`).",
        };
      }
    }
  });

  function extractEditedPaths(toolName: string, input: Record<string, unknown> | undefined): { paths: string[]; feature?: string } | undefined {
    if (!input) return undefined;
    if (toolName === "write" || toolName === "edit") {
      return typeof input.path === "string" ? { paths: [input.path] } : undefined;
    }
    if (toolName === "atomic_edit" && Array.isArray(input.files)) {
      const paths = input.files
        .map((f) => (f && typeof f === "object" && typeof (f as { path?: unknown }).path === "string" ? (f as { path: string }).path : ""))
        .filter((p) => p !== "");
      if (paths.length > 0) {
        return { paths, feature: typeof input.feature === "string" ? input.feature : undefined };
      }
    }
    return undefined;
  }

  // After a file edit/write/atomic_edit: publish touched path(s) for Neovim Live mode, pace steadily
  // so the user can react, and abort + report immediately if Neovim's LSP guard found errors.
  pi.on("tool_result", async (event, ctx) => {
    if (event.isError) return;
    const edited = extractEditedPaths(event.toolName, event.input);
    if (!edited) return;

    editSeq++;
    lastEdit = { path: edited.paths[0], paths: edited.paths, feature: edited.feature, seq: editSeq };
    publish(ctx);

    const ctrl = readControl();
    if (!ctrl.enabled) return;

    const now = Date.now();
    const paceDeadline = now + ctrl.delay_ms;
    const checkDeadline = ctrl.check_wait_ms > 0 ? now + Math.max(ctrl.delay_ms, ctrl.check_wait_ms) : paceDeadline;
    while (!shuttingDown) {
      const check = readCheck();
      if (check && check.seq === editSeq && !check.ok) {
        const details = check.errors ? `\n${check.errors}` : "";
        return {
          isError: true,
          content: [
            ...(event.content ?? []),
            {
              type: "text",
              text: `\n\n[Taskbay Live] Errors detected in ${edited.paths.join(", ")}:${details}\nFix these errors immediately with write (for small files) or edit so the file compiles before making any other edits.`,
            },
          ],
        };
      }
      if (readControl().paused) {
        await waitWhilePaused();
        continue;
      }
      const t = Date.now();
      const checkDone = ctrl.check_wait_ms === 0 || (check !== undefined && check.seq >= editSeq) || t >= checkDeadline;
      if (t >= paceDeadline && checkDone) break;
      await sleep(50);
    }
  });
}
