-- Run on the TEST project inside begin; ... rollback;
-- Expected: 1 claimed=true; 2 claimed=false (duplicate); 3 stripe_webhook_replay_payload_mismatch; 4 stripe_environment_mismatch
set local role service_role; select set_config('request.jwt.claims','{"role":"service_role"}',true);
create temp table r(n int, j jsonb);
insert into r select 1, public.stripe_server_claim_webhook_event_v3('test','evt_QAreplay1','payment_intent.succeeded',now(),repeat('a',64),'payment:platform:pi_QA1');
insert into r select 2, public.stripe_server_claim_webhook_event_v3('test','evt_QAreplay1','payment_intent.succeeded',now(),repeat('a',64),'payment:platform:pi_QA1');
do $d$ begin insert into r select 3, public.stripe_server_claim_webhook_event_v3('test','evt_QAreplay1','payment_intent.succeeded',now(),repeat('b',64),'payment:platform:pi_QA1'); exception when others then insert into r values (3, jsonb_build_object('error', sqlerrm)); end $d$;
do $d$ begin perform public.stripe_server_claim_webhook_event_v3('live','evt_QAreplay2','payment_intent.succeeded',now(),repeat('a',64),'payment:platform:pi_QA2'); exception when others then insert into r values (4, jsonb_build_object('error', sqlerrm)); end $d$;
select n, j - 'lease_token' j from r order by n;
