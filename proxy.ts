import { createServerClient } from "@supabase/ssr"
import { NextResponse, type NextRequest } from "next/server"

export async function proxy(request: NextRequest) {
  let response = NextResponse.next({ request })

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY

  // Allow public pages to render during local setup or when Supabase
  // environment variables have not yet been configured.
  if (!url || !key) {
    return response
  }

  const supabase = createServerClient(url, key, {
    cookies: {
      getAll() {
        return request.cookies.getAll()
      },
      setAll(cookiesToSet, headers) {
        // Update the request cookies so Server Components in this request
        // see the refreshed session.
        cookiesToSet.forEach(({ name, value }) => {
          request.cookies.set(name, value)
        })

        response = NextResponse.next({ request })

        // Persist refreshed cookies and Supabase's cache-protection headers
        // on the response sent back to the browser/CDN.
        cookiesToSet.forEach(({ name, value, options }) => {
          response.cookies.set(name, value, options)
        })
        Object.entries(headers).forEach(([name, value]) => {
          response.headers.set(name, value)
        })
      },
    },
  })

  // Verify and refresh the session before any matched route uses Supabase.
  await supabase.auth.getClaims()

  return response
}

export const config = {
  matcher: [
    /*
     * Run on application routes so server-rendered pages and route handlers
     * receive refreshed Supabase cookies. Skip Next.js internals and static
     * image assets and the externally authenticated Razorpay webhook to avoid
     * unnecessary Supabase session work on provider-to-server callbacks.
     */
    "/((?!api/razorpay/webhook(?:/|$)|_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)",
  ],
}
