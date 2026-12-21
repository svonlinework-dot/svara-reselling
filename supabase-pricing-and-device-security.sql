-- SVARA: run once in the Supabase SQL Editor.
-- It adds saved product pricing controls and secure one-device enforcement
-- for reseller / wholesale accounts. Owners and teammates are not restricted.

alter table public.products
  add column if not exists reference_cost numeric not null default 0,
  add column if not exists reseller_margin_pct numeric not null default 15,
  add column if not exists wholesale_margin_pct numeric not null default 8;

create table if not exists public.svara_partner_devices (
  user_id uuid primary key references auth.users(id) on delete cascade,
  device_id text not null,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);

alter table public.svara_partner_devices enable row level security;

-- Browser clients cannot read or overwrite device bindings directly.
revoke all on table public.svara_partner_devices from anon, authenticated;

create table if not exists public.product_wishlists (
  user_id uuid not null references auth.users(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, product_id)
);

alter table public.product_wishlists enable row level security;

drop policy if exists "wishlist: read own" on public.product_wishlists;
create policy "wishlist: read own" on public.product_wishlists
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "wishlist: add own" on public.product_wishlists;
create policy "wishlist: add own" on public.product_wishlists
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "wishlist: remove own" on public.product_wishlists;
create policy "wishlist: remove own" on public.product_wishlists
  for delete to authenticated using (user_id = auth.uid());

create or replace function public.bind_svara_partner_device(p_device_id text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text;
  v_existing text;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required';
  end if;
  if length(trim(coalesce(p_device_id, ''))) < 20 then
    raise exception 'Invalid device identifier';
  end if;

  select role into v_role from public.user_profiles where id = auth.uid();
  if v_role in ('owner', 'team') then
    return jsonb_build_object('ok', true, 'restricted', false);
  end if;

  select device_id into v_existing
  from public.svara_partner_devices where user_id = auth.uid() for update;

  if v_existing is null then
    insert into public.svara_partner_devices (user_id, device_id)
    values (auth.uid(), p_device_id);
    return jsonb_build_object('ok', true, 'restricted', true, 'new_binding', true);
  end if;

  if v_existing <> p_device_id then
    raise exception 'This partner account is already active on another device. Ask Svara support to reset the device.';
  end if;

  update public.svara_partner_devices set last_seen_at = now() where user_id = auth.uid();
  return jsonb_build_object('ok', true, 'restricted', true);
end;
$$;

revoke all on function public.bind_svara_partner_device(text) from public;
grant execute on function public.bind_svara_partner_device(text) to authenticated;

-- Owner-only reset helper. Resetting a partner removes only their device binding,
-- not their account or orders. Call from SQL editor when required:
-- delete from public.svara_partner_devices where user_id = '<partner UUID>';
