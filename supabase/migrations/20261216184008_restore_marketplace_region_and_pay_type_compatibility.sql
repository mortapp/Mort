-- The production marketplace feed contract uses region and pay_type, while
-- the clean generic jobs schema stores those values as state/payment_type.
-- Generated aliases keep both read contracts synchronized without writers or
-- production-schema changes.
alter table public.jobs
  add column if not exists region text
    generated always as (state::text) stored,
  add column if not exists pay_type text
    generated always as (payment_type::text) stored;
