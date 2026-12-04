"use client"

import { useCallback, useEffect, useState, type FormEvent } from "react"
import Link from "next/link"
import { useRouter } from "next/navigation"
import { ArrowLeft, Building2, CheckCircle2, LoaderCircle, LogOut, RefreshCw, Save, ShieldCheck } from "lucide-react"
import { createClient } from "@/lib/supabase/client"

type StoreProfile = {
  business_name: string
  business_address: string
  gstin: string
  support_email: string
  support_phone: string
  return_policy: string
  invoice_prefix: string
}

const emptyProfile: StoreProfile = {
  business_name: "Timora",
  business_address: "",
  gstin: "",
  support_email: "",
  support_phone: "",
  return_policy: "",
  invoice_prefix: "TM",
}

const fields: Array<{ key: keyof StoreProfile; label: string; hint: string; multiline?: boolean }> = [
  { key: "business_name", label: "Legal / business display name", hint: "Name displayed as the seller on invoices." },
  { key: "business_address", label: "Registered business address", hint: "Full address to print on the invoice.", multiline: true },
  { key: "gstin", label: "GSTIN (optional)", hint: "Enter only a valid GSTIN belonging to the business." },
  { key: "support_email", label: "Customer support email", hint: "Shown on customer invoices." },
  { key: "support_phone", label: "Customer support phone", hint: "Shown on customer invoices." },
  { key: "return_policy", label: "Return / support note", hint: "Short customer-facing policy note, up to 2,000 characters.", multiline: true },
  { key: "invoice_prefix", label: "Invoice number prefix", hint: "For example TM. Existing invoice IDs retain their current year and order-derived suffix." },
]

