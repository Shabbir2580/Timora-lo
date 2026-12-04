"use client"

import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, Download, LoaderCircle, Plus, RefreshCw, ShieldCheck, Wallet } from "lucide-react"
import { createClient } from "@/lib/supabase/client"

type Role = "admin" | "employee"
type OrderFinanceRow = {
  id: string
  total_paise: number
  order_status: string
  payment_status: string
  payment_provider: string | null
  payment_verified_at: string | null
  cod_collected_at: string | null
}
type Expense = {
  id: string
  category: string
  amount_paise: number
  incurred_on: string
  description: string | null
  reference_code: string | null
  created_at: string
}
type OrderCostSummary = { order_id: string; total_units: number; costed_units: number; uncosted_units: number; cost_of_goods_paise: number }
type ReturnFinanceRow = {
  id: string
  order_id: string
  status: string
  refund_amount_paise: number | null
  refunded_at: string | null
  refund_reference: string | null
  refund_gateway_refund_id: string | null
  refund_gateway_status: string | null
  refund_requested_amount_paise: number | null
}
type ReturnInventoryRow = { id: string; disposition: string | null; inspected_quantity: number | null; unit_cost_paise: number | null; inspected_at: string | null; quarantine_released_quantity: number; quarantine_released_at: string | null }
type QuarantineReleaseRow = { id: string; quantity: number; unit_cost_paise: number; released_at: string }
type InventoryAdjustmentRow = {
  id: string
  adjustment_type: "supplier_return" | "damaged_writeoff"
  supplier_name: string | null
  credit_reference: string | null
  credit_amount_paise: number | null
  reason: string
  total_cost_paise: number
  posted_at: string
}
const money = (paise: number) => new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 2 }).format(paise / 100)
const localDate = (date: Date) => {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, "0")
  const day = String(date.getDate()).padStart(2, "0")
  return `${year}-${month}-${day}`
}
const today = () => localDate(new Date())
const startOfMonth = () => { const d = new Date(); d.setDate(1); return localDate(d) }
const friendlyError = (error: unknown) => error && typeof error === "object" && "message" in error ? String((error as { message: unknown }).message) : "Something went wrong."

