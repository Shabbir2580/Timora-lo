# New database bootstrap — staged, not production ready

The original Timora project was restored and inspected on 31 December 2026. It contained no public/private application tables, no recorded migrations, no auth users and no storage buckets. The existing migration history in GitHub assumes a missing foundational schema.

`supabase/bootstrap/000_foundation.sql` reconstructs five core tables from the application and migration contracts. It is intended for a new empty project only. RLS is enabled; client order writes, staff-role changes and product mutations are deliberately disabled at this stage. Do not run on an established database.

## Release gates
1. Restore Mumbai project availability; apply the bootstrap and verify table/column definitions and RLS with anonymous/customer/staff role tests.
2. Review historical migrations in dependency order, resolving discrepancies (notably older text comparisons of UUID product IDs and function signature dependencies). Do not blindly replay payment/stock migrations on a new database.
3. Add and verify address RPCs, supplier and seller tables, inventory/audit functionality, customer notifications, refunds, and checkout.
4. Register a real owner account and establish the first admin through trusted database administration only. No self-promotion policy or default admin account.
5. Configure Auth callback allowlists and Google provider as needed; obtain project keys through secure dashboard. Do not commit secrets.
6. Run security advisors, regression checks and real test orders before changing Vercel production variables. Use one release for the staged UI and database cutover.

This is a foundation, not a complete migration or production-ready ecommerce backend.


## Mumbai installation — 1 January 2027
The replacement database is ACTIVE_HEALTHY. Installed 13 public tables with RLS enabled. The only persistent seed is the default Timora store profile; no customers, products or orders were created. Migration history uses the remote service's generated versions, so do not blindly replay GitHub's legacy migration directory.

Replay on a NEW empty database, in this order (each step is a separate transaction):
1. `supabase/bootstrap/000_foundation.sql`
2. `supabase/migrations/202610160005_atomic_customer_address_defaults.sql`
3. `supabase/migrations/20261231090000_supplier_directory_and_seller_applications.sql`
4. `supabase/bootstrap/003_notifications_support.sql`
5. `supabase/bootstrap/001_store_profile.sql`
6. `supabase/bootstrap/002_catalogue_metadata.sql`
7. `supabase/bootstrap/004_employee_tasks.sql`
8. `supabase/bootstrap/005_private_task_rpcs.sql`
9. `supabase/bootstrap/006_finance_permissions.sql`
10. `supabase/bootstrap/007_inventory_fifo.sql`
11. `supabase/bootstrap/008_finance_precision.sql`
12. `supabase/bootstrap/009_supplier_returns.sql`
13. `supabase/bootstrap/010_customer_returns.sql`
14. `supabase/bootstrap/011_checkout.sql`
15. `supabase/bootstrap/012_gateway_refunds.sql`
16. `supabase/bootstrap/013_reviews_rewards.sql`
17. `supabase/bootstrap/014_marketing_and_notifications.sql`
18. `supabase/bootstrap/015_launch_safety_and_cart.sql`

The store profile bootstrap replaces the malformed legacy invoice migration for clean installations. The catalogue bootstrap permits zero-stock creation and metadata changes by authorized staff only. Stock adjustments, permanent product deletion and order/payment mutations remain disabled pending FIFO, audit and checkout installation. Do not configure Vercel production keys yet.

Recorded Mumbai migration names and versions:
- 20270101044530 timora_clean_foundation
- 20270101044548 atomic_customer_address_defaults
- 20270101044551 supplier_directory_and_seller_applications
- 20270101044643 timora_notifications_and_support
- 20270101044724 timora_store_invoice_profile_repaired
- 20270101044726 timora_catalogue_metadata_only
- 20270101044835 timora_employee_task_workflow

