"use client"

import { FileText } from "lucide-react"
import { createClient } from "@/lib/supabase/client"

type InvoiceItem = {
  id?: string
  order_id?: string
  product_name: string
  quantity: number
  unit_price_paise: number
  line_total_paise: number
  variant?: string | null
  product_slug?: string | null
}

type InvoiceOrder = {
  id: string
  customer_name: string
  customer_email?: string | null
  customer_phone?: string | null
  address: string
  landmark?: string | null
  city: string
  state: string
  pincode: string
  subtotal_paise: number
  shipping_paise: number
  discount_paise?: number
  coupon_code?: string | null
  total_paise: number
  payment_provider?: string | null
  payment_status?: string | null
  payment_reference?: string | null
  payment_verified_at?: string | null
  cod_collected_at?: string | null
  order_status?: string | null
  tracking_number?: string | null
  courier_name?: string | null
  shipped_at?: string | null
  delivered_at?: string | null
  created_at: string
  order_items?: InvoiceItem[]
}

const money = (paise: number) => new Intl.NumberFormat("en-IN", {
  style: "currency", currency: "INR", minimumFractionDigits: 2, maximumFractionDigits: 2,
}).format(Number(paise || 0) / 100)

const safe = (value: unknown) => String(value ?? "").replace(/[&<>"]/g, (char) => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;",
}[char] || char))

const date = (value?: string | null) => value
  ? new Date(value).toLocaleDateString("en-IN", { day: "2-digit", month: "short", year: "numeric" })
  : "Not available"

