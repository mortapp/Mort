-- Synthetic users for rolled-back dry-run tests only.
insert into auth.users(id, instance_id, aud, role, email, email_confirmed_at, raw_user_meta_data, raw_app_meta_data, created_at, updated_at) values
 ('11111111-1111-4111-8111-111111111111','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-staff@invalid.test',now(),'{"date_of_birth":"1990-01-01"}','{"provider":"email"}',now(),now()),
 ('33333333-3333-4333-8333-333333333333','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-adult@invalid.test',now(),'{"date_of_birth":"1985-01-01"}','{"provider":"email"}',now(),now()),
 ('44444444-4444-4444-8444-444444444444','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-teen@invalid.test',now(),'{"date_of_birth":"2011-03-01"}','{"provider":"email"}',now(),now()),
 ('55555555-5555-4555-8555-555555555555','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-other@invalid.test',now(),'{"date_of_birth":"1980-01-01"}','{"provider":"email"}',now(),now()),
 ('66666666-6666-4666-8666-666666666666','00000000-0000-0000-0000-000000000000','authenticated','authenticated','dryrun-guardian@invalid.test',now(),'{"date_of_birth":"1975-01-01"}','{"provider":"email"}',now(),now());
update public.profiles set account_status='active', role='adult' where id in ('11111111-1111-4111-8111-111111111111','33333333-3333-4333-8333-333333333333','55555555-5555-4555-8555-555555555555');
update public.profiles set account_status='active', role='teen' where id='44444444-4444-4444-8444-444444444444';
update public.profiles set account_status='active', role='guardian' where id='66666666-6666-4666-8666-666666666666';
insert into private.user_roles(user_id, role) values ('11111111-1111-4111-8111-111111111111','admin');
