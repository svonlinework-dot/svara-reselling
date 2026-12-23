-- SVARA COMMUNICATION CENTRE V8
-- Run after the earlier Svara migrations.
-- Records operational WhatsApp/SMS/email communication history. The app only
-- prepares messages; external WhatsApp delivery is still confirmed by a person.

create table if not exists public.order_communications (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  created_by uuid not null references auth.users(id) on delete restrict,
  channel text not null default 'whatsapp' check (channel in ('whatsapp','sms','email')),
  template_key text,
  recipient text not null,
  message text not null,
  status text not null default 'prepared' check (status in ('prepared','sent','failed')),
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists order_communications_order_idx
  on public.order_communications(order_id, created_at desc);

alter table public.order_communications enable row level security;

drop policy if exists "internal team manage order communications" on public.order_communications;
create policy "internal team manage order communications" on public.order_communications
for all to authenticated
using (public.svara_is_internal_user())
with check (public.svara_is_internal_user() and created_by = auth.uid());

-- Partners may never read another reseller's messages or internal notes.
-- Add a partner-facing notification table later if customer delivery receipts are required.

do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='order_communications') then
    alter publication supabase_realtime add table public.order_communications;
  end if;
end $$;
