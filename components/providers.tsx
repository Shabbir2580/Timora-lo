"use client"

import type { ReactNode } from "react"
import { CartProvider } from "@/lib/cart-context"
import { GoldCursor } from "@/components/store/gold-cursor"
import { LanguageProvider } from "@/lib/language-context"
import { CartReturnBanner } from "@/components/store/cart-return-banner"

export function Providers({ children }: { children: ReactNode }) {
  return <LanguageProvider><CartProvider><GoldCursor />{children}<CartReturnBanner /></CartProvider></LanguageProvider>
}
