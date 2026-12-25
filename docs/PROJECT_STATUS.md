# GREEN SHELL — Project Status

- **Last updated:** 2026-12-25
- **Phase:** Architecture and database design complete — **pre-implementation**
- **Storefront / admin UI:** Not built (intentionally deferred until architecture review)

---

## 1. Current state of the repository

At the start of this task, the repository `duynam3004/green-shell` contained only:

- `README.md` (minimal, with corrupted Vietnamese diacritics — now corrected);
- empty placeholder files: `AGENTS.md`, `database/schema.sql`, and all files in `docs/`;
- empty folders: `admin/`, `assets/`, `css/`, `js/`;
- `.gitignore` (`.env`, `.env.*`, `.env.example` exception, `node_modules/`, `dist/`,
  `build/`, `.DS_Store`, `Thumbs.db`, `*.log`).

No application code, no Supabase project link, no tests, no CI and no deployment
configuration existed. All work below is currently uncommitted in the local working tree
unless separately committed.

---

## 2. Completed work

| Deliverable | File | Status |
|---|---|---|
| Requirements document with scope, rules, metrics, NFRs and open questions | [`docs/REQUIREMENTS.md`](REQUIREMENTS.md) | Done |
| Database design (ERD, tables, functions, RLS matrix, state machines, analytics policy) | [`docs/DATABASE.md`](DATABASE.md) | Done |
| Executable PostgreSQL/Supabase schema + RPCs + RLS + grants + audit | [`database/schema.sql`](../database/schema.sql) | Done; syntax parsed and smoke-tested (see §6) |
| Frontend/backend interface (reads, RPC request/response shapes, errors, client rules) | [`docs/API_CONTRACT.md`](API_CONTRACT.md) | Done |
| Shared project rules, architecture, security and coding conventions | [`AGENTS.md`](../AGENTS.md) | Done |
| Project status, decisions, open questions, risks | [`docs/PROJECT_STATUS.md`](PROJECT_STATUS.md) | This file |
| Deployment, bootstrap, operations, testing and handover guide | [`docs/HANDOVER.md`](HANDOVER.md) | Done |
| README refresh with UTF-8 Vietnamese and document links | [`README.md`](../README.md) | Done |
| `.gitignore` hardening for local env/Cloudflare files | [`.gitignore`](../.gitignore) | Done |

### What the schema actually includes

- Tables: `admin_users`, `products`, `product_variants`, `store_settings` (singleton),
  `orders`, `order_items` (immutable snapshot), `order_events` (admin-only audit).
- One parent product model with three variant rows (Chanh, Sả, Quế); **no products,
  variants, prices, shipping fees or bank details are seeded** because business values
  are not yet provided.
- Store settings seeded disabled with null bank details/fees.
- RPCs:
  - customer/public: `create_order` (server-side pricing, shipping, totals, snapshot,
    order code generation, bank details in response);
  - admin: `admin_save_product`, `admin_save_variant`,
    `admin_update_order_status`, `admin_update_payment_status`,
    `admin_update_store_settings`, `admin_get_analytics`.
- RLS enabled on all tables; browser roles have SELECT-only grants; all writes go
  through `SECURITY DEFINER` functions with fixed `search_path`.
- Internal helpers: `private.normalize_phone`, `private.is_admin`,
  `private.set_updated_at`, `private.generate_order_code`.
- Analytics policy implemented: qualifying order = not cancelled and paid; unique buyers
  by normalized phone; date bucketing in `Asia/Ho_Chi_Minh`; revenue in integer VND.

### Not started (deliberately)

- Customer storefront HTML/CSS/JS (product page, variant selector, checkout, confirmation).
- Admin dashboard HTML/CSS/JS (login gate, catalogue management, order board/detail,
  payment verification screen, settings form, Chart.js analytics).
