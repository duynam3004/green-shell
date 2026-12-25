# GREEN SHELL — Frontend ↔ Backend API Contract (v1)

- **Status:** Baseline contract, pre-implementation
- **Backend:** Supabase (PostgREST + Auth + PostgreSQL RPCs) defined in [`database/schema.sql`](../database/schema.sql)
- **Related:** [DATABASE.md](DATABASE.md), [REQUIREMENTS.md](REQUIREMENTS.md), [AGENTS.md](../AGENTS.md)

The frontend is static HTML/CSS/vanilla JS on Cloudflare Pages. It talks **directly** to
Supabase using `@supabase/supabase-js` (or equivalent REST calls). There is no custom
application server in MVP. Authorization lives in the database (RLS + RPC checks), not
in the browser.

---

## 1. Connection and authentication

### 1.1 Configuration (public values only)

| Value | Where it lives | Secret? |
|---|---|---|
| Supabase project URL `https://<project-ref>.supabase.co` | `js/config.js` (public) | No |
| Supabase publishable key (`sb_publishable_...`) or legacy anon key | `js/config.js` (public) | No — designed for browser; protected by RLS/grants |
| Supabase secret key (`sb_secret_...`) / legacy `service_role` JWT | **Never in frontend, repo, or Cloudflare build env exposed to client** | **Yes** — operator-only |

```js
// js/config.js (planned; values filled at deployment, not in this phase)
export const SUPABASE_URL = 'https://<project-ref>.supabase.co';
export const SUPABASE_PUBLISHABLE_KEY = '<publishable-or-anon-key>';
```

The Supabase JS client sets the `apikey` header automatically. Signed-in requests also
send `Authorization: Bearer <access_token>` after `signInWithPassword`. Never accept a
user id, role, price or total from client input as authoritative.

### 1.2 Roles seen by the API

| Caller | PostgREST role | How |
|---|---|---|
| Guest | `anon` | No signed-in session; publishable key only |
| Customer | `authenticated` | Supabase Auth session (email/password, etc. — method pending Q7) |
| Admin | `authenticated` + admin allowlist row | Supabase Auth session; `admin_users` row checked by RLS/RPCs |
| Operator/script | `service_role` / SQL | Never from browser; SQL Editor or trusted server scripts only |

There is no API path that lets a client choose its role. Admin status comes only from
`public.admin_users`.

### 1.3 Conventions

- Base path for database REST: `https://<project-ref>.supabase.co/rest/v1`.
- RPC calls: `POST /rest/v1/rpc/<function_name>` with JSON body whose keys are the exact
  PostgreSQL parameter names (`p_...`). Omitted parameters use SQL defaults, if any.
- Table reads: `GET /rest/v1/<table>?select=...&...`.
- Request/response JSON is UTF-8. Timestamps are ISO-8601 UTC (`timestamptz` from
  PostgreSQL). UUIDs are lowercase strings.
- Money fields are integer VND (`*_vnd`, `bigint`); never send or expect decimal money.
- Nullable fields may be `null`; clients must not assume non-null except where stated.
- Database writes are **only** RPCs. Any client-side `insert`, `update`, `delete` on
  tables is unsupported and will fail with `permission denied` (or affect zero rows).
- RLS on reads is fail-closed: a non-admin authenticated user gets an empty array (not an
  error) when querying admin-only rows such as `order_events`; guests get empty results
  for customer reads or have no table access at all.

---

## 2. Endpoint overview

