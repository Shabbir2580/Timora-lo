// Server-only payment configuration. Never return credentials to the browser.
export const paymentProviders = ["cod","upi_qr","razorpay","whatsapp"] as const
export type PaymentProvider = typeof paymentProviders[number]
export function configuredPaymentProviders(): PaymentProvider[] {
  const result: PaymentProvider[] = ["cod"]
  // Enable manual UPI only after the merchant has verified the published QR.
  if (process.env.TIMORA_UPI_VERIFIED === "true") result.push("upi_qr")
  if (process.env.TIMORA_WHATSAPP_ORDERS_ENABLED === "true") result.push("whatsapp")
  if (process.env.RAZORPAY_KEY_ID?.startsWith("rzp_live_") &&
      process.env.RAZORPAY_KEY_SECRET && process.env.RAZORPAY_WEBHOOK_SECRET &&
      process.env.NEXT_PUBLIC_SUPABASE_URL &&
      (process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY)) result.push("razorpay")
  return result
}
export function availablePaymentProviders(enabled: unknown): PaymentProvider[] {
  if (!Array.isArray(enabled)) return []
  return configuredPaymentProviders().filter(provider => enabled.includes(provider))
}
