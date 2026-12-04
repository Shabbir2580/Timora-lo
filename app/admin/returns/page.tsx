"use client"

import { useCallback, useEffect, useState } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, CheckCircle2, Clock3, LogOut, RefreshCw, ShieldCheck } from "lucide-react"
import { createClient } from "@/lib/supabase/client"

type ReturnRow = {
  id: string; order_id: string; customer_id: string; reason: string; customer_note: string; status: string
  refund_amount_paise: number | null; refund_reference: string | null; refunded_at: string | null; refund_gateway_refund_id: string | null; refund_gateway_status: string | null; refund_requested_amount_paise: number | null; created_at: string; updated_at: string
}
type OrderInfo = { id: string; customer_name: string; customer_email: string; customer_phone: string; total_paise: number; order_status: string; payment_status: string; payment_provider: string | null }
type ReturnItemRow = { id: string; return_request_id: string; product_name: string; claimed_quantity: number; inspected_quantity: number | null; disposition: string | null; quarantine_released_quantity: number }

const money = (paise: number) => new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 2 }).format(Number(paise || 0) / 100)
const reasonLabel: Record<string, string> = { damaged: "Item arrived damaged", wrong_item: "Wrong item received", missing_item: "Item or accessory missing", not_as_described: "Item differs from description", other: "Other issue" }
const allowedReturnTransitions: Record<string, string[]> = {
  requested: ["under_review", "rejected"],
  under_review: ["approved", "rejected"],
  approved: ["pickup_scheduled", "received", "refund_pending", "closed"],
  pickup_scheduled: ["received", "closed"],
  received: ["refund_pending", "closed"],
  refund_pending: ["refunded", "closed"],
  refunded: ["closed"],
  rejected: ["closed"],
  closed: [],
}

