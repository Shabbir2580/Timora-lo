"use client"
import { useEffect,useState } from "react"

export type CheckoutProvider = "cod"|"upi_qr"|"razorpay"|"whatsapp"
type CheckoutStatus = {available:boolean;methods:CheckoutProvider[]}
export function useCheckoutStatus() {
  const [status,setStatus] = useState<CheckoutStatus|null>(null)
  const [attempt,setAttempt] = useState(0)
  useEffect(()=>{
    const controller = new AbortController()
    const timeout = setTimeout(()=>controller.abort(),10000)
    let active = true
    setStatus(null)
    async function load(){
      try {
        const response = await fetch("/api/checkout/status",{cache:"no-store",signal:controller.signal})
        if(!response.ok) throw new Error("Unavailable")
        const data = await response.json()
        const methods = (Array.isArray(data.methods)?data.methods:[]).filter((x:unknown):x is CheckoutProvider=>typeof x==="string" && ["cod","upi_qr","razorpay","whatsapp"].includes(x))
        if(active)setStatus({available:data.available===true&&methods.length>0,methods})
      }catch{if(active)setStatus({available:false,methods:[]})}finally{clearTimeout(timeout)}
    }
    void load()
    return()=>{active=false;clearTimeout(timeout);controller.abort()}
  },[attempt])
  return {status,retry:()=>setAttempt(value=>value+1)}
}
