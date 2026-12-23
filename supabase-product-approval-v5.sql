-- SVARA PRODUCT APPROVAL V5
-- Run after the earlier Svara security migrations.
-- Teammates create/edit their own drafts; only owners publish a product.

alter table public.products
  add column if not exists catalogue_status text not null default 'published'
    check (catalogue_status in ('draft', 'review', 'published', 'archived')),
  add column if not exists created_by uuid references auth.users(id) on delete set null,
  add column if not exists reviewed_by uuid references auth.users(id) on delete set null,
  add column if not exists reviewed_at timestamptz,
  add column if not exists review_note text;

update public.products
set catalogue_status = case when active then 'published' else 'archived' end
where catalogue_status is null or catalogue_status = 'published';

create index if not exists products_catalogue_status_idx
  on public.products(catalogue_status, created_at desc);

create or replace function public.svara_is_owner_user()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.user_profiles
    where id = auth.uid() and role = 'owner' and active = true
  );
$$;
revoke all on function public.svara_is_owner_user() from public;
grant execute on function public.svara_is_owner_user() to authenticated;

-- Owner-only publish/reject/review action. Teammates cannot set these states.
create or replace function public.review_svara_product(
  p_product_id uuid,
  p_decision text,
  p_note text default null
) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.svara_is_owner_user() then
    raise exception 'Only the owner can review a product';
  end if;
  if p_decision not in ('published', 'draft', 'archived') then
    raise exception 'Invalid product review decision';
  end if;
  update public.products
  set catalogue_status = p_decision,
      active = (p_decision = 'published'),
      review_note = nullif(trim(coalesce(p_note, '')), ''),
      reviewed_by = auth.uid(), reviewed_at = now(), updated_at = now()
  where id = p_product_id;
end;
$$;
revoke all on function public.review_svara_product(uuid, text, text) from public;
grant execute on function public.review_svara_product(uuid, text, text) to authenticated;

-- Replace broad staff write access with owner and teammate-specific rules.
drop policy if exists "staff can manage products" on public.products;
drop policy if exists "owner manages products" on public.products;
drop policy if exists "teammates manage their drafts" on public.products;

create policy "owner manages products" on public.products
for all to authenticated
using (public.svara_is_owner_user())
with check (public.svara_is_owner_user());

create policy "teammates manage their drafts" on public.products
for all to authenticated
using (
  public.svara_is_internal_user()
  and not public.svara_is_owner_user()
  and created_by = auth.uid()
)
with check (
  public.svara_is_internal_user()
  and not public.svara_is_owner_user()
  and created_by = auth.uid()
  and catalogue_status in ('draft', 'review')
  and active = false
);

-- Existing products are owner-managed until an owner assigns/reviews them.
-- Teammates create new items as drafts; owners can publish in the app review queue.

-- Keep the secure catalogue API, while giving internal users the review fields
-- they need for the owner review queue. Partners never receive these fields.
create or replace function public.svara_catalogue()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_internal boolean := public.svara_is_internal_user();
  v_wholesale boolean := exists (
    select 1 from public.user_profiles
    where id = auth.uid() and role = 'partner' and active = true
      and approval_status = 'approved' and partner_type = 'wholesale'
  );
begin
  return coalesce((
    select jsonb_agg(row_payload order by p.created_at desc)
    from public.products p
    cross join lateral (
      select jsonb_strip_nulls(jsonb_build_object(
        'id', p.id, 'code', p.code, 'name', p.name,
        'category', p.category, 'fabric', p.fabric, 'colour', p.colour,
        'description', p.description, 'active', p.active,
        'wholesale_min_qty', p.wholesale_min_qty,
        'reseller_price', case when v_internal or not v_wholesale then p.reseller_price end,
        'wholesale_price', case when v_internal or v_wholesale then p.wholesale_price end,
        'reference_cost', case when v_internal then p.reference_cost end,
        'reseller_margin_pct', case when v_internal then p.reseller_margin_pct end,
        'wholesale_margin_pct', case when v_internal then p.wholesale_margin_pct end,
        'catalogue_status', case when v_internal then p.catalogue_status end,
        'created_by', case when v_internal then p.created_by end,
        'review_note', case when v_internal then p.review_note end,
        'reviewed_at', case when v_internal then p.reviewed_at end,
        'in_stock', exists (
          select 1 from public.stock s
          where s.product_id = p.id and (s.quantity - s.reserved_quantity) > 0
        ),
        'product_images', coalesce((
          select jsonb_agg(jsonb_build_object(
            'image_url', i.image_url, 'view_name', i.view_name, 'sort_order', i.sort_order
          ) order by i.sort_order)
          from public.product_images i where i.product_id = p.id
        ), '[]'::jsonb)
      )) as row_payload
    ) payload
    where p.active = true or v_internal
  ), '[]'::jsonb);
end;
$$;

revoke all on function public.svara_catalogue() from public;
grant execute on function public.svara_catalogue() to anon, authenticated;
