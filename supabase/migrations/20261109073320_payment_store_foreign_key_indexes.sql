create index if not exists payment_store_products_created_by_idx on public.payment_store_products (created_by);
create index if not exists payment_store_products_updated_by_idx on public.payment_store_products (updated_by);
create index if not exists payment_store_promotions_created_by_idx on public.payment_store_promotions (created_by);
create index if not exists payment_store_promotions_updated_by_idx on public.payment_store_promotions (updated_by);
create index if not exists payment_store_transactions_product_idx on public.payment_store_transactions (product_id);
