
"use client"

import { MobileBottomNav } from "@/components/store/mobile-bottom-nav"
import Link from "next/link"
import { SmartImage } from "@/components/store/smart-image"
import { CartRecovery } from "@/components/store/cart-recovery"
import {
  Minus,
  Plus,
  ShoppingBag,
  Trash2,
  ArrowRight,
  ShieldCheck,
  Heart,
} from "lucide-react"
import { maxQuantity, useCart } from "@/lib/cart-context"
import { formatINR } from "@/lib/format"
import { useLanguage } from "@/lib/language-context"
import { useCheckoutStatus } from "@/lib/use-checkout-status"

export default function CartPage() {
  const { t } = useLanguage()
  const { status: checkoutStatus, retry: retryCheckout } = useCheckoutStatus()
  const {
    lines,
    subtotal,
    count,
    removeFromCart,
    setQuantity,
    clearCart,
    hydrated,
    saveForLater,
  } = useCart()

  // Keep the cart estimate aligned with the server checkout rule: free shipping at ₹999,
  // otherwise ₹80. Checkout remains authoritative for the final amount.
  const freeShippingThreshold = 999
  const estimatedShipping = subtotal >= freeShippingThreshold ? 0 : 80
  const amountToFreeShipping = Math.max(0, freeShippingThreshold - subtotal)
  const shippingProgress = Math.min(100, (subtotal / freeShippingThreshold) * 100)

  return (
    <main className="pb-[calc(5rem+env(safe-area-inset-bottom))] lg:pb-0 mx-auto min-h-[60vh] max-w-6xl px-4 py-8 sm:px-6 sm:py-10 lg:px-8">
      <div className="mb-7">
        <p className="text-sm font-semibold tracking-widest text-primary">
          YOUR BAG
        </p>

        <h1 className="mt-1 text-3xl font-extrabold tracking-tight sm:text-4xl">
          {t("Shopping bag")}
        </h1>

        <div className="mt-2 flex flex-wrap items-center justify-between gap-3">
          <p className="text-sm text-muted-foreground">
            {hydrated ? `${count} item${count === 1 ? "" : "s"} in your bag` : t("Loading your shopping bag…")}
          </p>
          {lines.length > 1 && (
            <button
              type="button"
              onClick={() => {
                if (window.confirm("Remove every item from your shopping bag?")) clearCart()
              }}
              className="inline-flex min-h-10 items-center gap-2 rounded-full border border-border px-3 text-xs text-muted-foreground transition hover:border-red-300/30 hover:text-red-200 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring"
            >
              <Trash2 className="size-3.5" aria-hidden="true" />
              {t("Clear bag")}
            </button>
          )}
        </div>
      </div>

      <CartRecovery />

      {!hydrated ? (
        <p role="status" className="py-12 text-center text-sm text-muted-foreground">Loading your shopping bag…</p>
      ) : !lines.length ? (
        <section className="rounded-2xl border border-dashed border-border px-5 py-14 text-center sm:px-10">
          <div className="mx-auto grid size-16 place-items-center rounded-full bg-secondary">
            <ShoppingBag
              className="size-7 text-muted-foreground"
              aria-hidden="true"
            />
          </div>

          <h2 className="mt-5 text-xl font-bold">
            {t("Your bag is waiting")}
          </h2>

          <p className="mx-auto mt-2 max-w-sm text-sm leading-6 text-muted-foreground">
            Explore Timora and find something you’ll love. Items you add
            will appear here.
          </p>

          <Link
            href="/products"
            className="mt-6 inline-flex min-h-11 items-center justify-center gap-2 rounded-lg bg-primary px-5 py-2.5 text-sm font-semibold text-primary-foreground transition-opacity hover:opacity-90"
          >
            {t("Explore products")}
            <ArrowRight className="size-4" aria-hidden="true" />
          </Link>
          <Link href="/wishlist" className="mt-4 block text-sm font-semibold text-primary hover:underline">{t("View your saved products")}</Link>
        </section>
      ) : (
        <div className="grid items-start gap-6 lg:grid-cols-[minmax(0,1fr)_340px]">
          <a href="#bag-summary" className="flex items-center justify-between gap-3 rounded-xl border border-[#d4af37]/25 bg-card px-4 py-3 text-sm lg:hidden"><span><span className="block text-xs text-muted-foreground">{t("Estimated total")}</span><strong className="tabular-nums">{formatINR(subtotal + estimatedShipping)}</strong></span><span className="inline-flex min-h-11 items-center gap-1 text-primary">{t("Order summary")} <ArrowRight className="size-4" aria-hidden="true"/></span></a>
          <section
            aria-label="Items in your shopping bag"
            className="space-y-3"
          >
            {lines.map(({ product, variant, quantity }) => {
              const max = maxQuantity(product)

              const lineKey = `${product.id}-${variant}`

              return (
                <article
                  key={lineKey}
                  className="flex gap-3 rounded-2xl border border-border bg-card p-3 sm:gap-5 sm:p-5"
                >
                  <Link
                    href={`/product/${product.slug}`}
                    className="relative size-24 shrink-0 overflow-hidden rounded-xl bg-secondary sm:size-32"
                    aria-label={`View ${product.name}`}
                  >
                    <SmartImage
                      src={product.image || "/placeholder.svg"}
                      alt={product.name}
                      fill
                      sizes="(max-width: 640px) 96px, 128px"
                      className="object-contain p-2"
                    />
                  </Link>

                  <div className="flex min-w-0 flex-1 flex-col">
                    <p className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
                      {product.brand}
                    </p>

                    <Link
                      href={`/product/${product.slug}`}
                      className="mt-1 line-clamp-2 font-semibold leading-snug hover:underline"
                    >
                      {product.name}
                    </Link>

                    <p className="mt-1 text-xs text-muted-foreground">
                      Option: {variant}
                    </p>

                    <p className="mt-2 text-base font-bold">
                      {formatINR(product.price)}
                    </p>

                    <div className="mt-auto flex flex-wrap items-center justify-between gap-3 pt-3">
                      <div
                        className="inline-flex items-center rounded-lg border border-border"
                        aria-label={`Quantity for ${product.name}`}
                      >
                        <button
                          type="button"
                          aria-label={`Decrease quantity of ${product.name}`}
                          disabled={quantity <= 1}
                          onClick={() =>
                            setQuantity(
                              product.id,
                              quantity - 1,
                              variant,
                            )
                          }
                          className="grid size-11 place-items-center rounded-l-lg hover:bg-accent disabled:cursor-not-allowed disabled:opacity-40"
                        >
                          <Minus className="size-4" aria-hidden="true" />
                        </button>

                        <span
                          className="min-w-8 text-center text-sm font-semibold"
                          aria-live="polite"
                        >
                          {quantity}
                        </span>

                        <button
                          type="button"
                          aria-label={`Increase quantity of ${product.name}`}
                          disabled={quantity >= max}
                          onClick={() =>
                            setQuantity(
                              product.id,
                              quantity + 1,
                              variant,
                            )
                          }
                          className="grid size-11 place-items-center rounded-r-lg hover:bg-accent disabled:cursor-not-allowed disabled:opacity-40"
                        >
                          <Plus className="size-4" aria-hidden="true" />
                        </button>
                      </div>

                      <button
                        type="button"
                        onClick={() =>
                          removeFromCart(product.id, variant)
                        }
                        className="inline-flex min-h-11 items-center gap-1.5 rounded-lg px-2 text-sm text-destructive hover:bg-accent"
                      >
                        <Trash2 className="size-4" aria-hidden="true" />
                        {t("Remove")}
                      </button>
                    </div>

                    <button
                      type="button"
                      onClick={() => saveForLater(product.id, variant)}
                      className="mt-2 inline-flex min-h-11 w-fit items-center gap-1.5 rounded-lg px-2 text-xs text-primary hover:bg-accent focus-visible:outline-2"
                    >
                      <Heart className="size-4" aria-hidden="true" />
                      {t("Save for later")}
                    </button>

                    <p className="mt-2 text-right text-sm text-muted-foreground">
                      Line total:{" "}
                      <span className="font-semibold text-foreground">
                        {formatINR(product.price * quantity)}
                      </span>
                    </p>

                    {product.stock === "low_stock" &&
                      typeof product.stockCount === "number" && (
                        <p className="mt-1 text-xs text-muted-foreground">
                          Listed stock: {product.stockCount}
                        </p>
                      )}

                    {product.stock === "out_of_stock" && (
                      <p className="mt-1 text-xs font-medium text-destructive">
                        This product is currently out of stock.
                      </p>
                    )}
                  </div>
                </article>
              )
            })}

            <Link
              href="/products"
              className="inline-flex min-h-10 items-center gap-2 px-1 text-sm font-semibold text-primary hover:underline"
            >
              <ArrowRight
                className="size-4 rotate-180"
                aria-hidden="true"
              />
              {t("Continue shopping")}
            </Link>
          </section>

          <aside id="bag-summary" className="h-fit scroll-mt-24 rounded-2xl border border-border bg-card p-5 sm:p-6 lg:sticky lg:top-24">
            <h2 className="text-lg font-bold">{t("Order summary")}</h2>

            <section aria-label="Free shipping progress" className="mt-4 rounded-xl border border-[#d4af37]/20 bg-[#d4af37]/[0.045] p-3.5">
              {subtotal >= freeShippingThreshold ? (
                <p className="flex items-center gap-2 text-sm font-semibold text-[#dfc797]">
                  <ShieldCheck className="size-4 shrink-0" aria-hidden="true" />
                  You’ve unlocked free shipping!
                </p>
              ) : (
                <p className="text-sm leading-5 text-muted-foreground">
                  Add <span className="font-semibold text-foreground">{formatINR(amountToFreeShipping)}</span> more to unlock free shipping.
                </p>
              )}
              <div
                className="mt-3 h-2 overflow-hidden rounded-full bg-secondary"
                role="progressbar"
                aria-label="Free shipping threshold progress"
                aria-valuemin={0}
                aria-valuemax={freeShippingThreshold}
                aria-valuenow={Math.min(subtotal, freeShippingThreshold)}
              >
                <div
                  className="h-full rounded-full bg-gradient-to-r from-[#a78328] via-[#d4af37] to-[#f5d76e] transition-[width] duration-500 ease-out"
                  style={{ width: `${shippingProgress}%` }}
                />
              </div>
              <div className="mt-1.5 flex justify-between text-[10px] text-muted-foreground">
                <span>{formatINR(Math.min(subtotal, freeShippingThreshold))} reached</span>
                <span>{formatINR(freeShippingThreshold)} threshold</span>
              </div>
            </section>

            <div className="mt-5 space-y-3 text-sm">
              <div className="flex justify-between gap-4">
                <span className="text-muted-foreground">
                  Items ({count})
                </span>
                <span>{formatINR(subtotal)}</span>
              </div>

              <div className="flex justify-between gap-4">
                <span className="text-muted-foreground">Estimated shipping</span>
                <span className={estimatedShipping === 0 ? "font-semibold text-emerald-500" : "text-foreground"}>
                  {estimatedShipping === 0 ? "FREE" : formatINR(estimatedShipping)}
                </span>
              </div>

              <div className="border-t border-border pt-4">
                <div className="flex justify-between gap-4 text-base font-bold">
                  <span>{t("Estimated total")}</span>
                  <span className="tabular-nums">{formatINR(subtotal + estimatedShipping)}</span>
                </div>
                <p className="mt-2 text-xs text-muted-foreground">
                  Before any coupon. Final shipping and discounts are confirmed at checkout.
                </p>
              </div>
            </div>

            <div className="mt-5 flex gap-2 rounded-xl bg-secondary/70 p-3 text-xs leading-5 text-muted-foreground">
              <ShieldCheck
                className="mt-0.5 size-4 shrink-0"
                aria-hidden="true"
              />
              Final price, delivery, stock and payment must be confirmed
              before an order is placed.
            </div>

            {checkoutStatus?.available ? <Link href="/checkout" className="mt-5 inline-flex min-h-12 w-full items-center justify-center gap-2 rounded-lg bg-primary px-4 text-sm font-semibold text-primary-foreground">{t("Proceed to checkout")}<ArrowRight className="size-4" aria-hidden="true"/></Link> : <div className="mt-5 rounded-xl border border-border bg-card p-4"><p role="status" className="text-sm font-semibold">{checkoutStatus===null?t("Checking checkout availability…"):t("Checkout is temporarily unavailable.")}</p><p className="mt-2 text-xs leading-5 text-muted-foreground">{t("Your shopping bag is safe. No payment is required while ordering is paused.")}</p>{checkoutStatus!==null && <button type="button" onClick={retryCheckout} className="mt-2 min-h-11 text-sm font-semibold text-primary">Check availability again</button>}</div>}
            <p className="mt-2 text-center text-xs text-muted-foreground">Available payment methods are shown at checkout.</p>
          </aside>
        </div>
      )}
    <MobileBottomNav />
    </main>
  )
}
