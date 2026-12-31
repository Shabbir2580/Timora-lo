import { NextResponse } from "next/server"
import { createClient } from "@/lib/supabase/server"
import { createClient as createSupabaseAdminClient } from "@supabase/supabase-js"

export const runtime = "nodejs"

type RefundStart = {
  success?: boolean
  idempotency_key?: string
  payment_id?: string
  amount_paise?: number
  existing_refund_id?: string | null
}

type RazorpayRefund = {
  id?: string
  payment_id?: string
  amount?: number
  status?: string
}

export async function POST(request: Request) {
  try {
    const supabase = await createClient()
    const { data: { user }, error: authError } = await supabase.auth.getUser()
    if (authError || !user) return NextResponse.json({ error: "Sign in again to process this refund." }, { status: 401 })

    const { data: staff, error: roleError } = await supabase
      .from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
    if (roleError || staff?.role !== "admin") return NextResponse.json({ error: "Only an administrator can issue refunds." }, { status: 403 })

    let body: Record<string, unknown>
    try { body = await request.json() } catch { return NextResponse.json({ error: "Invalid refund request." }, { status: 400 }) }
    if (!body || typeof body !== "object" || Array.isArray(body)) return NextResponse.json({ error: "Invalid refund request." }, { status: 400 })
    const returnRequestId = typeof body.returnRequestId === "string" ? body.returnRequestId : ""
    const amountPaise = body.amountPaise
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(returnRequestId)
      || typeof amountPaise !== "number" || !Number.isSafeInteger(amountPaise) || amountPaise <= 0) {
      return NextResponse.json({ error: "Provide a valid return request and refund amount in paise." }, { status: 400 })
    }

    const keyId = process.env.RAZORPAY_KEY_ID
    const keySecret = process.env.RAZORPAY_KEY_SECRET
    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL
    const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY
    if (!keyId || !keySecret) return NextResponse.json({ error: "Razorpay refund credentials are not configured on the server." }, { status: 503 })
    if (!supabaseUrl || !serviceKey) return NextResponse.json({ error: "Secure server-side refund reconciliation is not configured." }, { status: 503 })

    // Persist the idempotency key before calling Razorpay. If the network times out,
    // the admin can retry the same amount and the gateway receives the same key.
    const { data: startData, error: startError } = await supabase.rpc("begin_razorpay_return_refund", {
      p_return_request_id: returnRequestId,
      p_amount_paise: amountPaise,
    })
    if (startError) return NextResponse.json({ error: startError.message }, { status: 409 })
    const start = startData as RefundStart | null
    if (!start?.success || !start.idempotency_key || !start.payment_id || start.amount_paise !== amountPaise) {
      return NextResponse.json({ error: "The database did not confirm the refund attempt." }, { status: 409 })
    }

    let gatewayResponse: Response
    try {
      const authorization = `Basic ${Buffer.from(`${keyId}:${keySecret}`).toString("base64")}`
      if (start.existing_refund_id) {
        // Reconcile an earlier attempt instead of creating another refund.
        gatewayResponse = await fetch(
          `https://api.razorpay.com/v1/refunds/${encodeURIComponent(start.existing_refund_id)}`,
          { headers: { Authorization: authorization }, cache: "no-store" },
        )
      } else {
        gatewayResponse = await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(start.payment_id)}/refund`, {
          method: "POST",
          headers: {
            Authorization: authorization,
            "Content-Type": "application/json",
            "X-Refund-Idempotency": start.idempotency_key,
          },
          body: JSON.stringify({
            amount: amountPaise,
            speed: "normal",
            receipt: `r-${start.idempotency_key}`,
            notes: { return_request_id: returnRequestId, idempotency_key: start.idempotency_key },
          }),
          cache: "no-store",
        })
      }
    } catch {
      return NextResponse.json({
        error: "Razorpay did not return a response. The attempt is saved in Timora; retry with the same amount to safely reconcile using the same idempotency key.",
        retryable: true,
      }, { status: 502 })
    }

    const gateway = await gatewayResponse.json().catch(() => ({})) as RazorpayRefund & { error?: { description?: string } }
    if (!gatewayResponse.ok) {
      console.error("Razorpay refund request failed:", { returnRequestId, status: gatewayResponse.status, code: gateway.error?.description })
      return NextResponse.json({
        error: gateway.error?.description || "Razorpay could not initiate the refund. Retry only after checking the gateway dashboard.",
        retryable: gatewayResponse.status === 409 || gatewayResponse.status >= 500,
      }, { status: gatewayResponse.status === 409 ? 409 : 502 })
    }

    if (!gateway.id || gateway.payment_id !== start.payment_id || gateway.amount !== amountPaise
      || !["pending", "processed", "failed"].includes(gateway.status || "")) {
      console.error("Razorpay returned an unexpected refund response:", { returnRequestId, refundId: gateway.id, status: gateway.status })
      return NextResponse.json({ error: "Razorpay returned an unexpected refund response. Reconcile this attempt in the Razorpay dashboard before retrying." }, { status: 502 })
    }

    const adminSupabase = createSupabaseAdminClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    })
    const { data: completed, error: completeError } = await adminSupabase.rpc("complete_razorpay_return_refund", {
      p_return_request_id: returnRequestId,
      p_refund_id: gateway.id,
      p_amount_paise: amountPaise,
      p_gateway_status: gateway.status,
      p_payment_id: start.payment_id,
      p_idempotency_key: start.idempotency_key,
      p_actor_id: user.id,
    })
    if (completeError || !(completed as { success?: boolean } | null)?.success) {
      console.error("Could not reconcile Razorpay refund in Timora:", completeError?.message)
      return NextResponse.json({
        error: "Razorpay accepted the refund, but Timora could not update the return record. Do not issue another refund; retry reconciliation with the same amount.",
        gatewayRefundId: gateway.id,
        retryable: true,
      }, { status: 500 })
    }

    return NextResponse.json({
      success: true,
      status: gateway.status,
      refundId: gateway.id,
      amountPaise,
      message: gateway.status === "processed"
        ? "Razorpay processed the refund and Timora recorded the confirmation."
        : gateway.status === "failed"
          ? "Razorpay marked this refund attempt failed. Review the gateway reason before retrying; a new attempt will use a new idempotency key."
          : "Razorpay accepted the refund request. It is still pending; Timora has not marked it refunded yet.",
    })
  } catch (error) {
    console.error("Timora return refund failed:", error)
    return NextResponse.json({ error: "Could not process the refund request." }, { status: 500 })
  }
}