export default function AdminSettingsPage() {
  const router = useRouter()
  const [profile, setProfile] = useState<StoreProfile>(emptyProfile)
  const [checking, setChecking] = useState(true)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState("")
  const [notice, setNotice] = useState("")

  const load = useCallback(async () => {
    setLoading(true)
    setError("")
    try {
      const supabase = createClient()
      const { data, error: queryError } = await supabase.from("store_profile_settings").select("business_name,business_address,gstin,support_email,support_phone,return_policy,invoice_prefix").eq("id", 1).maybeSingle()
      if (queryError) throw queryError
      if (data) setProfile({
        business_name: data.business_name ?? "Timora",
        business_address: data.business_address ?? "",
        gstin: data.gstin ?? "",
        support_email: data.support_email ?? "",
        support_phone: data.support_phone ?? "",
        return_policy: data.return_policy ?? "",
        invoice_prefix: data.invoice_prefix ?? "TM",
      })
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not load store settings. Confirm the latest database migration is applied.")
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
        if (authError || !user) { router.replace("/login?next=%2Fadmin%2Fsettings"); return }
        const { data: staff, error: roleError } = await supabase.from("staff_roles").select("role").eq("user_id", user.id).maybeSingle()
        if (roleError) throw roleError
        if (!staff || staff.role !== "admin") { router.replace("/admin"); return }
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

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setSaving(true); setError(""); setNotice("")
    const cleaned = Object.fromEntries(Object.entries(profile).map(([key, value]) => [key, value.trim()])) as StoreProfile
    if (!cleaned.business_name || !cleaned.invoice_prefix) {
      setError("Business name and invoice prefix are required."); setSaving(false); return
    }
    if (cleaned.support_email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(cleaned.support_email)) {
      setError("Enter a valid support email address."); setSaving(false); return
    }
    const normalizedGstin = cleaned.gstin.toUpperCase()
    if (normalizedGstin && !/^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/.test(normalizedGstin)) {
      setError("Enter a GSTIN in the standard 15-character format, or leave it blank."); setSaving(false); return
    }
    try {
      const supabase = createClient()
      const { data: { user } } = await supabase.auth.getUser()
      if (!user) throw new Error("Your session expired. Sign in again.")
      const { error: saveError } = await supabase.from("store_profile_settings").upsert({
        id: 1,
        business_name: cleaned.business_name,
        business_address: cleaned.business_address || null,
        gstin: normalizedGstin || null,
        support_email: cleaned.support_email || null,
        support_phone: cleaned.support_phone || null,
        return_policy: cleaned.return_policy || null,
        invoice_prefix: cleaned.invoice_prefix.toUpperCase(),
        updated_by: user.id,
        updated_at: new Date().toISOString(),
      }, { onConflict: "id" })
      if (saveError) throw saveError
      setProfile(cleaned)
      setNotice("Store profile saved. New invoices will use these details.")
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not save store settings.")
    } finally {
      setSaving(false)
    }
  }

  async function signOut() {
    const supabase = createClient()
    await supabase.auth.signOut()
    router.replace("/login")
  }

  if (checking) return <main className="grid min-h-screen place-items-center bg-[#090a0b] text-[#e8d39b]"><LoaderCircle className="size-7 animate-spin" /></main>

  return (
    <main className="min-h-screen bg-[#090a0b] px-4 py-8 text-[#f6f5f0] sm:px-7 lg:px-10">
      <div className="mx-auto max-w-4xl">
        <header className="mb-8 flex flex-wrap items-center justify-between gap-4">
          <div>
            <Link href="/admin" className="inline-flex items-center gap-2 text-xs text-white/45 hover:text-white"><ArrowLeft className="size-4" /> Admin dashboard</Link>
            <div className="mt-5 flex items-center gap-3"><div className="grid size-11 place-items-center rounded-xl border border-[#d9b65d]/25 bg-[#d9b65d]/10 text-[#d9b65d]"><Building2 className="size-5" /></div><div><p className="text-[10px] uppercase tracking-[.2em] text-[#d9b65d]">Timora configuration</p><h1 className="mt-1 text-2xl font-semibold">Store & invoice settings</h1></div></div>
            <p className="mt-3 max-w-2xl text-sm leading-6 text-white/45">Manage the seller identity and customer contact details printed on invoices. Changes apply to invoices generated after saving.</p>
          </div>
          <button onClick={signOut} className="inline-flex min-h-10 items-center gap-2 rounded-xl border border-white/10 px-3 text-xs text-white/55 hover:text-white"><LogOut className="size-4" /> Sign out</button>
        </header>

        <section className="rounded-2xl border border-white/[0.09] bg-[#101112] p-5 sm:p-7">
          <div className="mb-6 flex items-center justify-between gap-3"><div><h2 className="font-semibold">Seller profile</h2><p className="mt-1 text-xs text-white/40">Optional legal and support information stays blank until you provide it.</p></div><ShieldCheck className="size-5 text-[#d9b65d]" /></div>
          {error && <p role="alert" className="mb-4 rounded-xl border border-red-300/20 bg-red-300/[0.06] p-3 text-sm text-red-200">{error}</p>}
          {notice && <p role="status" className="mb-4 flex items-center gap-2 rounded-xl border border-emerald-300/20 bg-emerald-300/[0.06] p-3 text-sm text-emerald-200"><CheckCircle2 className="size-4" />{notice}</p>}
          <form onSubmit={save} className="space-y-5">
            <div className="grid gap-5 sm:grid-cols-2">
              {fields.map((field) => <label key={field.key} className={field.multiline ? "sm:col-span-2" : ""}>
                <span className="block text-sm font-medium text-white/85">{field.label}</span>
                <span className="mt-1 block text-xs text-white/40">{field.hint}</span>
                {field.multiline
                  ? <textarea value={profile[field.key]} onChange={event => setProfile(current => ({ ...current, [field.key]: event.target.value }))} maxLength={field.key === "return_policy" ? 2000 : 500} rows={field.key === "return_policy" ? 4 : 3} className="mt-2 w-full rounded-xl border border-white/10 bg-black/25 px-3 py-3 text-sm text-white outline-none transition focus:border-[#d9b65d]/50" />
                  : <input value={profile[field.key]} onChange={event => setProfile(current => ({ ...current, [field.key]: event.target.value }))} maxLength={field.key === "business_name" ? 120 : field.key === "gstin" ? 20 : field.key === "support_email" ? 254 : field.key === "support_phone" ? 30 : 12} className="mt-2 min-h-11 w-full rounded-xl border border-white/10 bg-black/25 px-3 text-sm text-white outline-none transition focus:border-[#d9b65d]/50" />}
              </label>)}
            </div>
            <div className="rounded-xl border border-amber-200/15 bg-amber-200/[0.04] p-4 text-xs leading-5 text-amber-100/70">Entering a GSTIN here only displays the identifier. This setting does not calculate GST, determine tax rates, or convert the invoice into a tax invoice. Configure tax treatment separately with your accountant before using tax invoices.</div>
            <div className="flex flex-wrap items-center justify-between gap-3 border-t border-white/[0.07] pt-5">
              <button type="button" onClick={() => void load()} disabled={loading || saving} className="inline-flex min-h-10 items-center gap-2 rounded-xl border border-white/10 px-4 text-xs text-white/60 disabled:opacity-50"><RefreshCw className={`size-3.5 ${loading ? "animate-spin" : ""}`} /> Reload</button>
              <button type="submit" disabled={saving || loading} className="inline-flex min-h-11 items-center gap-2 rounded-xl bg-[#d9b65d] px-5 text-sm font-semibold text-[#17140b] transition hover:bg-[#ead49b] disabled:opacity-50"><Save className="size-4" />{saving ? "Saving..." : "Save store profile"}</button>
            </div>
          </form>
        </section>
        <p className="mt-5 text-center text-[11px] text-white/30">Only administrator accounts can change these settings.</p>
      </div>
    </main>
  )
}
