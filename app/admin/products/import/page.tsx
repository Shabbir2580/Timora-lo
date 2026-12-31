"use client"

import { useEffect, useState } from "react"
import Link from "next/link"
import { createClient } from "@/lib/supabase/client"
import { importHeaders, validateProductImport, type ImportProduct } from "@/lib/product-import"
import { downloadCsv } from "@/lib/download-csv"
import { normalizeImageUrl } from "@/components/store/smart-image"

export default function BulkImportPage() {
  const [authorized,setAuthorized] = useState(false)
  const [checking,setChecking] = useState(true)
  const [busy,setBusy] = useState(false)
  const [rows,setRows] = useState<ImportProduct[]>([])
  const [errors,setErrors] = useState<string[]>([])
  const [notice,setNotice] = useState("")
  useEffect(()=>{ let active=true; async function verify(){try{const db=createClient();const {data:{user}}=await db.auth.getUser();if(!user)return;const {data,error}=await db.from("staff_roles").select("role").eq("user_id",user.id).maybeSingle();if(active&&!error&&data?.role==="admin")setAuthorized(true)}catch{}finally{if(active)setChecking(false)}}void verify();return()=>{active=false}},[])
  async function readFile(file: File | undefined) {
    setRows([]);setErrors([]);setNotice("")
    if(!file)return
    setBusy(true)
    try{if(file.size>500000)throw new Error("Maximum file size is 500 KB.");const result=validateProductImport(await file.text());setRows(result.products);setErrors(result.errors)}catch(e){setErrors([e instanceof Error?e.message:"Could not read file."])}finally{setBusy(false)}
  }
  async function importRows(){
    if(!authorized||busy||errors.length||!rows.length)return
    if(!window.confirm("Create "+rows.length+" hidden, zero-stock products? Existing products will not be updated."))return
    setBusy(true);setNotice("")
    try{
      const db=createClient();const {data:{user}}=await db.auth.getUser();if(!user)throw new Error("Sign in again.")
      const {data:staff,error:roleError}=await db.from("staff_roles").select("role").eq("user_id",user.id).maybeSingle()
      if(roleError||staff?.role!=="admin")throw new Error("Administrator access required.")
      const {data:existing,error:lookupError}=await db.from("products").select("slug").in("slug",rows.map(row=>row.slug))
      if(lookupError)throw lookupError
      if(existing?.length)throw new Error("Existing slugs: "+existing.map(row=>row.slug).join(", "))
      const payload=rows.map(row=>{const image=row.image_url?normalizeImageUrl(row.image_url):"";return {...row,image_url:image,images:image?[image]:[]}})
      const {error}=await db.from("products").insert(payload)
      if(error)throw error
      setNotice(rows.length+" hidden products created. Review listings and receive stock through the normal inventory workflow.");setRows([])
    }catch(e){setErrors([e&&typeof e==="object"&&"message" in e?String(e.message):"Import failed. Refresh the catalogue before retrying."])}finally{setBusy(false)}
  }
  return <main className="min-h-screen bg-[#090a0b] px-4 py-10 text-white"><div className="mx-auto max-w-5xl"><Link href="/admin/products" className="text-sm text-[#e3ca96]">← Products</Link><h1 className="mt-5 text-3xl font-semibold">Bulk product import</h1>
  {checking?<p className="mt-4">Checking access…</p>:!authorized?<p role="alert" className="mt-4">Administrator access required.</p>:<>
  <p className="mt-3 text-sm text-white/60">Download the template, enter up to 100 new products and review validation before importing. New listings are hidden with zero stock; existing listings are never overwritten.</p>
  <div className="mt-5 flex flex-wrap gap-3"><button type="button" onClick={()=>downloadCsv("timora-product-template.csv",[importHeaders,["Example watch","example-watch","Watches","Example description","499","699","","sale"]])} className="rounded-lg border border-[#c9a96e]/40 px-4 py-3 text-sm text-[#e3ca96]">Download template</button><label className="rounded-lg border border-white/20 p-3 text-sm">Choose CSV<input type="file" accept=".csv,text/csv" disabled={busy} onChange={e=>void readFile(e.target.files?.[0])} className="ml-2 max-w-full text-xs"/></label></div>
  {errors.length>0&&<div role="alert" className="mt-4 rounded-xl border border-red-300/25 p-4 text-sm text-red-200">{errors.map((error,i)=><p key={i}>{error}</p>)}</div>}
  {notice&&<p role="status" className="mt-4 text-emerald-200">{notice}</p>}
  {rows.length>0&&<><p className="mt-5 text-sm">{rows.length} valid rows. {errors.length} errors.</p><div className="mt-3 overflow-x-auto rounded-xl border border-white/10"><table className="w-full min-w-[500px] text-left text-sm"><thead><tr>{["Name","Slug","Category","Price (INR)"].map(h=><th className="p-3" key={h}>{h}</th>)}</tr></thead><tbody>{rows.map(row=><tr key={row.slug} className="border-t border-white/10"><td className="p-3">{row.name}</td><td className="p-3">{row.slug}</td><td className="p-3">{row.category}</td><td className="p-3">{row.price}</td></tr>)}</tbody></table></div><button type="button" disabled={busy||errors.length>0} onClick={()=>void importRows()} className="mt-4 rounded-lg bg-[#d4af37] px-5 py-3 font-semibold text-black disabled:opacity-40">{busy?"Working…":"Import hidden products"}</button></>}
  </>}</div></main>
}
