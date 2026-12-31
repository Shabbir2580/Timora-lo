export type TicketDraft = { text: string; internal: boolean }
export type TicketDrafts = Record<string, TicketDraft>

export function getTicketDraft(drafts: TicketDrafts, ticketId: string): TicketDraft {
  return drafts[ticketId] ?? { text: "", internal: false }
}

export function updateTicketDraft(drafts: TicketDrafts, ticketId: string, patch: Partial<TicketDraft>): TicketDrafts {
  if (!ticketId) return drafts
  return { ...drafts, [ticketId]: { ...getTicketDraft(drafts, ticketId), ...patch } }
}

export function removeTicketDraft(drafts: TicketDrafts, ticketId: string): TicketDrafts {
  const next = { ...drafts }
  delete next[ticketId]
  return next
}

export type SupportQueueTicket = {
  id: string; status: string; priority: string; last_message_at: string
}

export function needsStaffAttention(ticket: SupportQueueTicket) {
  return ticket.status === "open" || ticket.status === "in_progress"
}

export function sortSupportQueue<T extends SupportQueueTicket>(tickets: readonly T[], sort: "priority" | "recent"): T[] {
  const weight: Record<string, number> = { high: 0, normal: 1, low: 2 }
  return [...tickets].sort((a, b) => {
    const aTime = Date.parse(a.last_message_at)
    const bTime = Date.parse(b.last_message_at)
    if (sort === "priority") {
      const attention = Number(needsStaffAttention(b)) - Number(needsStaffAttention(a))
      if (attention) return attention
      const priority = (weight[a.priority] ?? 1) - (weight[b.priority] ?? 1)
      if (priority) return priority
      return (aTime - bTime || a.id.localeCompare(b.id))
    }
    return bTime - aTime || a.id.localeCompare(b.id)
  })
}
