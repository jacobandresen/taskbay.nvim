---
name: ts-webapp
description: Build and test offline zero-dependency strict TypeScript web apps, libraries, and Node modules with tsc and Node. Use when creating or editing tsconfig.json, index.html, or .ts files.
---

# TypeScript + Makefile Guide

## Minimal `tsconfig.json` (strict, zero `@types/node` needed)

```json
{
  "compilerOptions": {
    "target": "ES2022",
    "lib": ["ES2022", "DOM"],
    "module": "ESNext",
    "moduleResolution": "bundler",
    "allowImportingTsExtensions": true,
    "strict": true,
    "noEmit": true
  },
  "include": ["src/**/*.ts"]
}
```

## Minimal `Makefile` (literal TAB on recipe lines)

```makefile
.PHONY: check test

check:
	tsc --noEmit

test: check
	node src/app.test.ts
```

## Strict TypeScript & Zero-Dependency Test Rules

- Keep `"include": ["src/**/*.ts"]` at the **top level** of `tsconfig.json` (never inside `"compilerOptions"`).
- Import sibling modules with explicit `.ts` extensions (`import { ... } from "./app.ts";`).
- Keep pure logic in `src/<name>.ts` and guard any DOM access (`if (typeof document !== "undefined")`) so `node src/<name>.test.ts` runs without a browser.
- Satisfy `strict: true`: avoid `any`, narrow `undefined`/`null` explicitly, use `let` (never `const`) for any variable that is reassigned, handle `catch (err: unknown)` safely, and prefer immutable updates (`[...items]`, `items.map(...)`).
- Do NOT import `node:assert` or any third-party test library, and do NOT call Jest/Mocha globals (`test`, `describe`, `it`, `expect`). Use a plain `function assertEqual` helper at top level in `src/<name>.test.ts`:

```ts
function assertEqual<T>(actual: T, expected: T, label: string): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${label}: got ${JSON.stringify(actual)}, expected ${JSON.stringify(expected)}`);
  }
}
```
- Verify with `LC_ALL=C make check && make test`.
