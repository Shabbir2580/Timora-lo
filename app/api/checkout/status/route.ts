import { NextResponse } from "next/server"
import { createClient } from "@/lib/supabase/server"
import { availablePaymentProviders } from "@/lib/payment-availability"

export const dynamic = "force-dynamic"
export async function GET() {
  const headers = {"Cache-Control":"no-store"}
  try {
    const db = await createClient()
    const [availability,methods] = await Promise.all([
      db.rpc("get_checkout_availability"),
      db.rpc("get_enabled_payment_methods"),
    ])
    if (availability.error || methods.error) return NextResponse.json({available:false,methods:[]},{status:503,headers})
    const enabled = availablePaymentProviders(methods.data)
    return NextResponse.json({available:availability.data===true && enabled.length>0,methods:enabled},{headers})
  } catch {
    return NextResponse.json({available:false,methods:[]},{status:503,headers})
  }
}
