select
  n.nspname || '.' || p.proname || '(' ||
  pg_get_function_identity_arguments(p.oid) || ')'
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'private')
  and p.prokind in ('f', 'p')
  and not exists (
    select 1
    from pg_depend d
    where d.objid = p.oid
      and d.deptype = 'e'
  )
order by 1;
