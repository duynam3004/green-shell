-- =============================================================================
-- GREEN SHELL — database schema (Supabase / PostgreSQL 15+)
-- =============================================================================
-- Apply this file to a fresh Supabase project via the SQL Editor or as the
-- first migration. It is intentionally NOT idempotent: it creates objects and
-- policies once. After launch, use additive migrations instead of re-running it.
--
-- Security model in one paragraph:
--   * Browser roles are `anon` (guest) and `authenticated` (signed-in user).
--   * Both roles can only READ tables allowed by Row Level Security (RLS).
--   * There are NO direct INSERT/UPDATE/DELETE grants or policies for browser
--     roles. Every mutation goes through a SECURITY DEFINER RPC that validates
--     input, checks authorization, and computes prices/totals server-side.
--   * Admin RPCs verify membership in public.admin_users via private.is_admin().
--   * The service_role / secret key is never used by frontend code.
--
-- Business values that are not yet approved (variant prices, shipping fees,
-- bank details) are deliberately NOT seeded. store_settings starts with both
-- payment methods disabled and no prices are inserted into products/variants.
-- =============================================================================

begin;

-- -----------------------------------------------------------------------------
-- 1. Schemas and privilege defaults
-- -----------------------------------------------------------------------------
create schema if not exists private;

revoke all on schema private from public;
grant usage on schema private to anon, authenticated;

revoke create on schema public from public, anon, authenticated;

-- Future objects created by the migration role (postgres) are private by
-- default. Every new public RPC must be granted explicitly in its migration.
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke all on sequences from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

alter default privileges in schema private
  revoke execute on functions from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Internal helper functions (private schema, not exposed by PostgREST)
-- -----------------------------------------------------------------------------

-- Normalize a phone number for unique-buyer analytics:
--   * keep digits only
--   * convert Vietnamese country prefixes 0084 / 84 to a leading 0
--   * leave everything else untouched
-- Validation of the normalized shape happens in public.create_order().
create or replace function private.normalize_phone(p_phone text)
returns text
language sql
immutable
strict
set search_path = ''
as $$
  select case
    when left(d, 4) = '0084' then '0' || substr(d, 5)
    when left(d, 2) = '84' and length(d) > 10 then '0' || substr(d, 3)
    else d
  end
  from (select regexp_replace(p_phone, '[^0-9]', '', 'g') as d) as digits;
$$;

-- Shared BEFORE UPDATE trigger function to maintain updated_at.
create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Human-readable, non-sequential order code: GS-YYMMDD-XXXXXXXX (8 hex chars).
create or replace function private.generate_order_code()
returns text
language sql
volatile
set search_path = ''
as $$
  select 'GS-'
    || to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYMMDD')
    || '-'
    || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
$$;

-- -----------------------------------------------------------------------------
-- 3. Tables
-- -----------------------------------------------------------------------------

