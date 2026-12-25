# AGENTS.md — GREEN SHELL project rules

Shared operating guide for AI agents and developers working in this repository.
Read this file first, then the relevant docs. If instructions conflict, this file and
the architecture docs win over ad-hoc code.

## 1. Project at a glance

**GREEN SHELL: Tái Sinh Vỏ Trứng Việt** — an online storefront and order-management
system for a multipurpose cleaning cream made from processed eggshell waste.

- One **parent product** with three **flavour variants**: Chanh, Sả, Quế.
- Customer storefront, checkout, manual bank transfer + cash on delivery (COD).
- Admin dashboard: catalogue/variants, orders, payment verification, store settings,
  sales analytics (order count, unique buyers, units sold, revenue) with Chart.js.
- Two-day delivery deadline (operational definition pending — see Q6).
- Built for a student entrepreneurship competition; no paid services assumed.

**Stack constraints (confirmed):** HTML + CSS + vanilla JavaScript frontend; Supabase
PostgreSQL + Supabase Auth backend; Chart.js for charts; Cloudflare Pages hosting;
GitHub source repository. No framework, no paid dependencies.

**Current phase:** architecture/documentation + database schema complete; storefront and
admin UI **not built yet**. See `docs/PROJECT_STATUS.md`.

## 2. Source-of-truth documents

Read in this order for any task:

1. `AGENTS.md` (this file)
2. `docs/PROJECT_STATUS.md` — current state, decisions, open questions, risks
3. `docs/REQUIREMENTS.md` — requirements, policies, open business questions (Q1–Q16)
4. `docs/DATABASE.md` + `database/schema.sql` — data model, RLS, RPCs, analytics
5. `docs/API_CONTRACT.md` — exact frontend/backend interface and error identifiers
6. `docs/HANDOVER.md` — deployment, bootstrap, runbooks, security checklists

When behaviour changes, update the affected docs in the **same change** as the code/schema.

## 3. Architecture (do not bypass)

```
Browser (static HTML/CSS/vanilla JS on Cloudflare Pages)
   │  Supabase JS client with PUBLIC publishable/anon key
   ▼
Supabase PostgREST ── RLS-protected SELECTs (catalogue, own orders, admin reads)
   │
   ├─ POST /rest/v1/rpc/create_order          (anon + authenticated)
   └─ POST /rest/v1/rpc/admin_*               (authenticated + admin allowlist)
   ▼
PostgreSQL (tables, RLS, SECURITY DEFINER RPCs) + Supabase Auth
```

- **Reads:** PostgREST table selects filtered by RLS.
- **Writes:** only `SECURITY DEFINER` RPCs in `public`; there are no direct browser
  INSERT/UPDATE/DELETE grants.
- **Authorization:** `private.is_admin()` checks `public.admin_users` for admin RPCs;
  customer order reads use `orders.customer_id = auth.uid()` via RLS.
- **Money:** integer VND (`bigint`) everywhere. Never use floats for money.
- **Pricing:** `create_order` reads `product_variants.unit_price_vnd` and
  `store_settings`; it snapshots product/variant names and unit price into `order_items`.
  Client-sent prices/totals are ignored.
- **History:** never mutate/delete existing order snapshots or hard-delete variants that
  have orders. Deactivate with `is_active = false` instead.
- **Analytics:** `admin_get_analytics` defines qualifying order = `status <> 'cancelled'
  AND payment_status = 'paid'`; unique buyers = distinct normalized phone
  (`customer_phone_normalized`); dates use `Asia/Ho_Chi_Minh`. Policy is proposed pending
  business sign-off (Q14).

## 4. Non-negotiable security rules

1. **Never expose Supabase service-role/secret credentials in frontend code, GitHub,
   Cloudflare public config, or client-side logs.** Frontend gets only the project URL +
   publishable/anon key. Secret keys are for trusted operator scripts/SQL Editor only.
2. **Never add direct table write privileges or write RLS policies for `anon` or
   `authenticated`.** Add or modify an RPC instead, with authorization checks and audit
   where appropriate.
3. **Never trust client-supplied prices, shipping fees, totals, customer ids, statuses or
   payment statuses.** Compute them server-side.
4. **Customers must not access other customers' orders.** Do not weaken `orders` /
   `order_items` select policies. Guest orders must not get an anonymous table-read path.
   If guest order tracking is approved later (Q7), implement it as a narrowly scoped RPC
   requiring order code + matching phone (with rate limiting), never broad `anon` SELECT.
5. **Customers must not modify payment verification status.** Only
   `admin_update_payment_status` (admin-checked) changes payment fields.
6. **Admin access is allowlist-only.** No self-service admin signup, no role/user id
   trusted from the client. First admin is inserted via SQL Editor/service role.
