"use client"

import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, MessageSquare, RefreshCw, Send, ShieldCheck } from "lucide-react"
import { createClient } from "@/lib/supabase/client"
import { useTicketConversation } from "@/lib/use-ticket-conversation"
import { getTicketDraft, updateTicketDraft, removeTicketDraft, type TicketDrafts, needsStaffAttention, sortSupportQueue } from "@/lib/support-workflow"

type Ticket = {
  id: string
  ticket_number: number
  customer_id: string
  order_id: string | null
  subject: string
  category: string
  initial_message: string
  status: string
  priority: string
  created_at: string
  updated_at: string
  last_message_at: string
}
type Message = { id: string; ticket_id: string; sender_id: string | null; sender_role: string; body: string; is_internal: boolean; created_at: string }

const statusLabels: Record<string, string> = { open: "Open", in_progress: "In progress", waiting_customer: "Waiting for customer", resolved: "Resolved", closed: "Closed" }
const dateLabel = (value: string) => new Date(value).toLocaleString("en-IN", { day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" })

export default function AdminSupportPage() {
  const router = useRouter()
  const supabase = useMemo(() => createClient(), [])
  const [authorized, setAuthorized] = useState(false)
  const [checking, setChecking] = useState(true)
  const [userId, setUserId] = useState("")
  const [tickets, setTickets] = useState<Ticket[]>([])
  const [selectedId, setSelectedId] = useState("")
  const [statusFilter, setStatusFilter] = useState("attention")
  const [search, setSearch] = useState("")
  const [sort, setSort] = useState<"priority" | "recent">("priority")
  const [priorityFilter, setPriorityFilter] = useState("all")
  const [drafts, setDrafts] = useState<TicketDrafts>({})
  const [loading, setLoading] = useState(false)
  const [working, setWorking] = useState(false)
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")

  const loadTickets = useCallback(async () => {
    setLoading(true); setError("")
    try {
      const rows: Ticket[] = []
      for (let offset = 0; ; offset += 300) {
        const { data, error: queryError } = await supabase.from("support_tickets")
          .select("id,ticket_number,customer_id,order_id,subject,category,initial_message,status,priority,created_at,updated_at,last_message_at")
          .order("updated_at", { ascending: false }).order("id", { ascending: true }).range(offset, offset + 299)
        if (queryError) throw queryError
        const page = (data ?? []) as Ticket[]
        rows.push(...page)
        if (page.length < 300) break
      }
      setTickets(rows)
      setSelectedId((current) => current && rows.some((ticket) => ticket.id === current) ? current : rows[0]?.id ?? "")
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not load support requests.")
    } finally {
      setLoading(false)
    }
  }, [supabase])

  const fetchMessages = useCallback(async (ticketId: string) => {
    const { data, error: queryError } = await supabase
      .from("support_messages")
      .select("id,ticket_id,sender_id,sender_role,body,is_internal,created_at")
      .eq("ticket_id", ticketId)
      .order("created_at", { ascending: true })
      .order("id", { ascending: true })
    const rows = (data ?? []) as Message[]
    return { items: rows.filter(row => row.ticket_id === ticketId), error: queryError ? "Could not load this conversation: " + queryError.message : "" }
  }, [supabase])

  useEffect(() => {
    let active = true
    async function init() {
      const { data: { user }, error: authError } = await supabase.auth.getUser()
      if (authError || !user) { router.replace("/login?next=%2Fadmin%2Fsupport"); return }
      const { data: staff, error: roleError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
      if (roleError || !staff || !["admin", "employee"].includes(staff.role)) { router.replace("/"); return }
      if (active) {
        setUserId(user.id)
        setAuthorized(true)
        await loadTickets()
        setChecking(false)
      }
    }
    void init().catch((err) => { if (active) { setError(err instanceof Error ? err.message : "Could not verify staff access."); setChecking(false) } })
    return () => { active = false }
  }, [router, supabase, loadTickets])

  const filteredTickets = useMemo(() => sortSupportQueue(tickets.filter((ticket) => {
    const query = search.trim().toLowerCase()
    const matchesSearch = !query || String(ticket.ticket_number).includes(query) || ticket.subject.toLowerCase().includes(query) || ticket.customer_id.toLowerCase().includes(query)
    return matchesSearch && (priorityFilter === "all" || priorityFilter === ticket.priority) &&
      (statusFilter === "all" || (statusFilter === "attention" ? needsStaffAttention(ticket) : ticket.status === statusFilter))
  }), sort), [tickets, search, statusFilter, priorityFilter, sort])
  const selectedTicket = filteredTickets.find((ticket) => ticket.id === selectedId) ?? filteredTickets[0] ?? null
  const activeTicketId = selectedTicket?.id ?? ""
  const { messages, loadingMessages, messageError, reload } = useTicketConversation(activeTicketId, fetchMessages)
  const draft = getTicketDraft(drafts, activeTicketId)
  const reply = draft.text
  const internal = draft.internal

  async function updateTicket(patch: Partial<Pick<Ticket, "status" | "priority">>) {
    if (!selectedTicket || working) return
    setWorking(true); setError(""); setNotice("")
    try {
      const { error: updateError } = await supabase.from("support_tickets").update({ ...patch, updated_at: new Date().toISOString() }).eq("id", selectedTicket.id)
      if (updateError) throw updateError
      setNotice("Ticket #" + selectedTicket.ticket_number + " updated.")
      await loadTickets()
    } catch { setError("Could not update the ticket. Refresh to check and try again.") }
    finally { setWorking(false) }
  }

  async function sendReply(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!selectedTicket || !reply.trim() || working || loadingMessages || messageError) return
    const target = selectedTicket
    const content = reply.trim()
    const note = internal
    setWorking(true); setError(""); setNotice("")
    try {
      const { error: insertError } = await supabase.from("support_messages").insert({
        ticket_id: target.id, sender_id: userId, sender_role: "staff", body: content, is_internal: note,
      })
      if (insertError) throw insertError
      setDrafts(current => removeTicketDraft(current, target.id))
      setNotice(note ? "Internal note saved for ticket #" + target.ticket_number + "." : "Reply sent to the customer on ticket #" + target.ticket_number + ".")
      await Promise.all([reload(), loadTickets()])
    } catch {
      setError("Could not send the reply. The draft is retained; refresh before retrying.")
    } finally { setWorking(false) }
  }

  if (checking) return <main className="grid min-h-screen place-items-center bg-[#0b0b0a] text-sm text-white/50">Verifying staff access…</main>
  if (!authorized) return <main className="grid min-h-screen place-items-center bg-[#0b0b0a] text-white"><div className="text-center"><ShieldCheck className="mx-auto size-8 text-[#d4af37]"/><p className="mt-3">Staff access required</p><Link href="/" className="mt-4 inline-block text-sm text-[#d4af37]">Return home</Link></div></main>

  return (
    <main className="min-h-screen bg-[#0b0b0a] px-4 py-7 text-[#f5f1e8] sm:px-6">
      <div className="mx-auto max-w-7xl">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <Link href="/admin" className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-4 text-sm text-white/65 hover:border-[#d4af37]/40 hover:text-[#e4c878]"><ArrowLeft className="size-4"/> Admin dashboard</Link>
          <button type="button" onClick={() => { void loadTickets(); void reload() }} disabled={loading || working} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-4 text-xs text-white/65 hover:border-[#d4af37]/40 disabled:opacity-50"><RefreshCw className={loading ? "size-3.5 animate-spin" : "size-3.5"}/> Refresh inbox</button>
        </div>
        <div className="mt-7"><p className="text-[10px] font-semibold uppercase tracking-[0.25em] text-[#d4af37]">Staff workspace</p><h1 className="mt-2 text-3xl font-semibold sm:text-4xl">Customer support</h1><p className="mt-2 text-sm text-white/45">Reply to customers, manage ticket status, and keep internal notes private.</p></div>
        {error && <p role="alert" className="mt-5 rounded-xl border border-red-400/25 bg-red-400/10 p-3 text-sm text-red-200">{error}</p>}
        {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-300/20 bg-emerald-300/5 p-3 text-sm text-emerald-200">{notice}</p>}

        <div className="mt-6 grid gap-5 lg:grid-cols-[360px_minmax(0,1fr)]">
          <aside className="overflow-hidden rounded-2xl border border-white/10 bg-[#11110f]">
            <div className="space-y-3 border-b border-white/10 p-4">
              <div className="flex items-center justify-between"><h2 className="font-semibold">Inbox</h2><span className="text-xs text-white/35">{filteredTickets.length} tickets</span></div>
              <input aria-label="Search support tickets" disabled={working} value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Search ticket, subject or customer ID" className="min-h-10 w-full rounded-lg border border-white/10 bg-black/25 px-3 text-xs text-white outline-none focus:border-[#d4af37]"/>
              <select aria-label="Ticket status filter" disabled={working} value={statusFilter} onChange={(event) => setStatusFilter(event.target.value)} className="min-h-10 w-full rounded-lg border border-white/10 bg-black/25 px-3 text-xs text-white outline-none focus:border-[#d4af37]">
                <option value="attention">Needs attention</option><option value="open">Open</option><option value="in_progress">In progress</option><option value="waiting_customer">Waiting for customer</option><option value="resolved">Resolved</option><option value="closed">Closed</option><option value="all">All tickets</option>
              </select>
              <div className="grid grid-cols-2 gap-2">
                <select aria-label="Priority filter" disabled={working} value={priorityFilter} onChange={event => setPriorityFilter(event.target.value)} className="min-h-10 min-w-0 rounded-lg border border-white/10 bg-black/25 px-2 text-xs text-white"><option value="all">All priorities</option><option value="high">High</option><option value="normal">Normal</option><option value="low">Low</option></select>
                <select aria-label="Sort tickets" disabled={working} value={sort} onChange={event => setSort(event.target.value as typeof sort)} className="min-h-10 min-w-0 rounded-lg border border-white/10 bg-black/25 px-2 text-xs text-white"><option value="priority">Priority / oldest</option><option value="recent">Newest first</option></select>
              </div>
            </div>
            <div className="max-h-[700px] overflow-y-auto">
              {filteredTickets.length ? filteredTickets.map((ticket) => <button type="button" key={ticket.id} disabled={working} aria-pressed={activeTicketId === ticket.id} onClick={() => setSelectedId(ticket.id)} className={"block w-full border-b border-white/[0.06] p-4 text-left " + (activeTicketId === ticket.id ? "bg-[#d4af37]/[0.08]" : "hover:bg-white/[0.03]")}><div className="flex items-center justify-between gap-2"><span className="text-[10px] text-[#e4c878]">#{ticket.ticket_number} · {ticket.category}</span><span className="text-[10px] text-white/40">{statusLabels[ticket.status] || ticket.status}{ticket.priority === "high" && <span className="ml-1 text-amber-200"> · High</span>}</span></div><p className="mt-2 text-sm font-medium">{ticket.subject}</p><p className="mt-1 truncate text-[10px] text-white/35">Customer {ticket.customer_id.slice(0, 8)}… · {dateLabel(ticket.updated_at)}</p></button>) : <p className="p-7 text-center text-sm text-white/40">No tickets match this filter.</p>}
            </div>
          </aside>

          <section className="flex min-h-[600px] flex-col overflow-hidden rounded-2xl border border-white/10 bg-[#11110f]">
            {selectedTicket ? <>
              <div className="border-b border-white/10 p-4 sm:p-5">
                <div className="flex flex-wrap items-start justify-between gap-4"><div><p className="text-[10px] uppercase tracking-[0.2em] text-[#d4af37]">Ticket #{selectedTicket.ticket_number}</p><h2 className="mt-2 text-xl font-semibold">{selectedTicket.subject}</h2><p className="mt-1 text-xs text-white/40">Customer ID: {selectedTicket.customer_id} · {selectedTicket.order_id ? "Linked order " + selectedTicket.order_id.slice(0, 8) : "No linked order"}</p></div><div className="flex flex-wrap gap-2"><select aria-label="Ticket status" value={selectedTicket.status} disabled={working} onChange={(event) => void updateTicket({ status: event.target.value })} className="min-h-9 rounded-lg border border-white/10 bg-black/25 px-2 text-xs text-white"><option value="open">Open</option><option value="in_progress">In progress</option><option value="waiting_customer">Waiting for customer</option><option value="resolved">Resolved</option><option value="closed">Closed</option></select><select aria-label="Ticket priority" value={selectedTicket.priority} disabled={working} onChange={(event) => void updateTicket({ priority: event.target.value })} className="min-h-9 rounded-lg border border-white/10 bg-black/25 px-2 text-xs text-white"><option value="low">Low</option><option value="normal">Normal</option><option value="high">High</option></select></div></div>
              </div>
              <div className="flex-1 space-y-4 overflow-y-auto p-4 sm:p-5">
                <article className="max-w-[94%] rounded-2xl rounded-tl-sm border border-[#d4af37]/20 bg-[#d4af37]/[0.05] p-4"><p className="text-[10px] text-white/40">Customer · {dateLabel(selectedTicket.created_at)}</p><p className="mt-2 whitespace-pre-wrap text-sm leading-6 text-white/80">{selectedTicket.initial_message}</p></article>
                {loadingMessages ? <p className="text-sm text-white/40">Loading conversation…</p> : messageError ? <div role="alert" className="text-sm text-red-200">{messageError} <button type="button" onClick={() => void reload()} className="ml-2 underline">Retry</button></div> : messages.map((message) => <article key={message.id} className={"max-w-[94%] rounded-2xl p-4 " + (message.is_internal ? "border border-amber-300/20 bg-amber-300/[0.05]" : message.sender_role === "staff" ? "ml-auto rounded-tr-sm border border-white/10 bg-white/[0.04]" : "rounded-tl-sm border border-[#d4af37]/20 bg-[#d4af37]/[0.05]")}><p className="text-[10px] text-white/40">{message.is_internal ? "Internal staff note" : message.sender_role === "staff" ? "Timora Support" : "Customer"} · {dateLabel(message.created_at)}</p><p className="mt-2 whitespace-pre-wrap text-sm leading-6 text-white/80">{message.body}</p></article>)}
              </div>
              <form onSubmit={sendReply} className="border-t border-white/10 p-4">
                <label className="mb-2 flex items-center gap-2 text-xs text-white/50"><input type="checkbox" checked={internal} disabled={working} onChange={(event) => {
                  const next = event.target.checked
                  if (internal && !next && reply.trim() && !window.confirm("This draft is an internal note. Switch it to a customer-visible reply?")) return
                  setDrafts(current => updateTicketDraft(current, activeTicketId, { internal: next }))
                }} className="accent-[#d4af37]"/> Internal note (hidden from customer)</label>
                <p className="mb-2 text-xs text-white/45">{internal ? "Internal staff note" : "Customer-visible reply"} · Ticket #{selectedTicket.ticket_number}</p>
                <div className="flex items-end gap-2"><textarea value={reply} disabled={working} onChange={(event) => setDrafts(current => updateTicketDraft(current, activeTicketId, { text: event.target.value }))} rows={3} maxLength={3000} required placeholder={internal ? "Write an internal note…" : "Write a reply to the customer…"} className="min-h-16 flex-1 resize-y rounded-xl border border-white/10 bg-black/25 p-3 text-sm text-white outline-none focus:border-[#d4af37]"/><button type="submit" disabled={working || loadingMessages || Boolean(messageError) || !reply.trim()} aria-label={internal ? "Save internal note" : "Send support reply"} className="grid size-12 shrink-0 place-items-center rounded-xl bg-[#d4af37] text-[#17130c] disabled:opacity-50"><Send className="size-4"/></button></div>
              </form>
            </> : <div className="grid flex-1 place-items-center p-8 text-center"><div><MessageSquare className="mx-auto size-9 text-white/25"/><h2 className="mt-3 font-medium">Select a support ticket</h2><p className="mt-1 text-sm text-white/40">Customer requests will appear here.</p></div></div>}
          </section>
        </div>
      </div>
    </main>
  )
}
