-- SVARA RESELLER CUSTOMER BOOK V9
-- Run after the earlier Svara migrations.
-- Each approved reseller manages only their own customer delivery details.

create table if not exists public.reseller_customers (
  id uuid primary key default gen_random_uuid(),
  reseller_id uuid not null references auth.users(id) on delete cascade,
  full_name text not null check (char_length(trim(full_name)) between 2 and 120),
  phone text not null check (char_length(trim(phone)) between 8 and 24),
  address_line text,
  city text,
  state text,
  pincode text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(reseller_id, phone)
);

create index if not exists reseller_customers_owner_idx
  on public.reseller_customers(reseller_id, updated_at desc);

alter table public.reseller_customers enable row level security;

drop policy if exists "reseller manages own customers" on public.reseller_customers;
create policy "reseller manages own customers" on public.reseller_customers
for all to authenticated
using (reseller_id = auth.uid() and public.svara_is_approved_partner())
with check (reseller_id = auth.uid() and public.svara_is_approved_partner());

-- Internal staff do not receive this table: reseller customers remain private.

do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='reseller_customers') then
    alter publication supabase_realtime add table public.reseller_customers;
  end if;
end $$;
