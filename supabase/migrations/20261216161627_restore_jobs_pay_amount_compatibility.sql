-- The production job contract exposes pay_amount in currency units while the
-- clean generic schema stores pay_amount_cents. Preserve both interfaces with
-- a derived compatibility column; the production migration is a no-op because
-- pay_amount already exists there.
alter table public.jobs
  add column if not exists pay_amount numeric(10,2)
  generated always as ((pay_amount_cents::numeric / 100)::numeric(10,2)) stored;

