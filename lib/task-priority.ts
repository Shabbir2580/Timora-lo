export type QueueTask = {
  id: string
  status: "todo" | "in_progress" | "submitted" | "needs_changes" | "done"
  priority: "low" | "normal" | "high"
  due_date: string | null
  created_at: string
}

export function rankTask(task: QueueTask, today: string, role: "admin" | "employee"): number {
  if (task.status === "done") return 5
  if (task.status === "submitted") return role === "admin" ? 0 : 4
  if (task.due_date && task.due_date <= today) return 1
  if (task.status === "needs_changes" || task.priority === "high") return 2
  return 3
}

// Never mutate results from the database. Prioritize actionable work for the
// current role, with deterministic deadline, priority and ID tie breakers.
export function prioritizeTasks<T extends QueueTask>(tasks: readonly T[], today: string, role: "admin" | "employee"): T[] {
  const priorityWeight = { high: 0, normal: 1, low: 2 }
  return [...tasks].sort((a, b) =>
    rankTask(a, today, role) - rankTask(b, today, role) ||
    (a.due_date || "9999-12-31").localeCompare(b.due_date || "9999-12-31") ||
    priorityWeight[a.priority] - priorityWeight[b.priority] ||
    a.created_at.localeCompare(b.created_at) ||
    a.id.localeCompare(b.id),
  )
}