| Caller | Method / path | Purpose |
|---|---|---|
| Guest/Customer | `GET /rest/v1/products` | Read active parent product(s) |
| Guest/Customer | `GET /rest/v1/product_variants` | Read active variants |
| Guest/Customer | `GET /rest/v1/store_settings` | Read payment toggles, bank transfer details, shipping config |
| Guest/Customer | `POST /rest/v1/rpc/create_order` | Place an order (server-priced) |
| Customer | `GET /rest/v1/orders` (+ embedded items) | Read own orders only (RLS) |
| Customer | `GET /rest/v1/order_items` | Read items of own orders only (RLS) |
| Any signed-in | `GET /rest/v1/admin_users` | Check own admin allowlist row |
| Admin | `GET /rest/v1/products`, `GET /rest/v1/product_variants` | Read all, including inactive |
| Admin | `GET /rest/v1/orders` (+ embedded items/events) | Read/manage all orders |
| Admin | `GET /rest/v1/order_events` | Read audit trail |
| Admin | `POST /rest/v1/rpc/admin_save_product` | Create/update parent product |
| Admin | `POST /rest/v1/rpc/admin_save_variant` | Create/update variant (incl. price/active) |
| Admin | `POST /rest/v1/rpc/admin_update_order_status` | Fulfilment transition |
| Admin | `POST /rest/v1/rpc/admin_update_payment_status` | Verify/reject payment |
| Admin | `POST /rest/v1/rpc/admin_update_store_settings` | Update payment/shipping/bank settings |
| Admin | `POST /rest/v1/rpc/admin_get_analytics` | Sales metrics + daily series |
| Admin | Supabase Auth (`signInWithPassword`, `signOut`, `getSession`) | Admin login/session |

No other RPCs are exposed to browser roles.

---

## 3. Public storefront reads

### 3.1 Fetch active parent product and variants

```http
GET /rest/v1/products?select=id,slug,name,short_description,description&is_active=eq.true&order=created_at.asc
apikey: <publishable-key>
```

Response: array of products. For MVP there is one parent row for GREEN SHELL.

```http
GET /rest/v1/product_variants?select=id,product_id,slug,name,description,unit_price_vnd,sort_order&is_active=eq.true&order=sort_order.asc
apikey: <publishable-key>
```

Response field types:

| Field | Type | Notes |
|---|---|---|
| `id` | UUID string | Send back as `variant_id` in `create_order` |
| `product_id` | UUID string | Parent product |
| `slug` | string | `chanh`, `sa`, `que` (or as maintained) |
| `name` | string | Display name (Chanh / Sả / Quế) |
| `description` | string \| null | Product copy TBD |
| `unit_price_vnd` | integer | Current price; display only. Server re-reads it at order time |
| `sort_order` | integer | Display order |

RLS guarantees customers never see inactive variants or variants of an inactive product.
Clients should still filter/group by `product_id` and handle empty states.

> Implementation note: do not hardcode flavour names/prices in HTML/JS. Render from the
> database. Do not send `unit_price_vnd` back to `create_order`.

### 3.2 Fetch store settings (payment methods, bank details, shipping)

```http
GET /rest/v1/store_settings?id=eq.1&select=bank_transfer_enabled,cod_enabled,bank_name,bank_account_holder,bank_account_number,bank_transfer_instructions,shipping_fee_vnd,free_shipping_threshold_vnd
apikey: <publishable-key>
```

Response: one-element array (singleton). Example:

```json
[
  {
    "bank_transfer_enabled": false,
    "cod_enabled": false,
    "bank_name": null,
    "bank_account_holder": null,
    "bank_account_number": null,
    "bank_transfer_instructions": null,
    "shipping_fee_vnd": null,
    "free_shipping_threshold_vnd": null
  }
]
```

Storefront rules:
- Offer a payment method only if its boolean is `true`.
- If both are `false`, show a "store is being configured / ordering temporarily
  unavailable" state; do not accept checkout.
- Shipping fee shown at checkout is an **estimate for display only** if computed client
  side (same formula); the order confirmation total from `create_order` is authoritative.
- Bank details are public; show them on the order confirmation, not as secrets.

---

## 4. Customer order creation

```http
POST /rest/v1/rpc/create_order
apikey: <publishable-key>
Authorization: Bearer <customer-access-token>   # omit for guest
Content-Type: application/json
```

Request body (illustrative; prices are not accepted):

```json
{
  "p_customer_name": "Nguyễn Văn A",
  "p_customer_phone": "0912345678",
  "p_shipping_address": "123 Đường Ví Dụ, Phường ..., ...",
  "p_payment_method": "bank_transfer",
  "p_items": [
    { "variant_id": "00000000-0000-0000-0000-000000000001", "quantity": 2 },
    { "variant_id": "00000000-0000-0000-0000-000000000002", "quantity": 1 }
  ],
  "p_note": "Giao giờ hành chính"
}
```