- Supabase project creation/configuration; applying schema to the real project.
- Seeding real product content/prices/variant data after approval.
- Cloudflare Pages project, GitHub integration, `_headers`/CSP config, custom domain.
- Automated test suite / CI; only ad-hoc schema smoke test was run (see §6).
- Guest/customer account UX and signup method (blocked by Q7).
- Stock, wholesale, refunds, region shipping, delivery SLA computation (blocked by Q2,
  Q4, Q8, Q6, Q3).

---

## 3. Architecture decisions (made)

| # | Decision | Rationale / consequence |
|---|---|---|
| D-01 | Static multi-page frontend on Cloudflare Pages; Supabase as the only backend (PostgREST + Auth + PostgreSQL). No custom server/Edge Functions for MVP. | Meets stack and no-paid-service constraints; simplest deploy; DB remains single source of authority. Only the planned `public/` web root is deployed, never repo docs/SQL. |
| D-02 | All browser writes go through `SECURITY DEFINER` RPCs. No direct INSERT/UPDATE/DELETE grants/policies for `anon`/`authenticated`. | Prevents price/payment tampering even if UI is bypassed; RPCs centralize validation and audit. |
| D-03 | Read paths use PostgREST + RLS; default-deny with public reads only for active catalogue and public store settings. | Minimizes exposure; admin inactive rows remain visible to admins only. |
| D-04 | Admin = Supabase Auth user present in `admin_users`; allowlist managed only by SQL Editor/service role. | No self-service admin escalation; every admin RPC re-checks allowlist. |
| D-05 | Single parent product + variant rows, with orders referencing variant and snapshotting product/variant names and unit price. | Matches business model and guarantees historical accuracy across price/name changes. |
| D-06 | Money stored as integer VND (`bigint`); totals computed and invariant-checked server-side (`total = subtotal + shipping`). | Avoids floating-point errors; client never authoritative. |
| D-07 | Flat shipping fee per order plus optional free-shipping threshold in `store_settings`; values unset until business decides. | Minimal configurable model tied to Q3; avoids invented fees. |
| D-08 | Payment methods disabled initially; bank details/shipping must be configured before checkout works. | No accidental launch with placeholder bank data/fees. |
| D-09 | Payment state is separate from fulfilment state; COD can only become `paid` after `delivered`; only admin RPCs mutate both; audit rows in `order_events`. | Matches manual verification reality and supports accurate revenue; proposed state names pending Q5/Q6. |
| D-10 | Guest checkout enabled by default (`create_order` granted to `anon`); signed-in customers linked via `customer_id` and can read only own orders; no anonymous order reads. | Secure default that does not force login; account requirement and guest tracking remain Q7. |
| D-11 | Unique buyers = `count(distinct customer_phone_normalized)`; normalized by stripping non-digits and mapping `0084`/`84` prefixes to `0`; VN phone validation in `create_order`. | Meets explicit requirement; avoids counting orders as buyers; international/phone policy still Q9. |
| D-12 | Analytics policy as proposed: cohort by order creation date in `Asia/Ho_Chi_Minh`; qualifying = not cancelled AND paid; revenue includes shipping; COD counted only after paid; daily series included for Chart.js. | Transparent and testable; explicitly flagged for business confirmation Q14 before launch. |
| D-13 | Two-day deadline not auto-computed; nullable `delivery_due_at` reserved; timestamps recorded. | Deadline start/calendar/zone rules missing (Q6) — not invented. |
| D-14 | No stock columns; availability via variant `is_active`. | Stock policy missing (Q2); avoids half-built inventory logic. |
| D-15 | Order code is random human-readable `GS-YYMMDD-XXXXXXXX`; not an auth factor. | Usable as bank transfer memo without leaking sequential order volume; guest order reads still forbidden. |
| D-16 | Cloudflare Pages selected as target static host (free tier, Git integration, CDN, headers/redirects); vendor pinned supabase-js/Chart.js at implementation time. | Evaluation in §7/Handover; no paid add-ons; avoids runtime CDN supply-chain/CSP issues. |