7. **Do not weaken RLS, revoke-checked grants, or `SECURITY DEFINER` protections.**
   Every new function: `SET search_path = ''`, fully qualified names, explicit
   `REVOKE` from `PUBLIC`/`anon`/`authenticated`, then `GRANT EXECUTE` only to the roles
   that need it. Admin RPCs must start with `if not private.is_admin() then raise ...`.
8. **No secrets in the repo.** `.env*` is ignored; never commit real credentials, bank
   details/private keys, tokens or customer data. Public store settings (bank account for
   customer transfers) are not secrets but must be supplied by the business owner.
9. **Do not change analytics/revenue policy silently.** If changing qualifiers, timestamp
   basis or phone normalization, update docs, SQL comments, tests and call out the impact.
10. **Frontend XSS safety:** render dynamic database/user text with `textContent` or DOM
    APIs, never interpolate it into `innerHTML`/inline event handlers. Once CSP headers
    exist, no inline scripts/styles.

## 5. Do not invent business information

The following are **open decisions** owned by the business owner/technical lead
(details in `docs/REQUIREMENTS.md` §14). Do not pick plausible values and bake them into
seed data, UI copy or defaults:

- **Q1** variant prices (Chanh, Sả, Quế) and pack size/unit
- **Q2** stock tracking, quantities, reservations, oversell policy
- **Q3** shipping fees, free-shipping threshold, regional fees, COD surcharge
- **Q4** wholesale/reseller conditions, quantity limits
- **Q5** final order-status definitions/transitions, customer cancellation rules
- **Q6** exact meaning of the two-day delivery deadline (start point, calendar)
- **Q7** mandatory accounts vs guest checkout, signup methods, guest tracking
- **Q8** refunds/returns/cancellations after payment
- **Q9** address fields and phone format/international support
- **Q10** product content: descriptions, ingredients, usage, safety, images, unit label
- **Q11** real bank details, verification procedure, transfer reporting
- **Q12** admin roles/staffing / granular permissions
- **Q13** privacy policy, consent, retention, tax/invoice/legal text
- **Q14** confirmation of analytics/revenue policy
- **Q15** hosting accounts, domain, Supabase organisation/region
- **Q16** whether more products/variants will ever exist

If an implementation task needs one of these, stop and ask (or use an explicit visible
placeholder clearly marked as such) rather than fabricating a value. `store_settings`
starts disabled/unset for this reason; keep it that way unless approved values are being
configured by an operator.

## 6. Planned repository layout

Current tracked project files are documentation + `database/schema.sql`. When
implementation starts, follow this layout (approved changes to layout should be reflected
here):

```
public/                    Cloudflare Pages output directory (served static web root)
  index.html               Storefront landing/product page
  checkout.html            Checkout (optional separate page or section)
  admin/index.html         Admin shell (login gate + views)
  css/                     Shared styles (tokens, base, storefront, admin)
  js/
    config.js              PUBLIC Supabase URL + publishable key only
    lib/supabase-client.js Single supabase-js client instance
    services/              API wrappers (catalogue, orders, admin, analytics)
    ui/                    DOM helpers, formatting, error mapping
    storefront.js          Storefront controller (ES module entry)
    checkout.js            Checkout controller
    admin.js               Admin controller
  assets/                  Images, icons, vendored pinned supabase-js + Chart.js builds
  _headers                 Cloudflare Pages security/cache headers (CSP etc.)
database/
  schema.sql               Baseline schema (already authored)
  migrations/              Additive migrations after launch
docs/                      Requirements, database, API contract, status, handover
```

- Only `public/` is deployed. `docs/`, `database/`, `README.md`, `AGENTS.md` and tests
  must never be served by Cloudflare Pages; do not set the Pages output directory to the
  repository root. Cloudflare Pages build command can remain empty and build output
  directory set to `public`.
- The currently empty scaffold folders `admin/`, `assets/`, `css/`, `js/` at the repo
  root may be removed or left unused; implementation lives under `public/` unless the
  technical lead approves a different deploy root. Empty folders are not tracked by Git.
- Root `.env*`, `.dev.vars`, `.wrangler/` are local-only and ignored; no secret ever goes
  into `public/`.

- All JS uses native ES modules (`<script type="module">`); no bundler/npm build is
  required for MVP. If vendoring browser builds, pin exact versions in filenames and
  record the version + source/license under `public/assets/vendor/README.md`.
- Keep files UTF-8 with Vietnamese diacritics preserved.

## 7. Coding conventions

### HTML / CSS
- Language: Vietnamese UI copy; semantic landmarks (`header`, `main`, `nav`, `footer`),
  labelled form controls, accessible error messages, visible focus states, mobile-first
  responsive CSS (usable from ~360 px).
- No inline `<script>` or `style` attributes (CSP-friendly); bind events in JS with
  `addEventListener`.
