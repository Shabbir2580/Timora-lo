"use client"
import { useRouter } from "next/navigation"
import { useTransition } from "react"
import { RefreshCw } from "lucide-react"
export function RetryButton() {
  const router = useRouter()
  const [pending,startTransition] = useTransition()
  return <button type="button" disabled={pending} onClick={()=>startTransition(()=>router.refresh())} className="inline-flex min-h-11 shrink-0 items-center justify-center gap-2 rounded-lg border border-red-400/30 px-4 text-sm font-semibold hover:bg-red-500/10 disabled:opacity-60"><RefreshCw aria-hidden="true" className={pending?"size-4 animate-spin motion-reduce:animate-none":"size-4"}/>{pending?"Retrying…":"Try again"}</button>
}
