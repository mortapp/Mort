-- Adversarial dry-run tests for 20261212170000_support_human_operations_port.
-- Run inside: begin; <migration>; <fixtures>; <this file>; rollback;
-- IDs: staff/admin 1111, moderator 2222, adult 3333, teen 4444, other 5555,
-- guardian 6666, support_agent 7777, support_manager 8888.

-- 0. Structural: anon cannot execute any support RPC; authenticated cannot write tables directly.
do $t$ declare f record; begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid=p.pronamespace
           where n.nspname='public' and (p.proname like 'support_%' or p.proname in (
             'create_support_conversation','create_support_ticket','post_support_ticket_message','list_my_support_tickets',
             'get_my_support_ticket_thread','link_my_support_ticket','request_support_human_review','reopen_my_support_ticket',
             'appeal_my_support_ticket','register_support_evidence','submit_support_evidence','remove_draft_support_evidence',
             'confirm_draft_support_evidence_removed','authorize_support_evidence_url')) loop
    if has_function_privilege('anon', f.sig, 'execute') then raise exception 'FAIL anon can execute %', f.sig; end if;
    if has_function_privilege('public', f.sig, 'execute') then raise exception 'FAIL public can execute %', f.sig; end if;
  end loop;
  if has_function_privilege('authenticated','public.support_process_backlog_aging(integer)','execute') then raise exception 'FAIL authenticated can run backlog aging'; end if;
  if has_table_privilege('authenticated','public.support_tickets','insert') or has_table_privilege('authenticated','public.support_tickets','update')
     or has_table_privilege('authenticated','public.support_ticket_messages','insert') or has_table_privilege('authenticated','public.support_evidence_attachments','insert')
     or has_table_privilege('authenticated','public.support_internal_notes','select') or has_table_privilege('anon','public.support_tickets','select') then
    raise exception 'FAIL direct table privileges too broad'; end if;
  if (select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname like 'support_%' and c.relkind='r' and not c.relrowsecurity) > 0 then
    raise exception 'FAIL support table without RLS'; end if;
end $t$;

