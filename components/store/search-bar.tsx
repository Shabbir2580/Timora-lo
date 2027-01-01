"use client"

import { useEffect, useId, useRef, useState } from "react"
import Link from "next/link"
import { SmartImage } from "./smart-image"
import { useRouter } from "next/navigation"
import { Search, Clock, TrendingUp, X } from "lucide-react"
import { cn } from "@/lib/utils"
import { createClient } from "@/lib/supabase/client"
import { useLanguage } from "@/lib/language-context"

type SearchProduct = {
  id: string
  name: string
  slug: string
  category: string | null
  description: string | null
  image_url: string | null
  images: string[] | null
}

const RECENT_SEARCHES_KEY = "timora-recent-searches-v1"

export function SearchBar({ className, initialQuery = "", luxury = false }: { className?: string; initialQuery?: string; luxury?: boolean }) {
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState(initialQuery)
  const [recentSearches, setRecentSearches] = useState<string[]>([])
  const [matches, setMatches] = useState<SearchProduct[]>([])
  const [loading, setLoading] = useState(false)
  const [searchError, setSearchError] = useState(false)
  const [popularCategories, setPopularCategories] = useState<string[]>([])
  const [categoriesLoaded, setCategoriesLoaded] = useState(false)
  const router = useRouter()
  const { t } = useLanguage()
  const containerRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const suggestionsId = useId()

  useEffect(() => {
    setQuery(initialQuery)
  }, [initialQuery])
  useEffect(() => {
    if (!open || categoriesLoaded) return
    let active = true
    async function loadPopularCategories() {
      try {
        const supabase = createClient()
        const { data, error } = await supabase
          .from("products")
          .select("category")
          .eq("is_active", true)
          .not("category", "is", null)
          .order("category", { ascending: true })
          .limit(500)
        if (error) throw error
        const counts = new Map<string, number>()
        for (const row of data ?? []) {
          const category = typeof row.category === "string" ? row.category.trim() : ""
          if (category && category.toLowerCase() !== "other") {
            counts.set(category, (counts.get(category) ?? 0) + 1)
          }
        }
        const categories = [...counts.entries()]
          .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
          .slice(0, 5)
          .map(([category]) => category)
        if (active) { setPopularCategories(categories); setCategoriesLoaded(true) }
      } catch (error) {
        console.error("Could not load live search categories:", error)
        if (active) setPopularCategories([])
      }
    }
    void loadPopularCategories()
    return () => { active = false }
  }, [open, categoriesLoaded])


  useEffect(() => {
    try {
      const stored = window.localStorage.getItem(RECENT_SEARCHES_KEY)
      if (!stored) return
      const parsed: unknown = JSON.parse(stored)
      if (Array.isArray(parsed)) {
        setRecentSearches(parsed.filter((item): item is string => typeof item === "string" && item.trim().length > 0).slice(0, 5))
      }
    } catch {
      // Search still works when browser storage is unavailable or blocked.
    }
  }, [])

  useEffect(() => {
    if (!open) return

    const handlePointerDown = (event: PointerEvent) => {
      if (event.target instanceof Node && !containerRef.current?.contains(event.target)) {
        setOpen(false)
      }
    }
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape" && containerRef.current?.contains(document.activeElement)) {
        inputRef.current?.focus()
        setOpen(false)
      }
    }
    document.addEventListener("pointerdown", handlePointerDown)
    document.addEventListener("keydown", handleKeyDown)
    return () => {
      document.removeEventListener("pointerdown", handlePointerDown)
      document.removeEventListener("keydown", handleKeyDown)
    }
  }, [open])

  useEffect(() => {
    if (!open) return

    let active = true
    setLoading(true)
    setSearchError(false)
    setMatches([])
    const timer = window.setTimeout(async () => {
      try {
        const supabase = createClient()
        const term = query.trim()
        const baseQuery = () => supabase
          .from("products")
          .select("id,name,slug,category,description,image_url,images")
          .eq("is_active", true)
          .order("created_at", { ascending: false })
          .limit(5)

        let found: SearchProduct[]
        if (term) {
          // Match multi-word searches using the same all-words rule as the catalogue.
          const terms = term.split(/\s+/).filter(Boolean).slice(0, 5)
          const escapedTerms = terms.map((word) => word.replace(/[%_\\]/g, "\\$&"))
          const matchesByWord = await Promise.all(escapedTerms.map(async (word) => {
            const pattern = `%${word}%`
            const [nameResult, categoryResult, descriptionResult] = await Promise.all([
              supabase.from("products").select("id,name,slug,category,description,image_url,images").eq("is_active", true).ilike("name", pattern).order("created_at", { ascending: false }).limit(100),
              supabase.from("products").select("id,name,slug,category,description,image_url,images").eq("is_active", true).ilike("category", pattern).order("created_at", { ascending: false }).limit(100),
              supabase.from("products").select("id,name,slug,category,description,image_url,images").eq("is_active", true).ilike("description", pattern).order("created_at", { ascending: false }).limit(100),
            ])
            if (nameResult.error) throw nameResult.error
            if (categoryResult.error) throw categoryResult.error
            if (descriptionResult.error) throw descriptionResult.error
            return new Map([
              ...((nameResult.data ?? []) as SearchProduct[]),
              ...((categoryResult.data ?? []) as SearchProduct[]),
              ...((descriptionResult.data ?? []) as SearchProduct[]),
            ].map((product) => [product.id, product]))
          }))
          const firstWordMatches = matchesByWord[0] ?? new Map<string, SearchProduct>()
          found = [...firstWordMatches.values()]
            .filter((product) => matchesByWord.every((products) => products.has(product.id)))
            .sort((a, b) => a.name.localeCompare(b.name))
            .slice(0, 5)
        } else {
          const { data, error } = await baseQuery()
          if (error) throw error
          found = (data ?? []) as SearchProduct[]
        }
        if (active) setMatches(found)
      } catch (error) {
        console.error("Could not load live search suggestions:", error)
        if (active) {
          setMatches([])
          setSearchError(true)
        }
      } finally {
        if (active) setLoading(false)
      }
    }, 350)

    return () => {
      active = false
      window.clearTimeout(timer)
    }
  }, [open, query])

  function submit(term: string) {
    const normalized = term.trim().replace(/\s+/g, " ").slice(0, 120)
    if (!normalized) return
    const nextRecent = [normalized, ...recentSearches.filter((item) => item.toLowerCase() !== normalized.toLowerCase())].slice(0, 5)
    setRecentSearches(nextRecent)
    try {
      window.localStorage.setItem(RECENT_SEARCHES_KEY, JSON.stringify(nextRecent))
    } catch {
      // A blocked storage write should never prevent a customer from searching.
    }
    setOpen(false)
    router.push(`/products?q=${encodeURIComponent(normalized)}`)
  }

  function clearHistory() {
    setRecentSearches([])
    try { window.localStorage.removeItem(RECENT_SEARCHES_KEY) } catch { /* Search still works. */ }
    inputRef.current?.focus()
  }

  function changeQuery(value: string) {
    setQuery(value)
    setMatches([])
    setSearchError(false)
    setLoading(true)
    setOpen(true)
  }

  return (
    <div
      ref={containerRef}
      className={cn("relative", className)}
      onBlur={(event) => {
        // The outside pointer handler already closes the menu. Avoid removing
        // a suggestion before touch browsers activate it.
        if (event.relatedTarget && !event.currentTarget.contains(event.relatedTarget)) setOpen(false)
      }}
    >
      <form
        onSubmit={(e) => {
          e.preventDefault()
          submit(query)
        }}
        role="search"
      >
        <div className={cn(
          "group flex min-h-11 items-center gap-2.5 rounded-xl border px-3 py-2 transition-all duration-200 focus-within:ring-2",
          luxury
            ? "border-[#d4af37]/30 bg-[#11110f]/95 text-[#f5f1e8] shadow-[0_4px_18px_rgba(0,0,0,0.16)] focus-within:border-[#d4af37] focus-within:bg-[#15140f] focus-within:ring-[#d4af37]/20"
            : "border-input bg-card focus-within:border-ring focus-within:ring-ring/30"
        )}>
          <button type="submit" aria-label={t("Submit search")} disabled={!query.trim()} className="grid size-8 shrink-0 place-items-center rounded-md text-muted-foreground hover:text-foreground disabled:opacity-60"><Search className="size-4" aria-hidden /></button>
          <input
            ref={inputRef}
            type="search"
            value={query}
            onChange={(e) => changeQuery(e.target.value)}
            onFocus={() => setOpen(true)}
            placeholder={t("Search products and categories...")}
            aria-label={t("Search products")}
            aria-controls={open ? suggestionsId : undefined}
            maxLength={120}
            className={cn("min-w-0 w-full bg-transparent text-sm outline-none", luxury ? "text-[#f5f1e8] placeholder:text-white/45" : "placeholder:text-muted-foreground")}
          />
          {query && (
            <button
              type="button"
              onClick={() => { changeQuery(""); inputRef.current?.focus() }}
              aria-label={t("Clear search")}
              className="grid size-8 shrink-0 place-items-center rounded-lg text-muted-foreground hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring"
            >
              <X className="size-4" aria-hidden />
            </button>
          )}
        </div>
      </form>

      {open && (
        <div id={suggestionsId} role="region" aria-label="Search suggestions" className={cn(
          "absolute top-full z-[80] mt-2 max-h-[min(72vh,560px)] overflow-y-auto overscroll-contain rounded-2xl border shadow-[0_24px_70px_rgba(0,0,0,0.62)]",
          luxury
            ? "left-0 right-0 w-full 2xl:left-auto 2xl:w-[min(420px,calc(100vw-24px))] border-[#d4af37]/30 bg-[#11110f] text-[#f5f1e8] ring-1 ring-white/[0.04]"
            : "left-0 right-0 border-border bg-popover"
        )}>
          {!query && (
            <div className={cn("grid gap-4 p-4 sm:grid-cols-2", luxury && "bg-gradient-to-br from-[#d4af37]/[0.06] via-transparent to-transparent")}>
              <div>
                <p className="mb-2 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                  <Clock className="size-3.5" aria-hidden /> {t("Recent searches")}
                </p>
                {recentSearches.length > 0 && <button type="button" onClick={clearHistory} className="mb-2 min-h-8 text-xs text-muted-foreground underline hover:text-foreground">{t("Clear search history")}</button>}
                <ul className="space-y-1">
                  {recentSearches.length === 0 && <li className="px-2.5 py-2 text-xs text-muted-foreground">Your recent searches will appear here.</li>}
                  {recentSearches.map((term) => (
                    <li key={term}>
                      <button
                        type="button"
                        onClick={() => submit(term)}
                        className={cn("w-full rounded-lg px-2.5 py-2 text-left text-sm transition-colors", luxury ? "text-white/75 hover:bg-[#d4af37]/10 hover:text-[#f5d76e]" : "hover:bg-accent")}
                      >
                        {term}
                      </button>
                    </li>
                  ))}
                </ul>
              </div>
              <div>
                <p className="mb-2 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                  <TrendingUp className="size-3.5" aria-hidden /> {t("Popular categories")}
                </p>
                <ul className="space-y-1">
                  {popularCategories.length === 0 && <li className="px-2.5 py-2 text-xs text-muted-foreground">No suggestions available yet.</li>}
                  {popularCategories.map((term) => (
                    <li key={term}>
                      <button
                        type="button"
                        onClick={() => submit(term)}
                        className={cn("w-full rounded-lg px-2.5 py-2 text-left text-sm transition-colors", luxury ? "text-white/75 hover:bg-[#d4af37]/10 hover:text-[#f5d76e]" : "hover:bg-accent")}
                      >
                        {term}
                      </button>
                    </li>
                  ))}
                </ul>
              </div>
            </div>
          )}

          <div className={cn("border-t p-3", luxury ? "border-white/10 bg-[#0d0d0b]/70" : "border-border")}>
            <p className={cn("px-2 py-1.5 text-[10px] font-semibold uppercase tracking-[0.16em]", luxury ? "text-[#d4af37]" : "text-muted-foreground")}>
              {query ? "Live catalogue matches" : "Recently added products"}
            </p>
            {loading ? (
              <p role="status" className="px-2 py-3 text-sm text-muted-foreground">Searching the live catalogue…</p>
            ) : searchError ? (
              <div className="px-2 py-3">
                <p role="status" className="text-sm text-muted-foreground">Quick suggestions are temporarily unavailable.</p>
                {query.trim() && <button type="button" onClick={() => submit(query)} className={cn("mt-2 text-sm font-medium hover:underline", luxury ? "text-[#f5d76e]" : "text-primary")}>Search all products for “{query.trim()}”</button>}
              </div>
            ) : matches.length === 0 ? (
              <div className="px-2 py-3">
                <p className="text-sm text-muted-foreground">{query.trim() ? `No products match “${query.trim()}”.` : "No active products are available yet."}</p>
                {query.trim() && <button type="button" onClick={() => submit(query)} className="mt-2 text-sm font-medium text-primary hover:underline">Search the full catalogue</button>}
              </div>
            ) : (
              <ul>
                {matches.map((product) => {
                  const image = product.image_url || product.images?.[0] || "/placeholder.svg"
                  return (
                    <li key={product.id}>
                      <Link
                        href={`/product/${product.slug}`}
                        onClick={() => setOpen(false)}
                        className={cn("flex items-center gap-3 rounded-xl px-2.5 py-2.5 transition-colors", luxury ? "hover:bg-white/[0.06]" : "hover:bg-accent")}
                      >
                        <div className={cn("grid size-12 shrink-0 place-items-center overflow-hidden rounded-xl border", luxury ? "border-white/10 bg-[#1b1913]" : "border-border bg-secondary")}>
                          <SmartImage src={image} alt="" className="size-12 object-contain p-1" />
                        </div>
                        <div className="min-w-0 flex-1">
                          <p className="truncate text-sm font-medium">{product.name}</p>
                          <p className="text-xs text-muted-foreground">{product.category || "Timora collection"}</p>
                        </div>
                      </Link>
                    </li>
                  )
                })}
              </ul>
            )}
            {query.trim() && !searchError && (
              <button type="button" onClick={() => submit(query)} className={cn("mt-1 w-full rounded px-2 py-2 text-left text-xs font-medium", luxury ? "text-[#f5d76e] hover:bg-white/10" : "text-primary hover:bg-accent")}>
                View all results for “{query.trim()}” →
              </button>
            )}
          </div>

          {!query && (
            <div className="flex flex-wrap gap-2 border-t border-border p-3">
              {popularCategories.map((term) => (
                <Link
                  key={term}
                  href={`/products?category=${encodeURIComponent(term.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, ""))}`}
                  onClick={() => setOpen(false)}
                  className={cn("rounded-full border px-3 py-1.5 text-xs font-medium transition-colors", luxury ? "border-[#d4af37]/25 bg-white/[0.02] text-white/75 hover:border-[#d4af37]/60 hover:bg-[#d4af37]/10 hover:text-[#f5d76e]" : "border-border hover:bg-accent")}
                >
                  {term.replace(/\b\w/g, (letter) => letter.toUpperCase())}
                </Link>
              ))}
            </div>
          )}
        </div>
      )}
    </div>
  )
}
