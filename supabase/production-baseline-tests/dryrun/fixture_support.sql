-- Extra synthetic staff and an assignment/contract/dispute chain (rolled back).
insert into auth.users(id, instance_id, aud, role, email, email_confirmed_at, raw_user_meta_data, raw_app_meta_data, created_at, updated_at) values
 ('22222222-2222-4222-8222-222222222222','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-moderator@invalid.test',now(),'{"date_of_birth":"1988-01-01"}','{"provider":"email"}',now(),now()),
 ('77777777-7777-4777-8777-777777777777','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-agent@invalid.test',now(),'{"date_of_birth":"1989-01-01"}','{"provider":"email"}',now(),now()),
 ('88888888-8888-4888-8888-888888888888','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-manager@invalid.test',now(),'{"date_of_birth":"1987-01-01"}','{"provider":"email"}',now(),now());
update public.profiles set account_status='active', role='adult' where id in ('22222222-2222-4222-8222-222222222222','77777777-7777-4777-8777-777777777777','88888888-8888-4888-8888-888888888888');
insert into private.user_roles(user_id, role) values ('22222222-2222-4222-8222-222222222222','moderator');
insert into private.support_staff_assignments(user_id, role_key, assigned_by, reason, expires_at) values
 ('77777777-7777-4777-8777-777777777777','support_agent','11111111-1111-4111-8111-111111111111','dry-run support agent', now()+interval '30 days'),
 ('88888888-8888-4888-8888-888888888888','support_manager','11111111-1111-4111-8111-111111111111','dry-run support manager', now()+interval '30 days');
set local session_replication_role = replica;
insert into public.job_assignments(id,job_id,application_id,teen_user_id,adult_user_id,agreed_amount) values
 ('e1000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444','33333333-3333-4333-8333-333333333333',20),
 ('e2000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000002','b2000000-0000-4000-8000-000000000002','44444444-4444-4444-8444-444444444444','55555555-5555-4555-8555-555555555555',20);
insert into public.job_contracts(id,job_id,application_id,teen_id,adult_id) values
 ('f1000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444','33333333-3333-4333-8333-333333333333'),
 ('f2000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000002','b2000000-0000-4000-8000-000000000002','44444444-4444-4444-8444-444444444444','55555555-5555-4555-8555-555555555555');
insert into public.disputes(id,assignment_id,opened_by,category,description) values
 ('d1100000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444','nonpayment','dry-run dispute one'),
 ('d2200000-0000-4000-8000-000000000002','e2000000-0000-4000-8000-000000000002','44444444-4444-4444-8444-444444444444','nonpayment','dry-run dispute two');
set local session_replication_role = origin;
