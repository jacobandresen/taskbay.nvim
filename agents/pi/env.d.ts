// Minimal ambient declarations for Taskbay's bundled pi extension and contract probe,
// so TypeScript tooling checks them without an npm install in the plugin checkout.

declare var process: {
  readonly env: Record<string, string | undefined>;
  readonly pid: number;
};

declare function setTimeout(callback: () => void, ms?: number): unknown;

declare module "node:fs" {
  export function existsSync(path: string): boolean;
  export function mkdirSync(path: string, options?: { recursive?: boolean; mode?: number }): string | undefined;
  export function readFileSync(path: string, encoding: "utf8"): string;
  export function renameSync(oldPath: string, newPath: string): void;
  export function unlinkSync(path: string): void;
  export function writeFileSync(path: string, data: string, options?: { mode?: number }): void;
}

declare module "node:path" {
  export function dirname(path: string): string;
  export function join(...paths: string[]): string;
  export function relative(from: string, to: string): string;
  export function resolve(...paths: string[]): string;
}

declare module "node:assert/strict" {
  function assert(value: unknown, message?: string | Error): asserts value;
  namespace assert {
    function equal(actual: unknown, expected: unknown, message?: string | Error): void;
    function notEqual(actual: unknown, expected: unknown, message?: string | Error): void;
  }
  export default assert;
}

declare module "@earendil-works/pi-coding-agent" {
  export type ExtensionMode = "tui" | "rpc" | "json" | "print";
  export type AgentActivityOutcome = "completed" | "aborted" | "error";
  export type ProjectTrustEventDecision = "yes" | "no" | "undecided";
  export type UIPromptKind = "select" | "confirm" | "input" | "editor" | "custom";
  export type ModelSelectSource = "set" | "cycle" | "restore";

  export interface ExtensionModel {
    provider: string;
    id: string;
  }

  export interface ReadonlySessionManager {
    getSessionId(): string;
    getSessionFile(): string | undefined;
  }

  export interface ExtensionContext {
    mode: ExtensionMode;
    hasUI: boolean;
    cwd: string;
    sessionManager: ReadonlySessionManager;
    model: ExtensionModel | undefined;
    isIdle(): boolean;
    isProjectTrusted(): boolean;
    abort(): void;
    hasPendingMessages(): boolean;
    shutdown(): void;
  }

  export interface ProjectTrustEvent {
    type: "project_trust";
    cwd: string;
  }

  export interface ProjectTrustEventResult {
    trusted: ProjectTrustEventDecision;
    remember?: boolean;
  }

  export interface ProjectTrustContext {
    cwd: string;
    mode: ExtensionMode;
    hasUI: boolean;
  }

  export interface SessionStartEvent {
    type: "session_start";
    reason: "startup" | "reload" | "new" | "resume" | "fork";
    previousSessionFile?: string;
  }

  export interface SessionShutdownEvent {
    type: "session_shutdown";
    reason: "quit" | "reload" | "new" | "resume" | "fork";
    targetSessionFile?: string;
  }

  export interface AgentStartEvent {
    type: "agent_start";
  }

  export interface AgentBeforeSettleEvent {
    type: "agent_before_settle";
    outcome: AgentActivityOutcome;
  }

  export interface AgentBeforeSettleEventResult {
    continue?: boolean;
  }

  export interface AgentSettledEvent {
    type: "agent_settled";
    aborted: boolean;
  }

  export interface UIPromptStartEvent {
    type: "ui_prompt_start";
    reason: "ui_prompt";
    kind: UIPromptKind;
    title?: string;
  }

  export interface UIPromptEndEvent {
    type: "ui_prompt_end";
    reason: "ui_prompt";
    kind: UIPromptKind;
    title?: string;
  }

  export interface ModelSelectEvent {
    type: "model_select";
    model: ExtensionModel;
    previousModel: ExtensionModel | undefined;
    source: ModelSelectSource;
  }

  export interface ToolCallEvent {
    type: "tool_call";
    toolCallId: string;
    toolName: string;
    input: Record<string, unknown>;
  }

  export interface ToolCallEventResult {
    block?: boolean;
    reason?: string;
  }

  export interface ToolResultEvent {
    type: "tool_result";
    toolCallId: string;
    toolName: string;
    input: Record<string, unknown>;
    content?: Array<{ type: string; text?: string }>;
    isError?: boolean;
  }

  export interface ToolResultEventResult {
    content?: Array<{ type: string; text?: string }>;
    isError?: boolean;
  }

  export type ProjectTrustHandler = (
    event: ProjectTrustEvent,
    ctx: ProjectTrustContext,
  ) => Promise<ProjectTrustEventResult> | ProjectTrustEventResult;

  export type ExtensionHandler<E, R = void> = (event: E, ctx: ExtensionContext) => Promise<R> | R;

  export interface ExtensionAPI {
    on(event: "project_trust", handler: ProjectTrustHandler): () => void;
    on(event: "session_start", handler: ExtensionHandler<SessionStartEvent>): () => void;
    on(event: "session_shutdown", handler: ExtensionHandler<SessionShutdownEvent>): () => void;
    on(event: "agent_start", handler: ExtensionHandler<AgentStartEvent>): () => void;
    on(event: "agent_before_settle", handler: ExtensionHandler<AgentBeforeSettleEvent, AgentBeforeSettleEventResult | void>): () => void;
    on(event: "agent_settled", handler: ExtensionHandler<AgentSettledEvent>): () => void;
    on(event: "ui_prompt_start", handler: ExtensionHandler<UIPromptStartEvent>): () => void;
    on(event: "ui_prompt_end", handler: ExtensionHandler<UIPromptEndEvent>): () => void;
    on(event: "model_select", handler: ExtensionHandler<ModelSelectEvent>): () => void;
    on(event: "tool_call", handler: ExtensionHandler<ToolCallEvent, ToolCallEventResult | void>): () => void;
    on(event: "tool_result", handler: ExtensionHandler<ToolResultEvent, ToolResultEventResult | void>): () => void;
    registerTool(tool: unknown): void;
    registerCommand(name: string, options: unknown): void;
    registerShortcut(shortcut: string, options: unknown): void;
  }
}
