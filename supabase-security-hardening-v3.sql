-- SVARA SECURITY HARDENING V3
-- Run this once in Supabase Dashboard > SQL Editor.
-- Purpose: partners can create/read only their own orders; owner/team retain
-- operational access. Guest browsing remains available, but checkout requires
-- an approved authenticated partner.

alter table public.orders
  add column if not exists created_by uuid references auth.users(id) on delete set null,
  add column if not exists assigned_to uuid references auth.users(id) on delete set null;

create index if not exists orders_created_by_idx on public.orders(created_by, created_at desc);
create index if not exists orders_assigned_to_idx on public.orders(assigned_to, updated_at desc);

-- SECURITY DEFINER prevents policy recursion while checking the current user's role.
create or replace function public.svara_is_internal_user()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.user_profiles
    where id = auth.uid()
      and role in ('owner', 'team')
      and active = true
  );
$$;

create or replace function public.svara_is_approved_partner()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.user_profiles
    where id = auth.uid()
      and role = 'partner'
      and active = true
      and approval_status = 'approved'
  );
$$;

revoke all on function public.svara_is_internal_user() from public;
revoke all on function public.svara_is_approved_partner() from public;
grant execute on function public.svara_is_internal_user() to authenticated;
grant execute on function public.svara_is_approved_partner() to authenticated;

-- Remove the original public write/read permissions before adding scoped rules.
drop policy if exists "public can create orders" on public.orders;
drop policy if exists "staff can read orders" on public.orders;
drop policy if exists "staff can manage orders" on public.orders;
drop policy if exists "partner reads own orders" on public.orders;
drop policy if exists "partner creates own orders" on public.orders;
drop policy if exists "internal staff manage orders" on public.orders;

create policy "partner reads own orders" on public.orders
for select to authenticated
using (created_by = auth.uid());

create policy "partner creates own orders" on public.orders
for insert to authenticated
with check (
  public.svara_is_approved_partner()
  and created_by = auth.uid()
);

create policy "internal staff manage orders" on public.orders
for all to authenticated
using (public.svara_is_internal_user())
with check (public.svara_is_internal_user());

drop policy if exists "public can create order items" on public.order_items;
drop policy if exists "staff can read order items" on public.order_items;
drop policy if exists "staff can manage order items" on public.order_items;
drop policy if exists "partner reads own order items" on public.order_items;
drop policy if exists "partner creates own order items" on public.order_items;
drop policy if exists "internal staff manage order items" on public.order_items;

create policy "partner reads own order items" on public.order_items
for select to authenticated
using (
  exists (
    select 1 from public.orders o
    where o.id = order_id and o.created_by = auth.uid()
  )
);

create policy "partner creates own order items" on public.order_items
for insert to authenticated
with check (
  public.svara_is_approved_partner()
  and exists (
    select 1 from public.orders o
    where o.id = order_id and o.created_by = auth.uid()
  )
);

create policy "internal staff manage order items" on public.order_items
for all to authenticated
using (public.svara_is_internal_user())
with check (public.svara_is_internal_user());

-- Record security-sensitive operational actions. The application will use this
-- table in the next update for price, stock, refund and role change auditing.
create table if not exists public.security_audit_log (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  entity_type text not null,
  entity_id text,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table public.security_audit_log enable row level security;
drop policy if exists "owners read security audit" on public.security_audit_log;
create policy "owners read security audit" on public.security_audit_log
for select to authenticated
using (
  exists (
    select 1 from public.user_profiles p
    where p.id = auth.uid() and p.role = 'owner' and p.active = true
  )
);

-- Verification (run after the migration):
-- select column_name from information_schema.columns
-- where table_schema='public' and table_name='orders' and column_name='created_by';
