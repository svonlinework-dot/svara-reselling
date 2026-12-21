-- SVARA: secure partner applications and owner approval.
-- Run once in Supabase SQL Editor after the existing role migrations.

alter table public.user_profiles
  add column if not exists partner_type text check (partner_type in ('reseller', 'wholesale')),
  add column if not exists approval_status text not null default 'pending'
    check (approval_status in ('pending', 'approved', 'rejected', 'suspended')),
  add column if not exists requested_at timestamptz not null default now(),
  add column if not exists approved_at timestamptz,
  add column if not exists approved_by uuid references auth.users(id);

-- Existing internal accounts remain active. Existing active partner accounts are
-- preserved as approved; new sign-ups are pending until the owner reviews them.
update public.user_profiles
set approval_status = 'approved', active = true
where role in ('owner', 'team');

update public.user_profiles
set partner_type = coalesce(partner_type, 'reseller'),
    approval_status = case when active then 'approved' else 'pending' end
where role = 'partner';

create or replace function public.assign_svara_role_on_signup()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  assigned_role text := 'partner';
  assigned_active boolean := false;
  requested_type text := case
    when new.raw_user_meta_data ->> 'partner_type' in ('reseller', 'wholesale')
      then new.raw_user_meta_data ->> 'partner_type'
    else 'reseller'
  end;
begin
  select role, active into assigned_role, assigned_active
  from public.svara_role_allowlist
  where lower(email) = lower(new.email) limit 1;

  insert into public.user_profiles
    (id, full_name, role, active, partner_type, approval_status, requested_at)
  values
    (new.id, coalesce(new.raw_user_meta_data ->> 'full_name', ''),
     coalesce(assigned_role, 'partner'),
     case when coalesce(assigned_role, 'partner') = 'partner' then false else coalesce(assigned_active, true) end,
     case when coalesce(assigned_role, 'partner') = 'partner' then requested_type else null end,
     case when coalesce(assigned_role, 'partner') = 'partner' then 'pending' else 'approved' end,
     now())
  on conflict (id) do update set
    full_name = excluded.full_name,
    role = excluded.role,
    active = excluded.active,
    partner_type = excluded.partner_type,
    approval_status = excluded.approval_status,
    updated_at = now();
  return new;
end;
$$;

create or replace function public.review_svara_partner(
  p_user_id uuid, p_decision text, p_partner_type text default null
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (
    select 1 from public.user_profiles
    where id = auth.uid() and role = 'owner' and active = true
  ) then raise exception 'Only the owner can review partner applications'; end if;
  if p_decision not in ('approved', 'rejected', 'suspended') then
    raise exception 'Invalid review decision'; end if;
  if p_partner_type is not null and p_partner_type not in ('reseller', 'wholesale') then
    raise exception 'Invalid partner type'; end if;

  update public.user_profiles
  set approval_status = p_decision,
      active = (p_decision = 'approved'),
      partner_type = coalesce(p_partner_type, partner_type),
      approved_at = case when p_decision = 'approved' then now() else approved_at end,
      approved_by = auth.uid(), updated_at = now()
  where id = p_user_id and role = 'partner';
end;
$$;

revoke all on function public.review_svara_partner(uuid, text, text) from public;
grant execute on function public.review_svara_partner(uuid, text, text) to authenticated;
