"use client"

import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, Boxes, ClipboardList, Plus, RefreshCw, Save, Truck } from "lucide-react"
import { createClient } from "@/lib/supabase/client"
import { downloadCsv } from "@/lib/download-csv"

type Product = { id: string; name: string; category: string; stock: number; is_active: boolean }
type Receipt = { id: string; supplier_name: string; invoice_number: string | null; received_on: string; freight_paise: number; other_costs_paise: number; goods_subtotal_paise: number; landed_total_paise: number; received_at: string }
type ReceiptItem = { id: string; receipt_id: string; product_id: string | null; product_name: string; quantity_received: number; quantity_remaining: number; unit_cost_paise: number; allocated_extra_cost_paise: number; landed_unit_cost_paise: number; line_landed_cost_paise: number; supplier_sku: string | null }
type DraftLine = { key: number; productId: string; quantity: string; unitCost: string; supplierSku: string }

const money = (paise: number) => new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 2 }).format(Number(paise || 0) / 100)
const inputClass = "mt-1.5 w-full rounded-xl border border-white/10 bg-[#11120f] px-3 py-2.5 text-sm text-white outline-none focus:border-[#c9a96e]"
const today = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,"0")}-${String(d.getDate()).padStart(2,"0")}` }

export default function SupplierReceiptsPage() {
  const router = useRouter()
  const [checking, setChecking] = useState(true)
  const [authorized, setAuthorized] = useState(false)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [products, setProducts] = useState<Product[]>([])
  const [receipts, setReceipts] = useState<Receipt[]>([])
  const [items, setItems] = useState<ReceiptItem[]>([])
  const [supplier, setSupplier] = useState("")
  const [invoice, setInvoice] = useState("")
  const [receivedOn, setReceivedOn] = useState("")
  const [todayDate, setTodayDate] = useState("")
  const [freight, setFreight] = useState("0")
  const [otherCosts, setOtherCosts] = useState("0")
  const [notes, setNotes] = useState("")
  const [lines, setLines] = useState<DraftLine[]>([{ key: 1, productId: "", quantity: "1", unitCost: "", supplierSku: "" }])
  const [expanded, setExpanded] = useState<string | null>(null)
  const [receiptSearch, setReceiptSearch] = useState("")
  const [supplierFilter, setSupplierFilter] = useState("")
  const [fromDate, setFromDate] = useState("")
  const [toDate, setToDate] = useState("")
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")
  const [nextKey, setNextKey] = useState(2)

  const load = useCallback(async () => {
    setLoading(true)
    setError("")
    try {
      const supabase = createClient()
      const [productResult, receiptResult] = await Promise.all([
        supabase.from("products").select("id,name,category,stock,is_active").order("name"),
        supabase.from("purchase_receipts").select("id,supplier_name,invoice_number,received_on,freight_paise,other_costs_paise,goods_subtotal_paise,landed_total_paise,received_at").order("received_at", { ascending: false }).limit(100),
      ])
      if (productResult.error) throw productResult.error
      if (receiptResult.error) throw receiptResult.error
      const receiptRows = (receiptResult.data ?? []) as Receipt[]
      const receiptIds = receiptRows.map(receipt => receipt.id)
      const itemRows: ReceiptItem[] = []
      if (receiptIds.length) {
        const pageSize = 500
        for (let offset = 0; ; offset += pageSize) {
          const { data, error: itemError } = await supabase
            .from("purchase_receipt_items")
            .select("id,receipt_id,product_id,product_name,quantity_received,quantity_remaining,unit_cost_paise,allocated_extra_cost_paise,landed_unit_cost_paise,line_landed_cost_paise,supplier_sku")
            .in("receipt_id", receiptIds)
            .order("created_at", { ascending: false })
            .range(offset, offset + pageSize - 1)
          if (itemError) throw itemError
          const page = (data ?? []) as ReceiptItem[]
          itemRows.push(...page)
          if (page.length < pageSize) break
        }
      }
      setProducts((productResult.data ?? []) as Product[])
      setReceipts(receiptRows)
      setItems(itemRows)
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not load supplier receipts.")
    } finally {
      setLoading(false)
    }
  }, [])

  useEffect(() => {
    let active = true
    async function verify() {
      try {
        const supabase = createClient()
        const { data: { user }, error: authError } = await supabase.auth.getUser()
        if (authError || !user) { router.replace("/login?next=%2Fadmin%2Fpurchases"); return }
        const { data: staff, error: staffError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
        if (staffError) throw staffError
        if (staff?.role !== "admin") { router.replace("/admin"); return }
        if (active) setAuthorized(true)
        if (active) { setTodayDate(today()); setReceivedOn(current => current || today()); await load() }
      } catch (e) {
        if (active) setError(e instanceof Error ? e.message : "Could not verify administrator access.")
      } finally {
        if (active) setChecking(false)
      }
    }
    void verify()
    return () => { active = false }
  }, [router, load])

  const goodsSubtotal = useMemo(() => lines.reduce((sum, line) => {
    const qty = Number(line.quantity)
    const cost = Number(line.unitCost)
    return sum + (Number.isInteger(qty) && qty > 0 && Number.isFinite(cost) && cost > 0 ? Math.round(cost * 100) * qty : 0)
  }, 0), [lines])
  const overheadPaise = Math.round((Number(freight || 0) + Number(otherCosts || 0)) * 100)
  const landedTotal = goodsSubtotal + (Number.isSafeInteger(overheadPaise) && overheadPaise > 0 ? overheadPaise : 0)
  const selectedIds = new Set(lines.map(line => line.productId).filter(Boolean))

  const suppliers = [...new Set(receipts.map(receipt => receipt.supplier_name))].sort((a, b) => a.localeCompare(b))
  const visibleReceipts = receipts.filter(receipt => {
    const term = receiptSearch.trim().toLowerCase()
    return (!supplierFilter || receipt.supplier_name === supplierFilter)
      && (!fromDate || receipt.received_on >= fromDate)
      && (!toDate || receipt.received_on <= toDate)
      && (!term || [receipt.supplier_name, receipt.invoice_number, receipt.id].join(" ").toLowerCase().includes(term)
        || items.some(item => item.receipt_id === receipt.id && [item.product_name, item.supplier_sku].join(" ").toLowerCase().includes(term)))
  })
  const visibleIds = new Set(visibleReceipts.map(receipt => receipt.id))
  const visibleItems = items.filter(item => visibleIds.has(item.receipt_id))
  const receivedUnits = visibleItems.reduce((sum, item) => sum + Number(item.quantity_received), 0)
  const remainingUnits = visibleItems.reduce((sum, item) => sum + Number(item.quantity_remaining), 0)
  const visibleLandedTotal = visibleReceipts.reduce((sum, receipt) => sum + Number(receipt.landed_total_paise), 0)

  function exportReceipts() {
    if (!authorized || loading || error || !visibleReceipts.length) return
    downloadCsv("timora-supplier-receipts.csv", [
      ["Receipt ID", "Supplier", "Invoice", "Received date", "Goods INR", "Freight INR", "Other costs INR", "Landed total INR"],
      ...visibleReceipts.map(receipt => [receipt.id, receipt.supplier_name, receipt.invoice_number ?? "", receipt.received_on,
        Number(receipt.goods_subtotal_paise) / 100, Number(receipt.freight_paise) / 100, Number(receipt.other_costs_paise) / 100, Number(receipt.landed_total_paise) / 100]),
    ])
  }

  function updateLine(key: number, patch: Partial<DraftLine>) {
    setLines(current => current.map(line => line.key === key ? { ...line, ...patch } : line))
  }
  function addLine() {
    setLines(current => [...current, { key: nextKey, productId: "", quantity: "1", unitCost: "", supplierSku: "" }])
    setNextKey(key => key + 1)
  }

  async function receive(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!authorized || saving) return
    setError("")
    setNotice("")
    if (supplier.trim().length < 2) { setError("Enter the supplier name."); return }
    if (!receivedOn || !todayDate || receivedOn > todayDate) { setError("Choose a valid receipt date."); return }
    if (!lines.length || lines.length > 100) { setError("A receipt needs between 1 and 100 product lines."); return }
    const parsedLines = lines.map(line => ({
      productId: line.productId,
      quantity: Number(line.quantity),
      unitCostPaise: Math.round(Number(line.unitCost) * 100),
      supplierSku: line.supplierSku.trim() || null,
    }))
    if (parsedLines.some(line => !line.productId || !Number.isInteger(line.quantity) || line.quantity < 1 || line.quantity > 100000 || !Number.isSafeInteger(line.unitCostPaise) || line.unitCostPaise < 1 || line.unitCostPaise > 100000000000 || !Number.isSafeInteger(line.quantity * line.unitCostPaise))) {
      setError("Every product line needs a product, whole quantity and positive unit purchase cost.")
      return
    }
    if (new Set(parsedLines.map(line => line.productId)).size !== parsedLines.length) {
      setError("Each product can appear only once. Combine quantities on the same line.")
      return
    }
    const freightValue = Number(freight)
    const otherValue = Number(otherCosts)
    if (!Number.isFinite(freightValue) || freightValue < 0 || !Number.isFinite(otherValue) || otherValue < 0 || !Number.isSafeInteger(Math.round(freightValue * 100)) || !Number.isSafeInteger(Math.round(otherValue * 100)) || Math.round(freightValue * 100) + Math.round(otherValue * 100) > 100000000000) {
      setError("Freight and other costs must be zero or a positive amount.")
      return
    }
    if (notes.trim().length > 500) { setError("Notes must be 500 characters or fewer."); return }

    setSaving(true)
    try {
      const supabase = createClient()
      const { data, error: rpcError } = await supabase.rpc("admin_receive_purchase_receipt", {
        p_supplier_name: supplier.trim(),
        p_invoice_number: invoice.trim() || null,
        p_received_on: receivedOn,
        p_freight_paise: Math.round(freightValue * 100),
        p_other_costs_paise: Math.round(otherValue * 100),
        p_notes: notes.trim() || null,
        p_items: parsedLines,
      })
      if (rpcError) throw rpcError
      setNotice(`Supplier receipt ${String(data).slice(0, 8).toUpperCase()} received. Stock, FIFO batches and landed costs were updated atomically.`)
      setSupplier("")
      setInvoice("")
      setFreight("0")
      setOtherCosts("0")
      setNotes("")
      setLines([{ key: nextKey, productId: "", quantity: "1", unitCost: "", supplierSku: "" }])
      setNextKey(key => key + 1)
      await load()
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not receive supplier stock.")
    } finally {
      setSaving(false)
    }
  }

  if (checking) return <main className="min-h-screen bg-[#090a0b] p-8 text-center text-sm text-white/50">Checking administrator access…</main>
  if (!authorized) return <main className="min-h-screen bg-[#090a0b] p-8 text-center text-white"><p role="alert">{error || "Administrator access required."}</p><Link href="/admin" className="mt-4 inline-block text-sm text-[#e3ca96]">Return to dashboard</Link></main>

  return <main className="min-h-screen bg-[#090a0b] px-4 py-8 text-[#f6f5f0] sm:px-6">
    <div className="mx-auto max-w-7xl">
      <Link href="/admin" className="inline-flex min-h-10 items-center gap-2 text-sm text-white/55 hover:text-[#e3ca96]"><ArrowLeft className="size-4"/> Admin dashboard</Link>
      <header className="mt-6 flex flex-wrap items-start justify-between gap-4">
        <div><p className="text-xs font-semibold uppercase tracking-[0.25em] text-[#c9a96e]">Inventory & procurement</p><h1 className="mt-2 text-3xl font-semibold">Supplier receipts</h1><p className="mt-2 max-w-2xl text-sm leading-6 text-white/45">Record delivered stock against a supplier invoice. Freight and extra charges are allocated across lines by goods value, and each receipt line becomes a FIFO inventory batch.</p></div>
        <button type="button" onClick={() => void load()} disabled={loading} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-4 text-sm text-white/70 disabled:opacity-50"><RefreshCw className={`size-4 ${loading ? "animate-spin" : ""}`}/> Refresh</button>
      </header>
      {error && <p role="alert" className="mt-5 rounded-xl border border-red-300/20 bg-red-300/5 p-4 text-sm text-red-200">{error}</p>}
      {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-300/20 bg-emerald-300/5 p-4 text-sm text-emerald-200">{notice}</p>}
      <form onSubmit={receive} className="mt-6 rounded-2xl border border-[#c9a96e]/20 bg-[#15140f] p-5 sm:p-6">
        <div className="flex items-center gap-2"><Truck className="size-4 text-[#c9a96e]"/><h2 className="font-semibold">Receive a supplier delivery</h2></div>
        <div className="mt-4 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
          <label className="text-xs text-white/60">Supplier name<input required minLength={2} maxLength={120} value={supplier} onChange={e=>setSupplier(e.target.value)} className={inputClass} placeholder="Supplier / wholesaler" list="known-suppliers"/><datalist id="known-suppliers">{suppliers.map(name => <option key={name} value={name}/>)}</datalist></label>
          <label className="text-xs text-white/60">Invoice number (optional)<input maxLength={120} value={invoice} onChange={e=>setInvoice(e.target.value)} className={inputClass} placeholder="INV-2026-001"/></label>
          <label className="text-xs text-white/60">Received date<input required type="date" max={todayDate} value={receivedOn} onChange={e=>setReceivedOn(e.target.value)} className={inputClass}/></label>
          <label className="text-xs text-white/60">Freight / delivery (INR)<input required type="number" min="0" step="0.01" value={freight} onChange={e=>setFreight(e.target.value)} className={inputClass}/></label>
          <label className="text-xs text-white/60">Other landed costs (INR)<input required type="number" min="0" step="0.01" value={otherCosts} onChange={e=>setOtherCosts(e.target.value)} className={inputClass}/></label>
          <label className="text-xs text-white/60 sm:col-span-2 lg:col-span-3">Receipt notes (optional)<input maxLength={500} value={notes} onChange={e=>setNotes(e.target.value)} className={inputClass} placeholder="Condition, invoice notes or delivery reference"/></label>
        </div>
        <div className="mt-6 flex flex-wrap items-center justify-between gap-3"><h3 className="text-sm font-semibold">Delivered products</h3><button type="button" onClick={addLine} disabled={lines.length >= 100} className="inline-flex min-h-9 items-center gap-2 rounded-full border border-white/10 px-3 text-xs text-white/70 disabled:opacity-40"><Plus className="size-3.5"/> Add product line</button></div>
        <div className="mt-3 space-y-3">
          {lines.map((line,index)=><div key={line.key} className="grid gap-3 rounded-xl border border-white/10 bg-black/20 p-3 sm:grid-cols-2 lg:grid-cols-[minmax(0,2fr)_100px_150px_minmax(0,1.2fr)_auto] lg:items-end">
            <label className="text-xs text-white/55">Product<select required value={line.productId} onChange={e=>updateLine(line.key,{productId:e.target.value})} className={inputClass}><option value="">Select product…</option>{products.filter(p=>!selectedIds.has(p.id)||p.id===line.productId).map(p=><option key={p.id} value={p.id}>{p.name} · Current stock {p.stock}</option>)}</select></label>
            <label className="text-xs text-white/55">Quantity<input required type="number" min="1" step="1" value={line.quantity} onChange={e=>updateLine(line.key,{quantity:e.target.value})} className={inputClass}/></label>
            <label className="text-xs text-white/55">Unit cost (INR)<input required type="number" min="0.01" step="0.01" value={line.unitCost} onChange={e=>updateLine(line.key,{unitCost:e.target.value})} className={inputClass} placeholder="0.00"/></label>
            <label className="text-xs text-white/55">Supplier SKU<input maxLength={100} value={line.supplierSku} onChange={e=>updateLine(line.key,{supplierSku:e.target.value})} className={inputClass} placeholder="Optional"/></label>
            <button type="button" disabled={lines.length===1} onClick={()=>setLines(current=>current.filter(item=>item.key!==line.key))} className="min-h-10 rounded-lg border border-red-300/15 px-3 text-xs text-red-200/75 disabled:opacity-30">Remove</button>
          </div>)}
        </div>
        <div className="mt-5 grid gap-3 rounded-xl border border-white/10 bg-black/20 p-4 sm:grid-cols-3">
          <div><p className="text-xs text-white/40">Goods subtotal</p><p className="mt-1 text-lg font-semibold">{money(goodsSubtotal)}</p></div>
          <div><p className="text-xs text-white/40">Freight + other landed costs</p><p className="mt-1 text-lg font-semibold">{money(Number.isSafeInteger(overheadPaise) ? overheadPaise : 0)}</p></div>
          <div><p className="text-xs text-white/40">Total landed receipt value</p><p className="mt-1 text-lg font-semibold text-[#e3ca96]">{money(landedTotal)}</p></div>
        </div>
        <button disabled={saving || loading || !products.length} className="mt-5 inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-full bg-[#c9a96e] px-5 text-sm font-semibold text-[#17130c] disabled:opacity-50"><Save className="size-4"/>{saving ? "Receiving stock…" : "Confirm delivery & update inventory"}</button>
        <p className="mt-3 text-[11px] leading-5 text-amber-100/55">This action immediately increases available stock and cannot be undone. Verify the invoice and quantities before confirming. Use the separate supplier returns and write-offs workspace for stock adjustments; direct receipt reversal is not supported.</p>
      </form>

      <section className="mt-8 overflow-hidden rounded-2xl border border-white/10 bg-white/[0.02]">
        <div className="flex items-center gap-2 border-b border-white/10 px-5 py-4"><ClipboardList className="size-4 text-[#c9a96e]"/><div><h2 className="font-semibold">Received stock batches</h2><p className="mt-1 text-xs text-white/40">Most recent 100 receipts · oldest available batch is consumed first at checkout</p></div></div>
        <div className="border-b border-white/10 p-4 sm:p-5">
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <label className="text-xs text-white/60">Search receipts<input value={receiptSearch} onChange={e=>setReceiptSearch(e.target.value)} className={inputClass} placeholder="Invoice, product, SKU…"/></label>
            <label className="text-xs text-white/60">Supplier<select value={supplierFilter} onChange={e=>setSupplierFilter(e.target.value)} className={inputClass}><option value="">All suppliers</option>{suppliers.map(name=><option key={name} value={name}>{name}</option>)}</select></label>
            <label className="text-xs text-white/60">Received from<input type="date" value={fromDate} max={toDate || undefined} onChange={e=>setFromDate(e.target.value)} className={inputClass}/></label>
            <label className="text-xs text-white/60">Received to<input type="date" value={toDate} min={fromDate || undefined} onChange={e=>setToDate(e.target.value)} className={inputClass}/></label>
          </div>
          <div className="mt-4 grid grid-cols-2 gap-3 sm:grid-cols-4">
            {[["Matching receipts", String(visibleReceipts.length)], ["Units received", String(receivedUnits)], ["Units remaining", String(remainingUnits)], ["Landed value", money(visibleLandedTotal)]].map(([label,value])=><div key={label} className="rounded-xl border border-white/10 p-3"><p className="text-xs text-white/45">{label}</p><p className="mt-1 font-semibold">{value}</p></div>)}
          </div>
          <div className="mt-3 flex flex-wrap items-center gap-3">
            <button type="button" onClick={exportReceipts} disabled={loading || Boolean(error) || !visibleReceipts.length} className="min-h-10 rounded-full border border-[#c9a96e]/40 px-4 text-xs text-[#e3ca96] disabled:opacity-40">Export receipts CSV</button>
            <button type="button" onClick={()=>{setReceiptSearch("");setSupplierFilter("");setFromDate("");setToDate("")}} className="min-h-10 text-xs text-white/60 hover:text-white">Clear filters</button>
            <Link href="/admin/inventory-adjustments" className="text-xs text-[#e3ca96] hover:underline">Supplier returns &amp; write-offs</Link><Link href="/admin/suppliers" className="text-xs text-[#e3ca96] hover:underline">Supplier contacts</Link>
          </div>
          <p className="mt-2 text-xs text-white/40">Totals and filters apply to the latest 100 loaded receipts, not all-time procurement. Remaining units reflect current batch quantities.</p>
        </div>
        <div className="divide-y divide-white/[0.06]">
          {visibleReceipts.map(receipt=>{
            const receiptItems=items.filter(item=>item.receipt_id===receipt.id)
            const isOpen=expanded===receipt.id
            return <article key={receipt.id}>
              <button type="button" onClick={()=>setExpanded(isOpen?null:receipt.id)} className="flex w-full flex-wrap items-center justify-between gap-3 px-5 py-4 text-left hover:bg-white/[0.025]">
                <span className="min-w-0"><span className="block text-sm font-medium">{receipt.supplier_name} {receipt.invoice_number ? `· ${receipt.invoice_number}` : ""}</span><span className="mt-1 block text-xs text-white/40">{receipt.received_on} · {receiptItems.length} product lines · {receipt.id.slice(0,8).toUpperCase()}</span></span>
                <span className="flex items-center gap-4"><span className="text-right"><span className="block text-sm font-semibold">{money(receipt.landed_total_paise)}</span><span className="block text-[10px] text-white/35">Landed total</span></span><span className="text-xs text-[#e3ca96]">{isOpen?"Hide":"Details"}</span></span>
              </button>
              {isOpen && <div className="border-t border-white/[0.06] bg-black/20 px-5 py-4">
                <div className="mb-3 flex flex-wrap gap-4 text-xs text-white/45"><span>Goods {money(receipt.goods_subtotal_paise)}</span><span>Freight {money(receipt.freight_paise)}</span><span>Other {money(receipt.other_costs_paise)}</span></div>
                <div className="space-y-2">{receiptItems.map(item=><div key={item.id} className="grid gap-2 rounded-lg border border-white/[0.07] p-3 text-xs sm:grid-cols-[minmax(0,1fr)_auto_auto_auto] sm:items-center"><span className="font-medium">{item.product_name}{item.supplier_sku? <span className="ml-2 text-white/35">SKU {item.supplier_sku}</span>:null}</span><span className="text-white/55">{item.quantity_received} received</span><span className="text-white/55">{item.quantity_remaining} remaining</span><span className="text-right text-[#e3ca96]">{money(item.landed_unit_cost_paise)} / unit</span></div>)}</div>
              </div>}
            </article>
          })}
          {!visibleReceipts.length && <p className="p-10 text-center text-sm text-white/40">{receipts.length ? "No receipts match these filters." : "No supplier receipts have been recorded yet."}</p>}
        </div>
      </section>
      <div className="mt-5 rounded-xl border border-amber-300/15 bg-amber-300/[0.035] p-4 text-xs leading-5 text-amber-100/75">FIFO allocations are recorded against individual receipt batches. Existing stock without receipt history is treated as opening balance and uses the current weighted-average cost. The finance report identifies any quantities that still have no cost record.</div>
    </div>
  </main>
}