-- Allowlist of admin users. Rows are inserted only by a trusted operator
-- (SQL Editor as postgres / service_role), never by browser roles.
create table public.admin_users (
  user_id uuid primary key references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

-- Parent catalogue. GREEN SHELL is one parent product; its flavours live in
-- product_variants. The table supports multiple products without schema change.
create table public.products (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique
    constraint products_slug_format check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  name text not null
    constraint products_name_length check (char_length(btrim(name)) between 1 and 120),
  short_description text,
  description text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Variants (flavours) of a parent product. History outside this table:
-- order_items snapshots name and price, so repricing or renaming a variant
-- never changes an existing order. Variants are deactivated via is_active,
-- never hard-deleted once ordered (FK is ON DELETE RESTRICT).
-- No stock column exists yet; stock tracking is an open business decision.
create table public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products (id) on delete restrict,
  slug text not null
    constraint product_variants_slug_format check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  name text not null
    constraint product_variants_name_length check (char_length(btrim(name)) between 1 and 120),
  description text,
  unit_price_vnd bigint not null
    constraint product_variants_price_positive check (unit_price_vnd > 0),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint product_variants_product_slug_key unique (product_id, slug)
);

-- Singleton store configuration (id = 1). All values are null/false until the
-- business owner supplies them. Payment methods stay disabled until required
-- details (bank account, shipping fee) are configured.
create table public.store_settings (
  id smallint primary key default 1
    constraint store_settings_singleton check (id = 1),
  bank_transfer_enabled boolean not null default false,
  cod_enabled boolean not null default false,
  bank_name text,
  bank_account_holder text,
  bank_account_number text,
  bank_transfer_instructions text,
  shipping_fee_vnd bigint
    constraint store_settings_shipping_fee_non_negative
    check (shipping_fee_vnd is null or shipping_fee_vnd >= 0),
  free_shipping_threshold_vnd bigint
    constraint store_settings_free_shipping_non_negative
    check (free_shipping_threshold_vnd is null or free_shipping_threshold_vnd >= 0),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users (id) on delete set null,
  constraint store_settings_bank_details_check check (
    not bank_transfer_enabled
    or (
      nullif(btrim(coalesce(bank_name, '')), '') is not null
      and nullif(btrim(coalesce(bank_account_holder, '')), '') is not null
      and nullif(btrim(coalesce(bank_account_number, '')), '') is not null
    )
  ),
  constraint store_settings_payment_requires_shipping_check check (
    (not bank_transfer_enabled and not cod_enabled)
    or shipping_fee_vnd is not null
  )
);

-- Orders. Prices and names are copied into order_items at creation time.
-- Statuses and payment statuses are managed only through admin RPCs.
create table public.orders (
  id uuid primary key default gen_random_uuid(),
  order_code text not null unique
    constraint orders_order_code_format check (order_code ~ '^GS-[0-9]{6}-[0-9A-F]{8}$'),
  customer_id uuid references auth.users (id) on delete set null,
  customer_name text not null
    constraint orders_customer_name_length check (char_length(btrim(customer_name)) between 1 and 120),
  customer_phone text not null
    constraint orders_customer_phone_length check (char_length(btrim(customer_phone)) between 8 and 20),
  customer_phone_normalized text generated always as (private.normalize_phone(customer_phone)) stored,
  shipping_address text not null
    constraint orders_shipping_address_length check (char_length(btrim(shipping_address)) between 5 and 500),
  customer_note text
    constraint orders_customer_note_length check (customer_note is null or char_length(customer_note) <= 500),
  payment_method text not null
    constraint orders_payment_method_check check (payment_method in ('bank_transfer', 'cod')),
  payment_status text not null default 'unpaid'
    constraint orders_payment_status_check
    check (payment_status in ('unpaid', 'awaiting_verification', 'paid', 'rejected')),
  status text not null default 'pending'
    constraint orders_status_check
    check (status in ('pending', 'confirmed', 'shipping', 'delivered', 'cancelled')),
  subtotal_vnd bigint not null
    constraint orders_subtotal_non_negative check (subtotal_vnd >= 0),
  shipping_fee_vnd bigint not null
    constraint orders_shipping_fee_non_negative check (shipping_fee_vnd >= 0),
  total_vnd bigint not null
    constraint orders_total_non_negative check (total_vnd >= 0),
  payment_reference text,
  payment_verified_at timestamptz,
  payment_verified_by uuid references auth.users (id) on delete set null,
  -- Reserved for the two-day delivery SLA once its starting point and calendar
  -- rule are confirmed. It is deliberately not auto-calculated yet.
  delivery_due_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  confirmed_at timestamptz,
  shipped_at timestamptz,
  delivered_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text,
  constraint orders_total_check check (total_vnd = subtotal_vnd + shipping_fee_vnd)
);

-- Order lines. product_name / variant_name / unit_price_vnd are the
-- authoritative historical snapshot; line_total_vnd is derived from the
-- snapshot, never from the current catalogue price.
create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete restrict,
  product_id uuid not null references public.products (id) on delete restrict,
  variant_id uuid not null references public.product_variants (id) on delete restrict,
  product_name text not null,
  variant_name text not null,
  unit_price_vnd bigint not null
    constraint order_items_unit_price_positive check (unit_price_vnd > 0),
  quantity integer not null
    constraint order_items_quantity_positive check (quantity > 0),
  line_total_vnd bigint generated always as (unit_price_vnd * quantity) stored,
  created_at timestamptz not null default now(),
  constraint order_items_order_variant_key unique (order_id, variant_id)
);

-- Append-only audit trail for operator actions on an order. Not readable by
-- customers; customers never see admin identity or internal notes.
create table public.order_events (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders (id) on delete restrict,
  event_type text not null
    constraint order_events_type_check
    check (event_type in ('created', 'status_changed', 'payment_changed')),
  from_value text,
  to_value text,
  note text
    constraint order_events_note_length check (note is null or char_length(note) <= 500),
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- 4. Indexes
-- -----------------------------------------------------------------------------
create index product_variants_product_sort_idx
  on public.product_variants (product_id, sort_order);

create index orders_customer_created_idx
  on public.orders (customer_id, created_at desc);

create index orders_created_idx
  on public.orders (created_at desc);

create index orders_status_payment_created_idx
  on public.orders (status, payment_status, created_at);

create index orders_phone_normalized_idx
  on public.orders (customer_phone_normalized);

create index order_items_order_idx
  on public.order_items (order_id);

create index order_items_variant_idx
  on public.order_items (variant_id);

create index order_items_product_idx
  on public.order_items (product_id);

create index order_events_order_created_idx
  on public.order_events (order_id, created_at desc);

-- -----------------------------------------------------------------------------
-- 5. updated_at triggers
-- -----------------------------------------------------------------------------
create trigger products_set_updated_at
  before update on public.products
  for each row execute function private.set_updated_at();

create trigger product_variants_set_updated_at
  before update on public.product_variants
  for each row execute function private.set_updated_at();

create trigger store_settings_set_updated_at
  before update on public.store_settings
  for each row execute function private.set_updated_at();

create trigger orders_set_updated_at
  before update on public.orders
  for each row execute function private.set_updated_at();

-- Default row: payment methods disabled, no fees or bank details assumed.
insert into public.store_settings (id) values (1)
on conflict (id) do nothing;

-- -----------------------------------------------------------------------------
-- 6. Authorization helper and customer RPC
-- -----------------------------------------------------------------------------

-- True only when the current JWT belongs to a row in public.admin_users.
-- SECURITY DEFINER lets it read the allowlist regardless of RLS; the fixed
-- empty search_path prevents object shadowing.
create or replace function private.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.admin_users as au
    where au.user_id = auth.uid()
  );
