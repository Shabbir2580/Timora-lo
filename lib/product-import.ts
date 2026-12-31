export type ImportProduct = {
  name: string; slug: string; category: string; description: string; price: number
  compare_at_price: number | null; image_url: string; images: string[]; videos: string[]
  tags: string[]; stock: number; is_active: boolean
}
export const importHeaders = ["name", "slug", "category", "description", "price", "compare_at_price", "image_url", "tags"]

export function parseCsv(text: string): string[][] {
  if (text.length > 500_000) throw new Error("CSV exceeds 500,000 characters.")
  const source = text.replace(/^\uFEFF/, "")
  const rows: string[][] = []
  let row: string[] = [], field = "", quoted = false, closed = false
  function cell() { row.push(field); field = ""; closed = false }
  function line() { cell(); if (row.some(value => value.trim())) rows.push(row); row = [] }
  for (let i = 0; i < source.length; i++) {
    const char = source[i]
    if (quoted) {
      if (char === '"' && source[i + 1] === '"') { field += '"'; i++ }
      else if (char === '"') { quoted = false; closed = true }
      else field += char
    } else if (char === ",") cell()
    else if (char === "\n" || char === "\r") { if (char === "\r" && source[i+1] === "\n") i++; line() }
    else if (char === '"' && !field && !closed) quoted = true
    else if (closed || char === '"') throw new Error("Invalid CSV quoting.")
    else field += char
  }
  if (quoted) throw new Error("Unclosed quoted CSV field.")
  line()
  return rows
}

export function validateProductImport(text: string) {
  const [header, ...rows] = parseCsv(text)
  if (!header || header.length !== importHeaders.length || header.some((v, i) => v.trim().toLowerCase() !== importHeaders[i])) throw new Error("Use the exact template column order.")
  if (!rows.length || rows.length > 100) throw new Error("Import between 1 and 100 products per file.")
  const products: ImportProduct[] = [], errors: string[] = [], slugs = new Set<string>()
  for (const [i, row] of rows.entries()) {
    const label = "Record " + (i+2) + ": "
    if (row.length !== header.length) { errors.push(label + "Incorrect column count."); continue }
    const [name, rawSlug, category, description, priceText, mrpText, image, tagText] = row.map(v=>v.trim())
    const slug = rawSlug || name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")
    const price = Number(priceText), mrp = mrpText ? Number(mrpText) : null
    const tags = [...new Set(tagText.split("|").map(v=>v.trim()).filter(Boolean))]
    const issues: string[] = []
    if (!name || name.length > 160 || !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug) || slug.length > 160) issues.push("Invalid name or slug")
    if (slugs.has(slug)) issues.push("Duplicate slug in file")
    slugs.add(slug)
    if (!category || category.length > 100 || description.length > 5000) issues.push("Invalid category or description")
    if (!/^\d+(?:\.\d{1,2})?$/.test(priceText) || !Number.isFinite(price) || price <= 0 || price > 1000000) issues.push("Invalid price")
    if (mrp !== null && (!/^\d+(?:\.\d{1,2})?$/.test(mrpText) || !Number.isFinite(mrp) || mrp < price || mrp > 1000000)) issues.push("Invalid compare-at price")
    if (image) { try { const u = new URL(image); if (u.protocol !== "https:" || u.username || u.password || image.length > 2000) throw new Error() } catch { issues.push("Image must be a valid HTTPS URL") } }
    if (tags.length > 5 || tags.some(v=>v.length > 60)) issues.push("Use at most five tags separated by |")
    if (issues.length) { errors.push(label + issues.join("; ")); continue }
    products.push({name,slug,category,description,price,compare_at_price:mrp,image_url:image,images:image?[image]:[],videos:[],tags,stock:0,is_active:false})
  }
  return {products,errors}
}
