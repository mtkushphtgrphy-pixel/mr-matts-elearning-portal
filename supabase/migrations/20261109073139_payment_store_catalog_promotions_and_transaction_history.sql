create table if not exists public.payment_store_products (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 2 and 100),
  description text not null default '',
  icon text not null default '✨',
  artwork_url text,
  xp_amount bigint not null default 0 check (xp_amount >= 0),
  helix_amount bigint not null default 0 check (helix_amount >= 0),
  price_amount numeric(12,2) not null check (price_amount > 0),
  currency text not null default 'USD' check (currency in ('USD','KHR')),
  display_order integer not null default 0,
  is_published boolean not null default false,
  is_featured boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_store_product_has_value check (xp_amount > 0 or helix_amount > 0)
);

create index if not exists payment_store_products_published_order_idx
  on public.payment_store_products (is_published, display_order, created_at desc);

create table if not exists public.payment_store_promotions (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.payment_store_products(id) on delete cascade,
  discounted_price numeric(12,2) not null check (discounted_price > 0),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  max_total_purchases integer check (max_total_purchases is null or max_total_purchases > 0),
  max_purchases_per_student integer check (max_purchases_per_student is null or max_purchases_per_student > 0),
  badge_text text not null default 'LIMITED TIME OFFER' check (length(btrim(badge_text)) between 1 and 40),
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_store_promotion_window check (ends_at > starts_at)
);

create index if not exists payment_store_promotions_product_window_idx
  on public.payment_store_promotions (product_id, is_active, starts_at, ends_at);

create table if not exists public.payment_store_transactions (
  id uuid primary key default gen_random_uuid(),
  student_id uuid references public.profiles(id) on delete set null,
  product_id uuid references public.payment_store_products(id) on delete set null,
  product_name_snapshot text not null,
  amount numeric(12,2) not null check (amount > 0),
  currency text not null check (currency in ('USD','KHR')),
  xp_amount bigint not null default 0 check (xp_amount >= 0),
  helix_amount bigint not null default 0 check (helix_amount >= 0),
  status text not null default 'pending' check (status in ('pending','paid','failed','expired','cancelled')),
  provider text not null default 'bakong',
  provider_reference text,
  transaction_md5 text,
  checkout_expires_at timestamptz,
  paid_at timestamptz,
  failure_reason text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists payment_store_transactions_created_idx
  on public.payment_store_transactions (created_at desc);
create index if not exists payment_store_transactions_status_idx
  on public.payment_store_transactions (status, created_at desc);
create index if not exists payment_store_transactions_student_idx
  on public.payment_store_transactions (student_id, created_at desc);

alter table public.payment_store_products enable row level security;
alter table public.payment_store_promotions enable row level security;
alter table public.payment_store_transactions enable row level security;

drop policy if exists "payment store products read published or teacher" on public.payment_store_products;
create policy "payment store products read published or teacher"
  on public.payment_store_products for select to authenticated
  using (is_published or (select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store products teacher insert" on public.payment_store_products;
create policy "payment store products teacher insert"
  on public.payment_store_products for insert to authenticated
  with check ((select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store products teacher update" on public.payment_store_products;
create policy "payment store products teacher update"
  on public.payment_store_products for update to authenticated
  using ((select public.current_user_role()) = 'teacher'::public.user_role)
  with check ((select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store products teacher delete" on public.payment_store_products;
create policy "payment store products teacher delete"
  on public.payment_store_products for delete to authenticated
  using ((select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store promotions read active or teacher" on public.payment_store_promotions;
create policy "payment store promotions read active or teacher"
  on public.payment_store_promotions for select to authenticated
  using (
    (is_active and starts_at <= now() and ends_at > now())
    or (select public.current_user_role()) = 'teacher'::public.user_role
  );

drop policy if exists "payment store promotions teacher insert" on public.payment_store_promotions;
create policy "payment store promotions teacher insert"
  on public.payment_store_promotions for insert to authenticated
  with check ((select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store promotions teacher update" on public.payment_store_promotions;
create policy "payment store promotions teacher update"
  on public.payment_store_promotions for update to authenticated
  using ((select public.current_user_role()) = 'teacher'::public.user_role)
  with check ((select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store promotions teacher delete" on public.payment_store_promotions;
create policy "payment store promotions teacher delete"
  on public.payment_store_promotions for delete to authenticated
  using ((select public.current_user_role()) = 'teacher'::public.user_role);

drop policy if exists "payment store transactions teacher read" on public.payment_store_transactions;
create policy "payment store transactions teacher read"
  on public.payment_store_transactions for select to authenticated
  using ((select public.current_user_role()) = 'teacher'::public.user_role);

revoke all on public.payment_store_products from anon, authenticated;
revoke all on public.payment_store_promotions from anon, authenticated;
revoke all on public.payment_store_transactions from anon, authenticated;
grant select, insert, update, delete on public.payment_store_products to authenticated;
grant select, insert, update, delete on public.payment_store_promotions to authenticated;
grant select on public.payment_store_transactions to authenticated;
