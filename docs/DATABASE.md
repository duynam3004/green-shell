# GREEN SHELL — Database Design

- **Engine:** Supabase PostgreSQL 15+ (tested against PostgreSQL 17-compatible PGlite with Supabase stubs)
- **Source of truth:** [`database/schema.sql`](../database/schema.sql)
- **Related:** [REQUIREMENTS.md](REQUIREMENTS.md), [API_CONTRACT.md](API_CONTRACT.md), [AGENTS.md](../AGENTS.md)

The schema file is the executable definition. This document explains intent, security
boundaries, state machines and analytics policy. If the two ever differ, fix the
mismatch in the same pull request.

---

## 1. Design principles

1. **One parent product, three variants.** `products` holds GREEN SHELL; `product_variants`
   holds Chanh, Sả and Quế. There is no separate product table per flavour.
2. **The database is authoritative for price and totals.** Clients send variant ids and
   quantities only. `create_order` reads current prices and settings, computes subtotal,
   shipping and total, and snapshots names/prices into `order_items`.
3. **History is immutable by snapshot.** Renaming or repricing a variant never changes
   existing `order_items` or `orders`. Variants with orders cannot be hard-deleted.
4. **No direct browser writes.** Browser roles (`anon`, `authenticated`) receive only
   `SELECT` grants and RLS policies. Every write is a `SECURITY DEFINER` RPC with
   `search_path = ''`, explicit input validation and explicit authorization.
5. **Deny by default for admins too.** Admin RPCs check `private.is_admin()`. Admin
   accounts are an allowlist in `admin_users`, writable only by trusted operators.
6. **No invented business data.** Prices, shipping fee, bank details and product copy are
   not seeded. `store_settings` starts with both payment methods disabled and no fee.
   Checkout stays closed (`store_not_configured` / `payment_method_unavailable`) until an
   admin configures approved values.
7. **Money = integer VND (`bigint`).** No floating point or separate currencies.
8. **Phone-based buyer identity for analytics.** `customer_phone_normalized` is a stored
   generated column; unique buyers count distinct normalized phones, not orders.
9. **Audit operator actions.** Order creation, status changes and payment changes append
   to `order_events` (admin-only read).

---

## 2. Entity relationship diagram

```mermaid
erDiagram
    auth_users ||--o| admin_users : "allowlisted as admin"
    auth_users ||--o{ orders : "places (nullable for guests)"
    products ||--o{ product_variants : "has flavours"
    orders ||--|{ order_items : "contains"
    product_variants ||--o{ order_items : "snapshotted in"
    products ||--o{ order_items : "snapshotted in"
    orders ||--o{ order_events : "audit trail"

    auth_users {
      uuid id PK
    }
    admin_users {
      uuid user_id PK
      timestamptz created_at
    }
    products {
      uuid id PK
      text slug UK
      text name
      text short_description
      text description
      boolean is_active
    }
    product_variants {
      uuid id PK
      uuid product_id FK
      text slug
      text name
      text description
      bigint unit_price_vnd
      boolean is_active
      int sort_order
    }
    store_settings {
      smallint id PK "always 1"
      boolean bank_transfer_enabled
      boolean cod_enabled
      text bank_name
      text bank_account_holder
      text bank_account_number
      text bank_transfer_instructions
      bigint shipping_fee_vnd
      bigint free_shipping_threshold_vnd
    }
    orders {
      uuid id PK
      text order_code UK
      uuid customer_id FK
      text customer_name
      text customer_phone
      text customer_phone_normalized
      text shipping_address
      text customer_note
      text payment_method
      text payment_status
      text status
      bigint subtotal_vnd
      bigint shipping_fee_vnd
      bigint total_vnd
      timestamptz delivery_due_at
    }
    order_items {
      uuid id PK
      uuid order_id FK
      uuid product_id FK
      uuid variant_id FK
      text product_name
      text variant_name
      bigint unit_price_vnd
      int quantity
      bigint line_total_vnd
    }
    order_events {
      bigint id PK
      uuid order_id FK
      text event_type
      text from_value
      text to_value
      text note
      uuid created_by FK
      timestamptz created_at
    }
```

