# GREEN SHELL — Deployment & Handover Guide

- **Audience:** Technical lead, teammates, future maintainers/operators
- **Status:** Architecture baseline; frontend not yet implemented
- **Related:** [REQUIREMENTS.md](REQUIREMENTS.md), [DATABASE.md](DATABASE.md), [API_CONTRACT.md](API_CONTRACT.md), [PROJECT_STATUS.md](PROJECT_STATUS.md), [AGENTS.md](../AGENTS.md)

This guide covers how the system is meant to be deployed and operated. Some steps depend
on decisions still open in `REQUIREMENTS.md` §14 (denoted **Q#**); do not replace
placeholders with guessed values.

---

## 1. Architecture recap for operators

```
GitHub (main branch)
   │  Cloudflare Pages Git integration (static output only: public/)
   ▼
Cloudflare Pages — static storefront + admin HTML/CSS/JS (HTTPS, CDN, CSP headers)
   │  Browser → Supabase using PUBLIC project URL + publishable/anon key
   ▼
Supabase project (free tier assumed)
   ├─ Auth: admin (and optionally customer) users
   ├─ PostgREST: RLS-protected reads + RPC calls
   └─ PostgreSQL: tables, RLS, SECURITY DEFINER RPCs, analytics
```

- **There is no separate backend server or API key on Cloudflare.** Do not add the
  Supabase secret/service key to Cloudflare Pages environment variables or client code.
- **Only `public/` is deployed.** Repository docs, SQL schema, tests and migrations must
  not be served publicly. If the frontend has not been moved under `public/` yet, do not
  connect Cloudflare Pages to the repo root as output.
- **Writes only through RPCs.** Table reads are allowed only where RLS permits.

---

## 2. Repository map

| Path | Purpose |
|---|---|
| `database/schema.sql` | Baseline schema: tables, functions, RLS, grants, default settings row. Apply once to a fresh Supabase project. |
| `database/migrations/` | Planned location for additive migrations after launch (not yet created). |
| `docs/REQUIREMENTS.md` | Business/functional requirements, policies, open questions Q1–Q16. |
| `docs/DATABASE.md` | Data model, functions, state machines, analytics definitions, security matrix. |
| `docs/API_CONTRACT.md` | Exact reads, RPC payloads/responses, error identifiers. |
| `docs/PROJECT_STATUS.md` | Completed work, decisions, pending decisions, risks, next steps. |
| `docs/HANDOVER.md` | This guide. |
| `AGENTS.md` | Rules and conventions for anyone (human or AI) changing the project. |
| `public/` | Planned static web root deployed by Cloudflare Pages (frontend not built yet). |
| `admin/`, `assets/`, `css/`, `js/` (root) | Empty scaffold folders from repo init; not used by the planned `public/` layout. |

---

## 3. Roles and accounts needed

| Service | Needed for | Required setup |
|---|---|---|
| GitHub | Source, Cloudflare deployment hook | Repository access for maintainers; main branch protected if team size allows. |
| Supabase | Database, Auth, REST API | Account + project (Q15: org, region). Project owner should be a durable team/competition account with recovery configured. |
| Cloudflare | Static hosting | Account with Pages enabled; GitHub connection (Q15). |
| Domain (optional) | Pretty URL | Pending Q15; default `*.pages.dev` works. |
| Email | Admin/customer auth emails | Supabase default email provider works within free-tier limits; avoid relying on it for critical competition-day admin access. |

**Never commit:** Supabase secret key (`sb_secret_...`) / legacy `service_role` JWT,
database password, JWT secret, personal bank credentials, customer data, Cloudflare API
tokens, `.env*`.

---

## 4. Supabase setup (one-time)

### 4.1 Create project and record public credentials

1. Create a Supabase project (Q15: region/org). Save the database password in the team
   password manager — not in this repo.
2. From **Project Settings → API** (or Connect dialog) copy:
   - **Project URL** — public;
   - **Publishable key** (`sb_publishable_...`) or legacy **anon** key — public, safe for
     the browser (security comes from RLS/grants);
   - **Secret key** (`sb_secret_...`) / legacy `service_role` key — **server-side only,
     never in frontend, repo, or Cloudflare**.
3. Keep the project active before demos (free projects can pause after inactivity).

### 4.2 Configure Supabase Auth

1. **Authentication → URL Configuration**
   - Site URL: production frontend URL (e.g. `https://<project>.pages.dev/` until a custom
     domain is assigned).
   - Redirect URLs: production URL, custom domain if any, Cloudflare preview pattern if
     needed, and local dev URL (e.g. `http://localhost:8000/**`).
2. **Authentication → Providers → Email**: keep email provider enabled for admin login
   (email/password). Customer sign-up method is pending **Q7**; do not enable public
   customer sign-up until decided. Admin users can be created manually in the dashboard.
3. **Authentication → Users → Add user**: create the admin user with a team-owned email
   and strong password (or use a password manager). Confirm the user (auto-confirm) so
   login works immediately. Avoid using a personal student email that will be lost after
   handover; a shared team mailbox is safer.
4. If public customer signup is later approved (Q7), configure email templates/redirect
   URLs and be aware of free-tier email rate limits.
5. Never place admin credentials in frontend code or documentation.

### 4.3 Apply the database schema

1. Open **SQL Editor** in the Supabase dashboard.
2. Paste the **entire** contents of `database/schema.sql` and run it once on the fresh
   project. It runs inside `begin; ... commit;` and assumes Supabase's `auth` schema,
   `auth.users`, `auth.uid()` and roles `anon`, `authenticated`, `service_role`.
3. Expected result: success with no errors; `store_settings` has one row (`id = 1`) with
   `bank_transfer_enabled = false`, `cod_enabled = false`, null bank/fee fields; no
   products/variants exist yet.
4. Verify quickly in SQL Editor:

```sql
select id, bank_transfer_enabled, cod_enabled, shipping_fee_vnd from public.store_settings;
select count(*) as products from public.products;        -- expect 0
select count(*) as variants from public.product_variants;-- expect 0
select tablename, rowsecurity
from pg_tables
where schemaname = 'public'
order by tablename;                                     -- all rowsecurity = true
```

**Do not re-run `schema.sql` on an existing project** (it creates objects once and will
fail on duplicates). After launch, use additive migrations in `database/migrations/`.
To apply later migrations, the technical lead runs the SQL through the SQL Editor or
Supabase CLI; never hand-edit production data to emulate a migration.

### 4.4 Bootstrap the first admin

After creating the Auth user (step 4.2), insert their UUID into the allowlist. Run as
postgres in SQL Editor, substituting the approved admin email:

```sql
insert into public.admin_users (user_id)
select id
from auth.users
where email = '<approved-admin-email>'
on conflict (user_id) do nothing;

select au.user_id, u.email
from public.admin_users au
join auth.users u on u.id = au.user_id;
```

- If the query returns no inserted row, confirm the Auth user exists and email matches.
- To add another admin, repeat for the new user's email. To revoke admin access:
  `delete from public.admin_users where user_id = '<user-uuid>';` (the Auth login may
  remain; every admin RPC immediately fails with `not_authorized`). Optionally delete/ban
  the Auth user in the dashboard too.
- There is no admin signup UI and **no** RLS policy allowing browser writes to
  `admin_users`.

### 4.5 Configure store settings (only with approved values — Q3, Q11)

`store_settings` starts disabled with no bank/fee values. Checkout stays closed until
this row is configured. Use the admin dashboard's settings form once it exists (it calls
`admin_update_store_settings` with the logged-in admin's JWT), **or** for bootstrap via
SQL Editor as `postgres` (the admin RPCs require an authenticated admin JWT and will
return `not_authorized` when run from SQL Editor without auth context).

The table has check constraints that reject an invalid configuration:
- enabling bank transfer requires bank name, account holder and account number;
- enabling either payment method requires `shipping_fee_vnd` to be set (use `0` only if
  free shipping is the approved policy).

Template — **replace every `<...>` placeholder with approved values; do not run with
placeholders or guessed numbers**:

```sql
update public.store_settings
set
  cod_enabled                 = <true or false>,
  bank_transfer_enabled       = <true or false>,
  bank_name                   = <'<approved bank name>' or null>,
  bank_account_holder         = <'<approved account holder>' or null>,
  bank_account_number         = <'<approved account number>' or null>,
  bank_transfer_instructions  = <'<approved instructions>' or null>,
  shipping_fee_vnd            = <approved integer VND, or null while both methods stay disabled>,
  free_shipping_threshold_vnd = <approved integer VND or null>,
  updated_by                  = null          -- SQL Editor has no auth.uid(); dashboard RPC sets it
where id = 1;

select * from public.store_settings where id = 1;
```

If the business has not yet approved fees/bank details, **leave both payment methods
disabled**. Do not test with invented bank details on a production project.

### 4.6 Create the parent product and three variants (approved content/price — Q1, Q10)

Create via the admin dashboard once implemented, or as a bootstrap via SQL Editor as
postgres with approved values. Do **not** seed fake prices: the schema requires
`unit_price_vnd > 0`, and invented prices would corrupt totals/analytics.

Template (replace placeholders; run in one transaction and inspect results):

```sql
with p as (
  insert into public.products (slug, name, short_description, description, is_active)
  values ('green-shell', '<approved product name>', '<approved short description or null>',
          '<approved description or null>', true)
  returning id
)
insert into public.product_variants (product_id, slug, name, description, unit_price_vnd, sort_order)
select p.id, v.slug, v.name, null, v.price, v.sort_order
from p
cross join (values
  ('chanh', 'Chanh', <approved Chanh price VND>, 1),
  ('sa',    'Sả',    <approved Sả price VND>,    2),
  ('que',   'Quế',   <approved Quế price VND>,   3)
) as v(slug, name, price, sort_order)
returning id, slug, name, unit_price_vnd;
```

The slug `green-shell`, variant slugs `chanh`/`sa`/`que` are internal defaults; display
names must match approved Vietnamese spelling with diacritics (`Sả`, `Quế`). The real
parent product name and descriptions (Q10) may differ from placeholders.

### 4.7 Schema re-verification after setup (real Supabase)

Run Supabase **Security Advisor** (Database → Advisors) and resolve any high-severity
findings. Confirm default privileges/RLS by running the negative tests in Section 6.
Local PGlite smoke tests already verified logic, but real Supabase/JWT/CORS behavior must
be checked before launch.

---

## 5. Frontend config and Cloudflare Pages deployment

### 5.1 Public frontend configuration

When the frontend is implemented under `public/`:

- `public/js/config.js` holds **only** `SUPABASE_URL` and the publishable/anon key. These
  are public by design and safe to commit once the project exists. Provide a
  `public/js/config.example.js` with placeholders.
- Never add a secret key, database URL with password, or admin user credentials here.
- Local environment files (if ever needed for scripts) stay at repo root, ignored by
  `.gitignore` (`.env*`, `.dev.vars`, `.wrangler/`), and never copied into `public/`.

### 5.2 Cloudflare Pages project (Git integration)

1. Push the repository (including `public/` and the latest docs) to GitHub
   `duynam3004/green-shell`.
2. In Cloudflare Dashboard → **Workers & Pages → Create → Pages → Connect to Git**:
   - select repository `duynam3004/green-shell`;
   - production branch: `main`;
   - framework preset: **None**;
   - **build command:** leave empty (pure static site, no build step);
   - **build output directory:** `public`.
3. Save and deploy. First deployment URL is `https://<project-name>.pages.dev`.
   Subsequent pushes to `main` deploy production; other branches/PRs can create preview
   deployments (review preview security: they point at the same public config unless
   separated later).
4. Add the production URL (and custom domain, if Q15 approves one) to Supabase Auth
   **Site URL / Redirect URLs**.
5. **Do not configure any Supabase secret/service key in Cloudflare Pages settings.**
   Static Pages sites have no server runtime; anything in environment variables used by a
   build command could leak. MVP needs no Pages environment variables.
6. **Do not deploy the repository root as output.** Only `public/` may be served so docs,
   `database/schema.sql`, migrations and future tests are not exposed on the web.

### 5.3 Planned security/cache headers (`public/_headers`)

Add during frontend implementation (Cloudflare Pages reads `_headers` from the build
output directory). Replace `<project-ref>` with the real Supabase project ref. Adjust
`connect-src` if Realtime websockets are ever used (`wss://<project-ref>.supabase.co`).

```
/*
  Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self' https://<project-ref>.supabase.co; frame-ancestors 'none'; base-uri 'self'; form-action 'self'; object-src 'none'
  X-Content-Type-Options: nosniff
  Referrer-Policy: strict-origin-when-cross-origin
  X-Frame-Options: DENY
  Permissions-Policy: camera=(), microphone=(), geolocation=()
  Strict-Transport-Security: max-age=31536000
```

Consequences for implementation:
- No inline `<script>`, inline styles/event handlers, CDN script tags, or `eval` (CSP
  `script-src 'self'`). Vendor pinned `supabase-js` browser bundle and Chart.js under
  `public/assets/vendor/` (same-origin) and load via module/script files.
- No external fonts; use system font stack.
- Inline images may use `data:` only; prefer local assets.
- Test preview/production headers with browser devtools after first frontend deploy.

### 5.4 Cloudflare plan evaluation notes (for Q15)

- **Chosen:** Cloudflare Pages free plan / static hosting. Fits static HTML/CSS/JS,
  GitHub-triggered deployments, preview branches, free HTTPS, global CDN, `_headers` and
  `_redirects` control, custom domains (subject to plan/domain availability). No paid
  add-ons required.
- **Limits to confirm at setup** (Cloudflare may change limits): monthly build count,
  files per deployment, max file size, custom domain DNS requirements, preview URL
  access. Our site is tiny (static pages + vendored JS/CSS/images), so quotas should be
  ample.
- **Not needed for MVP:** Pages Functions, Workers paid features, R2/KV/D1, Cloudflare
  Access. If anti-spam/rate limiting for `create_order` is added later, a free Pages
  Function with Turnstile or a Supabase Edge Function is an option; authorization must
  still remain in Postgres RPCs.
- **Alternatives** (not chosen): Netlify/Vercel/GitHub Pages static hosting also fit
  technically; Cloudflare Pages is selected for the brief's evaluation and free-tier
  headers/CDN/Git workflow. Revisit only if a blocker appears (document decision in
  `PROJECT_STATUS.md`).

---

## 6. Verification and security test checklist (pre-launch and after schema changes)

Run these against the **real** Supabase project after applying schema and seeding
approved test fixtures (use a separate dev Supabase project if possible — Q15). Never
leave fake/test orders mixed with competition demo data without marking/cleaning them
through a documented process (there is no delete RPC; use SQL Editor only with lead
approval).

### 6.1 Automated/schema checks (to be committed with implementation)

- [ ] Apply `database/schema.sql` on fresh Supabase; no errors.
- [ ] `private.normalize_phone`: `+84 912 345 678`, `0084 912 345 678`,
      `(0912) 345-678`, `84912345678` → `0912345678`; `0912.345.679` → `0912345679`.
- [ ] `create_order` as anon and as signed-in customer succeeds with valid items and
      enabled method; totals = DB price × qty + shipping (or 0 above threshold).
- [ ] Client sends fake `unit_price_vnd`/`price`/`total_vnd` fields → ignored; order item
      prices equal DB prices.
- [ ] Inactive variant and inactive parent product rejected (`variant_unavailable`).
- [ ] Disabled method / missing shipping config rejected
      (`payment_method_unavailable` / `store_not_configured`).
- [ ] Duplicate variant lines merge; quantity cap 999 enforced; invalid phone/items
      rejected with documented messages.
- [ ] Change variant price/name after order → old `order_items` snapshot unchanged; new
      orders use new price.
- [ ] Order transitions: `pending → confirmed → shipping → delivered`; cancel only from
      `pending`/`confirmed`; terminal states reject further changes.
- [ ] Payment transitions: bank transfer matrix; COD only `unpaid → paid` after
      `delivered`; cancelled order blocks payment changes; paid terminal.
- [ ] Admin actions append `order_events`; `order_events` not readable by customers/guests.
- [ ] Analytics fixture (as in PGlite smoke test): `order_count`, `unique_buyers`
      (phone formats collapse), `units_sold`, `revenue_vnd`, `orders_placed`,
      `orders_cancelled`, daily series, average order value; unpaid/cancelled/rejected
      excluded; paid bank transfer with status pending counts; COD delivered+unpaid excluded.
- [ ] `admin_update_store_settings` rejects missing bank details or missing shipping fee
      when enabling methods; returns updated row otherwise.

### 6.2 HTTP/RLS negative checks (real Supabase)

Use the publishable/anon key for guest tests. For signed-in tests, sign in via
`supabase.auth.signInWithPassword` in a throwaway browser console/script or call
`POST /auth/v1/token?grant_type=password` with the publishable key and user credentials;
never put credentials in shared files.

| Check | Request (conceptual) | Expected |
|---|---|---|
| Guest cannot list orders | `GET /rest/v1/orders?select=id` with `apikey: <publishable>` | Permission denied / error |
| Guest can read active catalogue | `GET /rest/v1/products?select=id,slug` with publishable key | 200; only active products |
| Guest can read settings | `GET /rest/v1/store_settings?id=eq.1&select=*` | 200; no secrets by design |
| Customer A cannot read B's order/items | `GET /rest/v1/orders?select=id` with A's token | Only A's orders; B id absent; direct `id=eq.<B>` returns `[]` |
| Customer A cannot read guest orders | same with A token | Guest order id absent |
| Customer cannot read audit trail | `GET /rest/v1/order_events?select=id` with customer token | `[]` (no rows) |
| Customer cannot write tables directly | `PATCH /rest/v1/orders?id=eq.<own-id>` body `{"payment_status":"paid"}` with customer token | Denied (permission), DB unchanged |
| Customer cannot call admin RPC | `POST /rest/v1/rpc/admin_update_payment_status` with customer token | `42501 not_authorized` |
| Non-admin signed-in user cannot read admin data | admin endpoints with non-allowlisted token | Admin RPC `not_authorized`; orders list only own; admin_users `[]` |
| Customer A cannot call admin RPC after allowlist removal | remove row, retry | `not_authorized` |
| Guest cannot read orders table via REST | also try `order_items`, `admin_users` | denied |
| Secret key absent from browser | DevTools Network/Sources search for `sb_secret`/`service_role` | none |
| Service role/secret key not in repo | search git history/files | none |

SQL Editor spot-check (postgres role; roll back test changes). Only if your SQL role is
allowed to `SET ROLE authenticated`; otherwise use HTTP tests above:

```sql
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub', '<customer-a-uuid>', true);
select id, order_code, customer_id from public.orders; -- only A's orders
select public.admin_get_analytics('2026-01-01','2026-12-31'); -- expect not_authorized
rollback;
```

### 6.3 Frontend/manual acceptance (after implementation)

- [ ] Storefront loads catalogue from Supabase (no hardcoded prices/variants); mobile
      360 px and desktop layouts usable; keyboard-only checkout works; no console errors.
- [ ] Checkout with `cod` and `bank_transfer` as enabled; confirmation shows server
      totals; bank transfer shows correct bank details and transfer content = order code;
      double-submit prevented.
- [ ] Error states: empty cart, invalid phone, disabled method, inactive variant, network
      failure, session expired admin.
- [ ] Admin login gate works; non-admin sees unauthorized and is signed out; admin can
      create/update product/variant, change price/active, move valid order states, verify/
      reject payments, see audit trail, update settings, view analytics with Chart.js over
      a date range.
- [ ] Customer signed-in order history shows own snapshot data only (if customer auth
      enabled per Q7).
- [ ] XSS check: enter `<script>`/HTML in customer name/note/admin description; UI renders
      text literally.
- [ ] Cloudflare deployment: HTTPS, CSP present (no violations in console), only `public/`
      paths accessible (`/docs/`, `/database/schema.sql`, `/AGENTS.md` must 404).

---

## 7. Operations runbooks

### 7.1 Process pending orders (daily)

1. Open admin dashboard → Orders; filter `status = pending` (and/or `payment_status`).
2. For bank transfer: check the bank statement for the exact amount and the order code in
   the transfer memo. If matched, call `admin_update_payment_status` → `paid` with the
   bank transaction reference; if not matched, set `rejected` with a note (or
   `awaiting_verification` if awaiting more info). Then confirm the order
   (`admin_update_order_status` → `confirmed`).
3. For COD: call the customer to confirm; only then `confirmed`. If unreachable or
   customer declines, cancel with reason.
4. When handing to the delivery partner: `shipping`. When the customer receives and pays
   COD: first mark `delivered`, then mark payment `paid` with a collection reference.
   Never mark COD paid before delivery; the RPC rejects it.
5. Cancellation of a paid order: cancel before dispatch (`cancelled`), handle refund
   offline per Q8, and record a clear note. Paid + cancelled is excluded from revenue.

### 7.2 Two-day delivery follow-up (policy pending Q6)

Until Q6 is decided, the system records timestamps (`created_at`, `confirmed_at`,
`shipped_at`, `delivered_at`) but does not auto-calculate `delivery_due_at`. Operationally:
review pending/confirmed orders at least twice daily; once Q6 is confirmed, implement
`delivery_due_at` and an admin overdue filter. Do not communicate an exact deadline to
customers beyond the approved policy.

SQL for operational backlog (SQL Editor as postgres; read-only):

```sql
select order_code, status, payment_method, payment_status, created_at, confirmed_at
from public.orders
where status in ('pending', 'confirmed', 'shipping')
order by created_at asc;
```

### 7.3 Catalogue maintenance

- **Change price:** admin RPC `admin_save_variant` with the full current variant fields
  (including `p_id`, `p_product_id`, etc.). Takes effect for **new** orders only; old
  order items keep their snapshot.
- **Out of stock / pause a flavour:** deactivate via `admin_save_variant` with
  `p_is_active: false` (Q2 stock tracking is not implemented). Do not delete.
- **Rename / rewrite description:** same RPC; historical order items unchanged.
- **Add a variant:** `admin_save_variant` with `p_id: null`, unique `p_slug`; update the
  storefront automatically via DB reads. Product content must be approved (Q10).

### 7.4 Store settings changes

- Use admin dashboard settings form (preferred) once built; it invokes
  `admin_update_store_settings` with the logged-in admin.
- Via SQL Editor direct update (only with approved values), see §4.5. Check constraints
  protect invariants (bank details when enabled, shipping fee when enabled); after any
  direct edit run `select * from public.store_settings`.
- Disabling a payment method immediately hides it (storefront reads settings) and
  `create_order` rejects it for new orders. Existing orders are unaffected.

### 7.5 Admin management

- **Add admin:** create Auth user in dashboard → insert UUID into `admin_users` (§4.4).
- **Remove admin:** `delete from public.admin_users where user_id = '<uuid>';`
  (optionally ban/delete Auth user). Existing sessions immediately lose admin RPC access.
- **Reset admin password:** Supabase Dashboard → Authentication → Users → user menu →
  reset/update password; or send recovery email if email delivery works. Keep at least
  two trusted admins with recovery access before competition handover.
- Avoid shared personal accounts; use a team-owned mailbox for the admin account.

### 7.6 Backups and data export

- Supabase free-tier automated backups are limited; **do not assume point-in-time
  recovery**. Before the competition/demo and after major data changes, export key tables
  from SQL Editor or a trusted local script using the secret key **kept outside the repo**.
- Minimum export set: `products`, `product_variants`, `store_settings` (contains bank
  details — handle as sensitive in storage), `orders`, `order_items`, `order_events`,
  `admin_users`.
- Store exports in a team-controlled private location; do not commit customer personal
  data to GitHub.
- Example CSV export via SQL Editor / trusted script (run outside frontend):

```sql
copy (select * from public.orders order by created_at) to stdout with (format csv, header true);
copy (select * from public.order_items order by order_id) to stdout with (format csv, header true);
```

(If `COPY ... TO STDOUT` is not convenient in the dashboard, export via a trusted
`service_role` script locally; never expose that key to the browser.)

### 7.7 Analytics and reporting

- Use admin dashboard charts (`admin_get_analytics`); choose date range in
  `Asia/Ho_Chi_Minh`.
- Headline definitions: `order_count`, `unique_buyers`, `units_sold`, `revenue_vnd`;
  qualifying = not cancelled AND paid; unique buyers = normalized phone. `orders_placed`
  is context only. See `docs/REQUIREMENTS.md` §10 and `docs/DATABASE.md` §8; confirm Q14.
- A zero `units_sold`/`revenue_vnd` with non-zero `orders_placed` usually means orders
  are unpaid (bank transfer not verified yet, or COD not delivered+paid) or cancelled.

### 7.8 Incident response

| Incident | Immediate actions |
|---|---|
| Secret/service key or DB password leaked (committed, screenshot, log) | **Rotate immediately** in Supabase (Settings → API keys / JWT secret / DB password as applicable); update trusted operator scripts; check `admin_users` and `order_events` for unauthorized changes; remove leaked material from repo history if feasible; notify technical lead. |
| Publishable/anon key copied from frontend | Not a secret leak by itself; still verify RLS via negative tests and rotate if abuse occurs. |
| Suspicious admin account/activity | Remove `admin_users` row, ban Auth user, review `order_events`, reset credentials. |
| Spam/fake orders | Temporarily disable payment methods in settings (or set variants inactive), add rate limiting/Turnstile, block addresses, clean test orders only with lead approval. |
| Supabase project paused / unavailable | Restore project from Supabase dashboard; keep local export ready for demo; avoid last-minute changes before demo. |
| Cloudflare deployment broken | Roll back to previous successful deployment in Cloudflare Pages dashboard; verify root output dir is `public` and config has public credentials only. |
| Wrong price/order total | Do not edit historical order items; cancel the order and place a corrected one per ops policy (Q5/Q8); fix variant price via admin RPC for future orders. |

---

## 8. Local development and preview workflow (once frontend exists)

1. No Node/npm build is required for MVP. Serve `public/` with any static server, e.g.
   `python -m http.server 8000 --directory public` (or `npx serve public` if Node is
   available). Open `http://localhost:8000/`.
2. Add the local origin to Supabase Auth URL Configuration if testing auth.
3. Fill `public/js/config.example.js` → copy to `public/js/config.js` with the project
   URL + publishable key (public values). Do not create a local file containing the
   secret key in `public/`.
4. **Use a separate dev Supabase project** (recommended, Q15) for development/test orders.
   If only one project exists, coordinate test data cleanup with the technical lead and
   avoid polluting demo analytics.
5. Workflow: feature branch → local test → PR with docs updated → Cloudflare preview →
   review → merge to `main` → production deploy → run smoke tests.
6. Schema changes: create additive migration in `database/migrations/`, run it on dev
   first, update `docs/DATABASE.md` + `docs/API_CONTRACT.md`, and re-run security tests.

---

## 9. Troubleshooting

| Symptom | Likely cause | Resolution |
|---|---|---|
| `permission denied for table orders` as guest | Expected: `anon` has no SELECT on orders | Do not grant; guests use the `create_order` response only. |
| Admin RPC returns `not_authorized` | Logged-in user not in `admin_users`, or JWT from wrong Supabase project | Insert UUID into `admin_users` (§4.4); verify frontend URL/key match the project; sign out/in. |
| SQL Editor call to admin RPC returns `not_authorized` | SQL Editor has no end-user JWT (`auth.uid()` null) | Use the admin dashboard with an allowlisted login, or direct SQL as postgres for bootstrap (§4.5). |
| Checkout says store not configured / method unavailable | `store_settings` fields disabled or incomplete | Configure approved values (§4.5); check bank details + `shipping_fee_vnd`. |
| `variant_unavailable` at checkout | Variant/product inactive or deleted, or stale catalogue after admin change | Reload catalogue; re-enable via admin if intended. |
| `23505` when saving product/variant | Duplicate slug | Choose a unique slug (lowercase kebab-case); variant slug is unique per product. |
| `create_order` fails with `invalid_customer_phone` | Phone not Vietnamese shape after normalization | Ask for 10/11-digit VN number starting 0 / +84; confirm Q9 before supporting international. |
| `invalid_items` | Empty cart, >50 raw lines, bad UUID, non-integer/zero quantity, or merged quantity >999 | Refresh cart; check client payload matches API contract. |
| Customer sees empty order list | Not signed in, or orders were placed as guest, or signed in as different user | Guests have no order table access (Q7); sign in with the account that placed orders. |
| `order_cancelled` when updating payment | Order already cancelled | Payment changes are blocked on cancelled orders; handle refund offline per Q8. |
| `cod_requires_delivered` | Tried to mark COD paid before `delivered` | Move order to `delivered` first, then mark payment `paid`. |
| Analytics all zero / lower than expected | No qualifying orders (not paid or cancelled), wrong date range, orders outside range, COD not both delivered+paid | Check order status/payment and date range; see policy matrix in DATABASE.md §8. |
| Cloudflare shows docs/SQL files | Pages output directory set to repo root | Change build output directory to `public`; redeploy. Only `public/` may be served. |
| Blank page / 404 on Cloudflare | Output directory wrong or files not under `public/`; case-sensitive path issue | Verify Pages build output config and file paths; check deployment log. |
| CSP errors in console | Inline script/style, CDN script, or missing Supabase URL in `connect-src` | Move scripts/styles same-origin; update `_headers` `connect-src` to exact project URL; redeploy. |
| Auth redirect/CORS error | Supabase Site URL/Redirect URLs don't match Pages URL; wrong config URL/key | Update Auth URL configuration; confirm `SUPABASE_URL` + publishable key; check Supabase logs. |
| Re-running `schema.sql` fails | File is not idempotent | Use a fresh project or additive migrations; do not drop production objects to force it. |
| Supabase project asleep before demo | Free-tier inactivity pause | Open Supabase dashboard / make a request ahead of time; keep project active; have backup plan/export. |

---

## 10. Handover checklist

### Code and documentation
- [ ] Architecture docs (`REQUIREMENTS`, `DATABASE`, `API_CONTRACT`, `PROJECT_STATUS`,
      `HANDOVER`, `AGENTS`) reviewed and approved by technical lead.
- [ ] `database/schema.sql` applied to real Supabase project; Security Advisor clean/known.
- [ ] Frontend implemented under `public/` per `API_CONTRACT.md` (not yet done).
- [ ] Committed tests/checks for RLS, pricing/snapshot, state machines, analytics.
- [ ] README/docs links and deployment output directory accurate.

### Accounts and access
- [ ] GitHub repository ownership/access documented; `main` branch protection if possible.
- [ ] Supabase organisation/project owned by durable team account; recovery email/2FA set;
      DB password and secret key stored in team password manager (not repo).
- [ ] Cloudflare account/Pages project accessible to at least two team members; Git
      integration documented; custom domain (if any) DNS/ownership documented.
- [ ] At least two allowlisted admins with working logins; admin recovery procedure tested.
- [ ] Bank account/store contact ownership confirmed (business side).

### Configuration and content
- [ ] Q1, Q3, Q11, Q5, Q10, Q14 (and other needed questions) answered and recorded.
- [ ] Approved variant prices seeded; three variants (Chanh, Sả, Quế) under one parent
      product; storefront copy/images approved (Q10).
- [ ] Approved store settings configured (payment methods, bank details, shipping fee,
      threshold); checkout tested with real/approved values.
- [ ] Privacy/contact/legal text in place if required (Q13).

### Verification before competition/demo
- [ ] Section 6 security and acceptance checks passed on production URL.
- [ ] End-to-end demo rehearsal: guest order bank transfer + admin verification; COD
      order through delivered+paid; cancel flow; analytics refresh; Chart.js rendering.
- [ ] Backup/export of data taken; rollback deployment identified; project awake.
- [ ] No secret keys in frontend/repo; only `public/` served; CSP active.
- [ ] Support contacts and incident steps (Section 7.8) shared with team.

### Open handover items (tracked in `PROJECT_STATUS.md`)
- [ ] Q1–Q16 business decisions (owners assigned, deadlines set).
- [ ] Storefront and admin UI implementation, tests, Cloudflare Pages deployment.
- [ ] Stock/wholesale/refund/SLA/guest-tracking features only if approved.

---

## 11. Key contacts and ownership (to be filled at handover)

| Responsibility | Owner | Contact | Backup |
|---|---|---|---|
| Business decisions (pricing, shipping, policies) | `<business owner>` | `<...>` | `<...>` |
| Technical lead / architecture / releases | `<technical lead>` | `<...>` | `<...>` |
| Supabase project ownership | `<owner>` | `<...>` | `<...>` |
| Cloudflare Pages ownership | `<owner>` | `<...>` | `<...>` |
| GitHub repository admin | `<owner>` | `<...>` | `<...>` |
| Bank transfer verification (store operations) | `<owner>` | `<...>` | `<...>` |

Do not fill this table with fabricated names; the technical lead completes it at
handover.