| Parameter | Required | Validation / behavior |
|---|---|---|
| `p_customer_name` | yes | 1–120 chars after trim |
| `p_customer_phone` | yes | 8–20 chars raw; normalized to `^0[0-9]{9,10}$` (Vietnamese numbers) |
| `p_shipping_address` | yes | 5–500 chars after trim |
| `p_payment_method` | yes | `bank_transfer` or `cod`; must be enabled/configured |
| `p_items` | yes | Non-empty array, 1–50 raw entries; each entry `{variant_id: UUID, quantity: integer 1–999}`; duplicate `variant_id`s are merged; merged quantity per variant also capped at 999 |
| `p_note` | no | Optional, max 500 chars; empty/whitespace stored as `null` |

Unknown extra fields (e.g. `price`, `total`, `unit_price_vnd`, `shipping_fee_vnd`) are
**ignored** by the RPC. `customer_id` is taken from the verified JWT (`auth.uid()`) or is
`null` for guests.

Success response (`200`, JSON object — this is the RPC return value, not wrapped):

```json
{
  "id": "0b6f3a7e-6a5b-4c3e-9a6e-1d2c3b4a5f60",
  "order_code": "GS-261225-D5FA19A4",
  "status": "pending",
  "payment_method": "bank_transfer",
  "payment_status": "unpaid",
  "customer_name": "Nguyễn Văn A",
  "customer_phone": "0912345678",
  "shipping_address": "123 Đường Ví Dụ, Phường ..., ...",
  "subtotal_vnd": 180000,
  "shipping_fee_vnd": 20000,
  "total_vnd": 200000,
  "created_at": "2026-12-25T10:41:06.84+00:00",
  "bank_transfer": {
    "bank_name": "...",
    "bank_account_holder": "...",
    "bank_account_number": "...",
    "transfer_content": "GS-261225-D5FA19A4",
    "instructions": null
  }
}
```

- Number values above are **illustrative only**; no real price is set in the schema.
- For `payment_method: "cod"`, `bank_transfer` is `null`.
- For bank transfer, `transfer_content` is the order code; instruct the customer to put
  it in the transfer memo.
- The response is the guest's only view of the order. The client may store the return
  object in memory for the confirmation page, but must not treat `id` or `order_code` as
  authorization to read/modify the order later. Signed-in customers can re-read the order
  through RLS-protected queries.

Typical errors: `invalid_*`, `store_not_configured`, `payment_method_unavailable`,
`variant_unavailable`, `invalid_items` (see Section 9). HTTP status is 400 for these
PostgREST errors.

Frontend flow recommendation:
1. Disable the submit button while the RPC is in flight; do not optimistically show an order.
2. On success, clear the cart only after rendering confirmation from the response.
3. Map error `message` identifiers to Vietnamese messages; keep raw detail out of UI.

---

## 5. Customer reads (signed-in only)

Customers can read only rows where `orders.customer_id = auth.uid()`. Anonymous requests
to these endpoints are not granted table access. Guest tracking is not part of MVP (Q7).

```http
GET /rest/v1/orders?select=id,order_code,status,payment_method,payment_status,subtotal_vnd,shipping_fee_vnd,total_vnd,customer_name,customer_phone,shipping_address,customer_note,payment_reference,created_at,updated_at,confirmed_at,shipped_at,delivered_at,cancelled_at,cancel_reason,order_items(id,product_id,variant_id,product_name,variant_name,unit_price_vnd,quantity,line_total_vnd)&order=created_at.desc&limit=50
Authorization: Bearer <customer-access-token>
```

- `order_items` are the **historical snapshots** for that order; never replace them with
  current catalogue prices/names on the client.
- Customers have no endpoint to cancel, edit, or mark payment; they contact the store
  (operational policy pending Q5/Q11).
- Customer account UI/signup is pending Q7; this contract specifies the read shape once
  enabled.

---

## 6. Admin API

### 6.1 Login and admin check

Use Supabase Auth through `supabase-js`:

```js
await supabase.auth.signInWithPassword({ email, password });
await supabase.auth.signOut();
```

After login, confirm allowlist membership:

```http
GET /rest/v1/admin_users?select=user_id&user_id=eq.<auth.uid()>
Authorization: Bearer <admin-access-token>
```

- One row returned → admin UI may load. Empty array → show "not authorized" and sign out.
- RLS returns only the caller's own row, so this cannot enumerate other admins.
- If a user's row is removed from `admin_users`, existing UI must stop working because
  every RPC re-checks `private.is_admin()`; clients should still sign out on
  `not_authorized`.

