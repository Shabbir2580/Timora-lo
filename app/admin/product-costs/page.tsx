"use client"

import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, History, Package, RefreshCw, Save, ShieldCheck } from "lucide-react"
import { createClient } from "@/lib/supabase/client"
import { downloadCsv } from "@/lib/download-csv"

type Product = { id: string; name: string; slug: string; category: string; price: number; is_active: boolean }
type Cost = { product_id: string; unit_cost_paise: number; supplier_name: string | null; supplier_sku: string | null; updated_at: string }
type HistoryRow = { id: string; product_id: string; previous_unit_cost_paise: number | null; new_unit_cost_paise: number; previous_supplier_name: string | null; new_supplier_name: string | null; note: string; created_at: string }

const money = (paise: number) => new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 2 }).format(Number(paise || 0) / 100)
const inputClass = "mt-1.5 w-full rounded-xl border border-white/10 bg-[#11120f] px-3 py-2.5 text-sm text-white outline-none focus:border-[#c9a96e]"

export default function ProductCostsPage() {
  const router = useRouter()
  const [checking, setChecking] = useState(true)
  const [authorized, setAuthorized] = useState(false)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [products, setProducts] = useState<Product[]>([])
  const [costs, setCosts] = useState<Cost[]>([])
  const [history, setHistory] = useState<HistoryRow[]>([])
  const [selectedId, setSelectedId] = useState("")
  const [costRupees, setCostRupees] = useState("")
  const [supplier, setSupplier] = useState("")
  const [supplierSku, setSupplierSku] = useState("")
  const [reason, setReason] = useState("")
  const [search, setSearch] = useState("")
  const [costFilter, setCostFilter] = useState("all")
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")

  const load = useCallback(async () => {
    setLoading(true)
    setError("")
    try {
      const supabase = createClient()
      const [productResult, costResult, historyResult] = await Promise.all([
        supabase.from("products").select("id,name,slug,category,price,is_active").order("name", { ascending: true }),
        supabase.from("product_costs").select("product_id,unit_cost_paise,supplier_name,supplier_sku,updated_at"),
        supabase.from("product_cost_history").select("id,product_id,previous_unit_cost_paise,new_unit_cost_paise,previous_supplier_name,new_supplier_name,note,created_at").order("created_at", { ascending: false }).limit(100),
      ])
      if (productResult.error) throw productResult.error
      if (costResult.error) throw costResult.error
      if (historyResult.error) throw historyResult.error
      setProducts((productResult.data ?? []) as Product[])
      setCosts((costResult.data ?? []) as Cost[])
      setHistory((historyResult.data ?? []) as HistoryRow[])
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not load product acquisition costs.")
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
        if (authError || !user) { router.replace("/login?next=%2Fadmin%2Fproduct-costs"); return }
        const { data: staff, error: staffError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
        if (staffError) throw staffError
        if (staff?.role !== "admin") { router.replace("/admin"); return }
        if (active) setAuthorized(true)
        if (active) await load()
      } catch (e) {
        if (active) setError(e instanceof Error ? e.message : "Could not verify administrator access.")
      } finally {
        if (active) setChecking(false)
      }
    }
    void verify()
    return () => { active = false }
  }, [router, load])

  const costByProduct = useMemo(() => new Map(costs.map(cost => [cost.product_id, cost])), [costs])
  const selected = products.find(product => product.id === selectedId) ?? null
  const visibleProducts = products.filter(product => {
    const term = search.trim().toLowerCase()
    const cost = costByProduct.get(product.id)
    const matchesTerm = !term || [product.name, product.category, product.slug, cost?.supplier_name, cost?.supplier_sku].join(" ").toLowerCase().includes(term)
    const sellingPaise = Math.round(Number(product.price) * 100)
    const matchesCost = costFilter === "all" || (costFilter === "missing" && !cost)
      || (costFilter === "below-cost" && !!cost && sellingPaise < Number(cost.unit_cost_paise))
      || (costFilter === "recorded" && !!cost)
    return matchesTerm && matchesCost
  })
  const selectedHistory = history.filter(row => row.product_id === selectedId)

  function exportCosts() {
    if (!authorized || loading || error || !visibleProducts.length) return
    downloadCsv("timora-product-costs.csv", [
      ["Product", "Slug", "Supplier", "Supplier SKU", "Selling price INR", "Purchase cost INR", "Unit price less purchase cost INR", "Status"],
      ...visibleProducts.map(product => {
        const cost = costByProduct.get(product.id)
        const price = Math.round(Number(product.price) * 100)
        return [product.name, product.slug, cost?.supplier_name ?? "", cost?.supplier_sku ?? "", price / 100,
          cost ? Number(cost.unit_cost_paise) / 100 : "", cost ? (price - Number(cost.unit_cost_paise)) / 100 : "", product.is_active ? "Active" : "Inactive"]
      }),
    ])
  }

  function editCost(product: Product) {
    const cost = costByProduct.get(product.id)
    setSelectedId(product.id)
    setCostRupees(cost ? (cost.unit_cost_paise / 100).toFixed(2) : "")
    setSupplier(cost?.supplier_name ?? "")
    setSupplierSku(cost?.supplier_sku ?? "")
    setReason("")
    setError("")
    setNotice("")
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!authorized || saving) return
    if (!selected) return
    const rupees = Number(costRupees)
    if (!Number.isFinite(rupees) || rupees <= 0 || !Number.isSafeInteger(Math.round(rupees * 100))) {
      setError("Enter a valid purchase cost greater than zero.")
      return
    }
    if (reason.trim().length < 5) {
      setError("Explain why this cost record is being added or changed (at least 5 characters).")
      return
    }
    setSaving(true)
    setError("")
    setNotice("")
    try {
      const supabase = createClient()
      const { error: rpcError } = await supabase.rpc("admin_set_product_cost", {
        p_product_id: selected.id,
        p_unit_cost_paise: Math.round(rupees * 100),
        p_supplier_name: supplier.trim() || null,
        p_supplier_sku: supplierSku.trim() || null,
        p_note: reason.trim(),
      })
      if (rpcError) throw rpcError
      setNotice("Purchase cost and audit history saved. New orders will use this cost snapshot.")
      setReason("")
      await load()
      setCostRupees((Math.round(rupees * 100) / 100).toFixed(2))
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not save purchase cost.")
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
        <div><p className="text-xs font-semibold uppercase tracking-[0.25em] text-[#c9a96e]">Finance controls</p><h1 className="mt-2 text-3xl font-semibold">Product purchase costs</h1><p className="mt-2 max-w-2xl text-sm leading-6 text-white/45">Record what Timora pays suppliers per unit. Costs are private to administrators and are snapshotted onto new order items.</p></div>
        <button onClick={() => void load()} disabled={loading} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-4 text-sm text-white/70 disabled:opacity-50"><RefreshCw className={`size-4 ${loading ? "animate-spin" : ""}`}/> Refresh</button>
      </header>
      <div className="mt-6 grid gap-4 sm:grid-cols-3">
        <div className="rounded-2xl border border-white/10 bg-white/[0.025] p-5"><p className="text-xs text-white/40">Products in catalogue</p><p className="mt-2 text-2xl font-semibold">{products.length}</p></div>
        <div className="rounded-2xl border border-white/10 bg-white/[0.025] p-5"><p className="text-xs text-white/40">Products with purchase cost</p><p className="mt-2 text-2xl font-semibold">{costs.length}</p></div>
        <div className="rounded-2xl border border-white/10 bg-white/[0.025] p-5"><p className="text-xs text-white/40">Missing cost records</p><p className="mt-2 text-2xl font-semibold">{Math.max(0, products.length - costs.length)}</p></div>
      </div>
      {error && <p role="alert" className="mt-5 rounded-xl border border-red-300/20 bg-red-300/5 p-4 text-sm text-red-200">{error}</p>}
      {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-300/20 bg-emerald-300/5 p-4 text-sm text-emerald-200">{notice}</p>}
      <div className="mt-6 grid gap-5 xl:grid-cols-[1.05fr_.95fr]">
        <section className="overflow-hidden rounded-2xl border border-white/10 bg-white/[0.02]">
          <div className="border-b border-white/10 p-4"><div className="flex items-center gap-2"><Package className="size-4 text-[#c9a96e]"/><h2 className="font-semibold">Catalogue</h2></div><input value={search} onChange={e=>setSearch(e.target.value)} placeholder="Search products, suppliers or SKUs…" aria-label="Search products, suppliers or SKUs" className={inputClass}/><div className="mt-3 flex flex-wrap items-center gap-2"><select aria-label="Filter purchase cost" value={costFilter} onChange={e=>setCostFilter(e.target.value)} className="min-h-10 rounded-lg border border-white/10 bg-[#11120f] px-2 text-xs"><option value="all">All costs</option><option value="missing">Missing cost</option><option value="recorded">Cost recorded</option><option value="below-cost">Selling below cost</option></select><button type="button" onClick={exportCosts} disabled={loading || Boolean(error) || !visibleProducts.length} className="min-h-10 rounded-full border border-[#c9a96e]/40 px-3 text-xs text-[#e3ca96] disabled:opacity-40">Export filtered costs</button></div></div>
          <div className="max-h-[680px] overflow-y-auto divide-y divide-white/[0.06]">
            {visibleProducts.map(product => {
              const cost = costByProduct.get(product.id)
              return <button type="button" key={product.id} onClick={() => editCost(product)} className={`flex w-full items-center justify-between gap-4 px-4 py-4 text-left transition hover:bg-white/[0.035] ${selectedId === product.id ? "bg-[#c9a96e]/[0.07]" : ""}`}>
                <span className="min-w-0"><span className="block truncate text-sm font-medium">{product.name}</span><span className="mt-1 block text-xs text-white/40">{product.category} · Selling {money(Math.round(Number(product.price) * 100))} · {product.is_active ? "Active" : "Inactive"}</span></span>
                <span className="shrink-0 text-right"><span className="block text-sm">{cost ? money(cost.unit_cost_paise) : "Not set"}</span><span className="mt-1 block text-[10px] text-white/35">{cost ? "Purchase cost" : "Cost missing"}</span>{cost && <span className={`mt-1 block text-[10px] ${Math.round(Number(product.price)*100) < Number(cost.unit_cost_paise) ? "text-red-300" : "text-[#e3ca96]"}`}>Price less cost: {money(Math.round(Number(product.price)*100) - Number(cost.unit_cost_paise))}</span>}</span>
              </button>
            })}
            {!visibleProducts.length && <p className="p-8 text-center text-sm text-white/40">No matching products.</p>}
          </div>
        </section>
        <section className="space-y-5">
          <div className="rounded-2xl border border-[#c9a96e]/20 bg-[#15140f] p-5 sm:p-6">
            <h2 className="font-semibold">Record supplier cost</h2>
            {selected ? <><p className="mt-1 text-xs text-white/45">{selected.name} · Selling price {money(Math.round(Number(selected.price) * 100))}</p>
              <form onSubmit={save} className="mt-4 space-y-3">
                <label className="block text-xs text-white/60">Purchase cost per unit (INR)<input required type="number" min="0.01" step="0.01" value={costRupees} onChange={e=>setCostRupees(e.target.value)} className={inputClass} placeholder="e.g. 4200.00"/></label>
                <label className="block text-xs text-white/60">Supplier name (optional)<input maxLength={120} value={supplier} onChange={e=>setSupplier(e.target.value)} className={inputClass} placeholder="Wholesaler / authorized supplier"/></label>
                <label className="block text-xs text-white/60">Supplier SKU / invoice reference (optional)<input maxLength={100} value={supplierSku} onChange={e=>setSupplierSku(e.target.value)} className={inputClass} placeholder="Supplier item code"/></label>
                <label className="block text-xs text-white/60">Reason / source of cost (required)<textarea required minLength={5} maxLength={500} rows={3} value={reason} onChange={e=>setReason(e.target.value)} className={inputClass} placeholder="e.g. Supplier invoice dated 3 Dec 2026"/></label>
                <button disabled={saving} className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-full bg-[#c9a96e] px-5 text-sm font-semibold text-[#17130c] disabled:opacity-50"><Save className="size-4"/>{saving ? "Saving…" : "Save purchase cost"}</button>
              </form>
            </> : <p className="mt-3 rounded-xl border border-dashed border-white/10 p-5 text-sm text-white/40">Choose a product from the catalogue to record its current supplier cost.</p>}
          </div>
          <div className="rounded-2xl border border-white/10 bg-white/[0.02] p-5">
            <div className="flex items-center gap-2"><History className="size-4 text-[#c9a96e]"/><h2 className="font-semibold">Cost change history</h2></div>
            {!selectedId ? <p className="mt-3 text-xs text-white/40">Select a product to view its cost history.</p> : selectedHistory.length ? <div className="mt-4 space-y-3">{selectedHistory.map(row=><article key={row.id} className="rounded-xl border border-white/10 p-3"><div className="flex items-start justify-between gap-3"><p className="text-sm font-medium">{money(row.previous_unit_cost_paise ?? 0)} → {money(row.new_unit_cost_paise)}</p><time className="text-[10px] text-white/35">{new Date(row.created_at).toLocaleString("en-IN")}</time></div><p className="mt-2 text-xs text-white/45">{row.note}</p><p className="mt-1 text-[11px] text-white/35">{row.previous_supplier_name || "No previous supplier"} → {row.new_supplier_name || "No supplier entered"}</p></article>)}</div> : <p className="mt-3 text-xs text-white/40">No cost changes recorded for this product yet.</p>}
          </div>
        </section>
      </div>
      <div className="mt-6 flex items-start gap-3 rounded-xl border border-amber-300/15 bg-amber-300/[0.035] p-4 text-xs leading-5 text-amber-100/80"><ShieldCheck className="mt-0.5 size-4 shrink-0"/>Historical orders placed before a product cost was recorded will remain uncosted. New orders receive a purchase-cost snapshot. Supplier freight, packaging, payment fees and return restocking are separate costs and are not included in this unit cost.</div>
    </div>
  </main>
}