---

## 4. Pending decisions (need answers before launch)

The authoritative detail for each is in `docs/REQUIREMENTS.md` §14. Summary:

| ID | Decision needed | Blocks | Who decides |
|---|---|---|---|
| Q1 | Variant prices (VND) for Chanh, Sả, Quế; pack size/unit; promotions | Catalogue seeding, checkout totals, demo readiness | Business owner |
| Q2 | Stock tracking: tracked fields, reservation timing, oversell, restock | Inventory features, reliability after launch | Business owner |
| Q3 | Shipping fees, free-shipping threshold, regional/surcharge rules | Enabling payment methods, checkout totals/messaging | Business owner |
| Q4 | Wholesale/bulk pricing, limits, approvals | Pricing model, `create_order` changes | Business owner |
| Q5 | Confirm order/payment state definitions and transitions; customer cancellation policy | Admin UI actions, customer messaging, schema/RPC changes if different | Business owner + technical lead |
| Q6 | Two-day deadline: start event, calendar/business days, zones, missed-deadline remedy | SLA display/reporting; possible `delivery_due_at` logic | Business owner |
| Q7 | Mandatory customer accounts vs guest checkout; signup methods; guest order tracking | Storefront auth UX, account pages, guest tracking RPC | Business owner + technical lead |
| Q8 | Refunds/returns/exchanges and how paid-then-cancelled orders are recorded | Payment states, analytics policy, ops | Business owner |
| Q9 | Address fields; phone format/international support; unique phone constraints | Checkout form, validation/normalization, delivery | Business owner |
| Q10 | Product content: descriptions, ingredients, usage/safety, images, pack unit | Storefront copy/design, truthful claims | Business owner |
| Q11 | Real bank details, transfer verification procedure/timing, QR, wrong-amount handling | Enabling bank transfer, admin runbook | Business owner |
| Q12 | Admin/staff roles and granular permissions | Admin allowlist model (currently single admin role) | Business owner |
| Q13 | Contact info, privacy/consent/retention, tax/invoice/VAT, terms | Legal pages, data handling, checkout | Business owner |
| Q14 | Confirm analytics/revenue policy (cohort date, include shipping, paid-but-undelivered, COD timing, unique buyers scope) | Analytics sign-off; dashboard labels; possible SQL changes | Business owner + technical lead |
| Q15 | Supabase project/organisation/region, Cloudflare account/domain, production vs preview data | Deployment, handover | Technical lead |
| Q16 | Will more parent products/variants be added? Are flavours fixed? | Storefront layout/navigation; admin UX | Business owner |

**Recommended immediate focus for the technical lead:** Q1, Q3, Q11, Q5, Q14 first
(needed to configure a working checkout + admin verification + analytics), then Q10
(storefront content), Q7/Q9 (customer flow), Q6 (SLA), Q2/Q4/Q8 (post-MVP/expansion).

---

## 5. Risks and mitigations

