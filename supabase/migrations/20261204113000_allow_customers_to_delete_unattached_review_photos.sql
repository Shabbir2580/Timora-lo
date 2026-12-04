-- Permit customers to remove only their own review-photo uploads when no
-- review currently references the object. Deletion still goes through Storage API.
drop policy if exists "Customers delete unattached own product review photos" on storage.objects;

create policy "Customers delete unattached own product review photos"
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'product-review-photos'
  and owner_id = (select auth.uid())::text
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and not exists (
    select 1
    from public.product_reviews r
    where r.image_urls @> array[storage.objects.name]::text[]
  )
);
