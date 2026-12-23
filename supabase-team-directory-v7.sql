-- SVARA TEAM DIRECTORY V7
-- Run after Operations V6. Lets internal accounts select active teammates by name
-- without exposing partner/customer information.

create or replace function public.svara_team_directory()
returns table(id uuid, full_name text, role text)
language sql
stable
security definer
set search_path = public
as $$
  select p.id, p.full_name, p.role
  from public.user_profiles p
  where p.active = true and p.role in ('owner', 'team')
    and public.svara_is_internal_user()
  order by case when p.role = 'owner' then 0 else 1 end, p.full_name;
$$;

revoke all on function public.svara_team_directory() from public;
grant execute on function public.svara_team_directory() to authenticated;
