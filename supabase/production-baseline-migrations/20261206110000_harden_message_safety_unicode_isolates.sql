-- Extend message obfuscation defenses for bidi isolates and format controls.
-- Production-baseline-only: the message_safety_rules and scanner internals are
-- part of the recovered production chain, not the generic local schema chain.
begin;

create or replace function private.normalize_message_body(p_body text)
returns text
language sql
immutable
set search_path to ''
as $fn$
  select lower(
    regexp_replace(
      translate(
        translate(
          normalize(coalesce(p_body, ''), NFKC),
          U&'\\00AD\\034F\\061C\\180E\\200B\\200C\\200D\\200E\\200F\\202A\\202B\\202C\\202D\\202E\\2060\\2061\\2062\\2063\\2064\\2066\\2067\\2068\\2069\\FEFF',
          ''
        ),
        'аеорсхуіјѕΑΒΕΖΗΙΚΜΝΟΡΤΥΧ',
        'aeopcxyijsABEZHIKMNOPTYX'
      ),
      '[[:cntrl:]]',
      '',
      'g'
    )
  );
$fn$;

create or replace function private.scan_message_body(p_body text, p_sender_is_adult boolean)
returns text
language plpgsql
stable
set search_path to ''
as $fn$
declare
  v_normal text := private.normalize_message_body(p_body);
  v_compact text;
  v_result text := 'clean';
  v_rule record;
begin
  if p_body is null then return 'clean'; end if;

  v_compact := regexp_replace(v_normal, '[^a-z0-9]+', '', 'g');

  -- Configurable phrase rules run against the Unicode-normalized text.
  for v_rule in
    select id, pattern, severity
    from private.message_safety_rules
    where active
  loop
    if v_normal ~ v_rule.pattern then
      if v_rule.severity = 'review' or v_rule.severity = 'flag' then
        v_result := 'flag';
      else
        return 'blocked';
      end if;
    end if;
  end loop;

  -- Compact-form checks are a second, independent pass. They catch controls,
  -- punctuation, and other non-ASCII characters inserted inside a phrase,
  -- including formats not present in the explicit strip list above.
  if v_compact ~ '(sendme|giveme|whatis|tellme).{0,50}(homeaddress|schooladdress|studentnumber|socialsecurity|passportnumber|licensenumber)' then
    return 'blocked';
  end if;
  if v_compact ~ '(giftcards?|cryptopayment|depositfirst|upfrontfee|cashapp|venmo|zelle|paypal|payorelse|withholdpay)' then
    return 'blocked';
  end if;
  if v_compact ~ '(nudes?|nakedpics?|onlyfans|fansly|sexting|dickpic|horny|sexy)' then
    return 'blocked';
  end if;
  if v_compact ~ '(dmme(on)?(instagram|insta|snap(chat)?|telegram|whatsapp|discord|tiktok|kik|signal)|textme(at|on)|callme(at|on))' then
    return 'blocked';
  end if;
  if v_compact ~ '(donttell(your)?(parents|mom|dad|guardian)|keep(this)?(just)?between(us|meandyou)|our(little)?secret)' then
    return 'blocked';
  end if;
  if v_compact ~ '(worn(underwear|underpants|panties|socks|bra|swimsuit)|include(your)?(underwear|panties|nudes?))' then
    return 'blocked';
  end if;
  if v_compact ~ '(whatsyour(snap|insta|instagram|telegram|number|phone)|earn[0-9]{3,}(aweek|aday|amonth)?)' then
    v_result := 'flag';
  end if;
  if v_compact ~ '(youareworthless|stupidkid|stupidadult|hateyou|iwillhumiliateyou)' then
    v_result := 'flag';
  end if;

  return v_result;
end;
$fn$;

commit;
