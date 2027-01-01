"use client"

import { useEffect, useRef, useState } from "react"
import Link from "next/link"
import { Bookmark, RotateCcw, Trash2 } from "lucide-react"
import { useCart } from "@/lib/cart-context"
import { useLanguage } from "@/lib/language-context"
import { createClient } from "@/lib/supabase/client"
import { isReorderProductId, planReorder, type LiveReorderProduct } from "@/lib/reorder"

type SavedItem = { productId: string; quantity: number }
type SavedCart = { items: SavedItem[]; updated_at: string; expires_at: string }

export function CartRecovery() {
  const { lines, hydrated, addToCart } = useCart()
  const { t } = useLanguage()
  const [signedIn, setSignedIn] = useState<boolean | null>(null)
  const [saved, setSaved] = useState<SavedCart | null>(null)
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState("")
  const [failed, setFailed] = useState(false)
  const activeOperation = useRef(false)
  const requestVersion = useRef(0)

  useEffect(() => {
    let active = true
    const db = createClient()
    async function load() {
      const version = ++requestVersion.current
      setSaved(null)
      setMessage("")
      try {
        const { data: { user }, error: authError } = await db.auth.getUser()
        if (!active || version !== requestVersion.current) return
        if (authError || !user) { setSignedIn(false); return }
        setSignedIn(true)
        const { data, error } = await db.from("saved_customer_carts").select("items,updated_at,expires_at").eq("user_id",user.id).maybeSingle()
        if (!active || version !== requestVersion.current) return
        if (error) throw error
        setSaved(data as SavedCart | null)
        setFailed(false)
      } catch {
        if (active && version === requestVersion.current) { setSignedIn(false); setFailed(true) }
      }
    }
    void load()
    const { data: { subscription } } = db.auth.onAuthStateChange((event) => {
      if (event === "SIGNED_OUT" || event === "SIGNED_IN") {
        ++requestVersion.current
        setSaved(null)
        setSignedIn(event === "SIGNED_OUT" ? false : null)
        setMessage("")
        // Avoid executing a second auth request inside the Supabase callback.
        setTimeout(() => { if (active) void load() }, 0)
      }
    })
    return () => { active = false; ++requestVersion.current; subscription.unsubscribe() }
  }, [])

  async function run(action: "save" | "restore" | "delete") {
    if (!hydrated || activeOperation.current || signedIn !== true) return
    activeOperation.current = true
    const version = requestVersion.current
    setBusy(true); setMessage(""); setFailed(false)
    try {
      const db = createClient()
      const { data: { user }, error: authError } = await db.auth.getUser()
      if (authError || !user || version !== requestVersion.current) throw new Error("Sign in again to recover your shopping bag.")
      if (action === "save") {
        const items = lines.map(line => ({productId:line.product.id,quantity:line.quantity}))
        if (!items.length || items.length > 50) throw new Error("Save between 1 and 50 products.")
        const { error } = await db.rpc("save_customer_cart",{p_items:items})
        if (error) throw error
        const { data, error: readError } = await db.from("saved_customer_carts").select("items,updated_at,expires_at").eq("user_id",user.id).single()
        if (readError) throw readError
        if (version !== requestVersion.current) return
        setSaved(data as SavedCart)
        setMessage("Shopping bag saved to your account.")
      } else if (action === "delete") {
        const { error } = await db.from("saved_customer_carts").delete().eq("user_id",user.id)
        if (error) throw error
        if (version !== requestVersion.current) return
        setSaved(null);setMessage("Saved bag removed.")
      } else {
        const { data, error } = await db.from("saved_customer_carts").select("items,updated_at,expires_at").eq("user_id",user.id).maybeSingle()
        if (error) throw error
        if (version !== requestVersion.current) return
        if (!data) {setSaved(null);setMessage("No saved bag is available.");return}
        const snapshot = data as SavedCart
        const items = Array.isArray(snapshot.items) ? snapshot.items.filter(item=>item && isReorderProductId(item.productId) && Number.isInteger(item.quantity) && item.quantity>=1 && item.quantity<=99) : []
        if (!items.length) throw new Error("No valid saved products remain.")
        const { data: rows, error: productError } = await db.from("products").select("id,name,slug,description,price,compare_at_price,category,image_url,images,tags,stock,is_active").in("id",items.map(item=>item.productId)).eq("is_active",true)
        if (productError) throw productError
        if (version !== requestVersion.current) return
        const missing = items.map(item=>({id:item.productId,product_id:item.productId,product_name:"Saved product",quantity:Math.max(0,item.quantity-lines.filter(line=>line.product.id===item.productId).reduce((sum,line)=>sum+line.quantity,0)),variant:"Default"})).filter(item=>item.quantity>0)
        const entries = planReorder(missing, (rows ?? []) as LiveReorderProduct[],lines)
        let restored = 0, unavailable = 0
        for (const entry of entries) {
          if (entry.product && entry.available>0) {addToCart(entry.product,"Default",entry.available);restored+=entry.available}
          unavailable+=Math.max(0,entry.requested-entry.available)
        }
        setSaved(snapshot)
        setMessage(restored ? `Restored ${restored} item(s) at current prices.${unavailable ? ` ${unavailable} unavailable unit(s) skipped.` : ""}` : unavailable ? "Saved products are currently unavailable." : "Your bag already contains the saved quantities.")
      }
    } catch (error) {
      if (version === requestVersion.current) {setFailed(true);setMessage(error && typeof error==="object" && "message" in error ? String(error.message) : "Saved bag could not be updated.")}
    } finally {activeOperation.current=false;setBusy(false)}
  }

  if (!hydrated || signedIn === null) return null
  return <section aria-label={t("Account shopping bag")} className="mb-6 rounded-2xl border border-border bg-card p-4 sm:p-5">
    <div className="flex flex-wrap items-start justify-between gap-3">
      <div className="min-w-0">
        <h2 className="flex items-center gap-2 text-sm font-semibold"><Bookmark className="size-4 text-primary" aria-hidden="true"/>{t("Account shopping bag")}</h2>
        <p className="mt-1 text-xs leading-5 text-muted-foreground">{t("Save your bag for another device. Saved bags remain available for 30 days; current prices and stock apply.")}</p>
        {saved && <p className="mt-2 text-xs text-muted-foreground">{t("Last saved")}: {new Date(saved.updated_at).toLocaleDateString("en-IN")}</p>}
      </div>
      {signedIn ? <div className="flex flex-wrap gap-2">
        <button type="button" disabled={busy||!lines.length||lines.length>50} onClick={()=>void run("save")} className="inline-flex min-h-11 items-center gap-2 rounded-lg border border-primary/30 px-3 text-xs font-semibold text-primary disabled:opacity-40">{t("Save bag")}</button>
        <button type="button" disabled={busy||!saved} onClick={()=>void run("restore")} className="inline-flex min-h-11 items-center gap-2 rounded-lg border border-border px-3 text-xs font-medium disabled:opacity-40"><RotateCcw className="size-3.5" aria-hidden="true"/>{t("Restore saved bag")}</button>
        {saved && <button type="button" disabled={busy} onClick={()=>void run("delete")} className="inline-flex min-h-11 items-center gap-2 rounded-lg border border-border px-3 text-xs text-muted-foreground disabled:opacity-40"><Trash2 className="size-3.5" aria-hidden="true"/>{t("Remove saved bag")}</button>}
      </div>:<Link href="/login?next=%2Fcart" className="inline-flex min-h-11 items-center rounded-lg border border-primary/30 px-3 text-xs font-semibold text-primary">{t("Sign in")}</Link>}
    </div>
    {message && <p role={failed?"alert":"status"} className={`mt-3 text-xs ${failed?"text-red-300":"text-muted-foreground"}`}>{message}</p>}
  </section>
}
