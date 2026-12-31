# Timora launch readiness and scale plan

## Direction and scope

Preserve the existing black, gold and cream identity, typography, motion, product content, navigation conventions and Next.js storefront. Improve usability within those visual tokens rather than redesigning the brand. This is the current Timora-lo Next.js/Supabase project, not the older Timora repository. Keep all role checks and existing payment/inventory/return invariants.

Main automatically deploys. Work in reviewable branches and use a non-production Supabase project and Razorpay Test Mode before merge. No database migration, real order, refund, unsolicited customer message, production credentials, or production deployment is needed for the first slice. Do not copy production customer data into testing.

## First slice: usability and data accuracy

- Storefront quick search: normal keyboard, touch and mouse activation; preserve focus while moving within suggestions; escape closes; stale results clear as typing changes; clear recent search history locally; fail gracefully for images; keep the same theme.
- Customer account: exact full-history total and active order counts instead of deriving counts from a six-order preview; direct recent order links; distinguish unavailable data from a genuine empty state; correct shopping shortcut.
- Employee and admin tasks: role-specific focus sort, quick deadline and action filters; admin sees review work first; employees see actionable due work first, with submitted/completed work later. This changes presentation, not permission or task status.
- Admin dashboard: use exact active low-stock count, exact employee count, and pending review count for the moderation queue; notification failures no longer prevent loading core metrics. Label truncated task preview.

- Sitemap: refresh at hourly intervals instead of freezing active product URLs or a failed lookup until a new deployment.

### Verification for this slice

Local frozen-lockfile install, TypeScript, migration-contract, auth-return-path, CSV and task queue checks passed; production build compiled with non-secret placeholder configuration. The sitemap build fell back to static routes because the placeholder database is unreachable; its reported revalidation is one hour. Local HTTP smoke checks returned 200 for home, cart, account, admin, tasks, login, sitemap and robots, and 404 for an invalid route. These are render/status checks, not authentication or real data validation. Interactive browser automation could not run because the browser binary was unavailable and its download was blocked. The acceptance examples need real browser and authorized staging data checks.

## Release gates (P0)

| Area | Required evidence before release |
| --- | --- |
| Source | Frozen lockfile install, migration contract checks, auth redirect checks, CSV protections, task priority tests, TypeScript and build; CI on proposed changes. |
| Auth | Customer, regular employee, authorized important employee and administrator test accounts; anonymous and wrong-role access denied by server/RLS; password reset, login/logout, session expiry, and account isolation. |
| Catalogue | Correct active/inactive products; search, category filters, compare, wishlist, cart, mobile overflow, missing images, genuine prices and stock. |
| Checkout | Server recomputes totals/coupon, validates stock and address, survives retries and interrupted checkout, restores reservation once. Test only with sandbox products. |
| Payments | Razorpay test order created server-side, captured/verified signature and webhook, replay safe; COD and manual UPI require verified collection; refund and failed-payment states reconciled. Do not enable real payments until all pass. |
| Fulfilment | Staff can only execute authorized transitions; shipment and tracking; delivered versus paid; order item validation, returns and inventory restoration. |
| Data | Compare migration history and RLS against intended Supabase project; test on staging including concurrent orders, stale checkout expiry, backup/restore and rollback. |
| UI | 360/390, 768 and 1440px, keyboard navigation, focus visibility, reduced motion, tap targets, loading, empty, error and retry states. Verify public routes and all role dashboards with staged fixtures. |
| Operations | Accurate returns, shipping, privacy, support and payment policies; owner verifies merchant, business and tax details before launch. No claims about services that are not enabled. |

## Feature delivery after release gates

| Phase | Customer | Employee | Admin |
| --- | --- | --- | --- |
| P1: Core workflow | Saved search/filter links, reliable product detail reviews, current reorder with stock/price checks, order status/action links, accessible checkout recovery. | Focus queue with deep links to tasks, due soon and requested changes; fulfilment exception queue, support SLA views, bulk non-sensitive exports within existing permissions. | Unified action centre for pending COD/payment review, low stock, pending reviews, overdue support, refunds and task review; filterable, permission-gated reporting and audit drill-down. |
| P2: Retention and growth | Localized English/Hindi/Marathi UI as a separate translation pass; consent-aware notifications, accurate rewards, optional price/stock alerts. Complete and verify the existing bilingual navigation; translate checkout and policy text with review, not just labels. | Workload reporting based on defined time ranges, assigned-ticket ownership, well-labelled internal notes, controlled role-specific actions. | Product/customer segmentation, verified financial and inventory reports, scoped employee permission presets, responsible campaign planning and transparent attribution. |
| P3: Scale | Server-side pagination, indexed search; thumbnails and efficient loading, user-friendly error/retry handling. | Server-side task pagination and indexed work filters; avoid loading unnecessary customer or payment data. | Transaction-safe aggregates and indexed summary RPCs replacing full client-side scans; reliable reconciliation, backups, monitoring, performance budgets on realistic volumes. |
| P4: Optional integrations | Verified courier status, optional consent-based communications; never fabricate tracking. | Delivery exceptions and reconciliation queues. | Courier and payment provider integrations, GST/invoicing review, supplier workflows and approved marketing integrations. Introduce one at a time after sandbox validation. |

