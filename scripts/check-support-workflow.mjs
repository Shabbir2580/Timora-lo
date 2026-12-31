import assert from "node:assert/strict"
import { getTicketDraft, updateTicketDraft, removeTicketDraft, needsStaffAttention, sortSupportQueue } from "../lib/support-workflow.ts"
import { getSafeNotificationHref } from "../lib/safe-next-path.ts"

let drafts = {}
drafts = updateTicketDraft(drafts, "a", { text: "private note", internal: true })
assert.deepEqual(getTicketDraft(drafts, "b"), { text: "", internal: false })
drafts = updateTicketDraft(drafts, "b", { text: "customer reply" })
assert.deepEqual(getTicketDraft(drafts, "a"), { text: "private note", internal: true })
drafts = removeTicketDraft(drafts, "b")
assert.equal(getTicketDraft(drafts, "a").text, "private note")
assert.equal(getTicketDraft(drafts, "b").text, "")
const t = (id, status, priority, date) => ({id, status, priority, last_message_at: date})
const rows = [t("closed", "closed", "high", "2026-12-27"), t("normal", "open", "normal", "2026-12-28"), t("new-high", "in_progress", "high", "2026-12-31"), t("old-high", "open", "high", "2026-12-29")]
assert.deepEqual(sortSupportQueue(rows, "priority").map(x=>x.id), ["old-high","new-high","normal","closed"])
assert.deepEqual(sortSupportQueue(rows, "recent").map(x=>x.id), ["new-high","old-high","normal","closed"])
assert.equal(rows[0].id,"closed")
assert.equal(rows.filter(needsStaffAttention).length,3)
assert.equal(getSafeNotificationHref("/orders/123?tab=details"),"/orders/123?tab=details")
for (const link of [null, "", "//example.com", "/\\example.com", "/%2Fexample.com", "https://example.com", "/\t/example.com"]) assert.equal(getSafeNotificationHref(link), "/account")
assert.equal(getSafeNotificationHref("/"),"/")
console.log("Ticket isolation, queue ordering and notification link checks passed.")