`auth.users` is Supabase's managed auth table; only `auth.users(id)` is referenced.
`store_settings` is a standalone singleton (no FK).

---

## 3. Table reference

### 3.1 `public.admin_users`
Allowlist of administrators.

| Column | Type | Notes |
|---|---|---|
| `user_id` | `uuid` PK | References `auth.users(id) ON DELETE CASCADE` |
| `created_at` | `timestamptz` | Default `now()` |

- Inserted only by a trusted operator (SQL Editor/service role).
- RLS: authenticated users can select only their own row (`user_id = auth.uid()`).
  Useful for the admin UI to check "am I an admin?".
- Used by `private.is_admin()`.

### 3.2 `public.products`
Parent products (GREEN SHELL is one row).

| Column | Type | Constraints / notes |
|---|---|---|
| `id` | `uuid` PK | `gen_random_uuid()` |
| `slug` | `text` unique | lowercase kebab-case `^[a-z0-9]+(?:-[a-z0-9]+)*$` |
| `name` | `text` | trimmed length 1–120 |
| `short_description` | `text` | optional |
| `description` | `text` | optional |
| `is_active` | `boolean` | default `true` |
| `created_at`, `updated_at` | `timestamptz` | trigger maintains `updated_at` |

### 3.3 `public.product_variants`
Flavour variants. Current authoritative unit price lives here.

| Column | Type | Constraints / notes |
|---|---|---|
| `id` | `uuid` PK | |
| `product_id` | `uuid` FK | `products(id) ON DELETE RESTRICT` |
| `slug` | `text` | kebab-case; unique per product (`UNIQUE(product_id, slug)`) |
| `name` | `text` | trimmed length 1–120; snapshot copied to orders |
| `description` | `text` | optional |
| `unit_price_vnd` | `bigint` | `> 0`; current price, used for future orders only |
| `is_active` | `boolean` | default `true`; inactive not visible/orderable by customers |
| `sort_order` | `integer` | display order (default 0) |
| `created_at`, `updated_at` | `timestamptz` | |

**No stock/inventory columns.** Stock tracking is pending business decision Q2. Do not add
an ad-hoc stock column in a feature branch; design reservation/locking with the business
rule first.

### 3.4 `public.store_settings`
Singleton row (`id = 1`, enforced by PK + `CHECK (id = 1)`). Row is seeded with payment
methods disabled and all business values `NULL` / `false`.

| Column | Type | Notes |
|---|---|---|
| `id` | `smallint` PK | must be `1` |
| `bank_transfer_enabled` | `boolean` | default `false` |
| `cod_enabled` | `boolean` | default `false` |
| `bank_name` | `text` | required when bank transfer enabled |
| `bank_account_holder` | `text` | required when bank transfer enabled |
| `bank_account_number` | `text` | required when bank transfer enabled |
| `bank_transfer_instructions` | `text` | optional customer-facing instructions |
| `shipping_fee_vnd` | `bigint` | `NULL` until configured; `>= 0`; **required whenever any payment method is enabled** (use `0` for explicit free shipping) |
| `free_shipping_threshold_vnd` | `bigint` | optional; `>= 0`; if subtotal `>=` threshold shipping is 0 |
| `updated_at`, `updated_by` | | trigger / admin user id |

Check constraints:
- `store_settings_bank_details_check`: bank transfer can only be enabled with bank name,
  account holder and account number present.
- `store_settings_payment_requires_shipping_check`: enabling either payment method requires
  `shipping_fee_vnd` to be set (0 is allowed as an explicit decision).

Shipping formula (server-side in `create_order`):
`shipping = 0` if `free_shipping_threshold_vnd IS NOT NULL AND subtotal >= threshold`,
otherwise `shipping = shipping_fee_vnd`.
This is a flat per-order fee in MVP; regional/weight-based fees are out of scope (Q3).