### 6.2 Admin reads

Admin RLS grants SELECT on all rows of the tables (including inactive products/variants,
all orders, all order items and events).

```http
GET /rest/v1/products?select=id,slug,name,short_description,description,is_active,created_at,updated_at&order=created_at.asc
GET /rest/v1/product_variants?select=id,product_id,slug,name,description,unit_price_vnd,is_active,sort_order,created_at,updated_at&order=product_id.asc,sort_order.asc
GET /rest/v1/orders?select=id,order_code,customer_id,customer_name,customer_phone,customer_phone_normalized,shipping_address,customer_note,payment_method,payment_status,status,subtotal_vnd,shipping_fee_vnd,total_vnd,payment_reference,payment_verified_at,payment_verified_by,delivery_due_at,created_at,updated_at,confirmed_at,shipped_at,delivered_at,cancelled_at,cancel_reason,order_items(id,product_id,variant_id,product_name,variant_name,unit_price_vnd,quantity,line_total_vnd),order_events(id,event_type,from_value,to_value,note,created_by,created_at)&order=created_at.desc&order_items.order=created_at.asc&order_events.order=created_at.desc&limit=50&offset=0
```

Useful PostgREST filters for the admin order list (compose with `&`):
- `status=eq.pending`, `payment_status=eq.unpaid`, `payment_method=eq.cod`
- `order_code=ilike.*GS-2612*`
- `or=(customer_phone.ilike.*0912*,customer_name.ilike.*Nguyễn*)`
- `created_at=gte.2026-12-01T00:00:00+07:00&created_at=lt.2027-01-01T00:00:00+07:00`

`order_events`/`order_items` are embedded via the parent order request above; admins
with a specific order id may also query `GET /rest/v1/order_events?order_id=eq.<uuid>&order=created_at.desc`.
Admin order detail screen should always fetch fresh data after an RPC (or use the RPC's
returned updated order).

Admin settings read:

```http
GET /rest/v1/store_settings?id=eq.1&select=*
```

### 6.3 `admin_save_product`

```http
POST /rest/v1/rpc/admin_save_product
Authorization: Bearer <admin-access-token>
Content-Type: application/json

{
  "p_id": null,
  "p_slug": "green-shell",
  "p_name": "GREEN SHELL",
  "p_short_description": null,
  "p_description": null,
  "p_is_active": true
}
```

- `p_id: null` creates; a UUID updates that product (all fields replaced).
- Drafts/empty strings for descriptions are stored as `null`.
- Returns JSON string of the product UUID, e.g. `"9d1f...c2"`.
- Errors: `not_authorized`, `invalid_product`, `invalid_slug`, `invalid_name`,
  `invalid_description`, `product_not_found`, `23505` (duplicate slug).

### 6.4 `admin_save_variant`

```http
POST /rest/v1/rpc/admin_save_variant
Authorization: Bearer <admin-access-token>
Content-Type: application/json

{
  "p_id": null,
  "p_product_id": "<product-uuid>",
  "p_slug": "chanh",
  "p_name": "Chanh",
  "p_description": null,
  "p_unit_price_vnd": 60000,
  "p_is_active": true,
  "p_sort_order": 1
}
```

- `p_id: null` creates; UUID updates that variant. `p_product_id` must be the existing
  parent and cannot be changed for an existing variant.
- `p_unit_price_vnd` is integer VND, must be `> 0`. **Example value above is illustrative
  only — real prices require Q1 approval.**
- Deactivate with `p_is_active: false`; never delete.
- Returns variant UUID as a JSON string.
- Errors: `not_authorized`, `invalid_variant`, `invalid_slug`, `invalid_name`,
  `invalid_description`, `invalid_price`, `product_not_found`, `variant_not_found`,
  `variant_product_mismatch`, `23505` (duplicate slug within product).

### 6.5 `admin_update_order_status`

```http
POST /rest/v1/rpc/admin_update_order_status
Authorization: Bearer <admin-access-token>
Content-Type: application/json

{
  "p_order_id": "<order-uuid>",
  "p_new_status": "confirmed",
  "p_note": "Đã gọi xác nhận khách"
}
```