const dateTime = (value?: string | null) => value
  ? new Date(value).toLocaleString("en-IN", { day: "2-digit", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" })
  : "Not available"

const titleCase = (value?: string | null) => (value || "Not available")
  .replace(/_/g, " ")
  .replace(/\b\w/g, (letter) => letter.toUpperCase())

export function InvoiceButton({ order, admin = false }: { order: InvoiceOrder; admin?: boolean }) {
  async function printInvoice() {
    if (order.order_status === "pending_payment" || order.order_status === "cancelled") {
      window.alert("An invoice is available after the order is confirmed. Pending or cancelled orders cannot be invoiced.")
      return
    }

    const win = window.open("", "_blank", "width=900,height=900")
    if (!win) {
      window.alert("Please allow pop-ups for Timora to open your printable invoice.")
      return
    }
    win.document.write("<!doctype html><title>Preparing Timora invoice</title><p>Preparing your invoice...</p>")

    const supabase = createClient()
    const suppliedItems = Array.isArray(order.order_items) ? order.order_items : []
    let invoiceItems: InvoiceItem[] = suppliedItems
    let itemLoadError = ""
    let profileLoadError = ""
    let storeProfile: {
      business_name?: string | null
      business_address?: string | null
      gstin?: string | null
      support_email?: string | null
      support_phone?: string | null
      return_policy?: string | null
      invoice_prefix?: string | null
    } | null = null

    // Always read the canonical order-item rows at print time. This avoids stale
    // page state and confirms that the printed lines belong to this exact order.
    try {
      const { data: fetchedItems, error: fetchedItemsError } = await supabase
        .from("order_items")
        .select("id,order_id,product_name,product_slug,quantity,unit_price_paise,line_total_paise,variant")
        .eq("order_id", order.id)
        .order("id", { ascending: true })
      if (fetchedItemsError) {
        itemLoadError = fetchedItemsError.message
      } else if ((fetchedItems ?? []).length > 0) {
        invoiceItems = fetchedItems as InvoiceItem[]
      } else if (suppliedItems.length === 0) {
        invoiceItems = []
      }
    } catch (error) {
      itemLoadError = error instanceof Error ? error.message : "Could not read order item details."
    }

    try {
      const { data, error } = await supabase
        .from("store_profile_settings")
        .select("business_name,business_address,gstin,support_email,support_phone,return_policy,invoice_prefix")
        .eq("id", 1)
        .maybeSingle()
      if (error) profileLoadError = error.message
      else storeProfile = data
    } catch (error) {
      profileLoadError = error instanceof Error ? error.message : "Could not load store profile."
    }
    const businessName = storeProfile?.business_name || "Timora"
    const invoicePrefix = (storeProfile?.invoice_prefix || "TM").toUpperCase().replace(/[^A-Z0-9-]/g, "").slice(0, 12) || "TM"
    const sellerDetails = [
      storeProfile?.business_address ? safe(storeProfile.business_address) : "",
      storeProfile?.gstin ? `GSTIN: ${safe(storeProfile.gstin)}` : "",
      storeProfile?.support_email ? `Email: ${safe(storeProfile.support_email)}` : "",
      storeProfile?.support_phone ? `Phone: ${safe(storeProfile.support_phone)}` : "",
    ].filter(Boolean).join("<br>")
    const invoiceNumber = `${safe(invoicePrefix)}-${new Date(order.created_at).getFullYear()}-${order.id.replace(/-/g, "").slice(0, 10).toUpperCase()}`
    const orderItems = invoiceItems
    const itemCount = orderItems.reduce((sum, item) => sum + Number(item.quantity || 0), 0)
    const itemSubtotal = orderItems.reduce((sum, item) => sum + Number(item.line_total_paise || 0), 0)
    const hasInvalidItemLines = orderItems.some((item) => {
      const quantity = Number(item.quantity)
      const unitPrice = Number(item.unit_price_paise)
      const lineTotal = Number(item.line_total_paise)
      return !Number.isSafeInteger(quantity) || quantity < 1
        || !Number.isSafeInteger(unitPrice) || unitPrice < 0
        || !Number.isSafeInteger(lineTotal) || lineTotal < 0
        || unitPrice * quantity !== lineTotal
    })
    const hasItemMismatch = !itemLoadError && (
      Math.abs(itemSubtotal - Number(order.subtotal_paise || 0)) > 1
      || hasInvalidItemLines
    )
    const expectedGrandTotal = Number(order.subtotal_paise || 0)
      + Number(order.shipping_paise || 0)
      - Number(order.discount_paise || 0)
    const hasGrandTotalMismatch = Math.abs(expectedGrandTotal - Number(order.total_paise || 0)) > 1
    const items = orderItems.map((item, index) => `
      <tr>
        <td class="product-cell">
          <div class="product-line"><span class="item-index">${String(index + 1).padStart(2, "0")}</span>
            <div><strong>${safe(item.product_name)}</strong>
              ${item.variant && item.variant !== "Default" ? `<small>Variant: ${safe(item.variant)}</small>` : ""}
              <small>Item ${String(index + 1).padStart(2, "0")}</small>
            </div>
          </div>
        </td>
        <td class="num">${Number(item.quantity || 0)}</td>
        <td class="num">${money(item.unit_price_paise)}</td>
        <td class="num amount">${money(item.line_total_paise)}</td>
      </tr>`).join("")

    const address = [order.address, order.landmark, order.city, order.state, order.pincode]
      .filter(Boolean).map(safe).join(", ")
    const paymentMethod = order.payment_provider === "cod"
      ? "Cash on Delivery"
      : order.payment_provider === "razorpay"
        ? "Razorpay"
        : titleCase(order.payment_provider)
    const paymentReference = order.payment_reference || "Not provided"
    const paymentRecordedAt = order.payment_provider === "cod"
      ? order.cod_collected_at
      : order.payment_verified_at

    const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <title>Timora Invoice ${safe(invoiceNumber)}</title>
      <style>
        :root{--gold:#b08b35;--gold-dark:#80601e;--ink:#171713;--muted:#716f67;--line:#e8e4d9;--paper:#fff;--soft:#f8f6f0;--dark:#171713}
        *{box-sizing:border-box}html{print-color-adjust:exact;-webkit-print-color-adjust:exact}
        body{font:13px/1.55 Arial,Helvetica,sans-serif;color:var(--ink);margin:0;background:#efede7;padding:28px}
        .sheet{max-width:850px;min-height:1050px;margin:0 auto;background:var(--paper);padding:42px 48px;box-shadow:0 12px 45px #00000012}
        .topline{height:5px;background:linear-gradient(90deg,#80601e,#d8bb70,#80601e);margin:-42px -48px 32px}
        header{display:flex;justify-content:space-between;align-items:flex-start;gap:24px;padding-bottom:24px;border-bottom:1px solid var(--line)}
        .brand-mark{font-size:30px;font-weight:800;letter-spacing:5px;color:var(--gold);margin:0}.tagline{margin:3px 0 0;color:var(--muted);font-size:10px;letter-spacing:1.6px;text-transform:uppercase}
        .seller{margin-top:12px;color:var(--muted);font-size:10px;line-height:1.7}
        .eyebrow{font-size:9px;letter-spacing:1.8px;text-transform:uppercase;color:var(--gold-dark);font-weight:bold}
        .doc-title{font-size:27px;letter-spacing:1.5px;margin:4px 0 7px}.meta{font-size:10px;color:var(--muted);line-height:1.9}.right{text-align:right}
        .status{display:inline-block;background:var(--soft);border:1px solid var(--line);padding:3px 9px;border-radius:20px;font-size:9px;text-transform:capitalize}
        .summary-strip{display:grid;grid-template-columns:repeat(3,1fr);gap:10px;margin:20px 0}
        .summary-cell{padding:11px 13px;background:var(--soft);border:1px solid var(--line);border-radius:6px;min-width:0}
        .summary-label{font-size:8px;letter-spacing:1.2px;text-transform:uppercase;color:var(--muted)}
        .summary-value{font-size:11px;font-weight:700;margin-top:4px;overflow-wrap:anywhere}
        .blocks{display:grid;grid-template-columns:1fr 1fr;gap:14px;margin:20px 0 25px}
        .panel{border:1px solid var(--line);padding:15px 16px;border-radius:7px;min-width:0}
        .panel h2{font-size:9px;text-transform:uppercase;letter-spacing:1.4px;color:var(--muted);margin:0 0 9px}
        .customer{font-size:14px;font-weight:bold}.muted{color:var(--muted);font-size:10px;line-height:1.8;overflow-wrap:anywhere;margin:5px 0 0}
        .section-heading{display:flex;justify-content:space-between;align-items:center;gap:12px;margin-top:8px}
        .section-heading .count{font-size:10px;color:var(--muted)}
        table{width:100%;border-collapse:collapse;margin-top:10px}
        th{background:#f2eee3;color:#625b4d;font-size:8px;text-transform:uppercase;letter-spacing:1px;padding:11px 9px;text-align:left}
        td{padding:13px 9px;border-bottom:1px solid var(--line);font-size:10px;vertical-align:top}
        th:first-child,td:first-child{width:50%}.num{text-align:right;white-space:nowrap}
        .product-line{display:flex;gap:9px;align-items:flex-start}.item-index{color:var(--gold-dark);font-size:9px;font-weight:bold;padding-top:1px}
        .product-cell strong{font-size:11px;font-weight:700}.product-cell small{display:block;color:var(--muted);font-size:9px;margin-top:3px}.amount{font-weight:700}
        .lower{display:grid;grid-template-columns:1fr 260px;gap:18px;align-items:start;margin-top:22px}
        .shipping-panel{border:1px solid var(--line);border-radius:7px;padding:14px}
        .shipping-panel h2{font-size:9px;letter-spacing:1.4px;text-transform:uppercase;color:var(--muted);margin:0 0 10px}
        .shipping-row{font-size:10px;line-height:1.8;margin:4px 0}.shipping-row b{font-weight:600}
        .totals{border:1px solid var(--line);border-radius:7px;padding:14px 15px}
        .totals-title{font-size:9px;letter-spacing:1.4px;text-transform:uppercase;color:var(--gold-dark);font-weight:bold;margin-bottom:7px}
        .line{display:flex;justify-content:space-between;gap:12px;padding:6px 0;font-size:10px}
        .line span:first-child{color:var(--muted)}.grand{border-top:1px solid var(--line);margin-top:7px;padding-top:12px;font-size:15px;font-weight:bold}
        .grand span:first-child{color:var(--ink)}.grand span:last-child{color:var(--gold-dark)}
        .payment-panel{margin-top:16px;border:1px solid var(--line);border-radius:7px;padding:14px 16px}
        .payment-panel h2{font-size:9px;text-transform:uppercase;letter-spacing:1.4px;color:var(--muted);margin:0 0 9px}
        .payment-grid{display:grid;grid-template-columns:repeat(3,1fr);gap:12px}
        .payment-label{font-size:8px;color:var(--muted);text-transform:uppercase;letter-spacing:.8px}.payment-value{font-size:10px;font-weight:600;margin-top:3px;overflow-wrap:anywhere}
        .note{margin-top:17px;padding:11px 13px;background:var(--soft);border-left:3px solid var(--gold);font-size:9px;color:var(--muted)}
        footer{margin-top:26px;padding-top:15px;border-top:1px solid var(--line);display:flex;justify-content:space-between;gap:14px;color:var(--muted);font-size:9px}
        .thanks{font-size:12px;color:var(--ink);font-weight:bold}.footer-right{text-align:right}
        @media(max-width:620px){body{padding:0;background:#fff}.sheet{min-height:0;padding:25px 17px;box-shadow:none}.topline{margin:-25px -17px 23px}header{gap:12px}.brand-mark{font-size:23px;letter-spacing:3px}.doc-title{font-size:20px}.summary-strip{gap:6px}.summary-cell{padding:9px 7px}.summary-value{font-size:9px}.blocks{gap:8px}.panel{padding:11px}.lower{grid-template-columns:1fr}.totals{max-width:none}.payment-grid{grid-template-columns:1fr 1fr}.right{max-width:55%;overflow-wrap:anywhere}td,th{padding:9px 5px;font-size:9px}.product-cell strong{font-size:10px}}
        @media print{body{padding:0;background:#fff}.sheet{max-width:none;min-height:0;padding:0;box-shadow:none}.topline{margin:0 0 25px}@page{size:A4;margin:14mm}}
      </style></head><body><main class="sheet"><div class="topline"></div>
        <header>
          <div><p class="brand-mark">${safe(businessName).toUpperCase()}</p><p class="tagline">Timeless style. Modern shopping.</p><p class="seller">Seller: ${safe(businessName)}${sellerDetails ? `<br>${sellerDetails}` : "<br>Customer care: Contact Timora through the website support centre"}</p></div>
          <div class="right"><div class="eyebrow">Order record</div><h1 class="doc-title">ORDER INVOICE</h1>
            <div class="meta"><b>Document reference</b> ${safe(invoiceNumber)}<br><b>Order date</b> ${safe(date(order.created_at))}<br><b>Order ID</b> ${safe(order.id)}</div>
          </div>
        </header>
        <section class="summary-strip">
          <div class="summary-cell"><div class="summary-label">Order status</div><div class="summary-value"><span class="status">${safe(titleCase(order.order_status))}</span></div></div>
          <div class="summary-cell"><div class="summary-label">Payment status</div><div class="summary-value">${safe(titleCase(order.payment_status))}</div></div>
          <div class="summary-cell"><div class="summary-label">Items / units</div><div class="summary-value">${orderItems.length ? `${orderItems.length} product line(s) · ${itemCount} unit(s)` : "Details unavailable"}</div></div>
        </section>
        <div class="blocks">
          <section class="panel"><h2>Bill to</h2><div class="customer">${safe(order.customer_name)}</div><p class="muted">${order.customer_email ? safe(order.customer_email) + "<br>" : ""}${order.customer_phone ? safe(order.customer_phone) + "<br>" : ""}${address || "Address not available"}</p></section>
          <section class="panel"><h2>Ship to</h2><div class="customer">${safe(order.customer_name)}</div><p class="muted">${address || "Delivery address not available"}</p></section>
        </div>
        <div class="section-heading"><div class="eyebrow">Purchased items</div><span class="count">${orderItems.length} line item(s)</span></div>
        <table><thead><tr><th>Product description</th><th class="num">Qty</th><th class="num">Unit price</th><th class="num">Line total</th></tr></thead>
          <tbody>${items || `<tr><td colspan="4">${itemLoadError ? "Product details could not be loaded: " + safe(itemLoadError) : "No product line items are currently linked to this order. Do not use this invoice as a complete itemised record until the order is reviewed."}</td></tr>`}</tbody></table>
        ${hasItemMismatch ? `<div class="note">The item records do not reconcile with the recorded item subtotal of ${money(order.subtotal_paise)}. Available line totals: ${money(itemSubtotal)}. ${hasInvalidItemLines ? "At least one product line has an invalid quantity, unit price or line total. " : ""}${orderItems.length === 0 ? "No item rows are linked to this order. " : ""}Please review this order before using the invoice for accounting.</div>` : ""}
        ${hasGrandTotalMismatch ? `<div class="note">The recorded grand total (${money(order.total_paise)}) does not equal subtotal plus delivery charges minus discount (${money(expectedGrandTotal)}). Review the order's financial totals before accounting.</div>` : ""}
        ${itemLoadError ? `<div class="note">Item records could not be refreshed from the database: ${safe(itemLoadError)}. ${orderItems.length ? "The available order item snapshot is shown instead." : "This invoice is incomplete until item records can be loaded."}</div>` : ""}
        ${profileLoadError ? `<div class="note">Store profile could not be loaded. Default Timora seller details are shown.</div>` : ""}
        <div class="lower">
          <section class="shipping-panel"><h2>Delivery information</h2>
            <p class="shipping-row"><b>Courier:</b> ${safe(order.courier_name || "Not assigned")}</p>
            <p class="shipping-row"><b>Tracking number:</b> ${safe(order.tracking_number || "Not assigned")}</p>
            <p class="shipping-row"><b>Shipped on:</b> ${safe(dateTime(order.shipped_at))}</p>
            <p class="shipping-row"><b>Delivered on:</b> ${safe(dateTime(order.delivered_at))}</p>
          </section>
          <section class="totals"><div class="totals-title">Price summary</div>
            <div class="line"><span>Item subtotal</span><span>${money(order.subtotal_paise)}</span></div>
            ${Number(order.discount_paise || 0) > 0 ? `<div class="line"><span>Discount ${order.coupon_code ? "(" + safe(order.coupon_code) + ")" : ""}</span><span>−${money(Number(order.discount_paise))}</span></div>` : ""}
            <div class="line"><span>Delivery charges</span><span>${money(order.shipping_paise)}</span></div>
            <div class="line grand"><span>Grand total</span><span>${money(order.total_paise)}</span></div>
          </section>
        </div>
        <section class="payment-panel"><h2>Payment information</h2><div class="payment-grid">
          <div><div class="payment-label">Payment method</div><div class="payment-value">${safe(paymentMethod)}</div></div>
          <div><div class="payment-label">Payment status</div><div class="payment-value">${safe(titleCase(order.payment_status))}</div></div>
          <div><div class="payment-label">Payment recorded</div><div class="payment-value">${safe(dateTime(paymentRecordedAt))}</div></div>
          <div><div class="payment-label">Transaction / reference</div><div class="payment-value">${safe(paymentReference)}</div></div>
        </div></section>
        <div class="note"><strong>GST information:</strong> ${storeProfile?.gstin ? `Seller GSTIN: ${safe(storeProfile.gstin)}.` : "Seller GSTIN has not been configured."} Delivery state: ${safe(order.state)}. Item-level HSN/SAC, taxable values and GST rates/amounts are not available in this order record. This document is not a verified GST tax invoice; no tax amounts have been inferred.</div><div class="note">This invoice reflects the order and payment information currently recorded by ${safe(businessName)}. Product prices and totals are shown from the order record. ${storeProfile?.return_policy ? safe(storeProfile.return_policy) : "Please retain this document for your records."}</div>
        <footer><div><div class="thanks">Thank you for choosing Timora.</div><div>We appreciate your trust in us.</div></div><div class="footer-right">${safe(businessName).toUpperCase()} · Timeless style. Modern shopping.<br>Generated on ${safe(dateTime(new Date().toISOString()))}</div></footer>
      </main><script>window.onload=()=>{window.focus();window.print()}</script></body></html>`

    win.document.open()
    win.document.write(html)
    win.document.close()
  }

  return <button type="button" onClick={printInvoice} className="inline-flex min-h-10 items-center justify-center gap-2 rounded-full border border-[#d4af37]/35 px-4 text-sm text-[#e4c878] transition hover:bg-[#d4af37]/10">
    <FileText className="size-4" /> {admin ? "View / print invoice" : "Download invoice"}
  </button>
}