export default function AdminReturnsPage() {
  const router = useRouter()
  const [authorized, setAuthorized] = useState(false)
  const [checking, setChecking] = useState(true)
  const [role, setRole] = useState("")
  const [rows, setRows] = useState<ReturnRow[]>([])
  const [orders, setOrders] = useState<Record<string, OrderInfo>>({})
  const [returnItems, setReturnItems] = useState<ReturnItemRow[]>([])
  const [inspectionDrafts, setInspectionDrafts] = useState<Record<string, { disposition: string; quantity: string; note: string }>>({})
  const [statusDrafts, setStatusDrafts] = useState<Record<string, string>>({})
  const [notes, setNotes] = useState<Record<string, string>>({})
  const [refunds, setRefunds] = useState<Record<string, string>>({})
  const [refundReferences, setRefundReferences] = useState<Record<string, string>>({})
  const [loading, setLoading] = useState(false)
  const [working, setWorking] = useState<string | null>(null)
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")

  const load = useCallback(async () => {
    setLoading(true); setError("")
    try {
      const supabase = createClient()
      const { data, error: queryError } = await supabase.from("return_requests").select("*").order("created_at", { ascending: false })
      if (queryError) throw queryError
      const result = (data ?? []) as ReturnRow[]
      setRows(result)
      const requestIds = result.map(row => row.id)
      const { data: itemRows, error: itemError } = requestIds.length ? await supabase.from("return_request_items").select("id,return_request_id,product_name,claimed_quantity,inspected_quantity,disposition,quarantine_released_quantity").in("return_request_id", requestIds) : { data: [], error: null }
      if (itemError) throw itemError
      setReturnItems((itemRows ?? []) as ReturnItemRow[])
      setInspectionDrafts(current => { const next = { ...current }; for (const item of (itemRows ?? []) as ReturnItemRow[]) if (!next[item.id]) next[item.id] = { disposition: "restock", quantity: String(item.claimed_quantity), note: "" }; return next })
      const { data: noteRows, error: notesError } = requestIds.length
        ? await supabase.from("return_request_staff_notes").select("return_request_id,staff_note").in("return_request_id", requestIds)
        : { data: [], error: null }
      if (notesError) throw notesError
      const privateNotes = Object.fromEntries((noteRows ?? []).map((note: { return_request_id: string; staff_note: string }) => [note.return_request_id, note.staff_note]))
      result.forEach(row => {
        setStatusDrafts(current => ({ ...current, [row.id]: row.status }))
        setNotes(current => ({ ...current, [row.id]: privateNotes[row.id] ?? "" }))
        setRefunds(current => ({ ...current, [row.id]: row.refund_amount_paise == null ? "" : String(row.refund_amount_paise / 100) }))
        setRefundReferences(current => ({ ...current, [row.id]: row.refund_reference ?? "" }))
      })
      const ids = Array.from(new Set(result.map(row => row.order_id)))
      if (ids.length) {
        const { data: orderRows, error: orderError } = await supabase.from("orders").select("id,customer_name,customer_email,customer_phone,total_paise,order_status,payment_status,payment_provider").in("id", ids)
        if (orderError) throw orderError
        setOrders(Object.fromEntries(((orderRows ?? []) as OrderInfo[]).map(order => [order.id, order])))
      } else setOrders({})
    } catch (e) { setError(e instanceof Error ? e.message : "Could not load return requests.") }
    finally { setLoading(false) }
  }, [])

  useEffect(() => {
    let active = true
    async function verify() {
      try {
        const supabase = createClient()
        const { data: { user }, error: authError } = await supabase.auth.getUser()
        if (authError || !user) { router.replace("/login?next=%2Fadmin%2Freturns"); return }
        const { data: staff, error: roleError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
        if (roleError) throw roleError
        if (!staff || !["admin", "employee"].includes(staff.role)) { router.replace("/"); return }
        if (active) { setRole(staff.role); setAuthorized(true); await load() }
      } catch (e) { if (active) setError(e instanceof Error ? e.message : "Could not verify staff access.") }
      finally { if (active) setChecking(false) }
    }
    void verify()
    return () => { active = false }
  }, [router, load])

  async function save(row: ReturnRow) {
    if (role !== "admin") { setError("Only an admin can update return request decisions."); return }
    const status = statusDrafts[row.id] || row.status
    const refundText = refunds[row.id]?.trim() ?? ""
    const refundAmount = refundText === "" ? null : Number(refundText)
    if (refundAmount !== null && (!Number.isFinite(refundAmount) || refundAmount <= 0)) { setError("Enter a valid refund amount greater than zero."); return }
    const refundReference = (refundReferences[row.id] ?? "").trim()
    if (status === "refunded" && (refundAmount === null || !refundReference)) { setError("Enter the confirmed refund amount and payment-provider or bank-transfer reference before marking a request refunded."); return }
    setWorking(row.id); setError(""); setNotice("")
    try {
      const supabase = createClient()
      const { data: { user }, error: authError } = await supabase.auth.getUser()
      if (authError || !user) throw new Error("Please sign in again.")
      const { data: staff, error: roleError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
      if (roleError || staff?.role !== "admin") throw new Error("Admin permission could not be verified.")
      const { data: result, error: updateError } = await supabase.rpc("admin_update_return_request", {
        p_return_request_id: row.id,
        p_status: status,
        p_refund_amount_paise: status === "refunded" && refundAmount !== null ? Math.round(refundAmount * 100) : null,
        p_refund_reference: status === "refunded" ? refundReference || null : null,
        p_staff_note: (notes[row.id] ?? "").trim(),
      })
      if (updateError) throw updateError
      if (!(result as { success?: boolean } | null)?.success) throw new Error("The database did not confirm the return update.")
      setNotice(status === "refunded"
        ? "Refund confirmation recorded with its reference. The money movement itself must be verified with the payment provider or bank."
        : "Return request and private staff note updated.")
      await load()
    } catch (e) { setError(e instanceof Error ? e.message : "Could not update return request.") }
    finally { setWorking(null) }
  }

  async function inspectItem(item: ReturnItemRow) {
    if (role !== "admin" || item.disposition) return
    const draft = inspectionDrafts[item.id]
    const quantity = Number(draft?.quantity)
    if (!draft || !Number.isInteger(quantity) || quantity < 0 || quantity > item.claimed_quantity) { setError("Enter a valid inspected quantity."); return }
    if (draft.disposition === "not_received" && quantity !== 0) { setError("Set quantity to zero for items not received."); return }
    if (draft.disposition === "restock" && quantity < 1) { setError("Restock requires at least one received unit."); return }
    if (draft.disposition === "restock" && !window.confirm(`Add ${quantity} inspected unit(s) of ${item.product_name} back to sellable stock?`)) return
    setWorking(item.return_request_id); setError(""); setNotice("")
    try {
      const { data, error: rpcError } = await createClient().rpc("admin_inspect_return_item", {
        p_return_item_id: item.id, p_disposition: draft.disposition,
        p_inspected_quantity: quantity, p_note: draft.note.trim(),
      })
      if (rpcError) throw rpcError
      if (!(data as { success?: boolean } | null)?.success) throw new Error("Inspection was not confirmed.")
      setNotice(draft.disposition === "restock" ? "Inspection saved and accepted units added to sellable stock." : "Inspection saved. No sellable stock was added.")
      await load()
    } catch (e) { setError(e instanceof Error ? e.message : "Could not save inspection.") }
    finally { setWorking(null) }
  }

  async function releaseQuarantinedItem(item: ReturnItemRow) {
    if (role !== "admin" || item.disposition !== "quarantine") return
    const remaining = Math.max(0, (item.inspected_quantity ?? 0) - item.quarantine_released_quantity)
    if (!remaining) return
    if (!window.confirm(`Release ${remaining} quarantined unit(s) of ${item.product_name} to sellable stock? This will increase available inventory.`)) return
    setWorking(item.return_request_id); setError(""); setNotice("")
    try {
      const { data, error: rpcError } = await createClient().rpc("admin_release_quarantined_return_item", {
        p_return_item_id: item.id,
        p_release_quantity: remaining,
        p_note: inspectionDrafts[item.id]?.note?.trim() ?? "",
      })
      if (rpcError) throw rpcError
      const result = data as { success?: boolean; released_quantity?: number } | null
      if (!result?.success) throw new Error("Quarantine release was not confirmed.")
      setNotice(`${result.released_quantity ?? remaining} unit(s) released from quarantine and added to sellable stock.`)
      await load()
    } catch (e) { setError(e instanceof Error ? e.message : "Could not release quarantined stock.") }
    finally { setWorking(null) }
  }

  async function issueRazorpayRefund(row: ReturnRow) {
    if (role !== "admin") { setError("Only an admin can issue refunds."); return }
    const amount = Number(refunds[row.id])
    const amountPaise = Math.round(amount * 100)
    if (!Number.isFinite(amount) || amount <= 0 || !Number.isSafeInteger(amountPaise)) {
      setError("Enter a valid refund amount greater than zero.")
      return
    }
    setWorking(row.id); setError(""); setNotice("")
    try {
      const response = await fetch("/api/admin/returns/refund", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ returnRequestId: row.id, amountPaise }),
      })
      const result = await response.json().catch(() => ({})) as { success?: boolean; message?: string; error?: string; retryable?: boolean }
      if (!response.ok || !result.success) throw new Error(result.error || "Razorpay refund could not be confirmed.")
      setNotice(result.message || "Razorpay refund request updated.")
      await load()
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not issue the Razorpay refund.")
    } finally { setWorking(null) }
  }

  async function logout() {
    const supabase = createClient()
    await supabase.auth.signOut()
    router.replace("/login"); router.refresh()
  }

  if (checking) return <main className="grid min-h-screen place-items-center bg-[#0b0b0a] text-[#d4af37]">Verifying staff access…</main>
  if (!authorized) return <main className="grid min-h-screen place-items-center bg-[#0b0b0a] px-5 text-white"><div className="text-center"><ShieldCheck className="mx-auto size-9 text-[#d4af37]"/><h1 className="mt-3 text-xl font-semibold">Staff access required</h1><Link href="/" className="mt-4 inline-flex text-sm text-[#e4c878]">Return to Timora</Link></div></main>

  return <main className="min-h-screen bg-[#0b0b0a] px-4 py-7 text-[#f8f8f8] sm:px-6 sm:py-9"><div className="mx-auto max-w-6xl">
    <header className="flex flex-wrap items-center justify-between gap-3 border-b border-[#d4af37]/20 pb-5"><div className="flex items-center gap-3"><Link href="/admin/orders" aria-label="Back to orders" className="grid size-10 place-items-center rounded-full border border-white/10"><ArrowLeft className="size-4"/></Link><div><p className="text-lg font-semibold tracking-[0.18em]">TIMORA<span className="text-[#d4af37]">.</span></p><p className="text-[10px] uppercase tracking-[0.2em] text-white/40">Returns desk · {role}</p></div></div><div className="flex gap-2"><button onClick={() => void load()} disabled={loading} className="grid size-10 place-items-center rounded-full border border-white/10" aria-label="Refresh return requests"><RefreshCw className={`size-4 ${loading ? "animate-spin" : ""}`}/></button><button onClick={logout} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-3 text-xs text-white/70"><LogOut className="size-4"/>Sign out</button></div></header>
    <div className="mt-7 flex flex-wrap items-end justify-between gap-3"><div><p className="text-xs font-semibold uppercase tracking-[0.25em] text-[#d4af37]">Customer service</p><h1 className="mt-2 text-3xl font-semibold">Return requests</h1><p className="mt-2 text-sm text-white/50">Review each request, record decisions and track refund progress.</p></div><div className="rounded-xl border border-white/10 px-4 py-3"><p className="text-xs text-white/45">Total requests</p><p className="mt-1 text-2xl font-semibold">{rows.length}</p></div></div>
    {error && <p role="alert" className="mt-5 rounded-xl border border-red-300/20 bg-red-300/5 p-4 text-sm text-red-200">{error}</p>}
    {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-300/20 bg-emerald-300/5 p-4 text-sm text-emerald-200">{notice}</p>}
    <div className="mt-6 space-y-4">{loading && !rows.length ? <p className="rounded-xl border border-white/10 p-8 text-center text-sm text-white/50">Loading requests…</p> : rows.length === 0 ? <div className="rounded-2xl border border-dashed border-white/10 p-12 text-center"><Clock3 className="mx-auto size-8 text-white/30"/><p className="mt-3 font-medium">No return requests yet</p><p className="mt-1 text-sm text-white/45">Customer requests will appear here once submitted.</p></div> : rows.map(row => { const order = orders[row.order_id]; const availableStatuses = [row.status, ...(allowedReturnTransitions[row.status] ?? [])]; return <article key={row.id} className="rounded-2xl border border-white/10 bg-[#11110f] p-5 sm:p-6"><div className="flex flex-col justify-between gap-4 sm:flex-row"><div><div className="flex flex-wrap items-center gap-2"><h2 className="font-semibold">Order #{row.order_id.slice(0,8).toUpperCase()}</h2><span className="rounded-full bg-[#d4af37]/10 px-2.5 py-1 text-xs capitalize text-[#e4c878]">{row.status.replace(/_/g," ")}</span></div><p className="mt-2 text-xs text-white/40">Request created {new Date(row.created_at).toLocaleString("en-IN")}</p><p className="mt-3 text-sm">{reasonLabel[row.reason] || row.reason}</p>{row.customer_note && <p className="mt-2 max-w-2xl whitespace-pre-wrap text-sm leading-6 text-white/55">{row.customer_note}</p>}</div><div className="sm:text-right"><p className="text-sm font-medium">{order?.customer_name || "Customer"}</p><p className="mt-1 break-all text-xs text-white/50">{order?.customer_email}</p><p className="mt-1 text-xs text-white/50">{order?.customer_phone}</p><p className="mt-2 text-lg font-semibold text-[#e4c878]">{order ? money(order.total_paise) : "Order unavailable"}</p><p className="text-xs capitalize text-white/40">{order?.payment_provider || "Payment method unknown"} · {order?.payment_status || "status unknown"}</p>{row.refund_gateway_status && <p className="mt-1 text-xs text-[#e4c878]">Razorpay refund: {row.refund_gateway_status}{row.refund_gateway_refund_id ? " · " + row.refund_gateway_refund_id : ""}</p>}<Link href={`/orders/${row.order_id}`} className="mt-3 inline-flex text-xs text-[#e4c878]">View order →</Link></div></div>
      <div className="mt-5 space-y-3 border-t border-white/10 pt-5"><h3 className="text-sm font-semibold text-[#e4c878]">Returned products · physical inspection</h3>{returnItems.filter(item => item.return_request_id === row.id).map(item => { const draft = inspectionDrafts[item.id] || { disposition: "restock", quantity: String(item.claimed_quantity), note: "" }; return <div key={item.id} className="rounded-xl border border-white/10 bg-black/20 p-4"><div className="flex flex-wrap items-center justify-between gap-2"><p className="text-sm font-medium">{item.product_name}</p><span className="text-xs text-white/45">Claimed: {item.claimed_quantity}</span></div>{item.disposition ? <div className="mt-2 space-y-2"><p className="text-xs text-emerald-200">Inspected: {item.disposition.replace(/_/g," ")} · Qty {item.inspected_quantity} · {item.disposition === "restock" ? "Stock restored" : item.disposition === "quarantine" ? `Quarantine released: ${item.quarantine_released_quantity}/${item.inspected_quantity ?? 0}` : "No sellable stock added"}</p>{role === "admin" && item.disposition === "quarantine" && (item.inspected_quantity ?? 0) > item.quarantine_released_quantity && <button disabled={working===row.id} onClick={()=>void releaseQuarantinedItem(item)} className="min-h-9 rounded-full border border-[#d4af37]/40 px-4 text-xs font-semibold text-[#e4c878] disabled:opacity-50">{working===row.id ? "Releasing…" : `Release remaining ${(item.inspected_quantity ?? 0)-item.quarantine_released_quantity} to sellable stock`}</button>}</div> : role === "admin" && ["approved","pickup_scheduled","received"].includes(row.status) ? <div className="mt-3 grid gap-3 sm:grid-cols-3"><label className="text-xs text-white/50">Disposition<select value={draft.disposition} onChange={e=>setInspectionDrafts(current=>({...current,[item.id]:{...draft,disposition:e.target.value}}))} className="mt-1 min-h-10 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-2 text-sm text-white"><option value="restock">Restock (sellable)</option><option value="damaged">Damaged (do not restock)</option><option value="quarantine">Quarantine (do not restock)</option><option value="not_received">Not received</option></select></label><label className="text-xs text-white/50">Received quantity<input type="number" min="0" max={item.claimed_quantity} value={draft.quantity} onChange={e=>setInspectionDrafts(current=>({...current,[item.id]:{...draft,quantity:e.target.value}}))} className="mt-1 min-h-10 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-2 text-sm text-white"/></label><label className="text-xs text-white/50">Inspection note<input maxLength={1000} value={draft.note} onChange={e=>setInspectionDrafts(current=>({...current,[item.id]:{...draft,note:e.target.value}}))} placeholder="Condition / packaging" className="mt-1 min-h-10 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-2 text-sm text-white"/></label><div className="sm:col-span-3 flex justify-end"><button disabled={working===row.id} onClick={()=>void inspectItem(item)} className="min-h-9 rounded-full border border-[#d4af37]/40 px-4 text-xs font-semibold text-[#e4c878] disabled:opacity-50">{working===row.id ? "Saving…" : "Save inspection"}</button></div></div> : <p className="mt-2 text-xs text-white/40">Inspection becomes available after return approval.</p>}</div> })}</div>
      <div className="mt-5 grid gap-3 border-t border-white/10 pt-5 sm:grid-cols-2 lg:grid-cols-4"><label className="text-xs text-white/55">Request status<select disabled={role !== "admin"} value={statusDrafts[row.id] || row.status} onChange={e=>setStatusDrafts(current=>({...current,[row.id]:e.target.value}))} className="mt-2 min-h-10 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-3 text-sm text-white disabled:opacity-50">{availableStatuses.filter(status => status !== "refunded" || order?.payment_provider !== "razorpay" || row.status === "refunded").map(status=><option key={status} value={status}>{status.replace(/_/g," ")}</option>)}</select></label><label className="text-xs text-white/55">Actual refund amount (₹)<input disabled={role !== "admin"} type="number" min="0" step="0.01" value={refunds[row.id] ?? ""} onChange={e=>setRefunds(current=>({...current,[row.id]:e.target.value}))} placeholder="Only after issuing refund" className="mt-2 min-h-10 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-3 text-sm text-white disabled:opacity-50"/></label><label className="text-xs text-white/55 sm:col-span-1">Refund / transfer reference<input disabled={role !== "admin"} value={refundReferences[row.id] ?? ""} onChange={e=>setRefundReferences(current=>({...current,[row.id]:e.target.value}))} maxLength={160} placeholder="Required when confirming refund" className="mt-2 min-h-10 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-3 text-sm text-white disabled:opacity-50"/></label><label className="text-xs text-white/55 sm:col-span-1">Internal staff note<textarea disabled={role !== "admin"} value={notes[row.id] ?? ""} onChange={e=>setNotes(current=>({...current,[row.id]:e.target.value}))} maxLength={1500} rows={2} className="mt-2 w-full rounded-lg border border-white/10 bg-[#0b0b0a] px-3 py-2 text-sm text-white disabled:opacity-50"/></label></div>
      {role === "admin" && <div className="mt-4 flex flex-wrap justify-end gap-2">{order?.payment_provider === "razorpay" && order.payment_status === "paid" && row.status === "refund_pending" && <button disabled={working === row.id} onClick={() => void issueRazorpayRefund(row)} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-[#d4af37]/40 px-5 text-sm font-semibold text-[#e4c878] disabled:opacity-50">{working === row.id ? "Processing…" : row.refund_gateway_status === "failed" ? "Retry Razorpay refund" : row.refund_gateway_status === "pending" ? "Reconcile Razorpay refund" : "Issue Razorpay refund"}</button>}<button disabled={working === row.id} onClick={() => void save(row)} className="inline-flex min-h-10 items-center gap-2 rounded-full bg-[#d4af37] px-5 text-sm font-semibold text-[#17130c] disabled:opacity-50">{working === row.id ? "Saving…" : "Save decision"}<CheckCircle2 className="size-4"/></button></div>}
    </article>})}</div>
    <p className="mt-8 text-center text-xs leading-5 text-white/35">Changing a request to “refunded” does not move money. Process the refund through the payment provider first, then record the confirmed amount here.</p>
  </div></main>
}