## Acceptance examples

1. With 16 historical orders (only six returned in preview), account total is 16 and its in-progress count is independent of the displayed preview. A failed query shows an unavailable value, not 0; a recent order opens its detail.
2. Tab from search input to a suggestion, press Enter/Space, and verify the expected search. Click or tap the same suggestion. Press Escape and focus returns to the input. Clear recent history; the empty history state must not pretend the customer searched. Type two different searches rapidly: results must not be presented as belonging to the newer search.
3. With an overdue task, today's task, a changes-requested task, a high-priority later task, a submitted task, and a completed task, focus sorting must be stable and role-specific. Filters change only rows shown, never task status or access.
4. With 120 low-stock products and 4 pending out of 25 reviews, dashboard queue shows 120 and 4 (not the preview length or all reviews). If notifications fail, metrics remain usable and the notification block shows an explicit warning.

## Architecture and rollout

- Keep Supabase RLS/RPC safeguards, payment validation, staff permission model and migration ordering. New customer-visible controls must not bypass those checks.
- Do not add extra paid infrastructure based solely on feature count; benchmark staging with synthetic products and orders. For scale, reduce client-side full-table counting and use permission-scoped server aggregates. Measure before changing providers.
- After source checks, preview and signed-in staging checks, review the diff; merge/deploy only after explicit owner direction. Roll back with a repeatable previous deployment and reversible database plan. Recheck logs and error rates after any release.
- These are release gates and a staged plan, not a claim that live behaviour, payment setup or all future features have been verified.

## Batch 2 — customer care and notifications

- Customer and staff support conversations now ignore late responses from a different ticket, show an explicit retry on errors, and keep drafts scoped to their own tickets. Customer support queries only the current account's tickets and expressly excludes internal messages. Staff internal-note visibility is explicit; converting a nonempty internal draft to a public reply requires confirmation.
- Staff support can focus on open/in-progress tickets, filter priority and choose priority/oldest or newest ordering; ticket lists no longer silently stop at 300. Selected details and drafts stay tied to the visible ticket. Database role/RLS policies remain the security boundary and must still be verified in staging.
- Notification centre now shows accurate database unread counts, unread-only/all filters, 50-row pagination, refresh and retry, and safe internal detail links. Mark-read actions are scoped to the signed-in account. The staff dashboard uses the same safe-link rule.
- Synthetic test cases: type a private note in ticket A, switch to B, verify B is empty and the A draft is preserved; rapidly switch between tickets and verify only the selected response renders; confirm staff queue priority/oldest order; with 130 notifications, see exact unread totals and access page 3. Do not run write-capable tests against a production database.

## Batch 3 — repeat purchase and fulfilment

- Customer delivered-order details offer a Buy Again availability preview against original product IDs (never reuse historical slugs or prices as current facts). The preview explains limited stock, unavailable products and options; only available quantities are added to the existing bag with current prices, respecting the 99-unit and stock limits. It does not place an order, reserve stock or pay; checkout still revalidates.
- Staff can filter orders by confirmed, packing, shipped and COD collection due, sort oldest/newest, and view 25 matching cards per page. CSV export remains admin-only and exports all matches using the shared formula-safe exporter.
- Courier and tracking drafts are scoped to individual orders, preserved after failed shipment updates and cleared only after a confirmed update. A shipping confirmation shows the intended order/courier/tracking; integrity problems block fulfilment actions in the UI without changing the database guards.
- Verify with synthetic staging orders: reorder adds only the available quantity of an unchanged original ID, cannot substitute a deleted product or old variant; typing tracking on order A never fills order B; failed shipment preserves A's draft; export ignores pagination; no real payment or fulfilment action in production.
