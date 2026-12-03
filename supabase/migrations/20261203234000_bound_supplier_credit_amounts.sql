alter table public.inventory_adjustments
  add constraint inventory_adjustments_credit_amount_range
  check (credit_amount_paise is null or credit_amount_paise between 0 and 100000000000000);