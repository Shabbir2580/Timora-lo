"use client"

import { useCallback, useEffect, useRef, useState } from "react"
import Link from "next/link"
import { useParams, useRouter } from "next/navigation"
import { ArrowLeft, CheckCircle2, Clock3, MapPin, Package, RefreshCw, Truck, CreditCard, RotateCcw, AlertCircle, ShoppingBag } from "lucide-react"
import { createClient } from "@/lib/supabase/client"
import { useCart } from "@/lib/cart-context"
import { isReorderProductId, planReorder, type LiveReorderProduct } from "@/lib/reorder"

type Item = { id: string; product_id: string | null; product_name: string; product_slug: string; quantity: number; unit_price_paise: number; line_total_paise: number; variant: string | null }
type Order = {
  id: string; customer_id: string; customer_name: string; address: string; landmark: string | null; city: string; state: string; pincode: string
  subtotal_paise: number; shipping_paise: number; discount_paise: number; coupon_code: string | null; total_paise: number
  order_status: string; payment_status: string; payment_provider: string | null; tracking_number: string | null; courier_name: string | null
  shipped_at: string | null; delivered_at: string | null; cod_rejection_reason: string | null; created_at: string; updated_at: string
}
type ReturnRequest = { id: string; status: string; reason: string; created_at: string }

const money = (paise: number) => new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 2 }).format(Number(paise || 0) / 100)
const dateTime = (value: string | null) => value ? new Date(value).toLocaleString("en-IN", { dateStyle: "medium", timeStyle: "short" }) : "Pending"

const stages = [
  { key: "confirmed", label: "Order confirmed", description: "Your order has been accepted." },
  { key: "processing", label: "Preparing your order", description: "Timora is preparing the items." },
  { key: "shipped", label: "Shipped", description: "Your package has been handed to the courier." },
  { key: "delivered", label: "Delivered", description: "Your package has been delivered." },
]

