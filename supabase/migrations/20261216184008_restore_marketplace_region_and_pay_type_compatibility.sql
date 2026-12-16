-- The production marketplace feed contract uses region and pay_type, while
-- the clean generic jobs schema stores those values as state/payment_type.
-- Generated aliases keep both read contracts synchronized without writers or
-- production-schema changes. Generic jobs have no remote-work capability;
-- report false to the legacy feed rather than infer remote permission.
alter table public.jobs
  add column if not exists region text
    generated always as (state::text) stored,
  add column if not exists pay_type text
    generated always as (payment_type::text) stored,
  add column if not exists remote_allowed boolean
    generated always as (false) stored;