### 3.5 `public.orders`
Order header with totals and lifecycle state.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Internal id; not a secret but not used alone for access |
| `order_code` | `text` unique | `GS-YYMMDD-XXXXXXXX` where date is `Asia/Ho_Chi_Minh`; check constraint enforces format; random non-sequential |
| `customer_id` | `uuid` FK | `auth.users(id) ON DELETE SET NULL`; `auth.uid()` at order time or `NULL` for guest |
| `customer_name` | `text` | length 1–120 |
| `customer_phone` | `text` | as entered (trimmed), length 8–20 |
| `customer_phone_normalized` | `text` generated stored | `private.normalize_phone(customer_phone)`; used for unique buyers |
| `shipping_address` | `text` | free text, length 5–500 |
| `customer_note` | `text` | optional, max 500 (RPC-checked/table check) |
| `payment_method` | `text` | `bank_transfer` or `cod` |
| `payment_status` | `text` | `unpaid` (default), `awaiting_verification`, `paid`, `rejected` |
| `status` | `text` | `pending` (default), `confirmed`, `shipping`, `delivered`, `cancelled` |
| `subtotal_vnd` | `bigint` | sum of line totals, `>= 0`, server-calculated |
| `shipping_fee_vnd` | `bigint` | server-calculated, `>= 0` |
| `total_vnd` | `bigint` | `>= 0`; table check `total_vnd = subtotal_vnd + shipping_fee_vnd` |
| `payment_reference` | `text` | bank transaction ref or COD collection note (admin-provided, max 200 via RPC) |
| `payment_verified_at` | `timestamptz` | set when payment becomes `paid`/`rejected`; cleared on return to `awaiting_verification` |
| `payment_verified_by` | `uuid` FK `auth.users(id)` | admin who last verified/rejected |
| `delivery_due_at` | `timestamptz` | reserved for 2-day SLA; currently always `NULL` (Q6) |
| `created_at`, `updated_at` | `timestamptz` | |
| `confirmed_at`, `shipped_at`, `delivered_at`, `cancelled_at` | `timestamptz` | set on the corresponding transition |
| `cancel_reason` | `text` | from optional note when cancelling |

Notes:
- The order row is inserted with zero totals inside `create_order`, then updated with
  computed totals before the function returns; the transaction is atomic and the table
  check holds at every statement.
- No order deletion endpoint exists. Order rows are retained for analytics/history.
- `payment_verified_by` exposes an admin UUID to the owning customer in raw table reads.
  It is not a credential; if minimised later, expose a customer view/RPC.

### 3.6 `public.order_items`
Immutable order lines with historical snapshot.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | |
| `order_id` | `uuid` FK | `orders(id) ON DELETE RESTRICT` |
| `product_id` | `uuid` FK | `products(id) ON DELETE RESTRICT`; historical parent reference |
| `variant_id` | `uuid` FK | `product_variants(id) ON DELETE RESTRICT`; unique per order |
| `product_name` | `text` | snapshot at order time |
| `variant_name` | `text` | snapshot at order time (e.g. "Chanh") |
| `unit_price_vnd` | `bigint` | snapshot, `> 0` |
| `quantity` | `integer` | `> 0`; RPC caps merged quantity at 999 per variant |
| `line_total_vnd` | `bigint` generated stored | `unit_price_vnd * quantity` |
| `created_at` | `timestamptz` | |

`UNIQUE (order_id, variant_id)` — duplicate item lines for a variant are merged by
`create_order`, so an order never has two lines with the same variant.

### 3.7 `public.order_events`
Append-only audit trail, readable only by admins.

