import type { Product, ProductBadge, StockState } from "./data"

export type ReorderItem = {
  id: string; product_id: string | null; product_name: string; quantity: number; variant: string | null
}
export type LiveReorderProduct = {
  id: string; name: string; slug: string; description: string | null; price: number | string;
  compare_at_price: number | string | null; category: string | null; image_url: string | null;
  images: string[] | null; tags: string[] | null; stock: number; is_active: boolean
}
export type ReorderEntry = {
  key: string; name: string; requested: number; available: number; product: Product | null; note: string
}

export function isReorderProductId(value: unknown): value is string {
  return typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)
}

function toLiveProduct(row: LiveReorderProduct): Product | null {
  if (row.is_active !== true || !isReorderProductId(row.id) || !row.name || !row.slug ||
    (typeof row.price !== "number" && (typeof row.price !== "string" || !row.price.trim())) || !Number.isSafeInteger(row.stock) || row.stock < 0) return null
  const price = Number(row.price)
  if (!Number.isFinite(price) || price < 0 || !Number.isSafeInteger(Math.round(price * 100))) return null
  const candidateMrp = Number(row.compare_at_price)
  const mrp = Number.isFinite(candidateMrp) && candidateMrp > price ? candidateMrp : price
  const tags = Array.isArray(row.tags) ? row.tags.filter((tag): tag is string => typeof tag === "string") : []
  const badges: ProductBadge[] = mrp > price && tags.some(tag => tag.trim().toLowerCase() === "sale") ? ["SALE"] : []
  const image = row.image_url || row.images?.[0] || "/placeholder.svg"
  const category = row.category?.trim() || "Accessories"
  const stock: StockState = row.stock === 0 ? "out_of_stock" : row.stock <= 5 ? "low_stock" : "in_stock"
  return {
    id: row.id, slug: row.slug, name: row.name, brand: "Timora", category,
    categorySlug: category.toLowerCase().replace(/[^a-z0-9]+/g, "-"),
    price, mrp, rating: 0, reviewCount: 0, image, images: Array.from(new Set([image,...(row.images ?? [])].filter((value): value is string=>typeof value==="string"&&Boolean(value.trim())))).slice(0,6), tags, badges,
    verified: false, stock, stockCount: row.stock, deliveryBy: "Check delivery at checkout",
    freeDelivery: false, returnDays: 0, colors: [], highlights: [], specs: [], box: [],
    warranty: "See product details", description: row.description || "", reviews: [],
  }
}

// Never substitute by product slug or old price. Historical variants which
// cannot be ordered by the current Default-only checkout are skipped.
export function planReorder(items: readonly ReorderItem[], rows: readonly LiveReorderProduct[], cart: readonly { product: { id: string }; quantity: number }[]): ReorderEntry[] {
  const live = new Map(rows.map(row => [row.id, toLiveProduct(row)]))
  const grouped = new Map<string, { name: string; quantity: number }>()
  const skipped: ReorderEntry[] = []
  for (const item of items) {
    const validQuantity = Number.isSafeInteger(item.quantity) && item.quantity > 0
    if (!validQuantity || !isReorderProductId(item.product_id) || Boolean(item.variant && item.variant !== "Default")) {
      skipped.push({ key: item.id, name: item.product_name, requested: validQuantity ? item.quantity : 0, available: 0, product: null, note: !validQuantity ? "Invalid saved quantity." : item.variant && item.variant !== "Default" ? "This previous option is not supported for repeat purchase." : "Original product is unavailable." })
      continue
    }
    const previous = grouped.get(item.product_id)
    grouped.set(item.product_id, { name: previous?.name || item.product_name, quantity: Math.min(Number.MAX_SAFE_INTEGER, (previous?.quantity ?? 0) + item.quantity) })
  }
  const entries: ReorderEntry[] = []
  for (const [id, group] of grouped) {
    const product = live.get(id) ?? null
    const existing = cart.filter(line => line.product.id === id).reduce((sum, line) => sum + (Number.isSafeInteger(line.quantity) && line.quantity > 0 ? line.quantity : 0), 0)
    const room = product ? Math.max(0, Math.min(99, product.stockCount ?? 0) - existing) : 0
    const available = Math.min(group.quantity, room)
    entries.push({ key: id, name: product?.name || group.name, requested: group.quantity, available, product, note: !product ? "No active product with a valid current price." : product.stockCount === 0 ? "Out of stock." : !room ? "Your bag already holds the available quantity." : available < group.quantity ? "Only part of the previous quantity can be added." : "Available at the current price." })
  }
  return [...entries, ...skipped]
}
