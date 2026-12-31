
"use client"

import {
  createContext,
  useContext,
  useEffect,
  useMemo,
  useState,
  type ReactNode,
} from "react"
import { type Product } from "./data"

export interface CartLine {
  product: Product
  variant: string
  quantity: number
}

interface CartState {
  lines: CartLine[]
  wishlist: string[]
  hydrated: boolean
  saveForLater: (id: string, variant?: string) => void
  addToCart: (product: Product, variant?: string, quantity?: number) => void
  removeFromCart: (id: string, variant?: string) => void
  setQuantity: (id: string, quantity: number, variant?: string) => void
  toggleWishlist: (id: string) => void
  clearCart: () => void
  count: number
  subtotal: number
}

const CartContext = createContext<CartState | null>(null)

const STORAGE_KEY = "timora-shopping-state-v1"
const DEFAULT_MAX_QUANTITY = 99

function isLiveProductId(id: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(id)
}

export function maxQuantity(product: Product): number {
  if (product.stock === "out_of_stock") return 0

  if (typeof product.stockCount === "number" && Number.isFinite(product.stockCount)) {
    return Math.min(DEFAULT_MAX_QUANTITY, Math.max(0, Math.floor(product.stockCount)))
  }

  return DEFAULT_MAX_QUANTITY
}

function isValidQuantity(quantity: number): boolean {
  return Number.isFinite(quantity) && quantity > 0
}

function normalizeQuantity(product: Product, quantity: number): number {
  const limit = maxQuantity(product)

  if (limit === 0 || !isValidQuantity(quantity)) return 0

  return Math.min(limit, Math.max(1, Math.floor(quantity)))
}

function normalizeVariant(_product: Product, _variant: string): string {
  // The live order API and database currently support only the Default option.
  // Normalize old localStorage entries so stale preview colours cannot make checkout fail.
  return "Default"
}

function recordAttributedAddToCart(productId: string) {
  try {
    if (typeof window === "undefined") return
    const raw = window.sessionStorage.getItem("timora_last_ad_click")
    if (!raw) return
    const attribution = JSON.parse(raw) as {
      campaignId?: unknown
      clickId?: unknown
      placement?: unknown
      at?: unknown
    }
    const validPlacements = [
      "homepage_hero",
      "featured_product",
      "category_banner",
      "deals_banner",
      "homepage_secondary",
    ]
    if (
      typeof attribution.campaignId !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(attribution.campaignId) ||
      typeof attribution.clickId !== "string" ||
      !/^[0-9a-f-]{36}$/i.test(attribution.clickId) ||
      typeof attribution.placement !== "string" ||
      !validPlacements.includes(attribution.placement) ||
      typeof attribution.at !== "number" ||
      !Number.isFinite(attribution.at) ||
      Date.now() - attribution.at < 0 ||
      Date.now() - attribution.at > 30 * 24 * 60 * 60 * 1000
    ) return

    void import("@/lib/supabase/client").then(({ createClient }) => {
      const supabase = createClient()
      return supabase.rpc("record_ad_event", {
        p_event_key: crypto.randomUUID(),
        p_campaign_id: attribution.campaignId as string,
        p_event_type: "add_to_cart",
        p_placement: attribution.placement as string,
        p_product_id: productId,
        p_order_id: null,
        p_click_id: attribution.clickId as string,
        p_session_key: window.sessionStorage.getItem("timora_ad_session"),
      })
    }).catch(() => {
      // Attribution is optional and must never block adding a product to the cart.
    })
  } catch {
    // Ignore unavailable storage or malformed attribution; shopping must continue.
  }
}

function restoreCartLine(value: unknown): CartLine | null {
  if (!value || typeof value !== "object") return null

  const saved = value as Partial<CartLine>

  if (
    !saved.product ||
    typeof saved.product !== "object" ||
    typeof saved.product.id !== "string" ||
    !isLiveProductId(saved.product.id) ||
    typeof saved.product.name !== "string" ||
    typeof saved.product.slug !== "string" ||
    typeof saved.product.price !== "number" ||
    typeof saved.variant !== "string" ||
    !isValidQuantity(saved.quantity as number)
  ) {
    return null
  }

  // Keep the saved product itself. Database products are not in lib/data.ts.
  const product = saved.product as Product
  const quantity = normalizeQuantity(product, saved.quantity as number)

  if (quantity === 0) return null

  return {
    product,
    variant: normalizeVariant(product, saved.variant),
    quantity,
  }
}

function restoreWishlist(value: unknown): string[] {
  if (!Array.isArray(value)) return []

  // Only UUID-backed live catalogue products can be persisted in the wishlist.
  return Array.from(new Set(value.filter((id): id is string => typeof id === "string" && isLiveProductId(id))))
}

