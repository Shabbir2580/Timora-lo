import assert from "node:assert/strict"
import { prioritizeTasks } from "../lib/task-priority.ts"

const today = "2026-12-31"
const task = (id, status, priority, due_date = null) => ({ id, status, priority, due_date, created_at: today })
const tasks = [
  task("done", "done", "high", "2026-12-29"),
  task("routine", "todo", "normal"),
  task("submitted", "submitted", "normal", today),
  task("overdue", "todo", "low", "2026-12-30"),
  task("today", "in_progress", "normal", today),
  task("high", "todo", "high", "2027-01-05"),
  task("changes", "needs_changes", "normal", "2027-01-02"),
]
const ids = rows => rows.map(row => row.id)
assert.deepEqual(ids(prioritizeTasks(tasks, today, "employee")), ["overdue", "today", "changes", "high", "routine", "submitted", "done"])
assert.deepEqual(ids(prioritizeTasks(tasks, today, "admin")), ["submitted", "overdue", "today", "changes", "high", "routine", "done"])
assert.equal(tasks[0].id, "done")
assert.deepEqual(prioritizeTasks([], today, "employee"), [])
console.log("Role-aware task queue checks passed.")
