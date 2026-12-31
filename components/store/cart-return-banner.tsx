"use client"
import { useEffect,useState } from "react"
import Link from "next/link"
import { usePathname } from "next/navigation"
import { useCart } from "@/lib/cart-context"
import { useLanguage } from "@/lib/language-context"
export function CartReturnBanner(){
  const {hydrated,count}=useCart()
  const path=usePathname()
  const {t}=useLanguage()
  const [show,setShow]=useState(false)
  useEffect(()=>{if(!hydrated||!count)return;try{const last=Number(localStorage.getItem("timora-cart-last-visit")||0);const dismissed=sessionStorage.getItem("timora-cart-return-dismissed");if(last>0&&Date.now()-last>=30*60*1000&&!dismissed)setShow(true);localStorage.setItem("timora-cart-last-visit",String(Date.now()))}catch{}},[hydrated,count])
  useEffect(()=>{if(!hydrated||count)return;setShow(false);try{localStorage.removeItem("timora-cart-last-visit");sessionStorage.removeItem("timora-cart-return-dismissed")}catch{}},[hydrated,count])
  function dismiss(){setShow(false);try{sessionStorage.setItem("timora-cart-return-dismissed","1")}catch{}}
  if(!show||!count||path.startsWith("/admin")||path.startsWith("/checkout")||path==="/cart"||path.startsWith("/auth")||path==="/login"||path==="/register"||path.startsWith("/orders")||path.startsWith("/account")||path.startsWith("/addresses")||path.startsWith("/sell")||path.startsWith("/support"))return null
  return <aside aria-label="Saved shopping bag" className="fixed bottom-24 left-3 right-3 z-30 mx-auto max-w-md rounded-xl border border-[#d4af37]/40 bg-[#11110f] p-4 text-white shadow-xl lg:bottom-5 lg:left-auto lg:right-5"><div className="flex justify-between gap-3"><p className="text-sm font-semibold">{t("Your shopping bag is still saved")}</p><button type="button" onClick={dismiss} aria-label="Dismiss saved bag reminder" className="grid size-11 shrink-0 place-items-center rounded-lg text-white/70 hover:bg-white/10">×</button></div><p className="mt-1 text-xs text-white/60">{count} saved items on this browser. Prices and availability are confirmed at checkout.</p><Link href="/cart" onClick={dismiss} className="mt-3 inline-flex min-h-10 items-center rounded-lg bg-[#d4af37] px-4 text-sm font-semibold text-black">{t("Resume shopping")}</Link></aside>
}
