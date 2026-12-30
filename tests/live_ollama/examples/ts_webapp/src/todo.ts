export interface TodoItem {
  id: number;
  title: string;
  done: boolean;
}

/** Returns a new list with a pending todo appended. */
export function addTodo(items: TodoItem[], title: string): TodoItem[] {
  const nextId = items.length === 0 ? 1 : Math.max(...items.map((i) => i.id)) + 1;
  return [...items, { id: nextId, title, done: false }];
}