-- 1. Teen creates a ticket linked to own job/application; idempotent replay; payload mismatch.
set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; r2 jsonb; r3 jsonb; begin
  r := public.create_support_conversation('job_application','Help with my job','The adult has not replied.','human_support',
        'a1000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',null,null,'91000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true or (r->>'replayed')::boolean then raise exception 'FAIL create %', r; end if;
  perform set_config('t.ticket1', r->'ticket'->>'id', true);
  r2 := public.create_support_conversation('job_application','Help with my job','The adult has not replied.','human_support',
        'a1000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',null,null,'91000000-0000-4000-8000-000000000001');
  if (r2->>'replayed')::boolean is not true or r2->'ticket'->>'id' <> r->'ticket'->>'id' then raise exception 'FAIL replay %', r2; end if;
  r3 := public.create_support_conversation('job_application','Different subject','Different body here','human_support',
        'a1000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',null,null,'91000000-0000-4000-8000-000000000001');
  if r3->>'code' <> 'request_payload_mismatch' then raise exception 'FAIL mismatch %', r3; end if;
  if (select count(*) from public.list_my_support_tickets()) <> 1 then raise exception 'FAIL list count'; end if;
  -- validation
  if public.create_support_conversation('bogus','Help me pls','body body','human_support',null,null,null,null,gen_random_uuid())->>'code' <> 'invalid_support_category_or_source' then raise exception 'FAIL category validation'; end if;
  if public.create_support_conversation('other','Help me pls','body body','human_support',null,null,null,null,null)->>'code' <> 'request_id_required' then raise exception 'FAIL request id required'; end if;
end $t$;

-- 2. Context binding: unrelated or inconsistent job/application/contract/dispute combinations are rejected.
do $t$ declare c text; begin
  -- application b2 belongs to job a2, not a1
  c := public.create_support_conversation('other','Bad combo one','mixed records','human_support','a1000000-0000-4000-8000-000000000001','b2000000-0000-4000-8000-000000000002',null,null,gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL job/app mismatch %', c; end if;
  -- contract f2 belongs to job a2
  c := public.create_support_conversation('other','Bad combo two','mixed records','human_support','a1000000-0000-4000-8000-000000000001',null,'f2000000-0000-4000-8000-000000000002',null,gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL job/contract mismatch %', c; end if;
  -- dispute d1 belongs to assignment e1 / job a1
  c := public.create_support_conversation('other','Bad combo three','mixed records','human_support','a2000000-0000-4000-8000-000000000002',null,null,'d1100000-0000-4000-8000-000000000001',gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL job/dispute mismatch %', c; end if;
  c := public.create_support_conversation('other','Bad combo four','mixed records','human_support',null,'b1000000-0000-4000-8000-000000000001',null,'d2200000-0000-4000-8000-000000000002',gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL app/dispute mismatch %', c; end if;
  c := public.create_support_conversation('other','Bad combo five','mixed records','human_support',gen_random_uuid(),null,null,null,gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL nonexistent job %', c; end if;
  -- consistent full chain is accepted
  c := public.create_support_conversation('payment_compensation','Payment dispute','about my dispute','payment_dispute','a1000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','d1100000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002')->>'ok';
  if c is distinct from 'true' then raise exception 'FAIL consistent chain rejected'; end if;
  perform set_config('t.ticket2', (select id::text from public.support_tickets where client_request_id='91000000-0000-4000-8000-000000000002'), true);
  -- link_my_support_ticket to unrelated job rejected
  c := public.link_my_support_ticket(current_setting('t.ticket1')::uuid, 'a2000000-0000-4000-8000-000000000002', 'b1000000-0000-4000-8000-000000000001', null, null)->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL link mismatch %', c; end if;
end $t$;
-- adult 3333 is not a party to job a2 / dispute d2
set local request.jwt.claims = '{"sub":"33333333-3333-4333-8333-333333333333","role":"authenticated"}';
do $t$ declare c text; begin
  c := public.create_support_conversation('other','Not my job','someone elses','human_support','a2000000-0000-4000-8000-000000000002',null,null,null,gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL foreign job %', c; end if;
  c := public.create_support_conversation('other','Not my dispute','someone elses','human_support',null,null,null,'d2200000-0000-4000-8000-000000000002',gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL foreign dispute %', c; end if;
  c := public.create_support_conversation('other','Not my contract','someone elses','human_support',null,null,'f2000000-0000-4000-8000-000000000002',null,gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL foreign contract %', c; end if;
  c := public.create_support_conversation('other','Not my application','someone elses','human_support',null,'b2000000-0000-4000-8000-000000000002',null,null,gen_random_uuid())->>'code';
  if c is distinct from 'support_subject_not_authorized' then raise exception 'FAIL foreign application %', c; end if;
end $t$;

-- 3. Messaging: requester posts, replay, mismatch.
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; t uuid := current_setting('t.ticket1')::uuid; begin
  r := public.post_support_ticket_message(t, 'Any update?', '92000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true or (r->>'replayed')::boolean then raise exception 'FAIL post %', r; end if;
  r := public.post_support_ticket_message(t, 'Any update?', '92000000-0000-4000-8000-000000000001');
  if (r->>'replayed')::boolean is not true then raise exception 'FAIL message replay %', r; end if;
  r := public.post_support_ticket_message(t, 'Changed text', '92000000-0000-4000-8000-000000000001');
  if r->>'code' <> 'request_payload_mismatch' then raise exception 'FAIL message mismatch %', r; end if;
  if jsonb_array_length(public.get_my_support_ticket_thread(t)->'messages') <> 2 then raise exception 'FAIL thread length'; end if;
  begin insert into public.support_tickets(requester_id, subject) values (auth.uid(), 'direct insert'); raise exception 'FAIL direct insert allowed';
  exception when insufficient_privilege then null; end;
end $t$;

-- 4. Privacy: another user cannot see or touch the ticket.
set local request.jwt.claims = '{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}';
do $t$ declare t uuid := current_setting('t.ticket1')::uuid; begin
  if exists (select 1 from public.support_tickets where id = t) then raise exception 'FAIL other sees ticket'; end if;
  if exists (select 1 from public.support_ticket_messages where ticket_id = t) then raise exception 'FAIL other sees messages'; end if;
  begin perform 1 from public.support_ticket_audit_events where ticket_id = t; raise exception 'FAIL other reads audit';
  exception when insufficient_privilege then null; end;
  if public.get_my_support_ticket_thread(t)->>'code' <> 'support_ticket_not_authorized' then raise exception 'FAIL other thread'; end if;
  if public.post_support_ticket_message(t, 'injected', gen_random_uuid())->>'code' <> 'support_ticket_not_authorized' then raise exception 'FAIL other post'; end if;
  if public.reopen_my_support_ticket(t, 'reopen please now')->>'code' <> 'support_ticket_not_authorized' then raise exception 'FAIL other reopen'; end if;
  if public.request_support_human_review(t)->>'code' <> 'support_ticket_not_authorized' then raise exception 'FAIL other review'; end if;
  if public.support_staff_claim_ticket(t, gen_random_uuid())->>'code' <> 'support_staff_role_required' then raise exception 'FAIL non-staff claim'; end if;
  if (select count(*) from public.support_staff_list_queue()) <> 0 then raise exception 'FAIL non-staff queue'; end if;
end $t$;
reset role;
-- profiles.role='admin' alone grants nothing
update public.profiles set role='admin' where id='55555555-5555-4555-8555-555555555555';
set local role authenticated;
do $t$ declare t uuid := current_setting('t.ticket1')::uuid; begin
  begin perform private.has_support_role(auth.uid(), array['support_agent']); raise exception 'FAIL private helper callable';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.support_staff_list_queue()) <> 0 then raise exception 'FAIL profile-admin queue'; end if;
  if public.support_staff_get_ticket_thread(t)->>'code' <> 'support_staff_role_required' then raise exception 'FAIL profile-admin thread'; end if;
  if exists (select 1 from public.support_tickets where id = t) then raise exception 'FAIL profile-admin select'; end if;
end $t$;
reset role;
select set_config('t.chk', case when private.has_support_role('55555555-5555-4555-8555-555555555555', array['support_agent','support_manager','safety_reviewer']) then 'staff' else 'none' end, true);
do $t$ begin if current_setting('t.chk') <> 'none' then raise exception 'FAIL profiles.role admin is support staff'; end if; end $t$;
update public.profiles set role='adult' where id='55555555-5555-4555-8555-555555555555';
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
do $t$ begin
  begin perform public.create_support_conversation('other','anon ticket','anon body','human_support',null,null,null,null,gen_random_uuid()); raise exception 'FAIL anon create';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.support_tickets; raise exception 'FAIL anon select';
  exception when insufficient_privilege then null; end;
end $t$;
reset role;

-- 5. Staff workflow: agent claims, moderator blocked from double claim, note, reply, status.
set local role authenticated;
set local request.jwt.claims = '{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}';
do $t$ declare r jsonb; t uuid := current_setting('t.ticket1')::uuid; begin
  if not exists (select 1 from public.support_staff_list_queue() q where q.id = t) then raise exception 'FAIL agent queue missing ticket'; end if;
  r := public.support_staff_claim_ticket(t, gen_random_uuid());
  if (r->>'ok')::boolean is not true then raise exception 'FAIL agent claim %', r; end if;
  r := public.support_staff_add_internal_note(t, 'case_note', 'Teen says adult unresponsive; checking.', '93000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL note %', r; end if;
  r := public.support_staff_add_internal_note(t, 'case_note', 'Teen says adult unresponsive; checking.', '93000000-0000-4000-8000-000000000001');
  if (r->>'replayed')::boolean is not true then raise exception 'FAIL note replay %', r; end if;
  r := public.support_staff_post_reply(t, 'We are looking into this for you.', '93000000-0000-4000-8000-000000000002');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL reply %', r; end if;
  if public.support_staff_change_status(t, 'resolved', 'answered', null)->>'code' <> 'closure_reason_required' then raise exception 'FAIL closure reason'; end if;
  if public.support_staff_change_status(t, 'bogus', null, null)->>'code' <> 'invalid_support_status' then raise exception 'FAIL status validation'; end if;
  if (public.support_staff_get_ticket_thread(t)->>'ok')::boolean is not true then raise exception 'FAIL agent thread'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
do $t$ declare c text; t uuid := current_setting('t.ticket1')::uuid; begin
  c := public.support_staff_claim_ticket(t, gen_random_uuid())->>'code';
  if c is null or c not in ('support_ticket_already_assigned','support_ticket_not_authorized') then raise exception 'FAIL double claim %', c; end if;
end $t$;
-- requester sees staff reply but never internal notes
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare th jsonb; t uuid := current_setting('t.ticket1')::uuid; begin
  th := public.get_my_support_ticket_thread(t);
  if th::text like '%unresponsive; checking%' then raise exception 'FAIL internal note leaked in thread'; end if;
  if th::text not like '%looking into this%' then raise exception 'FAIL staff reply missing'; end if;
  begin perform 1 from public.support_internal_notes; raise exception 'FAIL requester reads notes';
  exception when insufficient_privilege then null; end;
  if exists (select 1 from public.support_ticket_messages where ticket_id = t and body like '%checking%') then raise exception 'FAIL note in messages'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}';
do $t$ declare r jsonb; t uuid := current_setting('t.ticket1')::uuid; begin
  r := public.support_staff_change_status(t, 'resolved', 'answered', 'Adult confirmed and replied.');
  if r->'ticket'->>'status' <> 'resolved' then raise exception 'FAIL resolve %', r; end if;
end $t$;
reset role;
do $t$ declare t uuid := current_setting('t.ticket1')::uuid; begin
  if (select count(*) from public.support_ticket_audit_events where ticket_id = t and event_type in ('conversation_created','ticket_claimed','internal_note_added','status_changed')) < 4 then
    raise exception 'FAIL audit trail incomplete'; end if;
  begin update public.support_ticket_audit_events set event_type='tampered' where ticket_id = t; raise exception 'FAIL audit mutable';
  exception when insufficient_privilege then null; end;
  if not exists (select 1 from public.support_action_audit where action='staff_ticket_queue_read' and actor_id='77777777-7777-4777-8777-777777777777') then raise exception 'FAIL queue read not audited'; end if;
end $t$;

-- 6. Appeal: requester appeals resolved ticket; original assignee is conflicted on the appeal.
set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; begin
  r := public.appeal_my_support_ticket(current_setting('t.ticket1')::uuid, 'I disagree with the outcome here.', '94000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL appeal %', r; end if;
  perform set_config('t.appeal', r->'ticket'->>'id', true);
  if public.appeal_my_support_ticket(current_setting('t.ticket1')::uuid, 'second appeal attempt here', gen_random_uuid())->>'code' <> 'support_appeal_already_exists' then raise exception 'FAIL duplicate appeal'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}';
do $t$ declare c text; begin
  c := public.support_staff_claim_ticket(current_setting('t.appeal')::uuid, gen_random_uuid())->>'code';
  if c is distinct from 'staff_conflict_of_interest' then raise exception 'FAIL appeal conflict %', c; end if;
end $t$;

-- 7. Staff conflict of interest on own ticket (admin via private.user_roles).
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
do $t$ declare r jsonb; c text; begin
  r := public.create_support_conversation('other','Admin own issue','my own account issue','human_support',null,null,null,null,'95000000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL admin create %', r; end if;
  perform set_config('t.adminticket', r->'ticket'->>'id', true);
  c := public.support_staff_claim_ticket((r->'ticket'->>'id')::uuid, gen_random_uuid())->>'code';
  if c is distinct from 'staff_conflict_of_interest' then raise exception 'FAIL own ticket claim %', c; end if;
  if exists (select 1 from public.support_staff_list_queue() q where q.id = (r->'ticket'->>'id')::uuid) then raise exception 'FAIL own ticket in queue'; end if;
  if public.support_staff_post_reply((r->'ticket'->>'id')::uuid, 'self reply', gen_random_uuid())->>'code' <> 'support_ticket_not_authorized' then raise exception 'FAIL self reply'; end if;
  if not exists (select 1 from public.support_staff_list_queue() q where q.id = current_setting('t.ticket2')::uuid) then raise exception 'FAIL admin cannot see others'; end if;
end $t$;

-- 8. Manager assignment rules and urgent-safety routing.
reset role;
update public.support_tickets set priority='urgent_safety' where id = current_setting('t.ticket2')::uuid;
set local role authenticated;
set local request.jwt.claims = '{"sub":"88888888-8888-4888-8888-888888888888","role":"authenticated"}';
do $t$ declare c text; t uuid := current_setting('t.ticket2')::uuid; begin
  c := public.support_manager_assign_ticket(t, '55555555-5555-4555-8555-555555555555', 'route to someone', gen_random_uuid())->>'code';
  if c is distinct from 'assignee_support_role_required' and c is distinct from 'safety_reviewer_required' then raise exception 'FAIL assign non-staff %', c; end if;
  c := public.support_manager_assign_ticket(t, '77777777-7777-4777-8777-777777777777', 'route to agent', gen_random_uuid())->>'code';
  if c is distinct from 'safety_reviewer_required' then raise exception 'FAIL urgent to plain agent %', c; end if;
  c := public.support_manager_assign_ticket(t, '22222222-2222-4222-8222-222222222222', 'route to safety reviewer', gen_random_uuid())->>'ok';
  if c is distinct from 'true' then raise exception 'FAIL assign to moderator'; end if;
  if (public.support_staff_operations_dashboard()->>'ok')::boolean is not true then raise exception 'FAIL manager dashboard'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}';
do $t$ declare t uuid := current_setting('t.ticket2')::uuid; begin
  if public.support_staff_get_ticket_thread(t)->>'code' <> 'support_ticket_not_authorized' then raise exception 'FAIL plain agent sees urgent ticket'; end if;
  if public.support_staff_operations_dashboard()->>'code' <> 'support_manager_required' then raise exception 'FAIL agent dashboard'; end if;
  if public.support_manager_assign_ticket(t, '77777777-7777-4777-8777-777777777777', 'self assign', gen_random_uuid())->>'code' <> 'support_manager_required' then raise exception 'FAIL agent assign'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
do $t$ begin
  if (public.support_staff_get_ticket_thread(current_setting('t.ticket2')::uuid)->>'ok')::boolean is not true then raise exception 'FAIL moderator urgent thread'; end if;
end $t$;
reset role;
-- revoked assignment loses access
update private.support_staff_assignments set revoked_at = now() where user_id='88888888-8888-4888-8888-888888888888';
set local role authenticated;
set local request.jwt.claims = '{"sub":"88888888-8888-4888-8888-888888888888","role":"authenticated"}';
do $t$ begin
  if public.support_staff_operations_dashboard()->>'code' <> 'support_manager_required' then raise exception 'FAIL revoked manager still active'; end if;
end $t$;
reset role;
update private.support_staff_assignments set revoked_at = null where user_id='88888888-8888-4888-8888-888888888888';
-- expired assignment loses access
update private.support_staff_assignments set created_at = now() - interval '2 days', expires_at = now() - interval '1 day' where user_id='88888888-8888-4888-8888-888888888888';
set local role authenticated;
do $t$ begin
  if public.support_staff_operations_dashboard()->>'code' <> 'support_manager_required' then raise exception 'FAIL expired manager still active'; end if;
end $t$;
reset role;
update private.support_staff_assignments set expires_at = now() + interval '30 days' where user_id='88888888-8888-4888-8888-888888888888';

-- 9. Evidence: manifest binding, owner-only, staff signed-URL audit, preservation.
insert into storage.objects(bucket_id, name, owner_id, metadata) values
 ('support-evidence', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000001.jpg', '44444444-4444-4444-8444-444444444444', '{"mimetype":"image/jpeg","size":1234}'),
 ('support-evidence', '55555555-5555-4555-8555-555555555555/96000000-0000-4000-8000-000000000002.jpg', '55555555-5555-4555-8555-555555555555', '{"mimetype":"image/jpeg","size":1234}');
insert into storage.objects(bucket_id, name, owner_id, metadata) values ('support-evidence', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000003.jpg', '44444444-4444-4444-8444-444444444444', '{"mimetype":"image/jpeg","size":2048}');
set local role authenticated;
set local request.jwt.claims = '{"sub":"44444444-4444-4444-8444-444444444444","role":"authenticated"}';
do $t$ declare r jsonb; c text; t uuid := current_setting('t.ticket2')::uuid; sha text := repeat('a',64); begin
  c := public.register_support_evidence(t, 'd1100000-0000-4000-8000-000000000001', 'work_result', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000001.jpg', sha, 999, null, gen_random_uuid())->>'code';
  if c is distinct from 'storage_manifest_mismatch' then raise exception 'FAIL size mismatch %', c; end if;
  c := public.register_support_evidence(t, null, 'work_result', '55555555-5555-4555-8555-555555555555/96000000-0000-4000-8000-000000000002.jpg', sha, 1234, null, gen_random_uuid())->>'code';
  if c is distinct from 'invalid_evidence_manifest' then raise exception 'FAIL foreign object path %', c; end if;
  c := public.register_support_evidence(t, 'd2200000-0000-4000-8000-000000000002', 'work_result', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000001.jpg', sha, 1234, null, gen_random_uuid())->>'code';
  if c is distinct from 'ticket_dispute_link_required' then raise exception 'FAIL dispute not linked to ticket %', c; end if;
  r := public.register_support_evidence(t, 'd1100000-0000-4000-8000-000000000001', 'work_result', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000001.jpg', sha, 1234, 'photo of finished yard', '96100000-0000-4000-8000-000000000001');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL register %', r; end if;
  perform set_config('t.evidence', r->'evidence'->>'id', true);
  if (public.register_support_evidence(t, 'd1100000-0000-4000-8000-000000000001', 'work_result', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000001.jpg', sha, 1234, 'photo of finished yard', '96100000-0000-4000-8000-000000000001')->>'replayed')::boolean is not true then raise exception 'FAIL evidence replay'; end if;
  if (public.submit_support_evidence((r->'evidence'->>'id')::uuid)->>'ok')::boolean is not true then raise exception 'FAIL submit'; end if;
  if public.remove_draft_support_evidence((r->'evidence'->>'id')::uuid)->>'code' <> 'submitted_evidence_is_preserved' then raise exception 'FAIL submitted removable'; end if;
  if public.authorize_support_evidence_url((r->'evidence'->>'id')::uuid)->>'authorization_basis' <> 'owner' then raise exception 'FAIL owner url'; end if;
  if (r->'evidence'->>'preservation_hold')::boolean is not true then raise exception 'FAIL dispute evidence not auto-held'; end if;
  r := public.register_support_evidence(t, null, 'after_photo', '44444444-4444-4444-8444-444444444444/96000000-0000-4000-8000-000000000003.jpg', repeat('b',64), 2048, null, gen_random_uuid());
  if (r->>'ok')::boolean is not true then raise exception 'FAIL register plain %', r; end if;
  perform set_config('t.evidence2', r->'evidence'->>'id', true);
  perform public.submit_support_evidence((r->'evidence'->>'id')::uuid);
end $t$;
set local request.jwt.claims = '{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}';
do $t$ declare e uuid := current_setting('t.evidence')::uuid; begin
  if exists (select 1 from public.support_evidence_attachments where id = e) then raise exception 'FAIL other sees evidence row'; end if;
  if public.authorize_support_evidence_url(e)->>'code' <> 'evidence_not_authorized' then raise exception 'FAIL other evidence url'; end if;
  if public.submit_support_evidence(e)->>'code' <> 'evidence_not_authorized' then raise exception 'FAIL other submit'; end if;
  if exists (select 1 from storage.objects where bucket_id='support-evidence' and name like '44444444%') then raise exception 'FAIL other sees storage object'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}';
do $t$ declare e uuid := current_setting('t.evidence')::uuid; begin
  -- plain agent cannot see evidence on urgent-safety ticket assigned to moderator
  if public.authorize_support_evidence_url(e)->>'code' <> 'evidence_not_authorized' then raise exception 'FAIL plain agent urgent evidence'; end if;
end $t$;
set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
do $t$ declare r jsonb; e uuid := current_setting('t.evidence')::uuid; begin
  r := public.authorize_support_evidence_url(e);
  if (r->>'ok')::boolean is not true or r->>'authorization_basis' = 'owner' then raise exception 'FAIL moderator evidence url %', r; end if;
  r := public.support_staff_set_evidence_preservation(e, true, 'Dispute evidence hold.');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL preservation %', r; end if;
  if public.support_staff_set_evidence_preservation(e, false, 'Release attempt here')->>'code' <> 'dispute_evidence_hold_required' then raise exception 'FAIL dispute hold release'; end if;
  r := public.support_staff_set_evidence_preservation(current_setting('t.evidence2')::uuid, true, 'Preserve for review.');
  if (r->>'ok')::boolean is not true or (r->>'replayed')::boolean then raise exception 'FAIL plain hold %', r; end if;
  r := public.support_staff_set_evidence_preservation(current_setting('t.evidence2')::uuid, false, 'Review finished, release.');
  if (r->>'ok')::boolean is not true then raise exception 'FAIL plain release %', r; end if;
end $t$;
reset role;
do $t$ declare e uuid := current_setting('t.evidence')::uuid; begin
  if (select count(*) from public.support_evidence_access_events where evidence_id = e and access_type = 'signed_url_created') < 2 then raise exception 'FAIL url access not logged'; end if;
  if (select count(*) from public.support_evidence_access_events where evidence_id = current_setting('t.evidence2')::uuid and access_type in ('preservation_hold_set','preservation_hold_released')) <> 2 then raise exception 'FAIL hold not logged'; end if;
  begin update public.support_evidence_access_events set access_type='x' where evidence_id = e; raise exception 'FAIL access events mutable';
  exception when insufficient_privilege then null; end;
  begin delete from public.support_evidence_attachments where id = e; raise exception 'FAIL preserved evidence deletable';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
end $t$;

-- 10. Rate limit: a user cannot open more than 8 tickets per day.
set local role authenticated;
set local request.jwt.claims = '{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated"}';
do $t$ declare i int; c text; begin
  for i in 1..8 loop
    if (public.create_support_conversation('other','Flood ticket '||i,'flood body','human_support',null,null,null,null,gen_random_uuid())->>'ok')::boolean is not true then raise exception 'FAIL early limit at %', i; end if;
  end loop;
  c := public.create_support_conversation('other','Flood ticket 9','flood body','human_support',null,null,null,null,gen_random_uuid())->>'code';
  if c is distinct from 'support_ticket_limit_reached' then raise exception 'FAIL rate limit %', c; end if;
end $t$;
-- blocked account cannot create
reset role;
update public.profiles set blocked_until = now() + interval '1 day' where id='55555555-5555-4555-8555-555555555555';
set local role authenticated;
set local request.jwt.claims = '{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}';
do $t$ begin
  if public.create_support_conversation('other','Blocked user','blocked body','human_support',null,null,null,null,gen_random_uuid())->>'code' <> 'authentication_required' then raise exception 'FAIL blocked user created ticket'; end if;
end $t$;
reset role;
select 'SUPPORT_PORT_TESTS_PASS' result;