- CSS: custom properties for colours/spacing/typography, system font stack (no external
  font CDN), low-specificity class selectors, no `!important` unless justified. Keep
  storefront and admin styles separated.
- Never inject HTML from data. Build nodes or set `textContent`; for attributes use
  `setAttribute` with safe values (no `javascript:` URLs).

### JavaScript
- Modern ES2022 modules in strict mode; `const`/`let`, `===`, async/await with
  try/catch; no global variables (attach nothing to `window` except module entry boot).
- One responsibility per module; API calls live in `js/services/`, not inline in page
  scripts or helpers.
- Use only RPCs and documented reads from `docs/API_CONTRACT.md`. Never call `.insert`,
  `.update`, `.delete` on tables.
- Handle errors by reading `error.message` identifiers and mapping to Vietnamese
  user-facing text; do not display raw Postgres details to customers. Disable action
  buttons while requests are in flight to prevent double submits.
- Money: integer VND; format display with `Intl.NumberFormat('vi-VN')` + `₫`; never do
  floating-point arithmetic on money. Dates: store/transport ISO UTC; business dates use
  `Asia/Ho_Chi_Minh`.
- Admin UI authorization: check `admin_users` self-row and handle `not_authorized` from
  any RPC by signing out; UI hiding is never a substitute for server checks.

### SQL / Supabase
- PostgreSQL 15+; migrations are additive, timestamped and reviewed; never edit/delete
  data destructively without explicit instruction. Apply `database/schema.sql` once to a
  fresh project; after launch use migrations.
- Naming: snake_case tables/columns/functions; `p_` prefix for RPC parameters; `_vnd`
  suffix for integer VND amounts; `_at` for `timestamptz`; `is_` for booleans.
- Every table has RLS enabled and explicit grants. Default deny for browser roles.
- `SECURITY DEFINER` functions: `SET search_path = ''`, fully qualified references,
  validate all inputs, raise stable lower_snake_case error identifiers, check
  authorization, and keep audit/event inserts consistent with state changes.
- Do not change `private.normalize_phone` semantics or the unique-buyer definition
  without a documented decision (Q14).
- After any schema change: update `docs/DATABASE.md`, `docs/API_CONTRACT.md` (if
  interface changes), and add/execute negative security tests.
- Do not store customer personal data in logs, analytics events or URLs.

### Git and collaboration
- Work on a feature branch; do not force-push `main`; keep commits focused with clear
  messages (e.g. `docs: ...`, `feat: ...`, `fix: ...`, `test: ...`, `chore: ...`).
- Never commit `.env*`, real keys, tokens or customer data. Ensure `.gitignore` covers
  local env/secret files.
- Pull requests state what changed, which docs were updated, and test/verification
  evidence (RLS negative tests, schema checks, manual browser steps). Do not deploy to
  production or run destructive SQL without the technical lead's approval.

## 8. Testing requirements (Definition of Done)

A change is not done until:

- [ ] It matches `REQUIREMENTS.md`, `DATABASE.md`, `API_CONTRACT.md`; docs updated in the
      same change if behaviour/interface changed.
- [ ] No security rule in §4 is weakened; no secret is introduced.
- [ ] Existing business decisions are respected; unresolved decisions are flagged, not
      invented.
- [ ] For schema/RPC changes: schema applies cleanly on a fresh Supabase project;
      positive and negative tests run for RLS/grants, authorization, state transitions,
      server-side pricing/snapshot, and analytics fixtures (see `docs/HANDOVER.md`).
- [ ] For frontend changes: tested manually on mobile + desktop viewports, keyboard
      usable, no console errors, no XSS via user-controlled fields, error states handled,
      uses only documented API calls.
- [ ] No direct table writes; no service-role/secret key in client; only public config
      values in frontend.
- [ ] `docs/PROJECT_STATUS.md` updated if phase/decision/risk/status changed.

## 9. Known pitfalls to avoid

- Do not put `product_variants` prices in frontend constants or HTML. Render from DB.
- Do not display client-calculated totals as final; use the `create_order` response.
- Do not use `customer_id` or order count as unique buyer identity; use normalized phone
  per the documented analytics policy.
- Do not automatically consider a delivered COD order paid; payment is a separate
  admin action after cash collection.
- Do not treat `paid` + `cancelled` as revenue; exclusions live in `admin_get_analytics`.
- Do not add a stock column or invent stock decrement logic before Q2 is decided.
- Do not compute or promise a two-day delivery date in UI until Q6 is decided.
- Do not expose `private.*` functions or add views that bypass RLS.
- Do not rely on the admin URL being hidden; the DB must enforce admin access.
- Do not add paid services, frameworks, build tooling or external runtime dependencies
  without approval; no paid dependencies are assumed.
