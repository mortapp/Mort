insert into public.jobs(id,poster_id,title,description,category,pay_amount,status,safety_review_status,city,region) values
 ('a1000000-0000-4000-8000-000000000001','33333333-3333-4333-8333-333333333333','Dryrun job 1','Dryrun job description one','yard_work',20,'open','approved','Indianapolis','IN'),
 ('a2000000-0000-4000-8000-000000000002','55555555-5555-4555-8555-555555555555','Dryrun job 2','Dryrun job description two','yard_work',20,'open','approved','Indianapolis','IN');
insert into public.job_applications(id,job_id,applicant_id) values
 ('b1000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','44444444-4444-4444-8444-444444444444'),
 ('b2000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000002','44444444-4444-4444-8444-444444444444');
insert into public.conversations(id,job_id) values ('c2000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000002');
insert into public.conversation_members(conversation_id,user_id) values ('c2000000-0000-4000-8000-000000000002','44444444-4444-4444-8444-444444444444'),('c2000000-0000-4000-8000-000000000002','55555555-5555-4555-8555-555555555555');
insert into public.messages(id,conversation_id,sender_id,body) values ('d2000000-0000-4000-8000-000000000002','c2000000-0000-4000-8000-000000000002','55555555-5555-4555-8555-555555555555','hello there');