| Risk | Likelihood / impact | Mitigation / owner |
|---|---|---|
| Service-role/secret key accidentally exposed in frontend/repo | Medium / **Critical** | Only publishable key in client; `.gitignore`; code review checklist; rotate key immediately if leaked; use CSP; no service key in Cloudflare public env. Owner: all developers. |
| RLS/privilege misconfiguration lets customers read others' orders or mutate payments | Low after schema / **Critical** if occurs | Default-deny RLS, no write grants, RPC-only mutations, negative tests before each release and against real Supabase project. Owner: technical lead. |
| Client tampering with price/total/payment status | Low / High | No write grants; `create_order` reads DB prices; admin-checked RPCs; tests for ignored fake price fields. Owner: backend/schema reviewer. |
| Open business questions block launch or cause rework (prices, shipping, states, SLA, accounts) | High / High | Answer Q1/Q3/Q5/Q6/Q7/Q11/Q14 before implementation of dependent UI; schema isolates values in settings/unseeded tables. Owner: technical lead + business owner. |
| Analytics numbers disputed because revenue policy ambiguous | Medium / Medium | Policy documented and exposed via `admin_get_analytics`; confirm Q14; label dashboard cards with policy; fixtures for exclusions/normalized phones. |
| No stock tracking → overselling in competition demo | Medium / Medium | Decide Q2; until then manual `is_active` control and low order volume; add stock migration if approved. |
| Flat shipping only → inaccurate fees if region-based pricing required | Medium / Medium | Confirm Q3/Q9 early; change `create_order` and schema if needed before launch. |
| Public `create_order` abused/spammed (anon endpoint) | Medium / Medium | Technical caps; rate limiting/Turnstile or edge function before public promotion; monitor orders. Owner: technical lead. |
| Guest order lookup/support confusion (guest has only one-time confirmation) | Medium / Medium | Clearly show order code at confirmation; decide Q7 guest tracking; keep order code out of auth assumptions. |
| Free-tier limits: Supabase project pause/inactivity, email sending limits/rate limits, DB size; Cloudflare build limits | Medium / Medium | Wake/test production before demo; avoid email-dependent auth for admins; no paid tier assumed; check limits in Handover; keep data lean. |
| Supabase project paused or credentials/ownership lost before handover | Medium / High | Record project owner, org, and recovery; handover checklist; multiple organisation admins; backup/export notes. |
| Vendor library/CDN supply-chain or CSP breakage (supabase-js, Chart.js) | Low–Medium / Medium | Vendor pinned same-origin builds with version/license note; strict CSP; no inline scripts; test after upgrade. |
| Phone normalization edge cases (international numbers, typos, shared phones) distort unique buyers | Medium / Medium | Validate VN format, display normalized support rule, document limitations; revisit if Q9 changes. |
| Timezone bugs in analytics/dates | Low / Medium | Use `timestamptz` UTC + `Asia/Ho_Chi_Minh` date conversion consistently; fixtures across UTC day boundary. |
| Schema drift between docs, `schema.sql` and real Supabase project | Medium / Medium | `schema.sql` as source of truth, additive migrations, docs updated in same PR, re-run verification checklist. |
| Two-day deadline missed during competition without operational process | Medium / Medium | Decide Q6 and operational flow (confirmation/shipping cutoffs); admin timestamps support measurement; do not promise auto-calculated date yet. |
| Privacy/legal gaps (customer phone/address collection, no privacy policy) | Medium / Medium | Q13 owner supplies policy/consent text; minimize data; restrict admin access; retention decision. |
| No automated tests/CI yet | High (current phase) / Medium | Add contract/RLS regression tests (SQL/script) with implementation; use manual checklist before demo; PGlite smoke test exists only ad hoc outside repo. |
| Single admin role; staff cannot have limited access | Low–Medium / Medium | Q12; current allowlist all-admin is acceptable for small team; extend with roles migration if needed. |
| Placeholder or wrong product claims published (eggshell cleaning cream) | Low / High (trust) | Q10 supplies verified content; no invented claims in docs/UI; content review before demo. |

---

## 6. Verification performed so far

All verification was local/ad hoc; **no live Supabase project was touched** and tests
are not yet committed as a suite.

1. **Repository inspection:** confirmed scaffold state, Git remote/branch
   (`main` tracking `origin/main`), no application code.
2. **SQL parser check:** ran `pglast` (PostgreSQL parser) against `database/schema.sql`
   — parsed successfully as 88 top-level statements.
