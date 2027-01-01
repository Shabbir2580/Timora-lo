"use client"

import Link from "next/link"
import { usePathname } from "next/navigation"
import { Home, LayoutGrid, Search, Heart, ShoppingCart } from "lucide-react"
import { cn } from "@/lib/utils"
import { useCart } from "@/lib/cart-context"
import { useLanguage } from "@/lib/language-context"

const tabs = [
  { href: "/", label: "Home", icon: Home },
  { href: "/products", label: "Categories", icon: LayoutGrid },
  { href: "/products#catalogue-search", label: "Search", icon: Search },
  { href: "/wishlist", label: "Wishlist", icon: Heart },
  { href: "/cart", label: "Cart", icon: ShoppingCart },
]

export function MobileBottomNav() {
  const pathname = usePathname()
  const { count } = useCart()
  const { t } = useLanguage()

  return (
    <nav aria-label="Quick navigation" className="fixed inset-x-0 bottom-0 z-40 border-t border-border bg-card pb-[env(safe-area-inset-bottom)] lg:hidden">
      <ul className="mx-auto flex max-w-md items-stretch justify-between px-1">
        {tabs.map(({ href, label, icon: Icon }) => {
          const active = href === "/" ? pathname === "/" : href === "/products" ? pathname === "/products" || pathname.startsWith("/category/") : !href.includes("#") && (pathname === href || pathname.startsWith(href + "/"))
          return (
            <li key={href} className="flex-1">
              <Link
                href={href}
                aria-current={active ? "page" : undefined}
                aria-label={label === "Cart" && count ? `${t(label)} (${count})` : undefined}
                className={cn(
                  "flex min-h-14 flex-col items-center justify-center gap-0.5 py-2 text-[10px] font-medium",
                  active ? "text-primary" : "text-muted-foreground",
                )}
              >
                <span className="relative">
                  <Icon className="size-5" aria-hidden />
                  {label === "Cart" && count > 0 && (
                    <span className="absolute -right-2 -top-1.5 grid size-4 min-w-4 place-items-center rounded-full bg-primary px-1 text-[9px] font-bold text-primary-foreground">
                      {count > 9 ? "9+" : count}
                    </span>
                  )}
                </span>
                {t(label)}
              </Link>
            </li>
          )
        })}
      </ul>
    </nav>
  )
}