| Column | Type | Notes |
|---|---|---|
| `id` | `bigint` identity PK | |
| `order_id` | `uuid` FK | `orders(id) ON DELETE RESTRICT` |
| `event_type` | `text` | `created`, `status_changed`, `payment_changed` |
| `from_value` | `text` | previous status/payment status (null for created) |
| `to_value` | `text` | new status/payment status |
| `note` | `text` | optional admin note (max 500) or cancel reason |
| `created_by` | `uuid` FK `auth.users(id)` | admin or signed-in customer who created order (`NULL` for guest) |
| `created_at` | `timestamptz` | |

---

## 4. Functions

All functions are schema-qualified, and every `SECURITY DEFINER` function has
`SET search_path = ''` and fully qualified object references.

### 4.1 Internal (`private` schema — not exposed by PostgREST)

| Function | Security | Purpose |
|---|---|---|
| `private.normalize_phone(text) → text` | invoker, `IMMUTABLE STRICT` | Digits only; `0084...` → `0...`; `84...` (length > 10) → `0...`; see examples below. Used by generated column and `create_order`. |
| `private.set_updated_at() → trigger` | invoker | Sets `NEW.updated_at = now()`. |
| `private.generate_order_code() → text` | invoker, `VOLATILE` | `GS-` + local `YYMMDD` + `-` + 8 uppercase hex chars from `gen_random_uuid()`. |
| `private.is_admin() → boolean` | **definer**, `STABLE` | True iff `auth.uid()` exists in `public.admin_users`. Called by RLS policies and admin RPCs. |

`private` schema usage is granted to `anon`/`authenticated` so RLS policies can call
`private.is_admin()`; all other private functions are revoked from browser roles.

**Phone normalization examples** (verified in schema tests):

| Input | Normalized |
|---|---|
| `+84 912 345 678` | `0912345678` |
| `0084 912 345 678` | `0912345678` |
| `(0912) 345-678` | `0912345678` |
| `84912345678` | `0912345678` |
| `0912.345.679` | `0912345679` |

`create_order` additionally rejects normalized numbers not matching `^0[0-9]{9,10}$`
(Vietnamese mobile/landline). International normalization is a pending decision (Q9).

### 4.2 Customer RPC (`public`, executable by `anon` + `authenticated`)

#### `public.create_order(...) → jsonb`

```
create_order(
  p_customer_name text,
  p_customer_phone text,
  p_shipping_address text,
  p_payment_method text,      -- 'bank_transfer' | 'cod'
  p_items jsonb,              -- [{"variant_id":"<uuid>","quantity":1}, ...]
  p_note text default null
) returns jsonb
```

Behavior:
1. Validates inputs (name, VN phone shape, address, note, method, items JSON: array of
   1–50 objects, valid UUIDs, integer-looking quantities; merged per variant 1–999).
2. Loads `store_settings`: errors `store_not_configured` if missing shipping fee,
   `payment_method_unavailable` if chosen method disabled or missing bank setup.
3. Inserts order shell with generated order code (up to 5 retries on unique collision)
   and `customer_id = auth.uid()` (or `null` for guests).
4. For each distinct variant: `SELECT ... FOR SHARE` on variant and parent product (locks
   against concurrent price/visibility edits), rejects missing/inactive with
   `variant_unavailable`, inserts `order_items` snapshot, accumulates subtotal.
5. Computes shipping (flat fee/free threshold) and total; updates order header.
6. Inserts `order_events` row `created`.
7. Returns JSON: order header fields + `bank_transfer` object (bank details + transfer
   content = order code) for bank transfer, `null` otherwise. See API contract for shape.

Security properties: client cannot pass prices, shipping, total, customer id, status or
payment status; all are derived server-side. Guest orders are allowed by default (Q7
pending whether to require accounts; to require login, revoke `anon` execute and add an
`auth.uid()` check in a migration).

### 4.3 Admin RPCs (`public`, executable by `authenticated`; each starts with `private.is_admin()` check → `not_authorized` 42501)