Verification: SQL role tests passed for public/hidden catalogue visibility, private addresses, supplier access, staff role isolation, seller approval, stock update denial, task assignment/submission/approval, support replies and private staff notes. All fixture transactions rolled back; separate count queries confirmed zero remaining fixture users/products/tasks/tickets/notifications. No live sign-in or browser tests performed. Security advisor output: {"lints":[{"name":"authenticated_security_definer_function_executable","title":"Signed-In Users Can Execute SECURITY DEFINER Function","level":"WARN","facing":"EXTERNAL","categories":["SECURITY"],"description":"Detects `SECURITY DEFINER` functions that are callable by signed-in users. Revoke `EXECUTE`, switch the function to `SECURITY INVOKER`, or move it out of your exposed API schema if signed-in users should not call it.","remediation":"https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable","count":5,"findings":[{"detail":"Function `public.assign_employee_task(p_title text, p_description text, p_assigned_to uuid, p_priority text, p_due_date date)` can be executed by the `authenticated` role as a `SECURITY DEFINER` function via `/rest/v1/rpc/assign_employee_task`. Revoke `EXECUTE` or switch it to `SECURITY INVOKER` if that is not intentional.","metadata":{"name":"assign_employee_task","schema":"public","language":"plpgsql","arguments":"p_title text, p_description text, p_assigned_to uuid, p_priority text, p_due_date date","security_definer":true},"observed_at":"2027-01-01T04:49:29.817Z"},{"detail":"Function `public.list_employee_task_members()` can be executed by the `authenticated` role as a `SECURITY DEFINER` function via `/rest/v1/rpc/list_employee_task_members`. Revoke `EXECUTE` or switch it to `SECURITY INVOKER` if that is not intentional.","metadata":{"name":"list_employee_task_members","schema":"public","language":"plpgsql","arguments":"","security_definer":true},"observed_at":"2027-01-01T04:49:29.817Z"},{"detail":"Function `public.review_employee_task(p_task_id uuid, p_decision text, p_review_note text)` can be executed by the `authenticated` role as a `SECURITY DEFINER` function via `/rest/v1/rpc/review_employee_task`. Revoke `EXECUTE` or switch it to `SECURITY INVOKER` if that is not intentional.","metadata":{"name":"review_employee_task","schema":"public","language":"plpgsql","arguments":"p_task_id uuid, p_decision text, p_review_note text","security_definer":true},"observed_at":"2027-01-01T04:49:29.817Z"},{"detail":"Function `public.start_employee_task(p_task_id uuid)` can be executed by the `authenticated` role as a `SECURITY DEFINER` function via `/rest/v1/rpc/start_employee_task`. Revoke `EXECUTE` or switch it to `SECURITY INVOKER` if that is not intentional.","metadata":{"name":"start_employee_task","schema":"public","language":"plpgsql","arguments":"p_task_id uuid","security_definer":true},"observed_at":"2027-01-01T04:49:29.817Z"},{"detail":"Function `public.submit_employee_task(p_task_id uuid)` can be executed by the `authenticated` role as a `SECURITY DEFINER` function via `/rest/v1/rpc/submit_employee_task`. Revoke `EXECUTE` or switch it to `SECURITY INVOKER` if that is not intentional.","metadata":{"name":"submit_employee_task","schema":"public","language":"plpgsql","arguments":"p_task_id uuid","security_definer":true},"observed_at":"2027-01-01T04:49:29.817Z"}]}]}.

Remaining gates: actual owner registration and secure staff assignment, audited FIFO inventory, coupons/reviews, returns/refund and payment RPCs, marketing and finance, authentication settings, end-to-end checkout tests, production keys and one controlled deployment. Do not treat this partial database as ready for sales.


## Verified inventory and finance installation — 1 January 2027
Mumbai has 23 RLS-enabled public application tables. The current remote migration sequence is:
- 20270101044530 timora_clean_foundation
- 20270101044548 atomic_customer_address_defaults
- 20270101044551 supplier_directory_and_seller_applications
- 20270101044643 timora_notifications_and_support
- 20270101044724 timora_store_invoice_profile_repaired
- 20270101044726 timora_catalogue_metadata_only
- 20270101044835 timora_employee_task_workflow
- 20270101044959 timora_private_employee_task_rpcs
- 20270101045309 timora_staff_permissions_and_finance_foundation
- 20270101045330 timora_audited_inventory_and_fifo
- 20270101045425 timora_finance_precision_and_role_revocation
The employee RPC wrappers preserve role checks and have passed SQL tests. Staff permissions are linked to current staff membership with cascading revocation. Private product costs, supplier receipts, inventory movement audit history, FIFO batch allocations, expense records and financial summary RPCs are installed. Test transactions confirmed receipt stock and overhead totals, duplicate invoice rejection, FIFO allocation and cancellation batch restoration, audited stock adjustment, customer cost isolation, exact paid-order FIFO totals, and permanent employee permission revocation. No live order RPCs have been activated. The final security advisor returned zero findings; this does not certify all production security. All fixtures rolled back. Only the Timora profile seed remains. No Vercel configuration changed. Next: supplier returns/writeoffs, customer returns/refund, coupons/reviews, marketing, checkout and real authentication tests. Reconciled bootstrap sources against main 17a660403583a7c19913dd2db5d8aa3dea5ee62f without publishing.