3. **Embedded PostgreSQL smoke test (PGlite):** applied the full schema after stubbing
   Supabase roles (`anon`, `authenticated`, `service_role`), `auth.users` and `auth.uid()`;
   then verified:
   - `private.normalize_phone` collapses `+84`, `0084`, punctuation and `84...` to the same
     `0...` number;
   - `anon` catalogue select sees active variants only (3 of 4; inactive hidden);
   - `anon` select on `orders` denied (permission denied);
   - `authenticated` customer `create_order` with fake client price returns database
     price and correct subtotal/shipping/total; duplicate variant lines merge;
   - customer B sees only own order; customer A cannot see B's order/items;
   - customer direct `UPDATE orders` denied; customer calling
     `admin_update_payment_status` raises `not_authorized`;
   - guest (`anon`) `create_order` succeeds for bank transfer and receives bank details;
     inactive variant rejected with `variant_unavailable`;
   - non-admin `admin_get_analytics` raises `not_authorized`;
   - admin payment/status flows: bank transfer `unpaid → awaiting_verification → paid`;
     COD paid before delivered rejected (`cod_requires_delivered`); after
     `confirmed → shipping → delivered`, COD `paid` succeeds; cancel delivered rejected;
   - variant price change does not change existing order item snapshot (`unit_price_vnd`
     remained original, new price applied via admin RPC);
   - analytics before payment excludes unpaid orders (only `orders_placed` increments);
     after payments, `order_count = 2`, `unique_buyers = 2`, `units_sold = 4`,
     `revenue_vnd = 290000` for test fixtures, with daily series; guest unpaid order excluded;
   - admin sees 4 variants, anon sees 3; admin catalogue/product/variant create/update and
     settings update succeed; variant reparent rejected; missing bank details rejected;
   - PGlite test harness lives outside the repository at
     `%TEMP%\opencode\pglite-validate` (not reproducible from repo yet — should be
     turned into committed tests).
4. **Not yet verified against real Supabase:** PostgREST HTTP behavior, actual auth JWT
   claims, Supabase Security Advisor, Supabase client libraries, Cloudflare Pages.

---

## 7. Hosting evaluation — Cloudflare Pages (summary)

Full deployment/evaluation detail is in [`docs/HANDOVER.md`](HANDOVER.md).

- **Fit:** static files only; no server runtime or paid functions needed for MVP;
  automatic HTTPS, global CDN, Git integration/preview deployments, custom headers via
  `_headers`, redirects via `_redirects`; free tier sufficient for a competition demo.
- **Backend impact:** none beyond Supabase; browser calls Supabase directly, so CORS/auth
  URLs are configured on Supabase, not through Pages.
- **Watch-outs:** free build quota and file/size limits (check current Cloudflare limits
  at setup); static sites expose all files publicly, so admin security must stay in
  Supabase; Cloudflare Pages environment variables are not secret at runtime unless
  injected at build — MVP avoids build-time injection and uses a public `js/config.js`.
- **Status:** selected as target host; no Pages project created yet.

---

## 8. Next steps (after technical lead reviews this baseline)

1. Review and approve architecture docs + `database/schema.sql`; resolve immediate
   business decisions (Q1, Q3, Q5, Q11, Q14 first).
2. Create Supabase project (Q15), apply `database/schema.sql`, run real Security Advisor
   and negative RLS tests, create first admin in `admin_users`.
3. Turn the ad hoc PGlite checks into committed SQL/JS test fixtures (or Supabase local
   dev tests) covering RLS, pricing, state transitions and analytics.
4. Implement storefront static pages (catalogue → variant selection → checkout →
   confirmation) against `API_CONTRACT.md`; vendor pinned supabase-js; configure CSP.
5. Implement admin UI (login gate, catalogue, orders/payment, settings, Chart.js
   analytics).
6. Configure Cloudflare Pages from GitHub; deploy preview; run end-to-end competition
   demo checklist.
7. Populate approved product content/prices/bank/shipping settings; optionally add stock,
   wholesale, refunds, delivery SLA per later decisions.

**Definition of ready for implementation kickoff:** architecture reviewed; Q1, Q3, Q11,
Q5 and Q14 answered; Supabase project allocated; a designated admin email known.
