-- SVARA OPERATIONS V6
-- Run after the previous Svara migrations.
-- Adds internal team tasks and secure UPI payment-reference review.

create table if not exists public.order_tasks (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  title text not null check (char_length(trim(title)) between 2 and 140),
  task_type text not null default 'general' check (task_type in ('availability','billing','packing','dispatch','support','general')),
  status text not null default 'todo' check (status in ('todo','in_progress','done','cancelled')),
  assigned_to uuid references auth.users(id) on delete set null,
  created_by uuid not null references auth.users(id) on delete restrict,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists order_tasks_order_idx on public.order_tasks(order_id, status, created_at desc);
create index if not exists order_tasks_assignee_idx on public.order_tasks(assigned_to, status, updated_at desc);

create table if not exists public.order_payment_proofs (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  submitted_by uuid not null references auth.users(id) on delete restrict,
  amount numeric(12,2) not null check (amount > 0),
  reference text not null check (char_length(trim(reference)) between 3 and 100),
  payment_method text not null default 'upi' check (payment_method in ('upi','bank_transfer','other')),
  note text,
  status text not null default 'submitted' check (status in ('submitted','verified','rejected')),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists order_payment_proofs_order_idx on public.order_payment_proofs(order_id, status, created_at desc);

alter table public.order_tasks enable row level security;
alter table public.order_payment_proofs enable row level security;

drop policy if exists "internal team manage tasks" on public.order_tasks;
create policy "internal team manage tasks" on public.order_tasks
for all to authenticated
using (public.svara_is_internal_user())
with check (public.svara_is_internal_user());

drop policy if exists "partner reads own payment proofs" on public.order_payment_proofs;
create policy "partner reads own payment proofs" on public.order_payment_proofs
for select to authenticated
using (submitted_by = auth.uid());

drop policy if exists "partner submits own payment proofs" on public.order_payment_proofs;
create policy "partner submits own payment proofs" on public.order_payment_proofs
for insert to authenticated
with check (
  public.svara_is_approved_partner()
  and submitted_by = auth.uid()
  and exists (select 1 from public.orders o where o.id = order_id and o.created_by = auth.uid())
);

drop policy if exists "internal team manage payment proofs" on public.order_payment_proofs;
create policy "internal team manage payment proofs" on public.order_payment_proofs
for all to authenticated
using (public.svara_is_internal_user())
with check (public.svara_is_internal_user());

-- Keep the status on the order in sync when an internal teammate verifies a proof.
create or replace function public.review_svara_payment_proof(
  p_proof_id uuid,
  p_decision text,
  p_note text default null
) returns void language plpgsql security definer set search_path = public as $$
declare
  v_order_id uuid;
begin
  if not public.svara_is_internal_user() then
    raise exception 'Only the Svara owner or team can verify a payment';
  end if;
  if p_decision not in ('verified', 'rejected') then
    raise exception 'Invalid payment review decision';
  end if;
  update public.order_payment_proofs
  set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(),
      review_note = nullif(trim(coalesce(p_note, '')), ''), updated_at = now()
  where id = p_proof_id
  returning order_id into v_order_id;
  if v_order_id is null then raise exception 'Payment proof not found'; end if;
  if p_decision = 'verified' then
    update public.orders set payment_status = 'verified', updated_at = now() where id = v_order_id;
  end if;
end;
$$;
revoke all on function public.review_svara_payment_proof(uuid, text, text) from public;
grant execute on function public.review_svara_payment_proof(uuid, text, text) to authenticated;

-- Realtime makes task and payment queues refresh instantly for the team.
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='order_tasks') then
    alter publication supabase_realtime add table public.order_tasks;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='order_payment_proofs') then
    alter publication supabase_realtime add table public.order_payment_proofs;
  end if;
end $$;
