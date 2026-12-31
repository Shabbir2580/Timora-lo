export type ShippingDraft = { courier: string; tracking: string }
export type ShippingDrafts = Record<string, ShippingDraft>
export const getShippingDraft = (drafts: ShippingDrafts, id: string): ShippingDraft =>
  drafts[id] ?? { courier: "", tracking: "" }

export function updateShippingDraft(drafts: ShippingDrafts, id: string, patch: Partial<ShippingDraft>): ShippingDrafts {
  return { ...drafts, [id]: { ...getShippingDraft(drafts, id), ...patch } }
}

export function removeShippingDraft(drafts: ShippingDrafts, id: string): ShippingDrafts {
  const next = { ...drafts }
  delete next[id]
  return next
}

type QueueOrder = { order_status: string; payment_status: string; payment_provider: string | null; cod_approved_at?: string | null }
export type OrderWorkFilter = "awaiting" | "all" | "cod" | "payment" | "cancelled" | "delivered" | "integrity" | "confirmed" | "packing" | "transit" | "cod_due"

export function matchesOrderWorkFilter(order: QueueOrder, filter: OrderWorkFilter, hasIntegrityIssue: boolean) {
  switch (filter) {
    case "all": return true
    case "integrity": return hasIntegrityIssue
    case "awaiting": return order.order_status === "pending_payment" && order.payment_status === "pending"
    case "cod": return order.payment_provider === "cod"
    case "payment": return order.payment_status !== "paid" && order.order_status !== "cancelled"
    case "cancelled": return order.order_status === "cancelled"
    case "delivered": return order.order_status === "delivered"
    case "confirmed": return order.order_status === "confirmed"
    case "packing": return order.order_status === "processing"
    case "transit": return order.order_status === "shipped"
    case "cod_due": return order.order_status === "delivered" && order.payment_provider === "cod" && order.payment_status !== "paid"
  }
}
