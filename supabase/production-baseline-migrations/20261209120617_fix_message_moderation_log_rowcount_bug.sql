create or replace function private.apply_message_safety_scanner()
 returns trigger
 language plpgsql
 set search_path to ''
as $function$
declare
  v_sender_is_adult boolean := false;
  v_scan text;
  v_logged_rules integer := 0;
begin
  select (p.role = 'adult') into v_sender_is_adult
  from public.profiles p
  where p.id = new.sender_id;

  v_scan := private.scan_message_body(new.body, coalesce(v_sender_is_adult, false));

  if new.attachment_path is not null and v_scan = 'clean' then
    v_scan := 'flag';
  end if;

  new.moderation_status := case v_scan
    when 'blocked' then 'blocked'
    when 'flag' then 'flagged'
    else 'approved'
  end;
  new.moderation_reason := case
    when v_scan = 'blocked' then
      'This message cannot be delivered because it may break MORT safety rules.'
    when v_scan = 'flag' and new.attachment_path is not null then
      'This attachment is held for safety review before it can be delivered.'
    when v_scan = 'flag' then
      'This message is held for safety review before it can be delivered.'
    else null
  end;

  if v_scan in ('blocked','flag') then
    insert into private.message_moderation_log(
      message_id, conversation_id, sender_id, rule_id, category, scan_result
    )
    select new.id, new.conversation_id, new.sender_id, r.id, r.category, v_scan
    from private.message_safety_rules r
    where r.active and private.normalize_message_body(new.body) ~ r.pattern;
    get diagnostics v_logged_rules = row_count;

    if v_logged_rules = 0 then
      insert into private.message_moderation_log(
        message_id, conversation_id, sender_id, rule_id, category, scan_result
      ) values (
        new.id, new.conversation_id, new.sender_id, 'normalized-pattern',
        'normalization', v_scan
      );
    end if;

    if new.attachment_path is not null then
      insert into private.message_moderation_log(
        message_id, conversation_id, sender_id, rule_id, category, scan_result
      ) values (
        new.id, new.conversation_id, new.sender_id, 'attachment-quarantine',
        'attachment', 'flag'
      );
    end if;
  end if;
  return new;
end;
$function$;