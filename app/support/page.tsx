"use client"

import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, MessageSquare, Plus, Send, RefreshCw, CheckCircle2 } from "lucide-react"
import { createClient } from "@/lib/supabase/client"
import { useTicketConversation } from "@/lib/use-ticket-conversation"
import { getTicketDraft, updateTicketDraft, removeTicketDraft, type TicketDrafts } from "@/lib/support-workflow"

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
type OrderOption = { id: string; created_at: string; order_status: string }

const statusLabel: Record<string, string> = {
  open: "Open", in_progress: "In progress", waiting_customer: "Waiting for you",
  resolved: "Resolved", closed: "Closed",
}
const dateLabel = (value: string) => new Date(value).toLocaleString("en-IN", { day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" })

export default function SupportPage() {
  const router = useRouter()
  const supabase = useMemo(() => createClient(), [])
  const [tickets, setTickets] = useState<Ticket[]>([])
  const [orders, setOrders] = useState<OrderOption[]>([])
  const [selectedId, setSelectedId] = useState("")
  const [drafts, setDrafts] = useState<TicketDrafts>({})
  const [subject, setSubject] = useState("")
  const [category, setCategory] = useState("order")
  const [orderId, setOrderId] = useState("")
  const [initialMessage, setInitialMessage] = useState("")
  const [showCreate, setShowCreate] = useState(false)
  const [loading, setLoading] = useState(true)
  const [working, setWorking] = useState(false)
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")

  const loadTickets = useCallback(async () => {
    const { data: { user }, error: authError } = await supabase.auth.getUser()
    if (authError || !user) { router.replace("/login?next=%2Fsupport"); return }
    const { data, error: queryError } = await supabase
      .from("support_tickets")
      .select("id,ticket_number,customer_id,order_id,subject,category,initial_message,status,priority,created_at,updated_at,last_message_at")
      .eq("customer_id", user.id)
      .order("updated_at", { ascending: false })
    if (queryError) throw queryError
    const rows = (data ?? []) as Ticket[]
    setTickets(rows)
    setSelectedId((current) => current && rows.some((row) => row.id === current) ? current : rows[0]?.id ?? "")
  }, [supabase, router])

  const fetchMessages = useCallback(async (ticketId: string) => {
    const { data, error: queryError } = await supabase
      .from("support_messages")
      .select("id,ticket_id,sender_id,sender_role,body,is_internal,created_at")
      .eq("ticket_id", ticketId)
      .eq("is_internal", false)
      .order("created_at", { ascending: true })
      .order("id", { ascending: true })
    const rows = (data ?? []) as Message[]
    return { items: rows.filter(row => row.ticket_id === ticketId && row.is_internal === false), error: queryError ? "Could not load this conversation: " + queryError.message : "" }
  }, [supabase])

  useEffect(() => {
    let active = true
    async function init() {
      setLoading(true)
      const { data: { user }, error: authError } = await supabase.auth.getUser()
      if (authError || !user) {
        router.replace("/login?next=%2Fsupport")
        return
      }
      if (!active) return
      const [ticketResult, orderResult] = await Promise.all([
        supabase.from("support_tickets").select("id,ticket_number,customer_id,order_id,subject,category,initial_message,status,priority,created_at,updated_at,last_message_at").eq("customer_id", user.id).order("updated_at", { ascending: false }),
        supabase.from("orders").select("id,created_at,order_status").eq("customer_id", user.id).order("created_at", { ascending: false }).limit(20),
      ])
      if (!active) return
      if (ticketResult.error) setError("Could not load your support requests: " + ticketResult.error.message)
      else {
        const rows = (ticketResult.data ?? []) as Ticket[]
        setTickets(rows)
        setSelectedId(rows[0]?.id ?? "")
      }
      if (orderResult.error) setError((current) => current || "Your orders could not be loaded for ticket linking.")
      else setOrders((orderResult.data ?? []) as OrderOption[])
      setLoading(false)
    }
    void init()
    return () => { active = false }
  }, [router, supabase])

  const selectedTicket = tickets.find((ticket) => ticket.id === selectedId) ?? null
  const activeTicketId = selectedTicket?.id ?? ""
  const { messages, loadingMessages, messageError, reload } = useTicketConversation(activeTicketId, fetchMessages)
  const reply = getTicketDraft(drafts, activeTicketId).text

  async function createTicket(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (working) return
    if (subject.trim().length < 5 || initialMessage.trim().length < 10) {
      setError("Enter a subject of at least 5 and a message of at least 10 characters.")
      return
    }
    setWorking(true); setError(""); setNotice("")
    try {
      const { data: { user } } = await supabase.auth.getUser()
      if (!user) { router.replace("/login?next=%2Fsupport"); return }
      const { data, error: insertError } = await supabase.from("support_tickets").insert({
        customer_id: user.id,
        order_id: orderId || null,
        subject: subject.trim(),
        category,
        initial_message: initialMessage.trim(),
      }).select("id,ticket_number,customer_id,order_id,subject,category,initial_message,status,priority,created_at,updated_at,last_message_at").single()
      if (insertError) throw insertError
      const ticket = data as Ticket
      setTickets((current) => [ticket, ...current])
      setSelectedId(ticket.id)
      setSubject(""); setInitialMessage(""); setOrderId(""); setCategory("order"); setShowCreate(false)
      setNotice("Support request #" + ticket.ticket_number + " created. Timora's team can now reply here.")
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not create your support request.")
    } finally {
      setWorking(false)
    }
  }

  async function sendReply(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!selectedTicket || !reply.trim() || working || loadingMessages || messageError) return
    setWorking(true); setError(""); setNotice("")
    try {
      const { data: { user } } = await supabase.auth.getUser()
      if (!user) { router.replace("/login?next=%2Fsupport"); return }
      if (selectedTicket.customer_id !== user.id) throw new Error("This request is not part of your account.")
      const { error: insertError } = await supabase.from("support_messages").insert({
        ticket_id: selectedTicket.id,
        sender_id: user.id,
        sender_role: "customer",
        body: reply.trim(),
        is_internal: false,
      })
      if (insertError) throw insertError
      setDrafts(current => removeTicketDraft(current, selectedTicket.id))
      await Promise.all([reload(), loadTickets()])
      setNotice("Your reply was sent to ticket #" + selectedTicket.ticket_number + ".")
    } catch (err) {
      setError(err instanceof Error ? err.message : "Could not send your reply.")
    } finally {
      setWorking(false)
    }
  }

  if (loading) return <main className="min-h-screen bg-[#0b0b0a] px-4 py-20 text-center text-sm text-white/55">Loading support…</main>

  return (
    <main className="min-h-screen bg-[#0b0b0a] px-4 py-8 text-[#f5f1e8] sm:px-6 sm:py-10">
      <div className="mx-auto max-w-6xl">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <Link href="/account" className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-4 text-sm text-white/65 hover:border-[#c9a96e]/40 hover:text-[#e3ca96]"><ArrowLeft className="size-4"/> My account</Link>
          <button type="button" disabled={working} onClick={() => { setShowCreate((value) => !value); setError(""); setNotice("") }} className="inline-flex min-h-10 items-center gap-2 rounded-full bg-[#c9a96e] px-4 text-sm font-semibold text-[#17130c]"><Plus className="size-4"/>{showCreate ? "Close form" : "New support request"}</button>
        </div>
        <div className="mt-7">
          <p className="text-[10px] font-semibold uppercase tracking-[0.25em] text-[#c9a96e]">Customer care</p>
          <h1 className="mt-2 text-3xl font-semibold sm:text-4xl">Support requests</h1>
          <p className="mt-2 text-sm text-white/50">Create a request and keep every reply in one place. Never send passwords or OTPs.</p>
        </div>
        {error && <p role="alert" className="mt-5 rounded-xl border border-red-400/25 bg-red-400/10 p-3 text-sm text-red-200">{error}</p>}
        {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-400/20 bg-emerald-400/5 p-3 text-sm text-emerald-200">{notice}</p>}

        {showCreate && (
          <form onSubmit={createTicket} className="mt-6 grid gap-4 rounded-2xl border border-[#c9a96e]/25 bg-[#11110f] p-5 sm:grid-cols-2">
            <label className="text-xs text-white/65">Subject
              <input value={subject} onChange={(event) => setSubject(event.target.value)} minLength={5} maxLength={120} required placeholder="What do you need help with?" className="mt-1.5 min-h-11 w-full rounded-lg border border-white/10 bg-black/25 px-3 text-sm text-white outline-none focus:border-[#c9a96e]"/>
            </label>
            <label className="text-xs text-white/65">Category
              <select value={category} onChange={(event) => setCategory(event.target.value)} className="mt-1.5 min-h-11 w-full rounded-lg border border-white/10 bg-black/25 px-3 text-sm text-white outline-none focus:border-[#c9a96e]">
                <option value="product">Product question</option><option value="order">Order</option><option value="payment">Payment</option><option value="delivery">Delivery</option><option value="return">Return or refund</option><option value="account">Account</option><option value="other">Other</option>
              </select>
            </label>
            <label className="text-xs text-white/65 sm:col-span-2">Related order (optional)
              <select value={orderId} onChange={(event) => setOrderId(event.target.value)} className="mt-1.5 min-h-11 w-full rounded-lg border border-white/10 bg-black/25 px-3 text-sm text-white outline-none focus:border-[#c9a96e]">
                <option value="">Not related to an order</option>
                {orders.map((order) => <option key={order.id} value={order.id}>#{order.id.replace(/-/g, "").slice(0, 8).toUpperCase()} · {order.order_status.replace(/_/g, " ")} · {new Date(order.created_at).toLocaleDateString("en-IN")}</option>)}
              </select>
            </label>
            <label className="text-xs text-white/65 sm:col-span-2">Describe the issue
              <textarea value={initialMessage} onChange={(event) => setInitialMessage(event.target.value)} minLength={10} maxLength={3000} rows={5} required placeholder="Include the details that will help us resolve this. Do not include passwords, OTPs or card details." className="mt-1.5 w-full rounded-lg border border-white/10 bg-black/25 p-3 text-sm text-white outline-none focus:border-[#c9a96e]"/>
            </label>
            <div className="flex flex-wrap justify-end gap-2 sm:col-span-2">
              <button type="button" onClick={() => setShowCreate(false)} className="min-h-10 rounded-full border border-white/15 px-4 text-sm text-white/65">Cancel</button>
              <button type="submit" disabled={working} className="inline-flex min-h-10 items-center gap-2 rounded-full bg-[#c9a96e] px-5 text-sm font-semibold text-[#17130c] disabled:opacity-50">{working ? "Creating…" : "Create request"}</button>
            </div>
          </form>
        )}

        <div className="mt-6 grid gap-5 lg:grid-cols-[320px_minmax(0,1fr)]">
          <aside className="overflow-hidden rounded-2xl border border-white/10 bg-[#11110f]">
            <div className="flex items-center justify-between border-b border-white/10 p-4"><h2 className="font-semibold">Your requests</h2><button type="button" disabled={working} onClick={() => { void loadTickets().catch(() => setError("Could not refresh your requests.")); void reload() }} className="text-white/45 hover:text-[#e3ca96]" aria-label="Refresh requests"><RefreshCw className="size-4"/></button></div>
            {tickets.length ? <div className="max-h-[620px] overflow-y-auto">{tickets.map((ticket) => <button type="button" key={ticket.id} disabled={working} aria-pressed={activeTicketId === ticket.id} onClick={() => setSelectedId(ticket.id)} className={"block w-full border-b border-white/[0.06] p-4 text-left transition " + (selectedId === ticket.id ? "bg-[#c9a96e]/[0.08]" : "hover:bg-white/[0.03]")}><div className="flex items-center justify-between gap-2"><span className="text-[10px] text-[#d8bc88]">#{ticket.ticket_number}</span><span className="text-[10px] text-white/40">{statusLabel[ticket.status] || ticket.status}</span></div><p className="mt-2 line-clamp-2 text-sm font-medium">{ticket.subject}</p><p className="mt-1 text-[10px] text-white/35">{dateLabel(ticket.updated_at)}</p></button>)}</div> : <div className="p-7 text-center"><MessageSquare className="mx-auto size-8 text-white/25"/><p className="mt-3 text-sm text-white/60">No support requests yet</p><p className="mt-1 text-xs text-white/35">Create a request when you need help.</p></div>}
          </aside>

          <section className="flex min-h-[520px] flex-col overflow-hidden rounded-2xl border border-white/10 bg-[#11110f]">
            {selectedTicket ? <>
              <div className="border-b border-white/10 p-4 sm:p-5"><div className="flex flex-wrap items-start justify-between gap-3"><div><p className="text-[10px] uppercase tracking-[0.2em] text-[#c9a96e]">Ticket #{selectedTicket.ticket_number}</p><h2 className="mt-2 text-lg font-semibold">{selectedTicket.subject}</h2><p className="mt-1 text-xs capitalize text-white/40">{selectedTicket.category} · Created {dateLabel(selectedTicket.created_at)}</p></div><span className="rounded-full border border-white/10 px-3 py-1.5 text-xs text-white/65">{statusLabel[selectedTicket.status] || selectedTicket.status}</span></div></div>
              <div className="flex-1 space-y-4 overflow-y-auto p-4 sm:p-5">
                <article className="max-w-[92%] rounded-2xl rounded-tl-sm border border-[#c9a96e]/20 bg-[#c9a96e]/[0.06] p-4"><p className="text-[10px] text-[#d8bc88]">You · {dateLabel(selectedTicket.created_at)}</p><p className="mt-2 whitespace-pre-wrap text-sm leading-6 text-white/80">{selectedTicket.initial_message}</p></article>
                {loadingMessages ? <p className="text-sm text-white/40">Loading replies…</p> : messageError ? <div role="alert" className="text-sm text-red-200">{messageError} <button type="button" onClick={() => void reload()} className="ml-2 underline">Retry</button></div> : messages.map((message) => <article key={message.id} className={"max-w-[92%] rounded-2xl p-4 " + (message.sender_role === "staff" ? "ml-auto rounded-tr-sm border border-white/10 bg-white/[0.04]" : "rounded-tl-sm border border-[#c9a96e]/20 bg-[#c9a96e]/[0.06]")}><p className="text-[10px] text-white/40">{message.sender_role === "staff" ? "Timora Support" : "You"} · {dateLabel(message.created_at)}</p><p className="mt-2 whitespace-pre-wrap text-sm leading-6 text-white/80">{message.body}</p></article>)}
              </div>
              {["resolved", "closed"].includes(selectedTicket.status) ? <div className="border-t border-white/10 p-4 text-center text-xs text-white/45"><CheckCircle2 className="mx-auto mb-2 size-5 text-emerald-300"/>This request is {selectedTicket.status}. Contact support if you need further help.</div> : <form onSubmit={sendReply} className="flex items-end gap-2 border-t border-white/10 p-3 sm:p-4"><textarea aria-label={"Reply to ticket " + selectedTicket.ticket_number} value={reply} disabled={working} onChange={(event) => setDrafts(current => updateTicketDraft(current, activeTicketId, { text: event.target.value }))} rows={2} maxLength={3000} placeholder="Write a reply…" required className="min-h-12 flex-1 resize-y rounded-xl border border-white/10 bg-black/25 p-3 text-sm text-white outline-none focus:border-[#c9a96e]"/><button type="submit" disabled={working || loadingMessages || Boolean(messageError) || !reply.trim()} aria-label="Send reply" className="grid size-12 shrink-0 place-items-center rounded-xl bg-[#c9a96e] text-[#17130c] disabled:opacity-50"><Send className="size-4"/></button></form>}
            </> : <div className="grid flex-1 place-items-center p-8 text-center"><div><MessageSquare className="mx-auto size-9 text-white/25"/><h2 className="mt-3 font-medium">Choose a request</h2><p className="mt-1 text-sm text-white/40">Select a ticket or create a new support request.</p></div></div>}
          </section>
        </div>
        <p className="mt-6 text-center text-[11px] text-white/25">Timora Support · Replies are private to your account.</p>
      </div>
    </main>
  )
}