- Allowed transitions: `pending → confirmed | cancelled`, `confirmed → shipping | cancelled`,
  `shipping → delivered`. Terminal: `delivered`, `cancelled`.
- `p_note` optional (max 500). For `cancelled`, it is stored in `cancel_reason`.
- Returns the full updated order row as JSON (same columns as admin order read header).
- Errors: `not_authorized`, `invalid_note`, `invalid_status`, `order_not_found`,
  `invalid_status_transition`.

### 6.6 `admin_update_payment_status`

```http
POST /rest/v1/rpc/admin_update_payment_status
Authorization: Bearer <admin-access-token>
Content-Type: application/json

{
  "p_order_id": "<order-uuid>",
  "p_new_payment_status": "paid",
  "p_reference": "FT26122500123",
  "p_note": "Đã đối soát sao kê"
}
```

- `p_new_payment_status` ∈ `unpaid | awaiting_verification | paid | rejected`.
- Transitions:
  - Bank transfer: per matrix in [DATABASE.md](DATABASE.md#72-payment-status-orderspayment_status).
  - COD: only `unpaid → paid` and only when order `status = delivered`.
  - Cancelled orders: any payment change raises `order_cancelled`.
- `p_reference` optional (max 200); non-empty value replaces `payment_reference`.
- `p_note` optional (max 500) stored on the audit event only.
- Returns the full updated order row as JSON.
- Errors: `not_authorized`, `invalid_payment_status`, `invalid_reference`, `invalid_note`,
  `order_not_found`, `order_cancelled`, `invalid_payment_transition`, `cod_requires_delivered`.

### 6.7 `admin_update_store_settings`

```http
POST /rest/v1/rpc/admin_update_store_settings
Authorization: Bearer <admin-access-token>
Content-Type: application/json

{
  "p_bank_transfer_enabled": true,
  "p_cod_enabled": true,
  "p_bank_name": "<approved bank name>",
  "p_bank_account_holder": "<approved account holder>",
  "p_bank_account_number": "<approved account number>",
  "p_bank_transfer_instructions": null,
  "p_shipping_fee_vnd": 20000,
  "p_free_shipping_threshold_vnd": null
}
```

- Full replacement of the singleton settings (send every field; use `null` for optional
  fields). Values above are placeholders — real values require Q3/Q11 approval.
- Enabling bank transfer requires non-empty bank name, account holder and account number
  (`bank_details_required`).
- Enabling either payment method requires `p_shipping_fee_vnd` non-null and `>= 0`
  (`shipping_fee_required`); use `0` only as an explicit approved free-shipping decision.
- Optional `p_free_shipping_threshold_vnd`: `>= 0` or `null`.
- Errors: `not_authorized`, `invalid_settings`, `invalid_shipping_fee`,
  `bank_details_required`, `shipping_fee_required`, `invalid_bank_details`.
- Returns updated settings row as JSON (all columns including `updated_at`, `updated_by`).

### 6.8 `admin_get_analytics`

```http
POST /rest/v1/rpc/admin_get_analytics
Authorization: Bearer <admin-access-token>
Content-Type: application/json

{ "p_from": "2026-12-01", "p_to": "2026-12-31" }
```

- `p_from`, `p_to` are inclusive calendar dates in `Asia/Ho_Chi_Minh`; `p_from <= p_to`
  else `invalid_date_range`.
- Returns JSON object:

```json
{
  "period": { "from": "2026-12-01", "to": "2026-12-31", "timezone": "Asia/Ho_Chi_Minh" },
  "orders_placed": 12,
  "orders_cancelled": 1,
  "order_count": 8,
  "unique_buyers": 6,
  "units_sold": 15,
  "revenue_vnd": 1650000,
  "average_order_value_vnd": 206250,
  "daily": [
    { "date": "2026-12-01", "order_count": 2, "unique_buyers": 2, "units_sold": 4, "revenue_vnd": 420000 }
  ]
}
```

(Values illustrative.) Metric definitions and exclusions are in
[REQUIREMENTS.md §10](REQUIREMENTS.md#10-sales-analytics-requirements) and
[DATABASE.md §8](DATABASE.md#8-analytics-definitions). The dashboard may render
`daily[]` with Chart.js (line/bar for `revenue_vnd`, `order_count`, `units_sold`) and the
headline cards from top-level fields. Only `order_count`, `unique_buyers`, `units_sold`,
`revenue_vnd` are headline sales metrics; `orders_placed` is context, not a replacement.
Missing days in `daily` mean zero orders and should be filled client-side only for chart
x-axis continuity.

- Errors: `not_authorized`, `invalid_date_range`.

---

## 7. Data shapes

### 7.1 Enumerations (strings; exact case)

| Field | Values |
|---|---|
| `orders.status` | `pending`, `confirmed`, `shipping`, `delivered`, `cancelled` |
| `orders.payment_status` | `unpaid`, `awaiting_verification`, `paid`, `rejected` |
| `orders.payment_method` | `bank_transfer`, `cod` |
| `order_events.event_type` | `created`, `status_changed`, `payment_changed` |

Labels are Vietnamese UI concerns; keep API values stable. Proposed Vietnamese labels
(confirm with Q5):

| API value | Suggested label |
|---|---|
| `pending` | Chờ xác nhận |
| `confirmed` | Đã xác nhận |
| `shipping` | Đang giao hàng |
| `delivered` | Đã giao hàng |
| `cancelled` | Đã hủy |
| `unpaid` | Chưa thanh toán |
| `awaiting_verification` | Chờ đối soát thanh toán |
| `paid` | Đã thanh toán |
| `rejected` | Thanh toán không hợp lệ |

### 7.2 Returned order row (admin RPC return / admin read)

Columns: `id`, `order_code`, `customer_id`, `customer_name`, `customer_phone`,
`customer_phone_normalized`, `shipping_address`, `customer_note`, `payment_method`,
`payment_status`, `status`, `subtotal_vnd`, `shipping_fee_vnd`, `total_vnd`,
`payment_reference`, `payment_verified_at`, `payment_verified_by`, `delivery_due_at`,
`created_at`, `updated_at`, `confirmed_at`, `shipped_at`, `delivered_at`, `cancelled_at`,
`cancel_reason`.

- `customer_phone_normalized` is read-only analytics data; do not display it as the
  customer's entered phone unless intended.
- `delivery_due_at` is currently always `null` (Q6).

### 7.3 Order item snapshot

`id`, `order_id`, `product_id`, `variant_id`, `product_name`, `variant_name`,
`unit_price_vnd`, `quantity`, `line_total_vnd`, `created_at`.

Always show `product_name`, `variant_name`, `unit_price_vnd`, `line_total_vnd` from the
order item for order history. Current catalogue values are for new purchases only.

---

## 8. Client implementation rules

1. **No direct writes.** Never call `.insert()`, `.update()`, `.delete()` on tables from
   the storefront or admin app. Use the RPCs above only.
2. **No client-side authority.** Totals/order totals from the client are display-only;
   use `create_order` response values on confirmation. Chart data must come from
   `admin_get_analytics`.
3. **Session handling.** Use `supabase.auth.getSession()` / `onAuthStateChange`; refresh
   is handled by `supabase-js`. Never store session tokens in `localStorage` manually.
4. **XSS safety.** Render all database/user text with `textContent` (or DOM creation);
   never interpolate untrusted strings into `innerHTML` or inline event handlers. This is
   required for CSP compatibility too.
5. **CSP/headers.** Frontend will be served with a strict Content-Security-Policy via
   Cloudflare `_headers`; vendor `supabase-js` and Chart.js as same-origin pinned files
   rather than inline scripts/CDN includes during implementation.
6. **Error handling.** Check `error.message` for business identifiers (Section 9), show
   localized user-friendly messages, log technical detail to console only in development.
7. **Dates/money.** Convert display to `Asia/Ho_Chi_Minh` for business dates; format VND
   with `Intl.NumberFormat('vi-VN')` plus `₫`. Send analytics dates as `YYYY-MM-DD`.
8. **Idempotency.** `create_order` has no idempotency key; prevent double submit by
   disabling the button and guarding against re-entry. If a network error occurs after
   submit, advise the customer to check with the store using their confirmation/order
   code; do not silently retry with a new order. (Idempotency key support is a possible
   later migration.)

---

## 9. Error reference

PostgREST errors are JSON objects with `code`, `message`, `details`, `hint`. Business
identifiers appear in `message`. HTTP status is typically 400 for validation/business
errors, 401/403 for auth/privilege, 409 for unique violations.

| SQLSTATE | `message` | Meaning | Suggested UI behavior |
|---|---|---|---|
| `42501` | `not_authorized` | Caller is not in `admin_users` | Show "Bạn không có quyền truy cập"; sign out admin |
| `22023` | `invalid_customer_name` | Missing/too long name | Highlight name field |
| `22023` | `invalid_customer_phone` | Bad phone format (VN only currently) | Ask for valid Vietnamese phone |
| `22023` | `invalid_shipping_address` | Missing/too short/long address | Highlight address field |
| `22023` | `invalid_note` | Note too long | Shorten note |
| `22023` | `invalid_payment_method` | Method not `bank_transfer`/`cod` | Refresh checkout |
| `22023` | `invalid_items` | Empty/too many items, bad ids/quantity | Refresh cart and retry |
| `P0001` | `store_not_configured` | Shipping config missing | "Cửa hàng đang cấu hình, vui lòng quay lại sau" |
| `P0001` | `payment_method_unavailable` | Method disabled or bank details missing | Refresh payment options |
| `P0001` | `variant_unavailable` | Variant missing/inactive/parent inactive | Remove item, reload catalogue |
| `P0001` | `order_code_generation_failed` | Rare code collision exhaustion | Ask customer to retry |
| `22023` | `invalid_slug`, `invalid_name`, `invalid_description`, `invalid_product`, `invalid_variant`, `invalid_price` | Admin catalogue input invalid | Inline form validation message |
| `22023` | `invalid_status`, `invalid_payment_status`, `invalid_reference`, `invalid_settings`, `invalid_shipping_fee`, `invalid_bank_details`, `bank_details_required`, `shipping_fee_required` | Admin input invalid | Show specific form error |
| `P0001` | `product_not_found`, `variant_not_found`, `variant_product_mismatch`, `order_not_found` | Target missing / wrong parent | Reload admin list |
| `P0001` | `invalid_status_transition`, `invalid_payment_transition` | Transition not allowed by state machine | Refresh order; disable invalid actions |
| `P0001` | `order_cancelled` | Payment change attempted on cancelled order | Hide payment actions |
| `P0001` | `cod_requires_delivered` | COD marked paid before delivered | Deliver order first |
| `22023` | `invalid_date_range` | `p_from > p_to` or null | Fix date picker |
| `23505` | (Postgres unique violation message) | Duplicate slug (product or variant in product) | "Mã (slug) đã tồn tại" |
| `42501` | `permission denied for table ...` | Forbidden direct table write/read attempt | Programming error; never a normal flow |
| — | `JWT expired` / auth error | Session expired | Refresh/sign in again |

Error message identifiers are part of this contract; do not rename them without updating
the schema functions, this table and frontend mapping together.

---

## 10. Versioning and change policy

- This contract is **v1**. All changes are additive where possible (new optional RPC
  parameters must have defaults; new response fields are optional for clients to ignore).
- Breaking changes (renaming fields/enums, changing metric definitions, removing
  endpoints) require: schema migration, updated `docs/API_CONTRACT.md`, updated
  `docs/DATABASE.md`/`REQUIREMENTS.md` if policy changes, frontend update in the same
  PR, and a note in `docs/PROJECT_STATUS.md`.
- Contract values are enforced by the database; documentation drift is a defect.

---

## 11. Contract test checklist (to implement with frontend)

- [ ] Catalogue visible to `anon`; inactive variants hidden; admin sees all.
- [ ] `create_order` as guest succeeds for enabled methods, returns authoritative totals;
      included fake price fields are ignored.
- [ ] Disabled method / missing shipping config / inactive variant / bad phone / invalid
      items return the documented identifiers.
- [ ] Customer A reading `/orders` sees only A's orders; cannot call admin RPCs.
- [ ] Direct table writes fail for both roles.
- [ ] Admin order status/payment RPCs follow transition tables and update timestamps;
      audit rows appear in `order_events`.
- [ ] Price and name change does not alter old order item snapshots.
- [ ] Analytics response matches fixtures and documented exclusions; Chart.js renders
      `daily[]`.
- [ ] No secret key appears in network requests or built files.