## Returns and write-offs — 1 January 2027
Installed 29 RLS-enabled public tables and 13 remote migrations. Latest migration records:
- 20270101045646 timora_supplier_returns_and_writeoffs
- 20270101045749 timora_customer_returns_and_inspection
The supplier returns bootstrap skips a malformed superseded legacy function, rejects NULL item arrays, restricts supplier returns to original supplier batches, and bounds stock audit descriptions. Tested supplier identity, stock and batch reduction, audit entries, private cost access and invalid input rejection.
Customer returns use role-checked RPCs for item-level claims, inspection, quarantine, releases, and manual refund records. The original refund guard now includes prior refunds even after closure. Tests confirmed nonowner rejection, private notes and costs, cumulative claims, quarantine release limits, restocking, refund reference requirement and cumulative refund cap. All temporary transactions rolled back. No gateway refund execution, checkout or live payment verification performed. Manual references are operator-supplied evidence, not independently verified bank transfers. Security advisor returned no findings at this stage.
Remaining: gateway refund reconciliation, coupons/reviews, marketing, verified checkout, real owner registration, browser/build checks and production cutover. Prepared UI and database changes remain unpublished; no new deployment triggered.


## Launch safety and account cart recovery — 1 January 2027
Installed checkout, coupon, fulfillment, gateway refund reconciliation, reviews/rewards, advertising, newsletter and saved cart modules. Checkout remains disabled in private.checkout_control. The final notification migration removes a duplicate order trigger. Saved cart recovery is explicitly opted into by the shopper; only product IDs and quantities are stored, accessible to the owning customer for 30 days. Current price and stock are rechecked during restore. No marketing emails are automatically sent. New product creation uses zero stock; archive replaces unsupported hard deletion. Order deletion/reopening is intentionally not exposed in the fresh installation, preserving financial records. Database role tests passed for saved-cart isolation and invalid quantities, checkout status and notification deduplication. No production credentials or payments have been verified.

Launch: register the actual owner using Supabase Auth, then assign that specific verified user an administrator role through trusted SQL; configure the new project URL, publishable key and server-only secret in Vercel. Do not paste keys into GitHub or chat. Configure Razorpay test-mode keys and webhook secret, verify merchant details, test API/browser flows, and enable checkout only after tests. Use CI-only timora-release-check branch for build checks; Vercel Git deployment is disabled for that branch in vercel.json. No automatic deployment is disabled for main.

## Storefront catalogue refresh
Shared product cards now render home and catalogue listings, with full product photos, concise stock status, clear add-to-bag actions, compact hero and collapsible filters. Missing product images use a neutral placeholder instead of an unrelated watch. Product archive regression assertions now match the non-destructive clean-database policy; legacy SQL safety checks remain intact. The Mumbai database was observed to contain zero products; no sample data or invented inventory has been inserted. Existing products must be restored from an authoritative export before sales are enabled.

## Product-only reconciliation — 1 January 2027
The original production project is now accessible through its separate account. Exact SQL comparison of all 15 product fields verified 29 records with identical UUIDs, names, slugs, categories, prices, compare-at prices, descriptions, image URLs, galleries, videos, tags, quantities, status, creation and update timestamps after six descriptions and 29 timestamp pairs were reconciled. The original 537 stock units are recorded stock, not a physical inventory count. No additional customer, order, auth, supplier or advertising records were migrated, per owner instruction. Product media are external references; source storage contains no product objects. No source data was deleted.
The storefront now filters a bounded 100-product homepage catalogue before selecting eight cards, links to the full matching catalogue, uses shared category aliases (including fragrance/perfume), recognizes the original Best Selling tag, and preserves gallery images on restored/reordered products. Missing detail photos use a neutral placeholder. No unverified return-day promise is added by product detail mapping; explicit Sale tags remain required for promotional badges. The installed foreign-key index script is included for reproducibility. Checkout remains disabled pending owner, inventory and credential verification.

## Launch payment controls and return UI
Installed explicit per-provider checkout controls (017) and a ten-minute pending-order expiration schedule (018). Global checkout remains closed while stock is unverified. Only COD is enabled at the database provider level; UPI requires owner verification of merchant QR and TIMORA_UPI_VERIFIED=true; Razorpay requires live gateway keys, webhook secret and server-only Supabase key. The public status API returns booleans/provider names only. The checkout and cart fail closed on an unavailable status. Customer returns load purchased items and return history and submit via the item-level guarded RPC. Mobile navigation is added to catalogue, product detail and bag. The existing contact number remains unchanged. Owner account must be registered and email-confirmed before a trusted administrator assignment; never use an automatic email-based privilege trigger. No legacy customer data migrated. No live checkout or payment verification performed.