$$;

-- Create an order from variant ids + quantities. The client never sends prices,
-- names, shipping fees, or totals: everything is read and calculated here.
-- Anonymous callers (guest checkout) get customer_id = null; signed-in callers
-- are linked to auth.uid().
create or replace function public.create_order(
  p_customer_name text,
  p_customer_phone text,
  p_shipping_address text,
  p_payment_method text,
  p_items jsonb,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_settings public.store_settings%rowtype;
  v_order_id uuid;
  v_order_code text;
  v_subtotal bigint := 0;
  v_shipping bigint;
  v_total bigint;
  v_item record;
  v_variant record;
  v_attempt integer;
  v_phone_normalized text;
  v_bank jsonb;
begin
  -- -- Input validation -------------------------------------------------------
  if p_customer_name is null
     or char_length(btrim(p_customer_name)) not between 1 and 120 then
    raise exception 'invalid_customer_name' using errcode = '22023';
  end if;

  if p_customer_phone is null
     or char_length(btrim(p_customer_phone)) not between 8 and 20 then
    raise exception 'invalid_customer_phone' using errcode = '22023';
  end if;

  v_phone_normalized := private.normalize_phone(btrim(p_customer_phone));
  -- Vietnamese numbers only for now: 10-digit mobile or 11-digit landline.
  -- Confirm before launch whether international numbers must be supported.
  if v_phone_normalized !~ '^0[0-9]{9,10}$' then
    raise exception 'invalid_customer_phone' using errcode = '22023';
  end if;

  if p_shipping_address is null
     or char_length(btrim(p_shipping_address)) not between 5 and 500 then
    raise exception 'invalid_shipping_address' using errcode = '22023';
  end if;

  if p_note is not null and char_length(btrim(p_note)) > 500 then
    raise exception 'invalid_note' using errcode = '22023';
  end if;

  if p_payment_method is null
     or p_payment_method not in ('bank_transfer', 'cod') then
    raise exception 'invalid_payment_method' using errcode = '22023';
  end if;

  if p_items is null
     or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1
     or jsonb_array_length(p_items) > 50 then
    raise exception 'invalid_items' using errcode = '22023';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(p_items) as elem
    where coalesce(jsonb_typeof(elem), '') <> 'object'
       or coalesce(jsonb_typeof(elem -> 'variant_id'), '') <> 'string'
       or coalesce(jsonb_typeof(elem -> 'quantity'), '') <> 'number'
       or coalesce(elem ->> 'variant_id', '')
            !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or coalesce(elem ->> 'quantity', '') !~ '^[0-9]{1,3}$'
  ) then
    raise exception 'invalid_items' using errcode = '22023';
  end if;

  -- -- Server-side configuration ----------------------------------------------
  select *
  into v_settings
  from public.store_settings
  where id = 1;

  if not found or v_settings.shipping_fee_vnd is null then
    raise exception 'store_not_configured' using errcode = 'P0001';
  end if;

  if (p_payment_method = 'bank_transfer' and not v_settings.bank_transfer_enabled)
     or (p_payment_method = 'cod' and not v_settings.cod_enabled) then
    raise exception 'payment_method_unavailable' using errcode = 'P0001';
  end if;

  -- -- Insert the order shell. Totals are filled after pricing the lines.
  -- The unique-violation retry handles the (very unlikely) order_code clash.
  for v_attempt in 1..5 loop
    begin
      v_order_code := private.generate_order_code();

      insert into public.orders (
        order_code,
        customer_id,
        customer_name,
        customer_phone,
        shipping_address,
        customer_note,
        payment_method,
        subtotal_vnd,
        shipping_fee_vnd,
        total_vnd
      ) values (
        v_order_code,
        v_uid,
        btrim(p_customer_name),
        btrim(p_customer_phone),
        btrim(p_shipping_address),
        nullif(btrim(p_note), ''),
        p_payment_method,
        0,
        0,
        0
      )
      returning id into v_order_id;

      exit;
    exception when unique_violation then
      v_order_id := null;
    end;
  end loop;

  if v_order_id is null then
    raise exception 'order_code_generation_failed' using errcode = 'P0001';
  end if;

  -- -- Price every line from the database. Rows are share-locked so a
  -- concurrent price or visibility change waits for this transaction.
  for v_item in
    select
      (elem ->> 'variant_id')::uuid as variant_id,
      sum((elem ->> 'quantity')::integer)::integer as quantity
    from jsonb_array_elements(p_items) as elem
    group by 1
    order by 1
  loop
    if v_item.quantity is null or v_item.quantity < 1 or v_item.quantity > 999 then
      raise exception 'invalid_items' using errcode = '22023';
    end if;

    select
      v.id as variant_id,
      v.product_id,
      v.name as variant_name,
      v.unit_price_vnd,
      v.is_active as variant_active,
      p.name as product_name,
      p.is_active as product_active
    into v_variant
    from public.product_variants as v
    join public.products as p on p.id = v.product_id
    where v.id = v_item.variant_id
    for share of v, p;

    if not found then
      raise exception 'variant_unavailable' using errcode = 'P0001';
    end if;

    if not v_variant.variant_active or not v_variant.product_active then
      raise exception 'variant_unavailable' using errcode = 'P0001';
    end if;

    insert into public.order_items (
      order_id,
      product_id,
      variant_id,
      product_name,
      variant_name,
      unit_price_vnd,
      quantity
    ) values (
      v_order_id,
      v_variant.product_id,
      v_variant.variant_id,
      v_variant.product_name,
      v_variant.variant_name,
      v_variant.unit_price_vnd,
      v_item.quantity
    );

    v_subtotal := v_subtotal + (v_variant.unit_price_vnd * v_item.quantity);
  end loop;

  -- -- Shipping fee and totals are computed here, never accepted from client.
  if v_settings.free_shipping_threshold_vnd is not null
     and v_subtotal >= v_settings.free_shipping_threshold_vnd then
    v_shipping := 0;
  else
    v_shipping := v_settings.shipping_fee_vnd;
  end if;

  v_total := v_subtotal + v_shipping;

  update public.orders
  set subtotal_vnd = v_subtotal,
      shipping_fee_vnd = v_shipping,
      total_vnd = v_total
  where id = v_order_id;

  insert into public.order_events (
    order_id, event_type, from_value, to_value, created_by
  ) values (
    v_order_id, 'created', null, 'pending', v_uid
  );

  if p_payment_method = 'bank_transfer' then
    v_bank := jsonb_build_object(
      'bank_name', v_settings.bank_name,
      'bank_account_holder', v_settings.bank_account_holder,
      'bank_account_number', v_settings.bank_account_number,
      'transfer_content', v_order_code,
      'instructions', v_settings.bank_transfer_instructions
    );
  else
    v_bank := null;
  end if;

  return jsonb_build_object(
    'id', v_order_id,
    'order_code', v_order_code,
    'status', 'pending',
    'payment_method', p_payment_method,
    'payment_status', 'unpaid',
    'customer_name', btrim(p_customer_name),
    'customer_phone', btrim(p_customer_phone),
    'shipping_address', btrim(p_shipping_address),
    'subtotal_vnd', v_subtotal,
    'shipping_fee_vnd', v_shipping,
    'total_vnd', v_total,
    'created_at', now(),
    'bank_transfer', v_bank
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Admin RPCs — catalogue
-- -----------------------------------------------------------------------------

-- Create (p_id is null) or update a parent product. Returns the product id.
create or replace function public.admin_save_product(
  p_id uuid,
  p_slug text,
  p_name text,
  p_short_description text,
  p_description text,
  p_is_active boolean
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not private.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  if p_is_active is null then
    raise exception 'invalid_product' using errcode = '22023';
  end if;

  if p_slug is null or p_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'invalid_slug' using errcode = '22023';
  end if;

  if p_name is null or char_length(btrim(p_name)) not between 1 and 120 then
    raise exception 'invalid_name' using errcode = '22023';
  end if;

  if p_short_description is not null and char_length(btrim(p_short_description)) > 500 then
    raise exception 'invalid_description' using errcode = '22023';
  end if;

  if p_description is not null and char_length(p_description) > 10000 then
    raise exception 'invalid_description' using errcode = '22023';
  end if;

  if p_id is null then
    insert into public.products (
      slug, name, short_description, description, is_active
    ) values (
      p_slug,
      btrim(p_name),
      nullif(btrim(p_short_description), ''),
      nullif(btrim(p_description), ''),
      p_is_active
    )
    returning id into v_id;
  else
    update public.products
    set slug = p_slug,
        name = btrim(p_name),
        short_description = nullif(btrim(p_short_description), ''),
        description = nullif(btrim(p_description), ''),
        is_active = p_is_active
    where id = p_id
    returning id into v_id;

    if v_id is null then
      raise exception 'product_not_found' using errcode = 'P0001';
    end if;
  end if;

  return v_id;
end;
$$;

-- Create (p_id is null) or update one variant of a product. A variant cannot
-- be moved to another product. Price changes affect future orders only.
create or replace function public.admin_save_variant(
  p_id uuid,
  p_product_id uuid,
  p_slug text,
  p_name text,
  p_description text,
  p_unit_price_vnd bigint,
  p_is_active boolean,
  p_sort_order integer
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not private.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  if p_product_id is null then
    raise exception 'product_not_found' using errcode = 'P0001';
  end if;

  if not exists (select 1 from public.products as p where p.id = p_product_id) then
    raise exception 'product_not_found' using errcode = 'P0001';
  end if;

  if p_is_active is null or p_sort_order is null then
    raise exception 'invalid_variant' using errcode = '22023';
  end if;

  if p_slug is null or p_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'invalid_slug' using errcode = '22023';
  end if;

  if p_name is null or char_length(btrim(p_name)) not between 1 and 120 then
    raise exception 'invalid_name' using errcode = '22023';
  end if;

  if p_description is not null and char_length(p_description) > 5000 then
    raise exception 'invalid_description' using errcode = '22023';
  end if;

  if p_unit_price_vnd is null or p_unit_price_vnd <= 0 then
    raise exception 'invalid_price' using errcode = '22023';
  end if;

  if p_id is null then
    insert into public.product_variants (
      product_id, slug, name, description, unit_price_vnd, is_active, sort_order
    ) values (
      p_product_id,
      p_slug,
      btrim(p_name),
      nullif(btrim(p_description), ''),
      p_unit_price_vnd,
      p_is_active,
      p_sort_order
    )
    returning id into v_id;
  else
    update public.product_variants
    set slug = p_slug,
        name = btrim(p_name),
        description = nullif(btrim(p_description), ''),
        unit_price_vnd = p_unit_price_vnd,
        is_active = p_is_active,
        sort_order = p_sort_order
    where id = p_id
      and product_id = p_product_id
    returning id into v_id;

    if v_id is null then
      if exists (select 1 from public.product_variants as v where v.id = p_id) then
        raise exception 'variant_product_mismatch' using errcode = 'P0001';
      else
        raise exception 'variant_not_found' using errcode = 'P0001';
      end if;
    end if;
  end if;

  return v_id;
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Admin RPCs — orders, payments, settings
-- -----------------------------------------------------------------------------

-- Move an order along the fulfilment state machine. Returns the updated order.
-- Allowed transitions:
--   pending   -> confirmed | cancelled
--   confirmed -> shipping  | cancelled
--   shipping  -> delivered
--   delivered / cancelled are terminal.
create or replace function public.admin_update_order_status(
  p_order_id uuid,
  p_new_status text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_updated public.orders%rowtype;
begin
  if not private.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  if p_note is not null and char_length(btrim(p_note)) > 500 then
    raise exception 'invalid_note' using errcode = '22023';
  end if;

  if p_new_status is null
     or p_new_status not in ('pending', 'confirmed', 'shipping', 'delivered', 'cancelled') then
    raise exception 'invalid_status' using errcode = '22023';
  end if;

  select *
  into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'order_not_found' using errcode = 'P0001';
  end if;

  if not (
    (v_order.status = 'pending' and p_new_status in ('confirmed', 'cancelled'))
    or (v_order.status = 'confirmed' and p_new_status in ('shipping', 'cancelled'))
    or (v_order.status = 'shipping' and p_new_status = 'delivered')
  ) then
    raise exception 'invalid_status_transition' using errcode = 'P0001';
  end if;

  update public.orders
  set status = p_new_status,
      confirmed_at = case when p_new_status = 'confirmed' then now() else confirmed_at end,
      shipped_at = case when p_new_status = 'shipping' then now() else shipped_at end,
      delivered_at = case when p_new_status = 'delivered' then now() else delivered_at end,
      cancelled_at = case when p_new_status = 'cancelled' then now() else cancelled_at end,
      cancel_reason = case
        when p_new_status = 'cancelled' then nullif(btrim(p_note), '')
        else cancel_reason
      end
  where id = p_order_id
  returning * into v_updated;

  insert into public.order_events (
    order_id, event_type, from_value, to_value, note, created_by
  ) values (
    p_order_id, 'status_changed', v_order.status, p_new_status,
    nullif(btrim(p_note), ''), auth.uid()
  );

  return to_jsonb(v_updated);
end;
$$;

-- Change payment verification state. Customers cannot call this function and
-- have no direct UPDATE privilege on orders. Returns the updated order.
-- Rules:
--   * Cancelled orders cannot change payment state.
--   * Bank transfer: unpaid -> awaiting_verification|paid|rejected;
--     awaiting_verification -> paid|rejected; rejected -> awaiting_verification|paid.
--   * COD: only unpaid -> paid, and only after the order is delivered.
--   * paid is terminal; refunds are not modelled (see docs/REQUIREMENTS.md).
create or replace function public.admin_update_payment_status(
  p_order_id uuid,
  p_new_payment_status text,
  p_reference text default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_updated public.orders%rowtype;
begin
  if not private.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  if p_new_payment_status is null
     or p_new_payment_status not in ('unpaid', 'awaiting_verification', 'paid', 'rejected') then
    raise exception 'invalid_payment_status' using errcode = '22023';
  end if;

  if p_reference is not null and char_length(btrim(p_reference)) > 200 then
    raise exception 'invalid_reference' using errcode = '22023';
  end if;

  if p_note is not null and char_length(btrim(p_note)) > 500 then
    raise exception 'invalid_note' using errcode = '22023';
  end if;

  select *
  into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'order_not_found' using errcode = 'P0001';
  end if;

  if v_order.status = 'cancelled' then
    raise exception 'order_cancelled' using errcode = 'P0001';
  end if;

  if v_order.payment_method = 'cod' then
    if not (v_order.payment_status = 'unpaid' and p_new_payment_status = 'paid') then
      raise exception 'invalid_payment_transition' using errcode = 'P0001';
    end if;

    if v_order.status <> 'delivered' then
      raise exception 'cod_requires_delivered' using errcode = 'P0001';
    end if;
  else
    if not (
      (v_order.payment_status = 'unpaid'
        and p_new_payment_status in ('awaiting_verification', 'paid', 'rejected'))
      or (v_order.payment_status = 'awaiting_verification'
        and p_new_payment_status in ('paid', 'rejected'))
      or (v_order.payment_status = 'rejected'
        and p_new_payment_status in ('awaiting_verification', 'paid'))
    ) then
      raise exception 'invalid_payment_transition' using errcode = 'P0001';
    end if;
  end if;

  update public.orders
  set payment_status = p_new_payment_status,
      payment_reference = coalesce(nullif(btrim(p_reference), ''), payment_reference),
      payment_verified_at = case
        when p_new_payment_status in ('paid', 'rejected') then now()
        when p_new_payment_status = 'awaiting_verification' then null
        else payment_verified_at
      end,
      payment_verified_by = case
        when p_new_payment_status in ('paid', 'rejected') then auth.uid()
        when p_new_payment_status = 'awaiting_verification' then null
        else payment_verified_by
      end
  where id = p_order_id
  returning * into v_updated;

  insert into public.order_events (
    order_id, event_type, from_value, to_value, note, created_by
  ) values (
    p_order_id, 'payment_changed', v_order.payment_status, p_new_payment_status,
    nullif(btrim(p_note), ''), auth.uid()
  );

  return to_jsonb(v_updated);
end;
$$;

-- Replace the singleton store settings. Payment methods can only be enabled
-- with complete bank details (for bank transfer) and a configured shipping fee.
create or replace function public.admin_update_store_settings(
  p_bank_transfer_enabled boolean,
  p_cod_enabled boolean,
  p_bank_name text,
  p_bank_account_holder text,
  p_bank_account_number text,
  p_bank_transfer_instructions text,
  p_shipping_fee_vnd bigint,
  p_free_shipping_threshold_vnd bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_settings public.store_settings%rowtype;
  v_bank_name text := nullif(btrim(p_bank_name), '');
  v_bank_account_holder text := nullif(btrim(p_bank_account_holder), '');
  v_bank_account_number text := nullif(btrim(p_bank_account_number), '');
  v_instructions text := nullif(btrim(p_bank_transfer_instructions), '');
begin
  if not private.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  if p_bank_transfer_enabled is null or p_cod_enabled is null then
    raise exception 'invalid_settings' using errcode = '22023';
  end if;

  if p_shipping_fee_vnd is not null and p_shipping_fee_vnd < 0 then
    raise exception 'invalid_shipping_fee' using errcode = '22023';
  end if;

  if p_free_shipping_threshold_vnd is not null and p_free_shipping_threshold_vnd < 0 then
    raise exception 'invalid_shipping_fee' using errcode = '22023';
  end if;

  if p_bank_transfer_enabled
     and (v_bank_name is null or v_bank_account_holder is null or v_bank_account_number is null) then
    raise exception 'bank_details_required' using errcode = '22023';
  end if;

  if (p_bank_transfer_enabled or p_cod_enabled) and p_shipping_fee_vnd is null then
    raise exception 'shipping_fee_required' using errcode = '22023';
  end if;

  if (v_bank_name is not null and char_length(v_bank_name) > 120)
     or (v_bank_account_holder is not null and char_length(v_bank_account_holder) > 120)
     or (v_bank_account_number is not null and char_length(v_bank_account_number) > 50)
     or (v_instructions is not null and char_length(v_instructions) > 1000) then
    raise exception 'invalid_bank_details' using errcode = '22023';
  end if;

  insert into public.store_settings (
    id,
    bank_transfer_enabled,
    cod_enabled,
    bank_name,
    bank_account_holder,
    bank_account_number,
    bank_transfer_instructions,
    shipping_fee_vnd,
    free_shipping_threshold_vnd,
    updated_by
  ) values (
    1,
    p_bank_transfer_enabled,
    p_cod_enabled,
    v_bank_name,
    v_bank_account_holder,
    v_bank_account_number,
    v_instructions,
    p_shipping_fee_vnd,
    p_free_shipping_threshold_vnd,
    auth.uid()
  )
  on conflict (id) do update
  set bank_transfer_enabled = excluded.bank_transfer_enabled,
      cod_enabled = excluded.cod_enabled,
      bank_name = excluded.bank_name,
      bank_account_holder = excluded.bank_account_holder,
      bank_account_number = excluded.bank_account_number,
      bank_transfer_instructions = excluded.bank_transfer_instructions,
      shipping_fee_vnd = excluded.shipping_fee_vnd,
      free_shipping_threshold_vnd = excluded.free_shipping_threshold_vnd,
      updated_by = excluded.updated_by
  returning * into v_settings;

  return to_jsonb(v_settings);
end;
$$;

-- -----------------------------------------------------------------------------
-- 9. Admin RPC — sales analytics
-- -----------------------------------------------------------------------------
-- Policy (documented in docs/DATABASE.md, pending business sign-off):
--   * Cohort: orders whose created_at falls on a date in [p_from, p_to] in
--     Asia/Ho_Chi_Minh (UTC+7).
--   * Qualifying order ("sale"): status <> 'cancelled' AND payment_status = 'paid'.
--   * order_count = number of qualifying orders (orders_placed = all orders).
--   * unique_buyers = distinct normalized phone among qualifying orders.
--   * units_sold = sum of order_items.quantity in qualifying orders.
--   * revenue_vnd = sum of orders.total_vnd in qualifying orders.
--   * daily buckets use the same order date; daily unique_buyers are not
--     additive across days.
create or replace function public.admin_get_analytics(
  p_from date,
  p_to date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_orders_placed bigint;
  v_orders_cancelled bigint;
  v_order_count bigint;
  v_unique_buyers bigint;
  v_units_sold bigint;
  v_revenue_vnd bigint;
  v_avg_order_value_vnd bigint;
  v_daily jsonb;
begin
  if not private.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'invalid_date_range' using errcode = '22023';
  end if;

  select
    count(*),
    count(*) filter (where o.status = 'cancelled'),
    count(*) filter (where o.status <> 'cancelled' and o.payment_status = 'paid'),
    count(distinct o.customer_phone_normalized)
      filter (where o.status <> 'cancelled' and o.payment_status = 'paid')
  into v_orders_placed, v_orders_cancelled, v_order_count, v_unique_buyers
  from public.orders as o
  where (o.created_at at time zone 'Asia/Ho_Chi_Minh')::date between p_from and p_to;

  select coalesce(sum(oi.quantity), 0)::bigint
  into v_units_sold
  from public.order_items as oi
  join public.orders as o on o.id = oi.order_id
  where o.status <> 'cancelled'
    and o.payment_status = 'paid'
    and (o.created_at at time zone 'Asia/Ho_Chi_Minh')::date between p_from and p_to;

  select coalesce(sum(o.total_vnd), 0)::bigint
  into v_revenue_vnd
  from public.orders as o
  where o.status <> 'cancelled'
    and o.payment_status = 'paid'
    and (o.created_at at time zone 'Asia/Ho_Chi_Minh')::date between p_from and p_to;

  if v_order_count > 0 then
    v_avg_order_value_vnd := round(v_revenue_vnd::numeric / v_order_count)::bigint;
  else
    v_avg_order_value_vnd := 0;
  end if;

  with qualifying as (
    select
      o.id,
      o.customer_phone_normalized,
      o.total_vnd,
      (o.created_at at time zone 'Asia/Ho_Chi_Minh')::date as order_day,
      (
        select coalesce(sum(oi.quantity), 0)::bigint
        from public.order_items as oi
        where oi.order_id = o.id
      ) as units
    from public.orders as o
    where o.status <> 'cancelled'
      and o.payment_status = 'paid'
      and (o.created_at at time zone 'Asia/Ho_Chi_Minh')::date between p_from and p_to
  ),
  daily as (
    select
      q.order_day,
      count(*) as order_count,
      count(distinct q.customer_phone_normalized) as unique_buyers,
      coalesce(sum(q.units), 0)::bigint as units_sold,
      coalesce(sum(q.total_vnd), 0)::bigint as revenue_vnd
    from qualifying as q
    group by q.order_day
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'date', to_char(d.order_day, 'YYYY-MM-DD'),
        'order_count', d.order_count,
        'unique_buyers', d.unique_buyers,
        'units_sold', d.units_sold,
        'revenue_vnd', d.revenue_vnd
      )
      order by d.order_day
    ),
    '[]'::jsonb
  )
  into v_daily
  from daily as d;

  return jsonb_build_object(
    'period', jsonb_build_object(
      'from', p_from,
      'to', p_to,
      'timezone', 'Asia/Ho_Chi_Minh'
    ),
    'orders_placed', v_orders_placed,
    'orders_cancelled', v_orders_cancelled,
    'order_count', v_order_count,
    'unique_buyers', v_unique_buyers,
    'units_sold', v_units_sold,
    'revenue_vnd', v_revenue_vnd,
    'average_order_value_vnd', v_avg_order_value_vnd,
    'daily', v_daily
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 10. Row Level Security
-- -----------------------------------------------------------------------------
alter table public.admin_users enable row level security;
alter table public.products enable row level security;
alter table public.product_variants enable row level security;
alter table public.store_settings enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.order_events enable row level security;

-- Admins may read their own allowlist row (used by the admin UI to confirm
-- access). There are no INSERT/UPDATE/DELETE policies on this table.
create policy admin_users_select_self
  on public.admin_users
  for select
  to authenticated
  using (user_id = (select auth.uid()));

-- Public catalogue: anyone reads active products; admins also see inactive.
create policy products_select_visible
  on public.products
  for select
  to anon, authenticated
  using (is_active or (select private.is_admin()));

-- Public variants: active variants of active products; admins see all.
create policy product_variants_select_visible
  on public.product_variants
  for select
  to anon, authenticated
  using (
    (select private.is_admin())
    or (
      is_active
      and exists (
        select 1
        from public.products as p
        where p.id = product_variants.product_id
          and p.is_active
      )
    )
  );

-- Storefront configuration (bank details, fees) is intentionally public.
create policy store_settings_select_public
  on public.store_settings
  for select
  to anon, authenticated
  using (true);

-- Customers can read only their own orders. Guests (anon) cannot read orders
-- at all; the create_order RPC response is their one-time confirmation.
create policy orders_select_own_or_admin
  on public.orders
  for select
  to authenticated
  using (
    customer_id = (select auth.uid())
    or (select private.is_admin())
  );

-- Line items follow the visibility of their parent order.
create policy order_items_select_own_or_admin
  on public.order_items
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.orders as o
      where o.id = order_items.order_id
        and (
          o.customer_id = (select auth.uid())
          or (select private.is_admin())
        )
    )
  );

-- Audit trail is admin-only.
create policy order_events_select_admin
  on public.order_events
  for select
  to authenticated
  using ((select private.is_admin()));

-- No INSERT/UPDATE/DELETE policies exist for anon or authenticated on ANY
-- table. With RLS enabled, default-deny applies to those operations.

-- -----------------------------------------------------------------------------
-- 11. Privileges (defence in depth on top of RLS)
-- -----------------------------------------------------------------------------
-- Revoke everything from browser roles first, then grant only what is needed.
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

-- Public storefront reads.
grant select on public.products, public.product_variants, public.store_settings
  to anon, authenticated;

-- Signed-in reads (still filtered by RLS).
grant select on public.orders, public.order_items, public.order_events, public.admin_users
  to authenticated;

-- Internal helpers: only is_admin() is executable by browser roles because
-- RLS policies call it. Everything else in private is owner-only.
revoke all on function private.normalize_phone(text) from public, anon, authenticated;
revoke all on function private.set_updated_at() from public, anon, authenticated;
revoke all on function private.generate_order_code() from public, anon, authenticated;
revoke all on function private.is_admin() from public, anon, authenticated;
grant execute on function private.is_admin() to anon, authenticated;

-- Customer RPC: callable by guests and signed-in users.
revoke all on function public.create_order(text, text, text, text, jsonb, text)
  from public, anon, authenticated;
grant execute on function public.create_order(text, text, text, text, jsonb, text)
  to anon, authenticated;

-- Admin RPCs: callable by signed-in users only; each function re-checks
-- private.is_admin() and raises not_authorized otherwise.
revoke all on function public.admin_save_product(uuid, text, text, text, text, boolean)
  from public, anon, authenticated;
grant execute on function public.admin_save_product(uuid, text, text, text, text, boolean)
  to authenticated;

revoke all on function public.admin_save_variant(uuid, uuid, text, text, text, bigint, boolean, integer)
  from public, anon, authenticated;
grant execute on function public.admin_save_variant(uuid, uuid, text, text, text, bigint, boolean, integer)
  to authenticated;

revoke all on function public.admin_update_order_status(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_update_order_status(uuid, text, text)
  to authenticated;

revoke all on function public.admin_update_payment_status(uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.admin_update_payment_status(uuid, text, text, text)
  to authenticated;

revoke all on function public.admin_update_store_settings(boolean, boolean, text, text, text, text, bigint, bigint)
  from public, anon, authenticated;
grant execute on function public.admin_update_store_settings(boolean, boolean, text, text, text, text, bigint, bigint)
  to authenticated;

revoke all on function public.admin_get_analytics(date, date)
  from public, anon, authenticated;
grant execute on function public.admin_get_analytics(date, date)
  to authenticated;

-- -----------------------------------------------------------------------------
-- 12. Documentation comments
-- -----------------------------------------------------------------------------
comment on table public.products is
  'Parent catalogue. GREEN SHELL is one product; Chanh/Sa/Que are rows in product_variants.';
comment on table public.product_variants is
  'Flavour variants with current unit_price_vnd. Never hard-delete a variant that has orders; deactivate it.';
comment on table public.orders is
  'Orders. Authoritative prices are stored in order_items and totals in orders; payment/status changes are admin-RPC only.';
comment on column public.orders.customer_phone_normalized is
  'Digits-only normalized phone (+84/0084 -> 0) generated by private.normalize_phone; used for unique-buyer analytics.';
comment on column public.orders.delivery_due_at is
  'Reserved for the two-day delivery SLA; start rule/calendar policy is not yet confirmed, so it is not auto-filled.';
comment on table public.order_items is
  'Immutable historical snapshot: product_name, variant_name, unit_price_vnd are copied at order creation.';
comment on table public.order_events is
  'Admin-only audit log for order creation, status changes and payment verification changes.';
comment on function public.admin_get_analytics(date, date) is
  'Admin-only sales metrics. Qualifying order = not cancelled AND paid; dates use Asia/Ho_Chi_Minh.';
comment on function public.create_order(text, text, text, text, jsonb, text) is
  'Customer order RPC: prices, shipping fee and totals are computed server-side; snapshots variant names and prices.';

commit;



