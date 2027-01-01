// Shared category matching for the homepage and full catalogue.
export function categorySlugFor(value: string): string {
  return value.trim().toLowerCase().replace(/[^a-z0-9]+/g,"-").replace(/^-|-$/g,"")
}

const aliases: Readonly<Record<string,readonly string[]>> = {
  attar: ["attar","ittar","attar-ittar","fragrance","perfume-oils","perfume","perfumes"],
  fragrance: ["attar","ittar","attar-ittar","fragrance","perfume-oils","perfume","perfumes"],
  perfume: ["attar","ittar","attar-ittar","fragrance","perfume-oils","perfume","perfumes"],
  headphones: ["headphones","earbuds","speakers","audio","audio-accessories"],
  accessories: ["accessories","keyboards","lifestyle-accessories"],
}
export function matchesCatalogueCategory(filter: string, category: string): boolean {
  const selected = categorySlugFor(filter)
  const actual = categorySlugFor(category)
  if (!selected || selected === "all") return true
  // Object.prototype names must not be interpreted as alias arrays.
  return selected === actual || (Object.hasOwn(aliases,selected) && aliases[selected].includes(actual))
}