| Function | Returns | Behavior |
|---|---|---|
| `admin_save_product(p_id uuid, p_slug text, p_name text, p_short_description text, p_description text, p_is_active boolean) → uuid` | product id | `p_id IS NULL` inserts; otherwise updates existing product or raises `product_not_found`. Slug/name/description validation. |
| `admin_save_variant(p_id uuid, p_product_id uuid, p_slug text, p_name text, p_description text, p_unit_price_vnd bigint, p_is_active boolean, p_sort_order integer) → uuid` | variant id | Creates/updates a variant for an existing product. `p_id IS NULL` inserts; otherwise cannot reparent (`variant_product_mismatch`). Price must be `> 0`. Price changes affect future orders only. |
| `admin_update_order_status(p_order_id uuid, p_new_status text, p_note text default null) → jsonb` | updated order row | Enforces fulfilment transition table (Section 7), sets matching timestamp, appends `order_events` (`status_changed`), sets `cancel_reason` when cancelling. |
| `admin_update_payment_status(p_order_id uuid, p_new_payment_status text, p_reference text default null, p_note text default null) → jsonb` | updated order row | Enforces payment transition rules and COD-delivered rule (Section 7), updates verifier fields and optional `payment_reference`, appends `order_events` (`payment_changed`). Cancelled orders rejected with `order_cancelled`. |
| `admin_update_store_settings(p_bank_transfer_enabled boolean, p_cod_enabled boolean, p_bank_name text, p_bank_account_holder text, p_bank_account_number text, p_bank_transfer_instructions text, p_shipping_fee_vnd bigint, p_free_shipping_threshold_vnd bigint) → jsonb` | updated settings row | Replaces singleton settings with full values (null allowed for optional fields). Validates non-negative fees; enabling bank transfer requires bank details; enabling either payment method requires `shipping_fee_vnd`. |
| `admin_get_analytics(p_from date, p_to date) → jsonb` | analytics object | See Section 8. `p_from <= p_to` required. |

There is **no** admin delete endpoint for products, variants, orders or events.

---

## 5. Error conventions

