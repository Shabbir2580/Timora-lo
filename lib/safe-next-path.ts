/**
 * Accept only internal return paths. Browsers normalize backslashes and
 * ASCII control characters in URLs, so a startsWith("/") check is insufficient.
 */
export function getSafeNextPath(value: string | null): string {
  if (!value || !value.startsWith("/") || value.startsWith("//")) return "/"
  if (/[\u0000-\u001f\u007f]/.test(value)) return "/"
  const pathname = value.split(/[?#]/, 1)[0]
  if (/[\\]/.test(pathname) || /%2f|%5c/i.test(pathname)) return "/"
  try {
    const base = "https://timora.invalid"
    const target = new URL(value, base)
    if (target.origin !== base || target.pathname.startsWith("//")) return "/"
    return value
  } catch {
    return "/"
  }
}

export function getSafeNotificationHref(value: unknown): string {
  if (typeof value !== "string") return "/account"
  const path = getSafeNextPath(value)
  return path === "/" && value !== "/" ? "/account" : path
}