export function CartProvider({ children }: { children: ReactNode }) {
  const [lines, setLines] = useState<CartLine[]>([])
  const [wishlist, setWishlist] = useState<string[]>([])
  const [hydrated, setHydrated] = useState(false)

  useEffect(() => {
    try {
      const saved = window.localStorage.getItem(STORAGE_KEY)

      if (saved) {
        const parsed: unknown = JSON.parse(saved)

        if (parsed && typeof parsed === "object") {
          const state = parsed as { lines?: unknown; wishlist?: unknown }

          if (Array.isArray(state.lines)) {
            const restored = state.lines
              .map(restoreCartLine)
              .filter((line): line is CartLine => line !== null)

            const merged = restored.reduce<CartLine[]>((result, line) => {
              const existing = result.find(
                (item) =>
                  item.product.id === line.product.id &&
                  item.variant === line.variant,
              )

              if (existing) {
                existing.quantity = normalizeQuantity(
                  line.product,
                  existing.quantity + line.quantity,
                )
              } else {
                result.push({ ...line })
              }

              return result.filter((item) => item.quantity > 0)
            }, [])

            setLines(merged)
          }

          setWishlist(restoreWishlist(state.wishlist))
        }
      }
    } catch (error) {
      console.warn("Timora saved cart could not be restored.", error)
    } finally {
      setHydrated(true)
    }
  }, [])

  useEffect(() => {
    if (!hydrated) return

    try {
      window.localStorage.setItem(
        STORAGE_KEY,
        JSON.stringify({ lines, wishlist }),
      )
    } catch (error) {
      console.warn("Timora cart could not be saved in this browser.", error)
    }
  }, [hydrated, lines, wishlist])

  function addToCart(
    product: Product,
    variant = product.colors?.[0] ?? "Default",
    quantity = 1,
  ) {
    // Only database-backed products may enter a real cart. Sample catalogue entries are previews.
    if (!product || typeof product.id !== "string" || !isLiveProductId(product.id)) return

    const safeVariant = normalizeVariant(product, variant)
    const safeQuantity = normalizeQuantity(product, quantity)

    if (safeQuantity === 0) return

    recordAttributedAddToCart(product.id)

    setLines((previous) => {
      const existing = previous.find(
        (line) =>
          line.product.id === product.id &&
          line.variant === safeVariant,
      )

      if (existing) {
        const updatedQuantity = normalizeQuantity(
          product,
          existing.quantity + safeQuantity,
        )

        if (updatedQuantity === 0) {
          return previous.filter(
            (line) =>
              line.product.id !== product.id ||
              line.variant !== safeVariant,
          )
        }

        return previous.map((line) =>
          line.product.id === product.id && line.variant === safeVariant
            ? {
                ...line,
                product,
                quantity: updatedQuantity,
              }
            : line,
        )
      }

      return [...previous, { product, variant: safeVariant, quantity: safeQuantity }]
    })
  }

  function removeFromCart(id: string, variant?: string) {
    setLines((previous) =>
      previous.filter(
        (line) =>
          line.product.id !== id ||
          (variant !== undefined && line.variant !== variant),
      ),
    )
  }

  function setQuantity(id: string, quantity: number, variant?: string) {
    if (!isValidQuantity(quantity)) return

    setLines((previous) =>
      previous
        .map((line) => {
          const matches =
            line.product.id === id &&
            (variant === undefined || line.variant === variant)

          if (!matches) return line

          return {
            ...line,
            quantity: normalizeQuantity(line.product, quantity),
          }
        })
        .filter((line) => line.quantity > 0),
    )
  }

  function saveForLater(id: string, variant?: string) {
    if (!isLiveProductId(id)) return
    setWishlist((previous) => previous.includes(id) ? previous : [...previous, id])
    removeFromCart(id, variant)
  }

  function clearCart() {
    setLines([])
  }

  function toggleWishlist(id: string) {
    if (typeof id !== "string" || !isLiveProductId(id)) return

    setWishlist((previous) =>
      previous.includes(id)
        ? previous.filter((item) => item !== id)
        : [...previous, id],
    )
  }

  const count = useMemo(
    () => lines.reduce((total, line) => total + line.quantity, 0),
    [lines],
  )

  const subtotal = useMemo(
    () =>
      lines.reduce(
        (total, line) => total + line.product.price * line.quantity,
        0,
      ),
    [lines],
  )

  const value: CartState = {
    lines,
    wishlist,
    hydrated,
    saveForLater,
    addToCart,
    removeFromCart,
    setQuantity,
    toggleWishlist,
    clearCart,
    count,
    subtotal,
  }

  return (
    <CartContext.Provider value={value}>
      {children}
    </CartContext.Provider>
  )
}

export function useCart() {
  const context = useContext(CartContext)

  if (!context) {
    throw new Error("useCart must be used within CartProvider")
  }

  return context
}