Errors are raised with a machine-readable `message` identifier and a SQLSTATE in
PostgREST's error JSON (`code`, `message`, `details`, `hint`). Full client mapping is in
[API_CONTRACT.md](API_CONTRACT.md#9-error-reference).

- `22023` (invalid_parameter_value): input validation failures
  (`invalid_customer_name`, `invalid_customer_phone`, `invalid_shipping_address`,
  `invalid_note`, `invalid_payment_method`, `invalid_items`, `invalid_slug`,
  `invalid_name`, `invalid_description`, `invalid_product`, `invalid_variant`,
  `invalid_price`, `invalid_status`, `invalid_payment_status`, `invalid_reference`,
  `invalid_settings`, `invalid_shipping_fee`, `invalid_bank_details`,
  `bank_details_required`, `shipping_fee_required`, `invalid_date_range`).
- `42501` (insufficient_privilege): `not_authorized`.
- `P0001`: business/state errors (`store_not_configured`, `payment_method_unavailable`,
  `variant_unavailable`, `order_code_generation_failed`, `product_not_found`,
  `variant_not_found`, `variant_product_mismatch`, `order_not_found`,
  `invalid_status_transition`, `invalid_payment_transition`, `order_cancelled`,
  `cod_requires_delivered`).
- `23505`: unique constraint violations that are not caught (e.g. duplicate slug/name
  slugs) — client shows "already exists / try another value".
- `42501` `permission denied for table ...`: direct write attempt by a browser role
  (expected security behavior; not a normal UI flow).

---

## 6. Row Level Security and privileges

RLS is enabled on every table. Browser roles have **no** `INSERT`, `UPDATE`, or `DELETE`
table privileges and there are **no** write policies. Writes happen only inside
`SECURITY DEFINER` functions owned by the migration role (`postgres`), which bypasses RLS
as table owner.

### 6.1 Effective access matrix

| Object | `anon` | `authenticated` (non-admin) | `authenticated` (admin in `admin_users`) | `service_role` / postgres |
|---|---|---|---|---|
| `products` | SELECT active | SELECT active | SELECT all | all |
| `product_variants` | SELECT active variants of active products | same | SELECT all | all |
| `store_settings` | SELECT all columns | SELECT all columns | SELECT all | all |
| `orders` | — (no grant) | SELECT own rows (`customer_id = auth.uid()`) | SELECT all rows | all |
| `order_items` | — | SELECT items of own orders | SELECT all | all |
| `order_events` | — | — (no rows) | SELECT all | all |
| `admin_users` | — | SELECT own row only | SELECT own row | all |
| `create_order` RPC | execute | execute | execute | owner |
| admin RPCs | no execute | execute granted, but fails `not_authorized` | execute | owner |
| direct writes (any table) | denied | denied | denied | allowed |
| `private.is_admin()` | execute | execute | execute | owner |
| other `private.*` functions | denied | denied | denied | owner |

Notes:
- **`store_settings` is public read.** Bank name/account/instructions are meant to be
  shown to customers for manual transfer; they are not secrets. Never put credentials or
  private notes in this table.
- **Customers cannot read guest orders.** Anonymous users have no `SELECT` on `orders`;
  a guest's confirmation is the return value of `create_order` only. Guest order lookup
  is intentionally not implemented (Q7).
- A signed-in customer's order list includes only orders where `customer_id = auth.uid()`.
  Orders placed as a guest before signing in are not automatically linked.
- Admin RLS policies use `(select private.is_admin())`; customer policies use
  `(select auth.uid())`, both wrapped for per-statement evaluation.
- `public` schema default privileges revoke future table/sequence/function grants from
  `anon`/`authenticated` for objects created by the migration role. Every new RPC must be
  explicitly granted; every new table is denied until a policy + grant is added.
- No views are exposed. If views are added later, prefer `security_invoker = true` or keep
  them behind an admin-checked RPC; a default view runs as owner and can bypass RLS.

### 6.2 Running the schema

1. Create a Supabase project (PostgreSQL 15+; Supabase Auth enabled).
2. Open **SQL Editor** and run [`database/schema.sql`](../database/schema.sql) once on a
   fresh project (or add it as the first migration via Supabase CLI if the team adopts CLI
   migrations). It runs in a transaction and is **not** re-runnable.
3. It creates the `private` schema, tables, indexes, triggers, functions, RLS policies,
   grants, the empty `store_settings` row (`id = 1`, methods disabled), and comments.
4. It does **not** seed products, variants, prices, shipping fees or bank details.
5. Prerequisites assumed from Supabase: roles `anon`, `authenticated`, `service_role`;
   `auth` schema with `auth.users` and `auth.uid()`.

Schema changes after launch: additive migration files only (e.g.
`database/migrations/YYYYMMDD_description.sql`), never edit production state by hand.
Migrations must preserve historical snapshot data and must not loosen RLS/grants.

---

## 7. State machines

Both state machines are enforced inside admin RPCs; table check constraints restrict
values to the documented sets. There is no direct browser write path.

### 7.1 Fulfilment status (`orders.status`)

```mermaid
stateDiagram-v2
    [*] --> pending: create_order
    pending --> confirmed: admin
    pending --> cancelled: admin
    confirmed --> shipping: admin
    confirmed --> cancelled: admin
    shipping --> delivered: admin
    delivered --> [*]
    cancelled --> [*]
```

| From | Allowed to | Timestamp set | Notes |
|---|---|---|---|
| `pending` | `confirmed`, `cancelled` | `confirmed_at` / `cancelled_at` | Initial state at order creation |
| `confirmed` | `shipping`, `cancelled` | `shipped_at` / `cancelled_at` | |
| `shipping` | `delivered` | `delivered_at` | No cancellation after dispatch in MVP |
| `delivered` | — | — | Terminal |
| `cancelled` | — | — | Terminal; `cancel_reason` set from `p_note` |

Any other transition raises `invalid_status_transition`. Fulfilment changes do not
automatically change payment status (except that COD cannot be paid before `delivered`).
For COD, the expected sequence is `confirmed → shipping → delivered → payment paid`.

### 7.2 Payment status (`orders.payment_status`)

```mermaid
stateDiagram-v2
    state "Bank transfer" as BT {
        [*] --> unpaid
        unpaid --> awaiting_verification
        unpaid --> paid
        unpaid --> rejected
        awaiting_verification --> paid
        awaiting_verification --> rejected
        rejected --> awaiting_verification
        rejected --> paid
        paid --> [*]
    }
```

| Method | From | Allowed to | Extra rule |
|---|---|---|---|
| Bank transfer | `unpaid` | `awaiting_verification`, `paid`, `rejected` | `unpaid → paid` allowed when admin directly matches statement |
| Bank transfer | `awaiting_verification` | `paid`, `rejected` | |
| Bank transfer | `rejected` | `awaiting_verification`, `paid` | Customer may have re-sent transfer/reference |
| Bank transfer | `paid` | — | Terminal in MVP (no refunds modelled) |
| COD | `unpaid` | `paid` | Only when `orders.status = 'delivered'`, else `cod_requires_delivered` |
| COD | any other | none | `invalid_payment_transition` |

General rules:
- Cancelled orders (`status = 'cancelled'`) reject any payment change (`order_cancelled`).
- `payment_reference` is updated when a non-empty reference is supplied; existing value
  is kept when omitted/null.
- Setting `paid` or `rejected` stamps `payment_verified_at = now()` and
  `payment_verified_by = auth.uid()`. Moving back to `awaiting_verification` clears them.
- Every accepted payment change writes `order_events` (`payment_changed`, from/to, note).
- Refunds/returns are not represented. If a paid order is cancelled, it stays `paid` but
  is excluded from revenue by policy; refund process must be handled offline until Q8.

---

## 8. Analytics definitions

Implemented in `public.admin_get_analytics(p_from date, p_to date)` (admin only).
The policy is **proposed** and requires business confirmation (Q14).

**Time zone:** `Asia/Ho_Chi_Minh` (UTC+7) for all date filtering and daily buckets.
`p_from` and `p_to` are inclusive calendar dates applied to `orders.created_at`.

**Cohort:** orders whose local creation date is within `[p_from, p_to]`.

**Qualifying order ("sale") condition:**
```sql
status <> 'cancelled' AND payment_status = 'paid'
```

**Returned JSON fields**

| Field | Definition |
|---|---|
| `period.from`, `period.to`, `period.timezone` | Echo of range and `Asia/Ho_Chi_Minh` |
| `orders_placed` | Count of all orders created in period (any status/payment) |
| `orders_cancelled` | Count of in-period orders currently `cancelled` |
| `order_count` | Count of qualifying orders (paid and not cancelled) |
| `unique_buyers` | `count(DISTINCT customer_phone_normalized)` across qualifying orders |
| `units_sold` | `sum(order_items.quantity)` across qualifying orders |
| `revenue_vnd` | `sum(orders.total_vnd)` across qualifying orders (includes shipping fee) |
| `average_order_value_vnd` | `round(revenue_vnd / order_count)` integer VND; 0 if no qualifying orders |
| `daily[]` | Per local creation date: `{date: 'YYYY-MM-DD', order_count, unique_buyers, units_sold, revenue_vnd}` ordered by date |

**Policy matrix**

| Order situation | In `orders_placed`? | Qualifies for sales metrics? |
|---|---|---|
| Bank transfer, `paid`, status `pending`/`confirmed`/`shipping`/`delivered` | Yes | **Yes** (proposed; confirm under Q14) |
| COD, `delivered`, `paid` | Yes | **Yes** |
| COD, `delivered`, still `unpaid` | Yes | No |
| Bank transfer, `unpaid`/`awaiting_verification`/`rejected` | Yes | No |
| Any method, `cancelled` (even if previously `paid`) | Yes (`orders_cancelled`) | No |
| Created outside `[p_from, p_to]` | No | No |

**Consequences to document for the business owner**
- Revenue is **not** cash collected to date and not strictly delivered revenue: paid
  bank transfers count before delivery; COD counts only when both delivered and marked paid.
- Cancelled paid orders are excluded; their refund is handled offline (out of scope).
- Unique buyers use normalized phone only. Same person using two different phone numbers
  counts twice; two people sharing one phone count once. `customer_id` is not used.
- Daily `unique_buyers` cannot be summed to get the period's `unique_buyers`.
- The cohort is based on order creation date, not payment date. If the owner needs
  cash-basis reporting, a separate metric/policy is required.
- Amounts are integer VND; numeric JSON values are safe JS integers for realistic volumes.

**Verification scenarios (already exercised in PGlite smoke test)**
- Orders with the same normalized phone (`+84`, `0084`, punctuation variants) collapse
  to one unique buyer.
- Unpaid/rejected/cancelled orders change `orders_placed` but not sales metrics.
- COD `paid` requires delivered first.
- Variant repricing does not alter existing order item prices; analytics reads order
  totals, not current catalogue prices.
- Cancelling a delivered order or moving out of allowed transitions is rejected.

---

## 9. Deliberately deferred / extension notes

| Area | Current state | Extension path if decision changes |
|---|---|---|
| Stock | No columns; `is_active` only | Add `inventory`/`stock_quantity` per variant + reservation inside `create_order` (atomic decrement or reservation table). Needs Q2. |
| Wholesale | Flat variant price; caps as technical limits | Add price tiers/pricing rules and admin approval; `create_order` must compute tier price; snapshot still preserves old lines. Q4. |
| Shipping | Flat fee + optional free threshold | If region-based, add shipping zones/rules and address structure; change `create_order` calculation. Q3/Q9. |
| Refunds/returns | Not modelled | Add `refunded`/`returned` statuses, refund records and policy update; admin-only RPCs; analytics policy update. Q8. |
| Delivery SLA | `delivery_due_at` nullable reserved | Once Q6 answered, compute due date on confirmation/creation in RPC; add admin overdue view/filter. |
| Guest tracking | No guest order read | If approved Q7: security-definer RPC requiring order code + matching phone, returning minimal fields, with rate limiting; do not grant anon table SELECT. |
| Customer accounts | Schema links `customer_id`; no signup UI | Enable desired Supabase Auth methods, customer profile/account UI; RLS already scopes own orders. |
| Notifications | None | Email/Zalo/SMS would be external (free-tier limits); out of MVP. |
| Rate limiting | None in DB | Cloudflare Turnstile / Pages Function / Edge Function in front of `create_order`; DB limits remain validation. |

---

## 10. Schema security checklist

- [x] RLS enabled on all 7 tables.
- [x] No write policies/grants for `anon` or `authenticated`; mutations through definer RPCs only.
- [x] `SECURITY DEFINER` functions use `SET search_path = ''` and qualified identifiers.
- [x] Function execute privileges explicitly revoked from `PUBLIC`/browser roles and granted selectively.
- [x] Default privileges revoke future table/sequence/function grants from browser roles in `public`.
- [x] Admin functions check allowlist on every call; allowlist has no browser write policy.
- [x] Customers cannot read other customers' orders; `anon` cannot read orders at all.
- [x] Server-side price/shipping/total calculation and snapshot columns.
- [x] Money stored as integer VND; total invariant enforced by check constraint.
- [x] Order/payment transitions validated and audited.
- [x] Unique-buyer analytics based on normalized phone.
- [x] No secrets or business values seeded.
- [ ] Run Supabase Security Advisor on the real project after applying schema (pending deployment).
- [ ] Re-run RLS/negative tests against the real Supabase project (pending deployment; local PGlite stubs covered logic).
