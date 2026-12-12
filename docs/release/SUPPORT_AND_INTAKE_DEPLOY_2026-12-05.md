# Deploy the closed support path and verification intake gate

Project `jxbnrkasktbhtiujkhay` only. Do not run `supabase db push`. The migration history does not match this database, so a push can apply the wrong files.

Source:

- Website: `mortapp/mort-web` `main` at `edbf225` or later. Instructions also live in `docs/SUPPORT_FALLBACK_DEPLOY.md` in that repo.
- Functions and SQL: `mortapp/Mort` `main` at `241da71` or later.

## Website

```bash
git clone https://github.com/mortapp/mort-web.git
cd mort-web
git checkout main
npm ci
npm run build
```

The build fails if any Support or admin page still selects `support_tickets` or `support_ticket_messages`.

Publish that `main` commit through the existing Vercel production project for mortapp.org. Do not set `MORT_SUPPORT_TICKETS_ENABLED`.

Check `/app/support` after the deployment is Ready. It must show `support@mortapp.org` and Safety Center, with no database error.

## Database guard

Run this in the Supabase SQL editor. It does not create ticket tables.

```sql
create or replace function public.support_internal_authorize()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce((select auth.role()) = 'service_role', false)
    and to_regclass('public.support_tickets') is not null
    and to_regclass('public.support_ticket_messages') is not null
    and exists (
      select 1
      from pg_proc function
      join pg_namespace namespace on namespace.oid = function.pronamespace
      where namespace.nspname = 'public'
        and function.proname = 'support_begin_chat'
    )
$$;

revoke all on function public.support_internal_authorize() from public, anon, authenticated;
grant execute on function public.support_internal_authorize() to service_role;

insert into supabase_migrations.schema_migrations (version, name)
select '20261205045000', 'support_authorize_fail_closed'
where not exists (
  select 1 from supabase_migrations.schema_migrations where version = '20261205045000'
);
```

If the verification intake gate from `20261204003000` is not already applied, run that migration in the same editor before deploying anything else. Do not set `verification_intake_approved` to true.

## Support Edge Functions

Link the CLI to `jxbnrkasktbhtiujkhay`, then deploy only these functions from current `main`:

```bash
for name in \
  support-chat \
  support-create-ticket \
  support-escalate \
  support-admin-copilot \
  support-evaluation-runner \
  support-feedback \
  support-intent-classify \
  support-kb-search \
  support-report-ai-response \
  support-retention-cleanup \
  support-safety-triage \
  support-tool-execute \
  support-upload-authorize
do
  supabase functions deploy "$name" --project-ref jxbnrkasktbhtiujkhay
done
```

Do not set `SUPPORT_SCHEMA_READY`. A POST to any deployed function above must return 503 and `support_temporarily_unavailable`.

Do not deploy Stripe functions. Do not change Stripe runtime controls. Do not merge draft PR #148 as part of this deploy.
