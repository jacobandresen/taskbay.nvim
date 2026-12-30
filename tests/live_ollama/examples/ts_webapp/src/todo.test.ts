import { addTodo } from "./todo.ts";

function assertEqual<T>(actual: T, expected: T, label: string): void {
  if (actual !== expected) {
    throw new Error(`${label}: expected ${String(expected)}, got ${String(actual)}`);
  }
}

const list = addTodo([], "Ship TaskbayLive");
assertEqual(list.length, 1, "list length");
assertEqual(list[0].done, false, "initial done");
console.log("TS_WEB_TESTS_OK");
