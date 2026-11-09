alter table public.payment_store_transactions alter column provider set default 'aba_payway';
comment on column public.payment_store_transactions.provider is 'Payment provider identifier. New App Store checkouts use aba_payway.';
