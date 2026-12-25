# GREEN SHELL — Requirements Document

- **Project:** GREEN SHELL: Tái Sinh Vỏ Trứng Việt
- **Document status:** Architecture baseline (v1.0), pre-implementation
- **Audience:** Technical lead, business owner, student team, future maintainers
- **Related documents:** [DATABASE.md](DATABASE.md), [API_CONTRACT.md](API_CONTRACT.md), [PROJECT_STATUS.md](PROJECT_STATUS.md), [HANDOVER.md](HANDOVER.md)

> **Convention used in this document**
> - **Confirmed** = stated in the project brief.
> - **Proposed** = architecture/process proposal awaiting business sign-off.
> - **TBD** = missing business information. It is intentionally not invented anywhere in the schema, code or copy. See [Open Questions](#14-open-questions).

---

## 1. Purpose and context

GREEN SHELL is an online storefront and order-management system for a multipurpose
cleaning cream made from processed eggshell waste. The venture sells **one parent
product** in **three flavour variants**:

| Parent product | Variant (flavour) | Internal slug |
|---|---|---|
| GREEN SHELL multipurpose cleaning cream | Chanh (lime) | `chanh` |
| GREEN SHELL multipurpose cleaning cream | Sả (lemongrass) | `sa` |
| GREEN SHELL multipurpose cleaning cream | Quế (cinnamon) | `que` |

The system supports direct-to-customer sales in Vietnam and is prepared for a student
entrepreneurship competition demonstration. The demo must be able to show real orders,
payment verification, immutable order-line snapshots, and sales analytics.

The repository currently contains architecture documentation and a PostgreSQL schema
only. Storefront, admin UI, seeding, deployment and tests are **not yet implemented**.

---

## 2. Goals and success criteria

| Goal | How we know it is met |
|---|---|
| Customers can browse one product and choose among three flavours | Storefront shows a single parent product with its active variants and current prices from Supabase |
| Customers can place an order with bank transfer or COD | `create_order` RPC accepts variant ids + quantities and returns an order code + total |
| Prices and totals cannot be tampered with from the browser | Client-supplied prices are ignored; schema and RPC tests prove server-side pricing |
| Historical orders stay accurate after price/name changes | Existing `order_items` rows keep old variant name and unit price after catalogue edits |
| Admin can manage catalogue, orders, payments and verify transfers | Admin dashboard works end-to-end with an allowlisted Supabase Auth user |
| Customers cannot read or alter each other's orders or payment verification | Negative RLS/privilege tests pass (see [HANDOVER.md](HANDOVER.md)) |
| Sales analytics are trustworthy and policy-documented | Dashboard metrics match the documented definitions and SQL test cases |
| No paid service or secret is exposed to the browser | Only public Supabase URL + publishable key reach the browser; Cloudflare Pages hosts static assets |
| The system is demo-ready for the competition | End-to-end scenario passes on the deployed URL (pending business data) |

---

## 3. Scope

### 3.1 In scope (MVP)

- Customer storefront (responsive, Vietnamese UI) presenting the single parent product
  and three variants: Chanh, Sả, Quế.
- Checkout with customer name, phone, delivery address, optional note, chosen variant(s),
  quantities, and one payment method: **manual bank transfer** or **cash on delivery (COD)**.
- Order confirmation showing order code, server-calculated totals, and bank-transfer
  instructions (when bank details are configured).
- Admin login via Supabase Auth and admin allowlist.
- Admin dashboard for:
  - products and variants (create/update, price, active flag, ordering);
  - order list/detail and fulfilment status changes;
  - manual payment verification and rejection;
  - store settings (payment methods toggles, bank details, shipping fee configuration);
  - sales analytics with Chart.js.
- Sales analytics: order count, unique buyers, units sold, revenue, plus daily series.
- Database schema, Row Level Security (RLS), RPC functions, API contract, and handover docs.
- Deployment on Cloudflare Pages from GitHub (frontend) + Supabase (backend).

### 3.2 Out of scope for MVP (unless business decides otherwise)

- Online payment gateways (MoMo, ZaloPay, VNPay, cards, e-wallets) — not in the brief.
- Automated shipping-carrier integration and live tracking.
- Automated bank-statement reconciliation; verification is manual by an admin.
- Inventory/stock tracking; stock is **not modelled** until the stock decision is made (Q2).
- Wholesale/volume price tiers (Q4).
- Refunds, returns, exchanges and partial refunds (Q8).
- Multi-vendor, multi-currency, tax/VAT invoices.
- Customer self-service cancellation, review/rating, wishlist, coupons.
- Mobile app, framework-based SPA, server-rendered site.
- Supabase Edge Functions / Cloudflare Pages Functions for MVP (possible later for rate
  limiting/captcha; not needed for core authorization).

### 3.3 Pending decisions that can change scope

Variant prices, stock tracking, shipping fees, wholesale rules, exact order-status
definitions, two-day deadline rules, customer accounts/guest tracking, refunds,
bank details and analytics policy confirmation. See [Section 14](#14-open-questions).

---

## 4. Roles and access

| Role | Description | Authentication | Powers |
|---|---|---|---|
| Guest (anonymous) | Visitor placing a guest order (default design) | Supabase `anon` role | Read active catalogue + public store settings; call `create_order`; cannot read any existing order |
| Customer (signed in) | Optional Supabase Auth user linked to orders via `customer_id` | Supabase Auth session | Everything a guest can do, plus read **own** orders and order items (RLS) |
| Admin | Staff member whose Auth user id is in `admin_users` | Supabase Auth session + allowlist row | Read all orders/catalogue/settings, call admin RPCs, manage catalogue/orders/payments/analytics |
| Service role | Trusted operator/scripts/migrations only, never the browser | Secret key / SQL Editor | Full database access; used only for bootstrap/maintenance |

**Rules**

- RLS is the enforcement point for reads; RPC authorization is the enforcement point for
  writes. Hiding a page or button in the UI is never a security control.
- Admin access is granted only by inserting the user's UUID into `admin_users`. There is
  no self-service admin signup.
- Customer accounts are supported by the schema (`orders.customer_id`), but whether
  customers must sign in, whether signup is open, and how guests track orders are
  **pending decisions** (Q7). The default build allows guest checkout and authenticated
  order history; no guest order-lookup API exists in the MVP.
- No customer can modify `orders.payment_status`, `payment_verified_at`, `payment_verified_by`,
  `status`, totals, prices, or order items. No browser role has direct table write grants.

---

## 5. Product catalogue requirements

| ID | Requirement | Priority |
|---|---|---|
| PR-01 | The catalogue MUST model one parent product (`products`) with three variants (`product_variants`): Chanh, Sả, Quế. Variants MUST NOT be three unrelated products. | Confirmed / MVP |
| PR-02 | Each variant MUST have its own current unit price in VND (`unit_price_vnd`, integer), active flag and display order. Prices are TBD by the business owner (Q1); no placeholder price is seeded. | Confirmed / MVP |
| PR-03 | Only active variants of active products MUST be visible to customers. Inactive variants remain visible to admins and MUST NOT be orderable. | MVP |
| PR-04 | Admin MUST be able to update variant name, description, price, active flag and display order, and create new variants/products through admin RPCs. | Confirmed / MVP |
| PR-05 | Variants referenced by orders MUST NOT be hard-deleted (`ON DELETE RESTRICT`). Admins deactivate them instead. | MVP |
| PR-06 | Product content (name, descriptions, ingredients, usage, safety notes, images, pack size/unit label) is TBD (Q10). The schema stores descriptions but no invented claims are to be published. | TBD |
| PR-07 | Stock/availability tracking beyond `is_active` is not modelled until Q2 is answered. | Pending |

**Parent/variant rule:** the storefront displays one product page/group for GREEN SHELL
and lets the customer select flavour, quantity, and price per flavour. `order_items`
references both `product_id` and `variant_id` and stores snapshots of both names.

---

## 6. Storefront and checkout requirements

| ID | Requirement | Priority |
|---|---|---|
| SF-01 | Storefront MUST be built with HTML, CSS and vanilla JavaScript (ES modules), no UI framework and no build step required. | Confirmed |
| SF-02 | Storefront MUST read the active catalogue from Supabase using only the public Supabase URL and publishable/anon key. | Confirmed |
| SF-03 | Product/variant data MUST be loaded dynamically; prices MUST display as VND integers formatted for `vi-VN`. | MVP |
| SF-04 | Checkout MUST collect: customer name, phone number, delivery address, optional note, variant + quantity lines, and payment method (`bank_transfer` or `cod`). | MVP |
| SF-05 | Checkout MUST NOT send or rely on client-calculated unit prices, shipping fees, discounts or totals; it sends variant ids and quantities only. | Confirmed / MVP |
| SF-06 | After order creation, the confirmation view MUST show the order code, authoritative subtotal, shipping fee, total, payment method, and bank-transfer instructions (for bank transfer) from the server response. | MVP |
| SF-07 | Payment methods not enabled/configured in store settings MUST NOT be offered and MUST be rejected server-side if submitted. | MVP |
| SF-08 | Storefront MUST NOT expose any secret/secret-key or private admin function. All errors should be shown in clear Vietnamese without leaking internals. | Confirmed |
| SF-09 | The UI SHOULD be responsive, keyboard-accessible, semantically structured, and readable on common mobile/desktop browsers. | NFR |
| SF-10 | Guest order tracking and customer account screens depend on Q7; not required for MVP unless decided otherwise. | Pending |

**Checkout identity:** if a signed-in customer places an order, `customer_id` is set
from the verified Supabase JWT (`auth.uid()`). Otherwise the order is a guest order.
The client never supplies `customer_id`.

---

## 7. Payment requirements

### 7.1 Manual bank transfer

- **Flow (proposed, admin-driven):**
  1. Customer places an order and receives bank details + order code (`GS-YYMMDD-XXXXXXXX`).
  2. Customer transfers the exact total to the configured bank account, using the
     **order code as transfer content/memo**.
  3. Admin checks the bank statement and marks the order's payment as verified (`paid`)
     or rejected (`rejected`) via admin RPC. No customer-side payment mutation exists.
  4. Admin may record a bank transaction reference and internal note; both are captured in
     the order/audit event.
- **Rules:**
  - Customers MUST NOT be able to change payment status, verification timestamp or
    verifier. (Enforced by no write grants + RPC authorization.)
  - Bank details are public store settings because customers must see them; they are not
    secrets. Real bank details are TBD (Q11) and the bank-transfer method stays disabled
    until they are configured.
  - Amount mismatches, duplicate transfers, and manual refund handling are operational
    procedures to confirm (Q11, Q8).

### 7.2 Cash on delivery (COD)

- **Flow (proposed):** order is placed unpaid; admin confirms the order, ships it, marks
  it delivered, collects cash, then marks payment `paid`.
- **Rule:** server enforces that COD payment can become `paid` only after the order
  status is `delivered`. A delivered-but-unpaid COD order remains excluded from revenue.

### 7.3 Payment statuses (proposed)

| Value | Meaning |
|---|---|
| `unpaid` | No verified payment received (initial for both methods) |
| `awaiting_verification` | Bank-transfer customer has notified the store; admin has not yet matched the transfer (bank transfer only) |
| `paid` | Admin has verified/collected full payment; terminal |
| `rejected` | Admin could not verify a claimed transfer; may be re-submitted as `awaiting_verification` or later `paid` |

Transitions are defined in [DATABASE.md](DATABASE.md#7-state-machines). Refund state is
not modelled (Q8); if a paid order is cancelled, payment remains `paid` as a record of
money received, but the order is excluded from revenue.

---

## 8. Order lifecycle and the two-day delivery deadline

### 8.1 Order statuses (proposed — requires business confirmation, Q5)

| Value | Meaning (proposed) | Allowed next |
|---|---|---|
| `pending` | Order placed, awaiting admin confirmation/payment check | `confirmed`, `cancelled` |
| `confirmed` | Admin accepted the order and is preparing it | `shipping`, `cancelled` |
| `shipping` | Handed to delivery partner / out for delivery | `delivered` |
| `delivered` | Customer received the order | terminal |
| `cancelled` | Order cancelled before dispatch | terminal |

`delivered` and `cancelled` are terminal in MVP. Returns/refunds after delivery are out
of scope until Q8 is decided. Fulfilment status and payment status are independent:
a bank-transfer order may be `paid` while still `pending`/`confirmed`, and a delivered
COD order is not revenue until it is also marked `paid`.

### 8.2 Two-day delivery deadline

The brief states a **two-day delivery deadline**. The following details are missing and
must not be guessed:

- Does the 2-day clock start at order placement, payment verification, or admin confirmation?
- Calendar days (48 hours) or working days?
- Which delivery areas are covered, and who bears the shipping cost (Q3, Q6)?
- What happens when the deadline is missed (refund, cancellation, remedy)?

**Architecture response:** `orders` records `created_at`, `confirmed_at`, `shipped_at`,
`delivered_at`, `cancelled_at`, and has a reserved nullable `delivery_due_at` column.
The MVP does **not** auto-calculate or promise a due date until Q6 is answered. Once the
rule is confirmed, a migration/RPC can populate `delivery_due_at` and the admin dashboard
can flag overdue orders.

### 8.3 Cancellation

- Admin may cancel from `pending` or `confirmed` via `admin_update_order_status`.
- Customers have no self-service cancel endpoint in MVP; they contact the store (Q5).
- Cancelling a paid order does not automatically refund; refund handling is pending (Q8).

---

## 9. Admin dashboard requirements

| ID | Requirement | Priority |
|---|---|---|
| AD-01 | Admin MUST sign in with Supabase Auth; non-allowlisted users MUST be treated as unauthorized even though static assets are public. | Confirmed / MVP |
| AD-02 | Admin MUST see all orders (any status) with customer, items, totals, payment/fulfilment status and timestamps; inactive products/variants visible for management. | Confirmed / MVP |
| AD-03 | Admin MUST be able to create/update products and variants, set prices (VND), toggle active, and reorder variants. | Confirmed / MVP |
| AD-04 | Admin MUST be able to move orders through allowed fulfilment transitions with an optional note; invalid transitions MUST be rejected. | MVP |
| AD-05 | Admin MUST be able to mark bank-transfer payments verified/rejected or pending verification, record a reference and note, and inspect the audit trail (`order_events`). | Confirmed / MVP |
| AD-06 | Admin MUST be able to view and update store settings: payment method toggles, bank details/instructions, shipping fee (pending value), optional free-shipping threshold. | MVP |
| AD-07 | Admin dashboard MUST show sales analytics generated by `admin_get_analytics` and render at least one Chart.js time-series chart (e.g. daily revenue/orders) for a chosen date range. | Confirmed / MVP |
| AD-08 | Admin reads MUST go through RLS-protected queries; admin writes through RPCs. No service-role key in admin frontend either. | Confirmed |
| AD-09 | Product/config changes MUST take effect for future orders only; existing orders keep their snapshot. | MVP |
| AD-10 | Admin UI MUST be static files under `/admin/` (HTML/CSS/vanilla JS) hosted on the same Cloudflare Pages project. URL secrecy is not security. | MVP |

Admin bootstrap and configuration procedures are in [HANDOVER.md](HANDOVER.md).

---

## 10. Sales analytics requirements

The brief requires four headline metrics: **order count, unique buyers, units sold,
revenue**. The following policy is implemented in `admin_get_analytics` and documented
in [DATABASE.md](DATABASE.md#8-analytics-definitions); it is **proposed** and must be
confirmed by the business owner (Q14).

**Qualifying order (a "sale")** = `status <> 'cancelled'` **AND** `payment_status = 'paid'`.
Equivalently:
- **Excluded:** cancelled orders, unpaid orders, bank transfers awaiting verification or
  rejected, delivered COD orders not yet marked paid, and all orders never paid.
- **Included:** paid non-cancelled orders, whether bank transfer or COD. A paid
  bank-transfer order counts even before delivery; COD counts only after delivery + payment.
- Paid orders that are later cancelled are excluded (refund handled offline for MVP).
- Returns/refunds are not modelled (Q8).

| Metric | Definition (API field) |
|---|---|
| Orders placed | `orders_placed`: all orders created in the period, regardless of status/payment (operational context) |
| Cancelled orders | `orders_cancelled`: orders in the period currently `cancelled` |
| **Order count** | `order_count`: number of qualifying orders (paid, not cancelled) in the period |
| **Unique buyers** | `unique_buyers`: `count(distinct customer_phone_normalized)` among qualifying orders |
| **Units sold** | `units_sold`: sum of `order_items.quantity` across qualifying orders |
| **Revenue** | `revenue_vnd`: sum of `orders.total_vnd` (includes shipping fee) across qualifying orders |
| Average order value | `average_order_value_vnd`: `revenue_vnd / order_count`, rounded to integer VND, 0 when no sales |
| Daily series | `daily[]`: per calendar day (`date`, `order_count`, `unique_buyers`, `units_sold`, `revenue_vnd`) |

**Period and cohort**
- Period filter is inclusive on the **order creation date** (`orders.created_at`), converted
  to `Asia/Ho_Chi_Minh` (UTC+7).
- Daily buckets use the same creation date. Daily `unique_buyers` are not additive across
  days (a buyer ordering on two days counts once per day, twice in the series, once overall).
- All monetary values are integer VND (`bigint`). No floating-point money.

**Unique buyers rule (confirmed design requirement)**
- Unique buyers are counted by normalized phone, never by order count or `customer_id`.
- `private.normalize_phone` strips non-digits and converts `0084` / `84` prefixes to a
  leading `0`. Example: `+84 912 345 678`, `0084 912 345 678`, `(0912) 345-678` and
  `84912345678` all normalize to `0912345678` and count as one buyer.
- Phone validation in `create_order` currently accepts Vietnamese shapes
  `^0[0-9]{9,10}$` after normalization. International phone support is TBD (Q9).
- Guest orders and signed-in orders with the same normalized phone count as one buyer.

**Known policy questions (Q14):** should bank-transfer paid-but-undelivered orders count as
revenue; should shipping fee be included in revenue; should cohort be order date or payment
date; do we need a separate "delivered revenue" metric; should unique buyers include unpaid
orders? These are documented as open, not silently chosen.

---

## 11. Non-functional requirements

### 11.1 Security (mandatory)

| ID | Requirement |
|---|---|
| SEC-01 | Never put Supabase `service_role`/secret key, database password, JWT secret, or any admin credential in browser code, GitHub, or Cloudflare Pages public config. Only the Supabase project URL and publishable/anon key are public. |
| SEC-02 | Enable RLS on every table; default-deny. Browser roles have SELECT only where required and **no** INSERT/UPDATE/DELETE table privileges. |
| SEC-03 | All mutations (order creation, catalogue changes, status/payment changes, settings) happen inside `SECURITY DEFINER` RPCs with fixed `search_path = ''`, explicit authorization checks, and server-side calculation. |
| SEC-04 | Customers can read only their own orders and items. Anonymous users cannot read `orders`, `order_items`, `order_events`, or `admin_users`. |
| SEC-05 | Customers cannot modify payment verification status, order status, prices, or totals by any request path. |
| SEC-06 | Admin RPCs verify `private.is_admin()` on every call; admin allowlist is writable only by trusted operators (SQL Editor/service role). |
| SEC-07 | Server-side pricing: `create_order` reads `product_variants.unit_price_vnd` and `store_settings`; ignores any client price/shipping/total values. |
| SEC-08 | Historical integrity: `order_items` snapshots product name, variant name, unit price and quantity; `order_id`/variant references are `ON DELETE RESTRICT`. |
| SEC-09 | Frontend escapes all dynamic text (use `textContent`, never unsanitized `innerHTML`); strict CSP via Cloudflare Pages `_headers` once frontend is built. |
| SEC-10 | Validate and normalize all RPC inputs; rate limiting/anti-spam for public `create_order` (e.g. free Cloudflare Turnstile or edge rate limit) is a launch risk to resolve before public promotion. |
| SEC-11 | Run Supabase Security Advisor and the negative access tests in [HANDOVER.md](HANDOVER.md) before each release. |

### 11.2 Privacy and data minimisation

- Personal data collected: customer name, phone, delivery address, optional note, order
  history, optional account email. Do not collect data that is not needed for fulfilment.
- Customer order data is visible only to the owning signed-in customer and admins.
- Customers never see admin identity or internal notes (audit table is admin-only).
- Privacy policy/consent, retention and deletion policy are TBD (Q13); not invented.

### 11.3 Performance and reliability

- Storefront is static and cached by Cloudflare CDN; Supabase serves data via PostgREST.
- Catalogue is small (one product, three variants); queries are indexed for orders and
  analytics. Charts request one aggregated RPC per date range.
- Server timezone for business-day bucketing is `Asia/Ho_Chi_Minh`; timestamps stored as
  `timestamptz` (UTC).
- Free-tier limits (Supabase project pause/inactivity, auth email limits, Cloudflare build
  limits) must be monitored before the competition demo; see risks in
  [PROJECT_STATUS.md](PROJECT_STATUS.md).

### 11.4 Accessibility, compatibility, maintainability

- Vietnamese-first UI copy; target modern evergreen mobile and desktop browsers.
- Semantic HTML, visible focus states, labelled form fields, adequate contrast, responsive
  layout down to ~360 px width.
- Code conventions and Definition of Done are defined in the root [AGENTS.md](../AGENTS.md).
- Charts use Chart.js only in the admin area; vendor pinned browser builds locally when
  implementation starts to avoid CDN supply-chain and CSP issues.

### 11.5 Hosting and dependencies

- **Frontend hosting:** Cloudflare Pages (free tier, Git integration or direct upload),
  static output from this repository. No server runtime required for MVP; no paid add-ons.
- **Backend/database/auth:** Supabase (PostgreSQL, PostgREST, Auth).
- **Source control:** GitHub `duynam3004/green-shell` (main branch deploys production;
  pull requests get Cloudflare preview URLs ideally).
- **Dependencies:** no paid services, no framework, no required npm build. Pinned vendor
  copies of `@supabase/supabase-js` and Chart.js are preferred over unversioned CDNs.

---

## 12. Data and historical integrity rules

1. One parent product; flavours are variants. Orders always reference a variant and record
   the parent product id.
2. Client sends only `variant_id` and `quantity` per line. Duplicate variant ids are merged
   and capped (1–999 units per variant after merge, max 50 raw lines) as a technical abuse
   safeguard; this is not a wholesale policy and will be revisited under Q4.
3. `orders.subtotal_vnd`, `shipping_fee_vnd`, `total_vnd` are computed by the database.
   `total_vnd = subtotal_vnd + shipping_fee_vnd` is a table check constraint.
4. `order_items` stores `product_name`, `variant_name`, `unit_price_vnd`, `quantity` and
   derived `line_total_vnd` at order time. Later catalogue edits never rewrite orders.
5. Only admins can move order/payment states, exclusively through RPCs that record an
   `order_events` audit row. No order or item deletion endpoint exists.
6. Order codes are random (`GS-YYMMDD-XXXXXXXX`), not sequential. They are identifiers for
   payment memos, not an authentication factor for reading orders.

---

## 13. Constraints and assumptions

**Confirmed constraints**
- Stack: HTML/CSS/vanilla JS, Supabase PostgreSQL + Auth, Chart.js, Cloudflare Pages
  (evaluated), GitHub, no paid dependencies, service-role key never in frontend.

**Architecture assumptions to validate**
- Prices are integer VND; no decimals, no multi-currency (VND is implied by Vietnamese
  market and COD; confirm under Q1/Q13 if needed).
- One flat shipping fee per order, optionally waived above a configured threshold, is the
  only MVP shipping model. Region-based or per-variant fees would require schema/function
  changes (Q3).
- Shipping addresses are stored as a single free-text field plus phone/name; structured
  province/ward fields or address validation are not assumed (Q9).
- Manual bank transfer is verified by an admin against the bank statement using the order
  code; no automatic gateway integration.
- Customer phone numbers are Vietnamese for normalization/validation (Q9).
- Admin role is a single capability ("admin"); multiple staff roles are not modelled (Q12).
- Clock/timezone: database stores UTC (`timestamptz`); business dates use
  `Asia/Ho_Chi_Minh`.
- Business data (prices, fees, bank account, product copy) will be provided by the owner;
  the schema is seeded with **no** fabricated prices or bank details.

---

## 14. Open questions

These must be answered by the business owner/technical lead before the corresponding
feature is considered launch-ready. None of the answers are guessed in code or seed data.

| ID | Open question | Why it matters | Current handling |
|---|---|---|---|
| **Q1** | What is the launch unit price (VND) for Chanh, Sả and Quế? Same pack size/unit for all? Any launch promotion? | Required to seed catalogue; prices drive totals and analytics | Prices TBD; no variants seeded; `unit_price_vnd > 0` |
| **Q2** | Do we track stock? Per variant? Initial quantity, low-stock threshold, reservation moment (order placed vs payment confirmed), oversell/backorder policy, restock flow? | Without a decision, `is_active` is the only availability control | No stock column; deactivate variant manually |
| **Q3** | Shipping fee amount? Flat nationwide or by region? Free-shipping threshold? Who pays return shipping? Any COD surcharge? | Drives `total_vnd` and customer messaging | Flat fee + optional threshold fields exist, all unset; checkout disabled until configured |
| **Q4** | Are wholesale/reseller/bulk orders allowed? Minimum quantities, tier prices, approvals, max per order? | Changes pricing model and order flow | No wholesale pricing; technical caps 1–999 per variant, 50 lines |
| **Q5** | Confirm order-status definitions and allowed transitions. Can customers request cancellation? When? Can an order be cancelled after payment/shipping? Is `awaiting_verification` needed? | State machine is enforced in RPCs and UI | Proposed 5-state order + 4-state payment model in this doc |
| **Q6** | Two-day deadline: start event (placed / confirmed / paid), calendar vs working days, delivery zones, handling missed deadlines? | Defines SLA; could affect promised date display and reporting | `delivery_due_at` exists but is not auto-calculated |
| **Q7** | Must customers have accounts to order, or is guest checkout allowed? Is self-service signup open? Which Auth methods (email/password, magic link, phone OTP)? Can guests track orders by order code + phone? | Changes auth UX and privacy surface | Guest checkout allowed; optional signed-in own-order history; no guest lookup endpoint |
| **Q8** | Refund/return/exchange policy? How are paid-then-cancelled orders refunded and recorded? Partial refunds? | Revenue and payment statuses have no refund state | Offline handling; paid cancelled orders stay `paid` but excluded from revenue |
| **Q9** | Required delivery fields (province/city, ward, street, recipient name/phone)? Accept landline or international numbers? Must phone be unique per customer/account? | Validation and normalization rules; delivery UX | Single address text, VN phone regex `^0[0-9]{9,10}$` |
| **Q10** | Final product content: pack size/unit label (e.g. jar weight), descriptions, ingredients, usage, safety/storage, images, brand story for competition? | Storefront cannot be finished without truthful product information | Content TBD; schema has description fields only |
| **Q11** | Bank details for receiving transfers (bank, account holder, account number, QR image?), transfer memo format, who verifies and within what time, how customers report transfers, handling wrong amount? | Needed to enable bank transfer and operate verification | Settings fields exist, unset; method disabled |
| **Q12** | How many admin/staff users? Who may change prices, settings, verify payments, cancel orders? Any audit/approval requirement? | Access control granularity and audit needs | Single `admin` allowlist; all admin RPCs equivalent |
| **Q13** | Store contact info, privacy policy/consent wording for name/phone/address, data retention, tax/invoice/VAT requirements, terms of sale? | Legal/privacy compliance and customer trust | Not modelled; must be supplied |
| **Q14** | Confirm analytics policy: is revenue = paid & not cancelled by order date? Include shipping fee? Should paid-but-undelivered bank transfers count? Unique buyers on qualifying orders? Report timezone/date range? | Dashboard numbers depend on policy | Policy implemented as documented in Section 10; pending sign-off |
| **Q15** | Supabase organisation/project (region Singapore?), Cloudflare account/domain, production vs preview data, custom domain, GitHub repo permissions? | Deployment and handover | Placeholders; no live credentials in repo |
| **Q16** | Will GREEN SHELL always be one parent product with three variants, or could more products be added? Are the three flavours fixed or seasonal? | UI structure and catalogue management | Schema supports multiple products; UI designed around one parent product + variants |

---

## 15. MVP acceptance criteria (draft)

These are testable once the open questions needed for each area are answered.

**A. Catalogue and pricing**
- [ ] Active parent product GREEN SHELL and its three variants are visible to guests; prices
      match the approved values.
- [ ] Inactive variants are not visible/orderable by customers and remain visible to admins.
- [ ] An order created with client-supplied fake prices has `order_items.unit_price_vnd`
      equal to the database price at time of order.
- [ ] After changing a variant's name and price, the earlier order still shows the old
      snapshot names and unit price.

**B. Ordering and payments**
- [ ] Guest (and signed-in) checkout succeeds for bank transfer and COD when enabled and
      configured; disabled/unconfigured methods are rejected.
- [ ] `subtotal_vnd`, `shipping_fee_vnd`, `total_vnd` are server-calculated and consistent.
- [ ] Confirmation displays order code, totals and bank-transfer details (for bank transfer).
- [ ] Bank-transfer order can move `unpaid -> awaiting_verification -> paid/rejected` only
      through an admin RPC; COD can become `paid` only after `delivered`.
- [ ] Invalid order status transitions are rejected.

**C. Security and isolation**
- [ ] Anonymous select on `orders`, `order_items`, `order_events`, `admin_users` is denied.
- [ ] Signed-in customer A sees only A's orders/items, not customer B's or guest orders.
- [ ] No browser role can INSERT/UPDATE/DELETE any table directly.
- [ ] A customer calling an admin RPC receives `not_authorized`; a non-allowlisted
      authenticated user sees zero admin data.
- [ ] No secret/secret key exists in repository, built frontend or browser requests.

**D. Admin and analytics**
- [ ] Allowlisted admin can manage catalogue/variants, settings, orders and payment
      verification; actions appear in `order_events`.
- [ ] `admin_get_analytics` returns correct `order_count`, `unique_buyers`, `units_sold`,
      `revenue_vnd` and daily series against fixture orders covering paid/unpaid/cancelled,
      COD bank transfer, and phone format variants.
- [ ] Chart.js renders admin analytics for a selected date range.
- [ ] Deployed static site on Cloudflare Pages works over HTTPS with Supabase backend.

---

## 16. Approval log

| Item | Status | Owner | Date |
|---|---|---|---|
| Architecture baseline (this document, DATABASE.md, API_CONTRACT.md, schema.sql, AGENTS.md, PROJECT_STATUS.md, HANDOVER.md) | Prepared for review | Technical architect | 2026-12-25 |
| Business decisions Q1–Q16 | **Open** | Business owner / technical lead | — |
| Storefront/admin implementation | Not started (blocked on key decisions) | Engineering | — |
