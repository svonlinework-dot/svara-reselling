-- SVARA CATALOGUE SECURITY V4
-- Run after supabase-security-hardening-v3.sql.
-- It prevents public/reseller users from fetching wholesale prices, cost data,
-- or exact inventory. The app reads the safe RPC below instead of raw tables.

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
    where id = auth.uid()
      and role = 'partner'
      and active = true
      and approval_status = 'approved'
      and partner_type = 'wholesale'
  );
begin
  return coalesce((
    select jsonb_agg(row_payload order by p.created_at desc)
    from public.products p
    cross join lateral (
      select jsonb_strip_nulls(jsonb_build_object(
        'id', p.id,
        'code', p.code,
        'name', p.name,
        'category', p.category,
        'fabric', p.fabric,
        'colour', p.colour,
        'description', p.description,
        'active', p.active,
        'wholesale_min_qty', p.wholesale_min_qty,
        -- Only the appropriate price is returned for a non-internal viewer.
        'reseller_price', case when v_internal or not v_wholesale then p.reseller_price end,
        'wholesale_price', case when v_internal or v_wholesale then p.wholesale_price end,
        'reference_cost', case when v_internal then p.reference_cost end,
        'reseller_margin_pct', case when v_internal then p.reseller_margin_pct end,
        'wholesale_margin_pct', case when v_internal then p.wholesale_margin_pct end,
        -- Catalogue users receive only availability, never exact quantities.
        'in_stock', exists (
          select 1 from public.stock s
          where s.product_id = p.id and (s.quantity - s.reserved_quantity) > 0
        ),
        'product_images', coalesce((
          select jsonb_agg(jsonb_build_object(
            'image_url', i.image_url,
            'view_name', i.view_name,
            'sort_order', i.sort_order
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

-- Staff keep raw catalogue and stock access. Everyone else must use the safe RPC.
drop policy if exists "public can read active products" on public.products;
drop policy if exists "public can read product images" on public.product_images;
drop policy if exists "public can read stock" on public.stock;
drop policy if exists "internal staff read products" on public.products;
drop policy if exists "internal staff read product images" on public.product_images;
drop policy if exists "internal staff read stock" on public.stock;

create policy "internal staff read products" on public.products
for select to authenticated using (public.svara_is_internal_user());

create policy "internal staff read product images" on public.product_images
for select to authenticated using (public.svara_is_internal_user());

create policy "internal staff read stock" on public.stock
for select to authenticated using (public.svara_is_internal_user());

-- Verification: as a reseller, `select * from products` must return no rows.
-- The catalogue continues to load through `select public.svara_catalogue();`.
