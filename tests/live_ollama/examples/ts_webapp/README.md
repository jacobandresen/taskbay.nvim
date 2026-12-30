# TypeScript Web Application Example

Minimal strict-mode TypeScript todo state module with an HTML entry point and zero-dependency Node test.

- `tsconfig.json`: strict ESNext compiler config (`noEmit: true`)
- `index.html`: minimal web app shell loading `src/todo.ts`
- `src/todo.ts`: immutable todo list state helpers (`TodoItem`, `addTodo`)
- `src/todo.test.ts`: companion assertion suite

## Typecheck & Test

```sh
tsc --noEmit
node src/todo.test.ts
```