export default function OrderDetailPage() {
  const params = useParams<{ id: string }>()
  const orderId = params.id
  const router = useRouter()
  const { lines, hydrated, addToCart } = useCart()
  const [reorderPreview, setReorderPreview] = useState<{orderId: string; products: LiveReorderProduct[]} | null>(null)
  const reorderProducts = reorderPreview?.orderId === orderId ? reorderPreview.products : null
  const loadVersion = useRef(0)
  const [reorderBusy, setReorderBusy] = useState(false)
  const [reorderMessage, setReorderMessage] = useState("")
  const [reorderError, setReorderError] = useState("")
  const [order, setOrder] = useState<Order | null>(null)
  const [items, setItems] = useState<Item[]>([])
  const [itemsAvailable, setItemsAvailable] = useState(false)
  const [returnStatusKnown, setReturnStatusKnown] = useState(false)
  const [returnRequest, setReturnRequest] = useState<ReturnRequest | null>(null)
  const [loading, setLoading] = useState(true)
  const [cancelling, setCancelling] = useState(false)
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")
  const [trackingMessage,setTrackingMessage] = useState("")

  const load = useCallback(async () => {
    const request = ++loadVersion.current
    setLoading(true); setError(""); setOrder(null); setItems([]); setItemsAvailable(false); setReturnStatusKnown(false); setReturnRequest(null); setReorderPreview(null); setReorderMessage(""); setReorderError("")
    try {
      const supabase = createClient()
      const { data: { user }, error: authError } = await supabase.auth.getUser()
      if (request !== loadVersion.current) return
      if (authError || !user) { router.replace(`/login?next=${encodeURIComponent(`/orders/${orderId}`)}`); return }
      const { data, error: orderError } = await supabase.from("orders")
        .select("id,customer_id,customer_name,address,landmark,city,state,pincode,subtotal_paise,shipping_paise,discount_paise,coupon_code,total_paise,order_status,payment_status,payment_provider,tracking_number,courier_name,shipped_at,delivered_at,cod_rejection_reason,created_at,updated_at")
        .eq("id", orderId).eq("customer_id", user.id).maybeSingle()
      if (request !== loadVersion.current) return
      if (orderError) throw orderError
      if (!data) { setOrder(null); setError("We couldn't find this order in your account."); return }
      setOrder(data as Order)
      const [itemsResult, returnResult] = await Promise.all([
        supabase.from("order_items").select("id,product_id,product_name,product_slug,quantity,unit_price_paise,line_total_paise,variant").eq("order_id", orderId),
        supabase.from("return_requests").select("id,status,reason,created_at").eq("order_id", orderId).order("created_at", { ascending: false }).limit(1).maybeSingle(),
      ])
      if (request !== loadVersion.current) return
      if (itemsResult.error) throw itemsResult.error
      setItems((itemsResult.data ?? []) as Item[])
      setItemsAvailable(true)
      setReturnStatusKnown(!returnResult.error)
      setReturnRequest(returnResult.error ? null : (returnResult.data ?? null) as ReturnRequest | null)
    } catch (e) {
      if (request === loadVersion.current) setError(e instanceof Error ? e.message : "Could not load order details.")
    } finally { if (request === loadVersion.current) setLoading(false) }
  }, [orderId, router])

  useEffect(() => { void load(); return () => { loadVersion.current += 1 } }, [load])

  async function cancelOrder() {
    if (!window.confirm("Cancel this unpaid pending order? Its stock reservation will be released.")) return
    setCancelling(true); setError(""); setNotice("")
    try {
      const supabase = createClient()
      const { error: rpcError } = await supabase.rpc("cancel_my_pending_order", { p_order_id: orderId })
      if (rpcError) throw rpcError
      setNotice("Your pending order has been cancelled.")
      await load()
    } catch (e) { setError(e instanceof Error ? e.message : "Could not cancel this order.") }
    finally { setCancelling(false) }
  }

  async function checkReorder() {
    if (!order || order.id !== orderId || order.order_status !== "delivered" || !hydrated || reorderBusy) return
    setReorderBusy(true); setReorderError(""); setReorderMessage(""); setReorderPreview(null)
    try {
      const supabase = createClient()
      const { data: { user }, error: authError } = await supabase.auth.getUser()
      if (authError || !user || user.id !== order.customer_id) throw new Error("Please sign in to this account again.")
      const ids = [...new Set(items.map(item => item.product_id).filter(isReorderProductId))]
      const rows: LiveReorderProduct[] = []
      for (let index = 0; index < ids.length; index += 100) {
        const { data, error: queryError } = await supabase.from("products")
          .select("id,name,slug,description,price,compare_at_price,category,image_url,images,tags,stock,is_active")
          .eq("is_active", true).in("id", ids.slice(index, index + 100))
        if (queryError) throw queryError
        rows.push(...((data ?? []) as LiveReorderProduct[]))
      }
      setReorderPreview({ orderId, products: rows })
    } catch {
      setReorderError("Could not check current product prices and stock. Try again.")
    } finally { setReorderBusy(false) }
  }

  const reorderEntries = reorderProducts && order?.id === orderId ? planReorder(items, reorderProducts, lines) : []
  const availableQuantity = reorderEntries.reduce((sum, entry) => sum + entry.available, 0)
  const reorderSubtotalPaise = reorderEntries.reduce((sum, entry) => sum + Math.round((entry.product?.price ?? 0) * 100) * entry.available, 0)

  function addReorderToBag() {
    if (!hydrated || !reorderProducts || order?.id !== orderId || order.order_status !== "delivered") return
    const plan = planReorder(items, reorderProducts, lines)
    const available = plan.filter(entry => entry.product && entry.available > 0)
    if (!available.length) { setReorderError("No additional units can be added right now."); return }
    for (const entry of available) if (entry.product) addToCart(entry.product, "Default", entry.available)
    setReorderPreview(null)
    setReorderMessage("Available items added to your shopping bag. Review current quantities and totals before checkout.")
  }

  async function copyTracking(){
    if(!order?.tracking_number)return
    try{await navigator.clipboard.writeText(order.tracking_number);setTrackingMessage("Tracking number copied.")}catch{setTrackingMessage("Select and copy the tracking number manually.")}
  }

  const currentIndex = stages.findIndex(s => s.key === order?.order_status)
  const canRequestReturn = order?.order_status === "delivered" && Boolean(order.delivered_at)

  return <main className="min-h-screen bg-[#0b0b0a] px-4 py-8 text-[#f5f1e8] sm:px-6 sm:py-10">
    <div className="mx-auto max-w-4xl">
      <Link href="/orders" className="inline-flex min-h-10 items-center gap-2 text-sm text-white/60 hover:text-[#e3ca96]"><ArrowLeft className="size-4"/> Back to my orders</Link>
      <header className="mt-6 flex flex-col justify-between gap-4 sm:flex-row sm:items-end">
        <div><p className="text-xs font-semibold uppercase tracking-[0.25em] text-[#c9a96e]">Order details</p><h1 className="mt-2 text-3xl font-semibold">Your order</h1><p className="mt-2 break-all font-mono text-xs text-white/45">{orderId}</p></div>
        <button onClick={() => void load()} disabled={loading} className="inline-flex min-h-10 items-center justify-center gap-2 self-start rounded-full border border-white/15 px-4 text-sm text-white/70 disabled:opacity-50"><RefreshCw className={`size-4 ${loading ? "animate-spin" : ""}`}/>Refresh</button>
      </header>
      {error && <div role="alert" className="mt-5 flex gap-2 rounded-xl border border-red-300/20 bg-red-300/5 p-4 text-sm text-red-200"><AlertCircle className="size-4 shrink-0"/>{error}</div>}
      {notice && <p role="status" className="mt-5 rounded-xl border border-emerald-300/20 bg-emerald-300/5 p-4 text-sm text-emerald-200">{notice}</p>}
      {loading ? <div className="mt-6 rounded-2xl border border-white/10 p-10 text-center text-sm text-white/50">Loading order…</div> : order && order.id === orderId && <>
        <section className="mt-6 rounded-2xl border border-[#c9a96e]/25 bg-gradient-to-br from-[#201c13] to-[#11110f] p-5 sm:p-7">
          <div className="flex flex-wrap items-center justify-between gap-3"><div><p className="text-xs text-white/45">Order placed</p><p className="mt-1 text-sm">{dateTime(order.created_at)}</p></div><span className={`rounded-full px-3 py-1.5 text-xs capitalize ${order.order_status === "cancelled" ? "bg-red-300/10 text-red-200" : order.order_status === "delivered" ? "bg-emerald-300/10 text-emerald-200" : "bg-[#c9a96e]/10 text-[#e3ca96]"}`}>{order.order_status.replace(/_/g, " ")}</span></div>
          {order.order_status === "cancelled" ? <p className="mt-5 rounded-xl border border-red-300/20 bg-red-300/5 p-4 text-sm text-red-200">This order was cancelled. {order.cod_rejection_reason ? `Reason: ${order.cod_rejection_reason}` : ""}</p> : order.order_status === "pending_payment" ? <p className="mt-5 rounded-xl border border-amber-300/20 bg-amber-300/5 p-4 text-sm text-amber-100">{order.payment_provider === "cod" ? "Your cash-on-delivery request is awaiting staff approval." : "Payment is pending verification. Dispatch will wait until payment is confirmed."}</p> : <ol className="mt-6 space-y-4">{stages.map((stage, index) => {
            const complete = currentIndex >= index
            const timestamp = stage.key === "shipped" ? order.shipped_at : stage.key === "delivered" ? order.delivered_at : null
            return <li key={stage.key} className="flex gap-3"><span className={`mt-0.5 grid size-8 shrink-0 place-items-center rounded-full border ${complete ? "border-[#c9a96e]/50 bg-[#c9a96e]/15 text-[#e3ca96]" : "border-white/10 text-white/25"}`}>{complete ? <CheckCircle2 className="size-4"/> : <Clock3 className="size-4"/>}</span><div className="flex-1 border-b border-white/[0.07] pb-4"><div className="flex flex-wrap justify-between gap-2"><p className={`text-sm ${complete ? "text-white" : "text-white/40"}`}>{stage.label}</p>{timestamp && <time className="text-xs text-white/40">{dateTime(timestamp)}</time>}</div><p className="mt-1 text-xs text-white/40">{stage.description}</p></div></li>
          })}</ol>}
          {(order.courier_name || order.tracking_number) && <div className="mt-5 grid gap-3 rounded-xl border border-white/10 bg-black/20 p-4 sm:grid-cols-2"><div className="flex items-start gap-3"><Truck className="size-5 text-[#c9a96e]"/><div><p className="text-xs text-white/40">Courier</p><p className="mt-1 text-sm">{order.courier_name || "Not provided"}</p></div></div><div><p className="text-xs text-white/40">Tracking number</p><p className="mt-1 break-all font-mono text-sm">{order.tracking_number || "Not provided"}</p>{order.tracking_number&&<button type="button" onClick={()=>void copyTracking()} className="mt-2 min-h-10 rounded-lg border border-white/20 px-3 text-xs text-[#e3ca96]">Copy tracking number</button>}{trackingMessage&&<p role="status" className="mt-1 text-xs text-white/60">{trackingMessage}</p>}</div><p className="text-xs leading-5 text-white/45 sm:col-span-2">Use the tracking number on the named courier’s official website. This timeline shows Timora’s recorded updates, not live courier scans. <Link href="/support" className="text-[#e3ca96] hover:underline">Contact support</Link> if you need help.</p></div>}
        </section>
        <section className="mt-5 rounded-2xl border border-white/10 bg-white/[0.025] p-5 sm:p-6"><h2 className="flex items-center gap-2 font-semibold"><Package className="size-4 text-[#c9a96e]"/> Items</h2>{!itemsAvailable && <p role="status" className="mt-3 text-sm text-amber-100">Item records could not be loaded. Refresh before relying on the order details.</p>}<div className="mt-4 divide-y divide-white/10">{items.map(item=><div key={item.id} className="flex justify-between gap-4 py-4"><div className="min-w-0"><p className="text-sm">{item.product_name}</p><p className="mt-1 text-xs text-white/40">Qty {item.quantity}{item.variant && item.variant !== "Default" ? ` · ${item.variant}` : ""}</p></div><p className="shrink-0 text-sm">{money(item.line_total_paise)}</p></div>)}</div><div className="mt-3 space-y-2 border-t border-white/10 pt-4 text-sm"><div className="flex justify-between text-white/55"><span>Subtotal</span><span>{money(order.subtotal_paise)}</span></div>{order.discount_paise > 0 && <div className="flex justify-between text-emerald-200"><span>Discount {order.coupon_code ? `(${order.coupon_code})` : ""}</span><span>−{money(order.discount_paise)}</span></div>}<div className="flex justify-between text-white/55"><span>Shipping</span><span>{money(order.shipping_paise)}</span></div><div className="flex justify-between border-t border-white/10 pt-3 font-semibold"><span>Total</span><span className="text-[#e3ca96]">{money(order.total_paise)}</span></div><p className="pt-1 text-xs capitalize text-white/40"><CreditCard className="mr-1 inline size-3"/>{order.payment_provider === "cod" ? "Cash on delivery" : order.payment_provider === "razorpay" ? "Razorpay" : order.payment_provider === "upi_qr" ? "UPI QR" : order.payment_provider === "whatsapp" ? "WhatsApp" : order.payment_provider || "Payment method unavailable"} · Payment: {order.payment_status}</p></div></section>
        {order.order_status === "delivered" && items.length > 0 && <section className="mt-5 rounded-2xl border border-[#c9a96e]/25 bg-white/[0.025] p-5 sm:p-6">
          <h2 className="flex items-center gap-2 font-semibold"><ShoppingBag className="size-5 text-[#c9a96e]"/> Buy again</h2>
          <p className="mt-2 text-sm text-white/55">Check which original products are still available at today's prices. No new order is placed until you complete checkout.</p>
          <button type="button" disabled={!hydrated || reorderBusy} onClick={() => void checkReorder()} className="mt-4 inline-flex min-h-11 items-center gap-2 rounded-full border border-[#c9a96e]/40 px-4 text-sm text-[#e3ca96] disabled:opacity-50"><RefreshCw className={`size-4 ${reorderBusy ? "animate-spin" : ""}`}/>{reorderBusy ? "Checking…" : "Check current availability"}</button>
          {reorderError && <p role="alert" className="mt-3 text-sm text-red-200">{reorderError}</p>}
          {reorderMessage && <div role="status" className="mt-3 rounded-xl border border-emerald-300/20 p-3 text-sm text-emerald-200">{reorderMessage} <Link href="/cart" className="underline">View shopping bag</Link></div>}
          {reorderProducts && <div className="mt-4 space-y-3">
            {reorderEntries.map(entry => <div key={entry.key} className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-white/10 p-3"><div><p className="text-sm font-medium">{entry.name}</p><p className="mt-1 text-xs text-white/45">{entry.note} · Previous quantity: {entry.requested}</p></div><div className="text-right text-xs text-[#e3ca96]">{entry.product ? money(Math.round(entry.product.price * 100)) + " each" : "Unavailable"}<p className="mt-1">Can add: {entry.available}</p></div></div>)}
            <div className="flex flex-wrap items-center justify-between gap-3 border-t border-white/10 pt-3"><span className="text-sm text-white/65">{availableQuantity} unit(s) · {money(reorderSubtotalPaise)} before shipping/discounts</span><button type="button" disabled={!availableQuantity} onClick={addReorderToBag} className="min-h-11 rounded-full bg-[#c9a96e] px-5 text-sm font-semibold text-[#17130c] disabled:opacity-40">Add available items to bag</button></div>
          </div>}
        </section>}
        <section className="mt-5 grid gap-5 sm:grid-cols-2">
          <div className="rounded-2xl border border-white/10 bg-white/[0.025] p-5"><h2 className="flex items-center gap-2 font-semibold"><MapPin className="size-4 text-[#c9a96e]"/> Delivery address</h2><p className="mt-3 text-sm">{order.customer_name}</p><p className="mt-1 text-sm leading-6 text-white/60">{order.address}{order.landmark ? `, ${order.landmark}` : ""}<br/>{order.city}, {order.state} {order.pincode}</p></div>
          <div className="rounded-2xl border border-white/10 bg-white/[0.025] p-5"><h2 className="flex items-center gap-2 font-semibold"><RotateCcw className="size-4 text-[#c9a96e]"/> Return or cancel</h2>{!returnStatusKnown ? <p className="mt-3 text-sm text-white/55">Return status is temporarily unavailable. Refresh or contact customer care.</p> : returnRequest ? <p className="mt-3 text-sm text-white/65">Return request: <span className="capitalize text-[#e3ca96]">{returnRequest.status.replace(/_/g, " ")}</span><br/><span className="mt-1 block text-xs text-white/40">Submitted {dateTime(returnRequest.created_at)}</span></p> : canRequestReturn ? <><p className="mt-2 text-sm leading-6 text-white/50">You can submit a return request for Timora support to review against the published store policy.</p><Link href={`/returns?orderId=${encodeURIComponent(order.id)}`} className="mt-4 inline-flex min-h-10 items-center justify-center rounded-full bg-[#c9a96e] px-4 text-sm font-semibold text-[#17130c]">Request a return</Link></> : <p className="mt-2 text-sm text-white/45">Return requests are available for delivered orders. Contact customer care if you need help with eligibility.</p>}
          {order.order_status === "pending_payment" && order.payment_status === "pending" && order.payment_provider !== "razorpay" && <button onClick={() => void cancelOrder()} disabled={cancelling} className="mt-4 inline-flex min-h-10 w-full items-center justify-center rounded-full border border-red-300/25 px-4 text-sm text-red-200 disabled:opacity-50">{cancelling ? "Cancelling…" : "Cancel unpaid order"}</button>}
          <Link href="/returns" className="mt-3 inline-flex min-h-10 items-center text-xs text-white/50 hover:text-[#e3ca96]">Returns & customer care</Link></div>
        </section>
      </>}
    </div>
  </main>
}
