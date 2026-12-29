-- Store the common design code shared by the five colour-specific product rows.
alter table public.products add column if not exists set_code text;
create index if not exists products_set_code_idx on public.products(set_code);
