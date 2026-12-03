"use client"

import { useCallback, useEffect, useMemo, useState } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, RefreshCw, RotateCcw, ShieldAlert } from "lucide-react"
import { createClient } from "@/lib/supabase/client"

type Batch = {
  id: string
  product_id: string | null
  product_name: string
  quantity_remaining: number
  landed_unit_cost_paise: number
  batch_source: string
  source_reference: string | null
  receipt_id: string | null
  created_at: string
  purchase_receipts: { supplier_name: string; invoice_number: string | null; received_on: string } | null
}
type Line = { key: number; batchId: string; quantity: string }
type Adjustment = {
  id: string
  adjustment_type: "supplier_return" | "damaged_writeoff"
  supplier_name: string | null
  credit_reference: string | null
  credit_amount_paise: number | null
  reason: string
  total_cost_paise: number
  posted_at: string
  inventory_adjustment_items: { product_name: string; quantity: number; line_cost_paise: number }[]
}
const money = (value: number) => new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 2 }).format(Number(value || 0) / 100)
const input = "mt-1.5 w-full rounded-xl border border-white/10 bg-[#11120f] px-3 py-2.5 text-sm text-white outline-none focus:border-[#c9a96e]"

export default function InventoryAdjustmentsPage() {
  const router = useRouter()
  const [checking, setChecking] = useState(true)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [type, setType] = useState<"supplier_return" | "damaged_writeoff">("supplier_return")
  const [supplier, setSupplier] = useState("")
  const [creditReference, setCreditReference] = useState("")
  const [creditAmount, setCreditAmount] = useState("")
  const [reason, setReason] = useState("")
  const [batches, setBatches] = useState<Batch[]>([])
  const [history, setHistory] = useState<Adjustment[]>([])
  const [lines, setLines] = useState<Line[]>([{ key: 1, batchId: "", quantity: "1" }])
  const [nextKey, setNextKey] = useState(2)
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")

  const load = useCallback(async () => {
    setLoading(true)
    setError("")
    try {
      const supabase = createClient()
      const [batchResult, historyResult] = await Promise.all([
        supabase.from("purchase_receipt_items").select("id,product_id,product_name,quantity_remaining,landed_unit_cost_paise,batch_source,source_reference,receipt_id,created_at,purchase_receipts(supplier_name,invoice_number,received_on)").gt("quantity_remaining", 0).order("created_at", { ascending: true }).limit(1000),
        supabase.from("inventory_adjustments").select("id,adjustment_type,supplier_name,credit_reference,credit_amount_paise,reason,total_cost_paise,posted_at,inventory_adjustment_items(product_name,quantity,line_cost_paise)").order("posted_at", { ascending: false }).limit(100),
      ])
      if (batchResult.error) throw batchResult.error
      if (historyResult.error) throw historyResult.error
      setBatches((batchResult.data ?? []) as unknown as Batch[])
      setHistory((historyResult.data ?? []) as unknown as Adjustment[])
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not load inventory adjustments.")
    } finally { setLoading(false) }
  }, [])

  useEffect(() => {
    let active = true
    async function verify() {
      try {
        const supabase = createClient()
        const { data: { user }, error: authError } = await supabase.auth.getUser()
        if (authError || !user) { router.replace("/login?next=%2Fadmin%2Finventory-adjustments"); return }
        const { data: staff, error: staffError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
        if (staffError) throw staffError
        if (staff?.role !== "admin") { router.replace("/admin"); return }
        if (active) await load()
      } catch (e) { if (active) setError(e instanceof Error ? e.message : "Could not verify administrator access.") }
      finally { if (active) setChecking(false) }
    }
    void verify()
    return () => { active = false }
  }, [router, load])

  const selectedBatchIds = useMemo(() => new Set(lines.map(line => line.batchId).filter(Boolean)), [lines])
  const selectableBatches = batches.filter(item => type === "damaged_writeoff" || (item.batch_source === "supplier_receipt" && Boolean(item.receipt_id)))
  const totalCost = useMemo(() => lines.reduce((sum, line) => {
    const batch = batches.find(item => item.id === line.batchId)
    const qty = Number(line.quantity)
    return batch && Number.isInteger(qty) && qty > 0 ? sum + qty * Number(batch.landed_unit_cost_paise) : sum
  }, 0), [lines, batches])

  function updateLine(key: number, patch: Partial<Line>) {
    setLines(current => current.map(line => line.key === key ? { ...line, ...patch } : line))
  }

  async function postAdjustment(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError("")
    setNotice("")
    if (reason.trim().length < 5) { setError("Enter a specific reason (at least 5 characters)."); return }
    if (!lines.length || lines.some(line => !line.batchId || !Number.isInteger(Number(line.quantity)) || Number(line.quantity) < 1)) { setError("Select a batch and a whole quantity for every line."); return }
    const payload = lines.map(line => {
      const batch = batches.find(item => item.id === line.batchId)
      return { batchId: line.batchId, productId: batch?.product_id, quantity: Number(line.quantity) }
    })
    if (payload.some(item => !item.productId || Number(item.quantity) > (batches.find(batch => batch.id === item.batchId)?.quantity_remaining ?? 0))) { setError("Quantity exceeds the selected batch's available stock."); return }
    if (new Set(payload.map(item => item.batchId)).size !== payload.length) { setError("Each batch can appear only once."); return }
    const amount = creditAmount.trim() === "" ? null : Math.round(Number(creditAmount) * 100)
    if (type === "supplier_return" && (supplier.trim().length < 2 || (amount !== null && (!Number.isSafeInteger(amount) || amount < 0)))) { setError("Enter the supplier and a valid optional credit amount."); return }

    setSaving(true)
    try {
      const supabase = createClient()
      const { data, error: rpcError } = await supabase.rpc("admin_post_inventory_adjustment", {
        p_adjustment_type: type,
        p_supplier_name: type === "supplier_return" ? supplier.trim() : null,
        p_credit_reference: type === "supplier_return" ? creditReference.trim() || null : null,
        p_credit_amount_paise: type === "supplier_return" ? amount : null,
        p_reason: reason.trim(),
        p_items: payload,
      })
      if (rpcError) throw rpcError
      setNotice(`${type === "supplier_return" ? "Supplier return" : "Inventory write-off"} ${String(data).slice(0, 8).toUpperCase()} posted. Stock and FIFO batch quantities were reduced atomically.`)
      setSupplier("")
      setCreditReference("")
      setCreditAmount("")
      setReason("")
      setLines([{ key: nextKey, batchId: "", quantity: "1" }])
      setNextKey(key => key + 1)
      await load()
    } catch (e) { setError(e instanceof Error ? e.message : "Could not post inventory adjustment.") }
    finally { setSaving(false) }
  }

  if (checking) return <main className="min-h-screen bg-[#090a0b] p-8 text-center text-sm text-white/50">Checking administrator access…</main>

  return <main className="min-h-screen bg-[#090a0b] px-4 py-8 text-[#f6f5f0] sm:px-6">
    <div className="mx-auto max-w-7xl">
      <Link href="/admin" className="inline-flex min-h-10 items-center gap-2 text-sm text-white/55 hover:text-[#e3ca96]"><ArrowLeft className="size-4"/> Admin dashboard</Link>
      <header className="mt-6 flex flex-wrap items-start justify-between gap-4">
        <div><p className="text-xs font-semibold uppercase tracking-[0.25em] text-[#c9a96e]">Inventory control</p><h1 className="mt-2 text-3xl font-semibold">Returns & write-offs</h1><p className="mt-2 max-w-3xl text-sm leading-6 text-white/45">Return stock to a supplier or remove damaged/expired units. Every posting locks the selected batch, reduces product stock, records its landed cost and writes a stock movement audit entry.</p></div>
        <button type="button" onClick={() => void load()} disabled={loading} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-4 text-sm text-white/70 disabled:opacity-50"><RefreshCw className={`size-4 ${loading ? "animate-spin" : ""}`}/> Refresh</button>
      </header>
      {error && <p role="alert" className="mt-5 rounded-xl border border-red-300/20 bg-red-300/5 p-4 text-sm text-red-200">{error}</p>}
      {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-300/20 bg-emerald-300/5 p-4 text-sm text-emerald-200">{notice}</p>}

      <form onSubmit={postAdjustment} className="mt-6 rounded-2xl border border-[#c9a96e]/20 bg-[#15140f] p-5 sm:p-6">
        <div className="flex flex-wrap items-center justify-between gap-3"><h2 className="font-semibold">Post inventory adjustment</h2><span className="rounded-full border border-red-300/20 bg-red-300/5 px-3 py-1 text-[10px] text-red-200">Immediate stock change</span></div>
        <div className="mt-4 grid gap-4 sm:grid-cols-2">
          <label className="text-xs text-white/60">Adjustment type<select value={type} onChange={e => { setType(e.target.value as typeof type); setLines([{ key: nextKey, batchId: "", quantity: "1" }]); setNextKey(key => key + 1) }} className={input}><option value="supplier_return">Return to supplier</option><option value="damaged_writeoff">Damaged / expired write-off</option></select></label>
          {type === "supplier_return" && <label className="text-xs text-white/60">Supplier name<input required minLength={2} maxLength={120} value={supplier} onChange={e => setSupplier(e.target.value)} className={input} placeholder="Must match receipt supplier"/></label>}
          {type === "supplier_return" && <label className="text-xs text-white/60">Supplier credit note / reference<input maxLength={120} value={creditReference} onChange={e => setCreditReference(e.target.value)} className={input} placeholder="Optional credit note number"/></label>}
          {type === "supplier_return" && <label className="text-xs text-white/60">Credit amount received / confirmed (INR)<input type="number" min="0" step="0.01" value={creditAmount} onChange={e => setCreditAmount(e.target.value)} className={input} placeholder="Optional; do not guess"/></label>}
          <label className="text-xs text-white/60 sm:col-span-2">Reason<textarea required minLength={5} maxLength={500} value={reason} onChange={e => setReason(e.target.value)} className={input} placeholder={type === "supplier_return" ? "Reason and supplier return details" : "Describe damage, expiry or quality issue"}/></label>
        </div>
        <div className="mt-6 flex items-center justify-between gap-3"><h3 className="text-sm font-semibold">Inventory batches</h3><button type="button" disabled={lines.length >= 100} onClick={() => { setLines(current => [...current, { key: nextKey, batchId: "", quantity: "1" }]); setNextKey(key => key + 1) }} className="rounded-full border border-white/10 px-3 py-2 text-xs text-white/65 disabled:opacity-40">Add batch</button></div>
        <div className="mt-3 space-y-3">{lines.map(line => {
          const batch = batches.find(item => item.id === line.batchId)
          return <div key={line.key} className="grid gap-3 rounded-xl border border-white/10 bg-black/20 p-3 sm:grid-cols-[minmax(0,1fr)_130px_auto] sm:items-end">
            <label className="text-xs text-white/55">Batch / product<select required value={line.batchId} onChange={e => updateLine(line.key, { batchId: e.target.value, quantity: "1" })} className={input}><option value="">Choose available batch…</option>{selectableBatches.filter(item => !selectedBatchIds.has(item.id) || item.id === line.batchId).map(item => <option key={item.id} value={item.id}>{item.product_name} · {item.purchase_receipts?.supplier_name ?? item.batch_source} · {item.quantity_remaining} available · {money(item.landed_unit_cost_paise)}/unit</option>)}</select>{batch && <span className="mt-1 block text-[10px] text-white/35">{batch.purchase_receipts?.invoice_number || batch.source_reference || batch.batch_source} · {batch.purchase_receipts?.received_on || new Date(batch.created_at).toLocaleDateString("en-IN")}</span>}</label>
            <label className="text-xs text-white/55">Quantity<input required type="number" min="1" max={batch?.quantity_remaining ?? 100000} step="1" value={line.quantity} onChange={e => updateLine(line.key, { quantity: e.target.value })} className={input}/></label>
            <button type="button" disabled={lines.length === 1} onClick={() => setLines(current => current.filter(item => item.key !== line.key))} className="min-h-10 rounded-lg border border-red-300/15 px-3 text-xs text-red-200/75 disabled:opacity-30">Remove</button>
          </div>
        })}</div>
        <div className="mt-5 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-white/10 bg-black/20 p-4"><div><p className="text-xs text-white/40">Inventory cost removed</p><p className="mt-1 text-xl font-semibold text-[#e3ca96]">{money(totalCost)}</p></div><button disabled={saving || loading || !batches.length} className="inline-flex min-h-11 items-center gap-2 rounded-full bg-[#c9a96e] px-5 text-sm font-semibold text-[#17130c] disabled:opacity-50"><RotateCcw className="size-4"/>{saving ? "Posting…" : "Confirm & update stock"}</button></div>
        <p className="mt-3 flex items-start gap-2 text-[11px] leading-5 text-amber-100/55"><ShieldAlert className="mt-0.5 size-4 shrink-0"/>Posting is irreversible. Supplier credit is recorded only as a reference/amount you enter; this does not reconcile a bank receipt or automatically add revenue. A damaged-stock write-off is recorded separately from operating expenses and customer refunds.</p>
      </form>

      <section className="mt-8 overflow-hidden rounded-2xl border border-white/10 bg-white/[0.02]">
        <div className="border-b border-white/10 px-5 py-4"><h2 className="font-semibold">Adjustment history</h2><p className="mt-1 text-xs text-white/40">Latest 100 supplier returns and stock write-offs</p></div>
        <div className="divide-y divide-white/[0.06]">{history.map(item => <article key={item.id} className="px-5 py-4"><div className="flex flex-wrap items-start justify-between gap-3"><div><p className="text-sm font-medium">{item.adjustment_type === "supplier_return" ? "Supplier return" : "Damaged / expired write-off"} · {item.id.slice(0,8).toUpperCase()}</p><p className="mt-1 text-xs text-white/40">{item.supplier_name || "Internal stock loss"} · {new Date(item.posted_at).toLocaleString("en-IN")}</p><p className="mt-2 text-xs text-white/65">{item.reason}</p>{item.credit_reference && <p className="mt-1 text-[11px] text-white/40">Credit note: {item.credit_reference}{item.credit_amount_paise !== null ? ` · ${money(item.credit_amount_paise)} entered` : ""}</p>}</div><div className="text-right"><p className="text-sm font-semibold">{money(item.total_cost_paise)}</p><p className="text-[10px] text-white/35">Inventory cost</p></div></div><div className="mt-3 flex flex-wrap gap-2">{(item.inventory_adjustment_items || []).map((line,index) => <span key={index} className="rounded-lg border border-white/[0.07] px-2.5 py-1.5 text-[10px] text-white/55">{line.product_name} × {line.quantity} · {money(line.line_cost_paise)}</span>)}</div></article>)}{!history.length && <p className="p-10 text-center text-sm text-white/40">No inventory adjustments recorded.</p>}</div>
      </section>
    </div>
  </main>
}
