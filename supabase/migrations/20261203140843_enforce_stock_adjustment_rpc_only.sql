revoke update on table public.products from authenticated;
grant update (name, slug, description, price, compare_at_price, category, image_url, images, videos, tags, is_active, updated_at)
  on table public.products to authenticated;
