-- Bind review photo attachments to real objects uploaded by the authenticated
-- customer. A valid-looking path alone is not proof of ownership or upload.
create or replace function public.attach_product_review_photos(
  p_product_id uuid,
  p_image_urls text[]
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_path text;
  v_review_id uuid;
  v_photo_count integer := cardinality(coalesce(p_image_urls, array[]::text[]));
  v_distinct_count integer;
  v_metadata jsonb;
begin
  if v_user_id is null then
    raise exception 'authentication required';
  end if;

  if p_product_id is null or p_image_urls is null
     or v_photo_count < 1 or v_photo_count > 4 then
    raise exception 'A review must include between one and four photos.';
  end if;

  select count(distinct path)
    into v_distinct_count
    from unnest(p_image_urls) as paths(path);

  if v_distinct_count <> v_photo_count then
    raise exception 'Duplicate review photo paths are not allowed.';
  end if;

  select r.id
    into v_review_id
    from public.product_reviews r
   where r.product_id = p_product_id
     and r.customer_id = v_user_id
     and r.status = 'pending'
   order by r.created_at desc, r.id desc
   limit 1
   for update;

  if v_review_id is null then
    raise exception 'Submit your review before attaching photos.';
  end if;

  foreach v_path in array p_image_urls loop
    if length(v_path) > 500
       or v_path !~ ('^' || v_user_id::text || '/[^/]+[.](jpg|jpeg|png|webp)$') then
      raise exception 'Invalid review photo path.';
    end if;

    select o.metadata
      into v_metadata
      from storage.objects o
     where o.bucket_id = 'product-review-photos'
       and o.name = v_path
       and o.owner_id = v_user_id::text;

    if not found then
      raise exception 'A review photo is missing or was not uploaded by your account.';
    end if;

    if coalesce(v_metadata->>'mimetype', '') not in ('image/jpeg','image/png','image/webp')
       or coalesce((v_metadata->>'size')::bigint, 0) < 1
       or (v_metadata->>'size')::bigint > 5242880 then
      raise exception 'Review photos must be JPG, PNG or WebP and no larger than 5 MB.';
    end if;

    if exists (
      select 1
        from public.product_reviews other_review
       where other_review.id <> v_review_id
         and other_review.image_urls @> array[v_path]::text[]
    ) then
      raise exception 'A photo is already attached to another review.';
    end if;
  end loop;

  update public.product_reviews
     set image_urls = p_image_urls,
         updated_at = now()
   where id = v_review_id;

  return jsonb_build_object(
    'success', true,
    'review_id', v_review_id,
    'photo_count', v_photo_count
  );
end
$function$;

revoke all on function public.attach_product_review_photos(uuid, text[]) from public, anon;
grant execute on function public.attach_product_review_photos(uuid, text[]) to authenticated;