export default function FinanceReportsPage() {
  const router = useRouter()
  const [role, setRole] = useState<Role | null>(null)
  const [userId, setUserId] = useState("")
  const [canViewSales, setCanViewSales] = useState(false)
  const [canViewProfit, setCanViewProfit] = useState(false)
  const [checking, setChecking] = useState(true)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [orders, setOrders] = useState<OrderFinanceRow[]>([])
  const [expenses, setExpenses] = useState<Expense[]>([])
  const [returnRows, setReturnRows] = useState<ReturnFinanceRow[]>([])
  const [inventoryAdjustments, setInventoryAdjustments] = useState<InventoryAdjustmentRow[]>([])
  const [returnInventory, setReturnInventory] = useState<ReturnInventoryRow[]>([])
  const [quarantineReleases, setQuarantineReleases] = useState<QuarantineReleaseRow[]>([])
  const [costSummaries, setCostSummaries] = useState<OrderCostSummary[]>([])
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")
  const [fromDate, setFromDate] = useState(startOfMonth)
  const [toDate, setToDate] = useState(today)
  const [category, setCategory] = useState("Marketing")
  const [amount, setAmount] = useState("")
  const [incurredOn, setIncurredOn] = useState(today)
  const [description, setDescription] = useState("")
  const [referenceCode, setReferenceCode] = useState("")

  const isAdmin = role === "admin"
  const canReadSales = isAdmin || canViewSales
  const canReadExpenses = isAdmin || canViewProfit

  const loadReports = useCallback(async () => {
    if (!canReadSales) return
    setLoading(true)
    setError("")
    try {
      const supabase = createClient()
      // Page through all matching rows instead of silently truncating reports at
      // the PostgREST response cap.
      const pageSize = 500
      const orderRows: OrderFinanceRow[] = []
      for (let offset = 0; ; offset += pageSize) {
        const { data, error: orderError } = await supabase
          .from("orders")
          .select("total_paise,order_status,payment_status,payment_provider,payment_verified_at,cod_collected_at,created_at,id")
          .eq("payment_status", "paid")
          .order("created_at", { ascending: true })
          .order("id", { ascending: true })
          .range(offset, offset + pageSize - 1)
        if (orderError) throw orderError
        const page = (data ?? []) as OrderFinanceRow[]
        orderRows.push(...page)
        if (page.length < pageSize) break
      }
      setOrders(orderRows)

      // Refunds are cash outflows and must be reported separately from the
      // original paid order. Only confirmed refund records count as processed.
      const returnFinanceRows: ReturnFinanceRow[] = []
      for (let offset = 0; ; offset += pageSize) {
        const { data, error: returnError } = await supabase
          .from("return_requests")
          .select("id,order_id,status,refund_amount_paise,refunded_at,refund_reference,refund_gateway_refund_id,refund_gateway_status,refund_requested_amount_paise")
          .order("created_at", { ascending: true })
          .order("id", { ascending: true })
          .range(offset, offset + pageSize - 1)
        if (returnError) throw returnError
        const page = (data ?? []) as ReturnFinanceRow[]
        returnFinanceRows.push(...page)
        if (page.length < pageSize) break
      }
      setReturnRows(returnFinanceRows)

      if (canReadExpenses) {
        const returnInventoryRows: ReturnInventoryRow[] = []
        for (let offset = 0; ; offset += pageSize) {
          const { data, error: returnItemsError } = await supabase
            .from("return_request_items")
            .select("id,disposition,inspected_quantity,unit_cost_paise,inspected_at,quarantine_released_quantity,quarantine_released_at")
            .order("created_at", { ascending: true })
            .order("id", { ascending: true })
            .range(offset, offset + pageSize - 1)
          if (returnItemsError) throw returnItemsError
          const page = (data ?? []) as ReturnInventoryRow[]
          returnInventoryRows.push(...page)
          if (page.length < pageSize) break
        }
        setReturnInventory(returnInventoryRows)
        const quarantineReleaseRows: QuarantineReleaseRow[] = []
        for (let offset = 0; ; offset += pageSize) {
          const { data, error: releaseError } = await supabase
            .from("return_quarantine_releases")
            .select("id,quantity,unit_cost_paise,released_at")
            .order("released_at", { ascending: true })
            .order("id", { ascending: true })
            .range(offset, offset + pageSize - 1)
          if (releaseError) throw releaseError
          const page = (data ?? []) as QuarantineReleaseRow[]
          quarantineReleaseRows.push(...page)
          if (page.length < pageSize) break
        }
        setQuarantineReleases(quarantineReleaseRows)
        const adjustmentRows: InventoryAdjustmentRow[] = []
        for (let offset = 0; ; offset += pageSize) {
          const { data, error: adjustmentError } = await supabase
            .from("inventory_adjustments")
            .select("id,adjustment_type,supplier_name,credit_reference,credit_amount_paise,reason,total_cost_paise,posted_at")
            .order("posted_at", { ascending: true })
            .order("id", { ascending: true })
            .range(offset, offset + pageSize - 1)
          if (adjustmentError) throw adjustmentError
          const page = (data ?? []) as InventoryAdjustmentRow[]
          adjustmentRows.push(...page)
          if (page.length < pageSize) break
        }
        setInventoryAdjustments(adjustmentRows)
        const expenseRows: Expense[] = []
        for (let offset = 0; ; offset += pageSize) {
          const { data, error: expenseError } = await supabase
            .from("business_expenses")
            .select("*")
            .order("incurred_on", { ascending: false })
            .order("id", { ascending: true })
            .range(offset, offset + pageSize - 1)
          if (expenseError) throw expenseError
          const page = (data ?? []) as Expense[]
          expenseRows.push(...page)
          if (page.length < pageSize) break
        }
        setExpenses(expenseRows)

        const costSummaryRows: OrderCostSummary[] = []
        for (let offset = 0; offset < orderRows.length; offset += pageSize) {
          const orderIds = orderRows.slice(offset, offset + pageSize).map(order => order.id)
          const { data, error: costError } = await supabase.rpc("get_finance_order_cost_summary", {
            p_order_ids: orderIds,
          })
          if (costError) throw costError
          costSummaryRows.push(...((data ?? []) as OrderCostSummary[]))
        }
        setCostSummaries(costSummaryRows)
      } else {
        setExpenses([])
        setInventoryAdjustments([])
        setReturnInventory([])
        setQuarantineReleases([])
        setCostSummaries([])
      }
    } catch (err) {
      setError(`Could not load finance reports. Confirm the business growth migration and financial permissions. ${friendlyError(err)}`)
    } finally {
      setLoading(false)
    }
  }, [canReadSales, canReadExpenses])

  useEffect(() => {
    let active = true
    async function verify() {
      try {
        const supabase = createClient()
        const { data: { user }, error: authError } = await supabase.auth.getUser()
        if (authError || !user) {
          router.replace("/login?next=%2Fadmin%2Ffinance")
          return
        }
        const { data: staff, error: roleError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
        if (roleError) throw roleError
        if (!staff || !["admin", "employee"].includes(staff.role)) {
          router.replace("/")
          return
        }
        let sales = staff.role === "admin"
        let profit = staff.role === "admin"
        if (staff.role === "employee") {
          const { data, error: permissionError } = await supabase.from("staff_permissions").select("view_sales_analytics,view_profit_analytics").eq("user_id", user.id).maybeSingle()
          if (permissionError) throw permissionError
          sales = Boolean(data?.view_sales_analytics)
          profit = Boolean(data?.view_profit_analytics)
        }
        if (!sales) {
          router.replace("/")
          return
        }
        if (!active) return
        setRole(staff.role as Role)
        setUserId(user.id)
        setCanViewSales(sales)
        setCanViewProfit(profit)
      } catch (err) {
        if (active) setError(`Could not verify finance access: ${friendlyError(err)}`)
      } finally {
        if (active) setChecking(false)
      }
    }
    void verify()
    return () => { active = false }
  }, [router])

  useEffect(() => {
    if (role && canReadSales) void loadReports()
  }, [role, canReadSales, canReadExpenses, loadReports])

  const eligibleOrders = useMemo(() => orders.filter((order) => {
    if (order.order_status === "cancelled") return false
    const collectedAt = order.payment_provider === "cod" ? order.cod_collected_at : order.payment_verified_at
    if (!collectedAt) return false
    const date = localDate(new Date(collectedAt))
    return date >= fromDate && date <= toDate
  }), [orders, fromDate, toDate])
  const collectedPaise = eligibleOrders.reduce((sum, order) => sum + Number(order.total_paise || 0), 0)
  const eligibleOrderIds = new Set(eligibleOrders.map(order => order.id))
  const eligibleCostSummaries = costSummaries.filter(item => eligibleOrderIds.has(item.order_id))
  const costOfGoodsPaise = eligibleCostSummaries.reduce((sum, item) => sum + Number(item.cost_of_goods_paise || 0), 0)
  const costedUnits = eligibleCostSummaries.reduce((sum, item) => sum + Number(item.costed_units || 0), 0)
  const uncostedUnits = eligibleCostSummaries.reduce((sum, item) => sum + Number(item.uncosted_units || 0), 0)
  const eligibleExpenses = expenses.filter((expense) => expense.incurred_on >= fromDate && expense.incurred_on <= toDate)
  const expensePaise = eligibleExpenses.reduce((sum, expense) => sum + Number(expense.amount_paise || 0), 0)
  const eligibleInventoryAdjustments = inventoryAdjustments.filter((item) => {
    const date = localDate(new Date(item.posted_at))
    return date >= fromDate && date <= toDate
  })
  const supplierCreditPaise = eligibleInventoryAdjustments
    .filter(item => item.adjustment_type === "supplier_return")
    .reduce((sum, item) => sum + Number(item.credit_amount_paise || 0), 0)
  const supplierReturnCostPaise = eligibleInventoryAdjustments
    .filter(item => item.adjustment_type === "supplier_return")
    .reduce((sum, item) => sum + Number(item.total_cost_paise || 0), 0)
  const inventoryWriteoffPaise = eligibleInventoryAdjustments
    .filter(item => item.adjustment_type === "damaged_writeoff")
    .reduce((sum, item) => sum + Number(item.total_cost_paise || 0), 0)
  const inspectedInPeriod = returnInventory.filter(item => item.inspected_at && localDate(new Date(item.inspected_at)) >= fromDate && localDate(new Date(item.inspected_at)) <= toDate)
  const returnedStockRestockedPaise = inspectedInPeriod.filter(item => item.disposition === "restock").reduce((sum,item) => sum + Number(item.inspected_quantity || 0) * Number(item.unit_cost_paise || 0),0)
  const damagedCustomerReturnPaise = inspectedInPeriod.filter(item => item.disposition === "damaged").reduce((sum,item) => sum + Number(item.inspected_quantity || 0) * Number(item.unit_cost_paise || 0),0)
  const quarantineReleasePaise = quarantineReleases.filter(item => localDate(new Date(item.released_at)) >= fromDate && localDate(new Date(item.released_at)) <= toDate).reduce((sum,item) => sum + Number(item.quantity || 0) * Number(item.unit_cost_paise || 0),0)
  const currentQuarantinePaise = returnInventory.filter(item => item.disposition === "quarantine").reduce((sum,item) => sum + Math.max(0,Number(item.inspected_quantity || 0)-Number(item.quarantine_released_quantity || 0)) * Number(item.unit_cost_paise || 0),0)
  const processedRefunds = returnRows.filter((row) => row.status === "refunded" && row.refunded_at && localDate(new Date(row.refunded_at)) >= fromDate && localDate(new Date(row.refunded_at)) <= toDate)
  const refundPaise = processedRefunds.reduce((sum, row) => sum + Number(row.refund_amount_paise || 0), 0)
  const estimatedContributionPaise = collectedPaise - refundPaise - costOfGoodsPaise
  const pendingGatewayRefunds = returnRows.filter((row) => row.status === "refund_pending" && row.refund_gateway_status === "pending")
  const pendingGatewayRefundPaise = pendingGatewayRefunds.reduce((sum, row) => sum + Number(row.refund_requested_amount_paise || 0), 0)
  const failedGatewayRefunds = returnRows.filter((row) => row.status === "refund_pending" && row.refund_gateway_status === "failed")
  const failedGatewayRefundPaise = failedGatewayRefunds.reduce((sum, row) => sum + Number(row.refund_requested_amount_paise || 0), 0)
  const refundRequestsAwaitingAmount = returnRows.filter((row) => row.status === "refund_pending" && !row.refund_requested_amount_paise).length

  async function addExpense(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!isAdmin) return
    const rupees = Number(amount)
    if (!Number.isFinite(rupees) || rupees <= 0 || !Number.isFinite(rupees * 100)) {
      setError("Enter a valid expense amount greater than zero.")
      return
    }
    setSaving(true)
    setError("")
    setNotice("")
    try {
      const supabase = createClient()
      const { error: insertError } = await supabase.from("business_expenses").insert({
        category: category.trim(),
        amount_paise: Math.round(rupees * 100),
        incurred_on: incurredOn,
        description: description.trim() || null,
        reference_code: referenceCode.trim() || null,
        recorded_by: userId,
      })
      if (insertError) throw insertError
      setAmount("")
      setDescription("")
      setReferenceCode("")
      setNotice("Expense recorded.")
      await loadReports()
    } catch (err) {
      setError(`Could not record expense: ${friendlyError(err)}`)
    } finally {
      setSaving(false)
    }
  }

  function exportCsv() {
    const header = ["Date", "Category", "Amount INR", "Description", "Reference"]
    const rows = eligibleExpenses.map((item) => [item.incurred_on, item.category, (Number(item.amount_paise) / 100).toFixed(2), item.description ?? "", item.reference_code ?? ""])
    const escape = (value: unknown) => {
      const raw = String(value ?? "")
      return /[",\n\r]/.test(raw) ? `"${raw.replace(/"/g, '""')}"` : raw
    }
    const csv = [header, ...rows].map((row) => row.map(escape).join(",")).join("\r\n")
    const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" })
    const url = URL.createObjectURL(blob)
    const link = document.createElement("a")
    link.href = url
    link.download = `timora-expenses-${fromDate}-to-${toDate}.csv`
    link.click()
    URL.revokeObjectURL(url)
  }

  function exportRefundsCsv() {
    const header = ["Refund date", "Return request", "Order", "Amount INR", "Gateway status", "Refund reference"]
    const rows = processedRefunds.map((item) => [
      item.refunded_at ? localDate(new Date(item.refunded_at)) : "",
      item.id,
      item.order_id,
      (Number(item.refund_amount_paise || 0) / 100).toFixed(2),
      item.refund_gateway_status || "manual / bank transfer",
      item.refund_reference || item.refund_gateway_refund_id || "",
    ])
    const escape = (value: unknown) => {
      const raw = String(value ?? "")
      return /[",\n\r]/.test(raw) ? `"${raw.replace(/"/g, '""')}"` : raw
    }
    const csv = [header, ...rows].map((row) => row.map(escape).join(",")).join("\r\n")
    const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" })
    const url = URL.createObjectURL(blob)
    const link = document.createElement("a")
    link.href = url
    link.download = `timora-refunds-${fromDate}-to-${toDate}.csv`
    link.click()
    URL.revokeObjectURL(url)
  }

  if (checking) return <main className="grid min-h-screen place-items-center bg-[#090a0b] text-[#d9b65d]"><LoaderCircle className="size-6 animate-spin" /><span className="sr-only">Checking finance permissions</span></main>
  if (!role || !canReadSales) return <main className="grid min-h-screen place-items-center bg-[#090a0b] px-5 text-white"><div className="max-w-md text-center"><ShieldCheck className="mx-auto size-9 text-[#d9b65d]" /><h1 className="mt-3 text-xl font-semibold">Finance access unavailable</h1><p className="mt-2 text-sm text-white/55">{error || "An administrator must grant sales analytics access."}</p><Link href="/" className="mt-4 inline-block text-sm text-[#e4c878]">Return to store</Link></div></main>

  return <main className="min-h-screen bg-[#090a0b] text-[#f6f5f0]">
    <header className="sticky top-0 z-20 border-b border-[#d9b65d]/15 bg-[#090a0b]/95 backdrop-blur"><div className="mx-auto flex max-w-7xl items-center justify-between gap-3 px-4 py-4 sm:px-6"><div className="flex items-center gap-3"><Link href="/admin" className="grid size-10 place-items-center rounded-full border border-white/10" aria-label="Back to dashboard"><ArrowLeft className="size-4" /></Link><div><p className="text-lg font-semibold tracking-[0.18em]">TIMORA<span className="text-[#d9b65d]">.</span></p><p className="text-[10px] uppercase tracking-[0.2em] text-white/45">Business Console · Finance</p></div></div><button type="button" onClick={() => void loadReports()} disabled={loading} className="inline-flex min-h-10 items-center gap-2 rounded-full border border-white/10 px-3 text-xs text-white/70"><RefreshCw className={`size-4 ${loading ? "animate-spin" : ""}`} />Refresh</button></div></header>
    <div className="mx-auto max-w-7xl px-4 py-8 sm:px-6 sm:py-10">
      <div className="mb-7 flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between"><div><div className="mb-3 inline-flex items-center gap-2 rounded-full border border-[#d9b65d]/25 bg-[#d9b65d]/5 px-3 py-1.5 text-xs text-[#e4cc8d]"><Wallet className="size-4" />Financial reports</div><h1 className="text-3xl font-semibold sm:text-4xl">Collections & <span className="text-[#d9b65d]">expenses</span></h1><p className="mt-2 max-w-2xl text-sm leading-6 text-white/50">Collections use verified payment timestamps; placed orders and unpaid COD requests are not counted as collected revenue.</p></div><div className="grid grid-cols-2 gap-2"><label className="text-[11px] text-white/45">From<input type="date" value={fromDate} max={toDate} onChange={(e) => setFromDate(e.target.value)} className="mt-1 min-h-10 w-full rounded-lg border border-white/10 bg-[#111] px-2 text-xs text-white" /></label><label className="text-[11px] text-white/45">To<input type="date" value={toDate} min={fromDate} max={today()} onChange={(e) => setToDate(e.target.value)} className="mt-1 min-h-10 w-full rounded-lg border border-white/10 bg-[#111] px-2 text-xs text-white" /></label></div></div>
      {error && <div role="alert" className="mb-5 rounded-xl border border-red-400/25 bg-red-400/10 p-4 text-sm text-red-200">{error}</div>}
      {notice && <div role="status" className="mb-5 rounded-xl border border-emerald-400/25 bg-emerald-400/10 p-4 text-sm text-emerald-200">{notice}</div>}
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3"><div className="rounded-2xl border border-emerald-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Gross verified collections</p><p className="mt-2 text-2xl font-semibold">{money(collectedPaise)}</p><p className="mt-2 text-[11px] text-white/35">{eligibleOrders.length} paid orders in selected period</p></div><div className="rounded-2xl border border-rose-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Refunds processed</p><p className="mt-2 text-2xl font-semibold">{money(refundPaise)}</p><p className="mt-2 text-[11px] text-white/35">{processedRefunds.length} confirmed refunds in selected period</p></div><div className="rounded-2xl border border-[#d9b65d]/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Net collections after refunds</p><p className="mt-2 text-2xl font-semibold">{money(collectedPaise - refundPaise)}</p><p className="mt-2 text-[11px] text-white/35">Cash collected less refunds processed during this period</p></div>{canReadExpenses && <div className="rounded-2xl border border-sky-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Recorded cost of goods sold</p><p className="mt-2 text-2xl font-semibold">{money(costOfGoodsPaise)}</p><p className="mt-2 text-[11px] leading-5 text-white/35">{costedUnits} units costed · {uncostedUnits} units missing historical cost</p></div>}{canReadExpenses && <div className="rounded-2xl border border-[#d9b65d]/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Contribution after product cost & refunds</p><p className="mt-2 text-2xl font-semibold">{money(estimatedContributionPaise)}</p><p className="mt-2 text-[11px] leading-5 text-white/35">{uncostedUnits > 0 ? "Partial estimate: some order items have no purchase-cost snapshot." : "Before operating expenses, shipping, payment fees and return stock adjustments."}</p></div>}{canReadExpenses && <div className="rounded-2xl border border-orange-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Recorded expenses</p><p className="mt-2 text-2xl font-semibold">{money(expensePaise)}</p><p className="mt-2 text-[11px] text-white/35">{eligibleExpenses.length} expense records</p></div>}{canReadExpenses && <div className="rounded-2xl border border-[#d9b65d]/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Net cash after refunds & recorded expenses</p><p className="mt-2 text-2xl font-semibold">{money(collectedPaise - refundPaise - expensePaise)}</p><p className="mt-2 text-[11px] leading-5 text-amber-100/55">Cash flow is not profit: stock purchases, shipping, payment fees, taxes and return-stock adjustments are recorded separately.</p></div>}</div>
      {canReadExpenses && <section className="mt-5 rounded-2xl border border-white/10 bg-white/[0.02] p-5"><div className="mb-4"><h2 className="font-semibold">Customer-return inventory</h2><p className="mt-1 text-xs leading-5 text-white/40">Inventory movements from inspected returns, separate from cash refunds and supplier adjustments.</p></div><div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4"><div><p className="text-xs text-white/45">Returned stock restocked</p><p className="mt-1 text-xl font-semibold">{money(returnedStockRestockedPaise)}</p><p className="text-[11px] text-white/35">Landed cost of units returned to sellable stock in period</p></div><div><p className="text-xs text-white/45">Damaged customer returns</p><p className="mt-1 text-xl font-semibold">{money(damagedCustomerReturnPaise)}</p><p className="text-[11px] text-white/35">Recorded cost of damaged units from inspections in period</p></div><div><p className="text-xs text-white/45">Quarantine released</p><p className="mt-1 text-xl font-semibold">{money(quarantineReleasePaise)}</p><p className="text-[11px] text-white/35">Cost of quarantined units approved for sale in period</p></div><div><p className="text-xs text-white/45">Currently held in quarantine</p><p className="mt-1 text-xl font-semibold">{money(currentQuarantinePaise)}</p><p className="text-[11px] text-white/35">Current remaining quarantine inventory value</p></div></div></section>}
      {canReadExpenses && <section className="mt-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
        <div className="rounded-2xl border border-violet-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Supplier credit notes recorded</p><p className="mt-2 text-2xl font-semibold">{money(supplierCreditPaise)}</p><p className="mt-2 text-[11px] leading-5 text-white/35">Only the amounts entered against supplier returns. This is not bank-reconciled cash.</p></div>
        <div className="rounded-2xl border border-orange-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Supplier inventory cost returned</p><p className="mt-2 text-2xl font-semibold">{money(supplierReturnCostPaise)}</p><p className="mt-2 text-[11px] text-white/35">Landed cost removed from available inventory.</p></div>
        <div className="rounded-2xl border border-rose-300/15 bg-white/[0.02] p-5"><p className="text-xs text-white/45">Damaged / expired stock write-offs</p><p className="mt-2 text-2xl font-semibold">{money(inventoryWriteoffPaise)}</p><p className="mt-2 text-[11px] text-white/35">Inventory cost removed; not added again to operating expenses.</p></div>
      </section>}
      {canReadExpenses && <section className="mt-5 overflow-hidden rounded-2xl border border-white/10 bg-white/[0.02]">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-white/10 px-5 py-4"><div><h2 className="font-semibold">Inventory adjustment ledger</h2><p className="mt-1 text-xs text-white/40">Supplier returns and damaged/expired write-offs posted in the selected period.</p></div><Link href="/admin/inventory-adjustments" className="text-xs text-[#e3ca96] hover:underline">Manage adjustments</Link></div>
        <div className="overflow-x-auto"><table className="w-full min-w-[760px] text-left text-xs"><thead className="bg-white/[0.03] text-white/45"><tr><th className="px-4 py-3 font-medium">Date</th><th className="px-4 py-3 font-medium">Type</th><th className="px-4 py-3 font-medium">Supplier / reason</th><th className="px-4 py-3 font-medium">Credit reference</th><th className="px-4 py-3 text-right font-medium">Inventory cost</th><th className="px-4 py-3 text-right font-medium">Credit entered</th></tr></thead><tbody className="divide-y divide-white/[0.06]">{eligibleInventoryAdjustments.map(item=><tr key={item.id}><td className="px-4 py-3 text-white/60">{localDate(new Date(item.posted_at))}</td><td className="px-4 py-3">{item.adjustment_type === "supplier_return" ? "Supplier return" : "Write-off"}</td><td className="max-w-[260px] px-4 py-3 text-white/55">{item.supplier_name || item.reason}</td><td className="px-4 py-3 text-white/40">{item.credit_reference || "—"}</td><td className="px-4 py-3 text-right">{money(Number(item.total_cost_paise || 0))}</td><td className="px-4 py-3 text-right">{item.credit_amount_paise === null ? "—" : money(Number(item.credit_amount_paise))}</td></tr>)}{eligibleInventoryAdjustments.length===0 && <tr><td colSpan={6} className="px-4 py-10 text-center text-white/40">No supplier returns or inventory write-offs in this period.</td></tr>}</tbody></table></div>
      </section>}
            <section className="mt-5 rounded-2xl border border-amber-300/15 bg-amber-300/[0.035] p-5"><div className="flex flex-wrap items-start justify-between gap-3"><div><h2 className="font-semibold">Refund reconciliation</h2><p className="mt-1 text-xs leading-5 text-white/45">Pending gateway refunds are not deducted from collections until Razorpay confirms processing.</p></div><div className="text-right"><p className="text-lg font-semibold">{money(pendingGatewayRefundPaise)}</p><p className="text-[11px] text-white/40">{pendingGatewayRefunds.length} gateway refunds pending</p></div></div>{failedGatewayRefunds.length > 0 && <p className="mt-3 text-xs text-rose-200/85">{failedGatewayRefunds.length} failed gateway attempt(s) totalling {money(failedGatewayRefundPaise)} need admin review. Failed attempts are not counted as paid refunds and can be retried after checking Razorpay.</p>}{refundRequestsAwaitingAmount > 0 && <p className="mt-3 text-xs text-amber-200/80">{refundRequestsAwaitingAmount} refund request(s) are awaiting an amount before gateway submission.</p>}</section>
      <section className="mt-6 overflow-hidden rounded-2xl border border-white/10 bg-white/[0.02]"><div className="flex flex-wrap items-center justify-between gap-3 border-b border-white/10 px-5 py-4"><div><h2 className="font-semibold">Processed refunds ledger</h2><p className="mt-1 text-xs text-white/40">Confirmed refunds in the selected date range.</p></div><button type="button" onClick={exportRefundsCsv} className="inline-flex min-h-9 items-center gap-2 rounded-lg border border-white/10 px-3 text-xs text-white/65"><Download className="size-3.5" />Export refunds CSV</button></div><div className="overflow-x-auto"><table className="w-full min-w-[700px] text-left text-xs"><thead className="bg-white/[0.03] text-white/45"><tr><th className="px-4 py-3 font-medium">Refund date</th><th className="px-4 py-3 font-medium">Return request</th><th className="px-4 py-3 font-medium">Order</th><th className="px-4 py-3 font-medium">Reference</th><th className="px-4 py-3 text-right font-medium">Amount</th></tr></thead><tbody className="divide-y divide-white/[0.06]">{processedRefunds.map((item)=><tr key={item.id}><td className="px-4 py-3 text-white/65">{item.refunded_at ? localDate(new Date(item.refunded_at)) : "—"}</td><td className="px-4 py-3 font-mono text-white/55">{item.id.slice(0,8).toUpperCase()}</td><td className="px-4 py-3 font-mono text-white/55">{item.order_id.slice(0,8).toUpperCase()}</td><td className="px-4 py-3 text-white/45">{item.refund_reference || item.refund_gateway_refund_id || "—"}</td><td className="px-4 py-3 text-right font-medium">{money(Number(item.refund_amount_paise || 0))}</td></tr>)}{processedRefunds.length===0 && <tr><td colSpan={5} className="px-4 py-10 text-center text-white/40">No confirmed refunds in this period.</td></tr>}</tbody></table></div></section>
      {isAdmin && <p className="mt-4 text-xs text-white/40">Manage supplier purchase prices and review cost changes in <a href="/admin/product-costs" className="text-[#e3ca96] hover:underline">Product purchase costs</a>.</p>}{isAdmin && <section className="mt-6 rounded-2xl border border-[#d9b65d]/20 bg-white/[0.025] p-5 sm:p-7"><h2 className="text-lg font-semibold">Record a business expense</h2><p className="mt-1 text-sm text-white/45">Only the admin can add or change expense records. Refunds are tracked automatically from confirmed return requests; do not enter them again as expenses.</p><form onSubmit={addExpense} className="mt-5 grid gap-4 sm:grid-cols-2 xl:grid-cols-3"><label className="block"><span className="mb-2 block text-xs text-white/55">Category</span><select value={category} onChange={(e) => setCategory(e.target.value)} className="min-h-11 w-full rounded-xl border border-white/10 bg-[#111] px-3 text-sm">{["Marketing","Shipping","Packaging","Payment fees","Supplier","Software","Other"].map((value) => <option key={value}>{value}</option>)}</select></label><label className="block"><span className="mb-2 block text-xs text-white/55">Amount (₹)</span><input type="number" min="0.01" step="0.01" required value={amount} onChange={(e) => setAmount(e.target.value)} className="min-h-11 w-full rounded-xl border border-white/10 bg-black/25 px-3 text-sm" /></label><label className="block"><span className="mb-2 block text-xs text-white/55">Date incurred</span><input type="date" required max={today()} value={incurredOn} onChange={(e) => setIncurredOn(e.target.value)} className="min-h-11 w-full rounded-xl border border-white/10 bg-[#111] px-3 text-sm" /></label><label className="block"><span className="mb-2 block text-xs text-white/55">Reference (optional)</span><input value={referenceCode} onChange={(e) => setReferenceCode(e.target.value)} maxLength={120} className="min-h-11 w-full rounded-xl border border-white/10 bg-black/25 px-3 text-sm" /></label><label className="block sm:col-span-2"><span className="mb-2 block text-xs text-white/55">Description (optional)</span><input value={description} onChange={(e) => setDescription(e.target.value)} maxLength={500} className="min-h-11 w-full rounded-xl border border-white/10 bg-black/25 px-3 text-sm" /></label><button type="submit" disabled={saving || !amount} className="inline-flex min-h-11 items-center justify-center gap-2 rounded-xl bg-[#d9b65d] px-4 text-sm font-semibold text-black disabled:opacity-50">{saving ? <LoaderCircle className="size-4 animate-spin" /> : <Plus className="size-4" />}Record expense</button></form></section>}
      <section className="mt-6 overflow-hidden rounded-2xl border border-white/10 bg-white/[0.02]"><div className="flex items-center justify-between gap-3 border-b border-white/10 px-5 py-4"><div><h2 className="font-semibold">Expense ledger</h2><p className="mt-1 text-xs text-white/40">Showing records within the selected date range.</p></div>{canReadExpenses && <button type="button" onClick={exportCsv} className="inline-flex min-h-9 items-center gap-2 rounded-lg border border-white/10 px-3 text-xs text-white/65"><Download className="size-3.5" />Export CSV</button>}</div>{!canReadExpenses ? <div className="p-8 text-center text-sm text-white/45">Your role can view verified collections. Expense and profit-related data requires a separate permission.</div> : <div className="overflow-x-auto"><table className="w-full min-w-[640px] text-left text-xs"><thead className="bg-white/[0.03] text-white/45"><tr><th className="px-4 py-3 font-medium">Date</th><th className="px-4 py-3 font-medium">Category</th><th className="px-4 py-3 font-medium">Description</th><th className="px-4 py-3 font-medium">Reference</th><th className="px-4 py-3 text-right font-medium">Amount</th></tr></thead><tbody className="divide-y divide-white/[0.06]">{eligibleExpenses.map((expense) => <tr key={expense.id}><td className="px-4 py-3 text-white/65">{expense.incurred_on}</td><td className="px-4 py-3">{expense.category}</td><td className="px-4 py-3 text-white/55">{expense.description || "—"}</td><td className="px-4 py-3 text-white/40">{expense.reference_code || "—"}</td><td className="px-4 py-3 text-right font-medium">{money(Number(expense.amount_paise))}</td></tr>)}{eligibleExpenses.length === 0 && <tr><td colSpan={5} className="px-4 py-10 text-center text-white/40">No expenses recorded in this period.</td></tr>}</tbody></table></div>}</section>
      <p className="mt-4 text-[11px] leading-5 text-white/35">All amounts are stored in paise. This report is operational bookkeeping, not a tax or accounting statement. Ensure expense entries are supported by records and reconciled before making business decisions.</p>
    </div>
  </main>
}
