-- Retain the precise client-selected safety reason separately from the
-- coarse category constrained by the existing production safety_reports table.
-- The original category lets staff distinguish threats, stalking, grooming,
-- PII requests, etc. without widening or dropping the existing DB constraint.
begin;

alter table public.safety_reports
  add column if not exists reported_category text not null default 'other_urgent_concern';

-- Backfill rows created before reported_category existed. Their coarse category
-- is the best available exact value; new rows preserve the canonical client reason.
update public.safety_reports
   set reported_category = category
 where reported_category = 'other_urgent_concern'
   and category in (
     'harassment','unsafe_meeting','scam','inappropriate_content',
     'privacy','underage_concern','payment','other'
   )
   and category <> 'other';

alter table public.safety_reports
  drop constraint if exists safety_reports_reported_category_check;
alter table public.safety_reports
  add constraint safety_reports_reported_category_check
  check (reported_category = any (array['harassment', 'sexual_harassment', 'sexual_conduct', 'stalking', 'threats', 'assault', 'attempted_assault', 'coercion', 'kidnapping_abduction_concern', 'inappropriate_touching', 'property_damage', 'theft', 'scam', 'nonpayment', 'underpayment', 'false_accusation', 'blackmail', 'discrimination', 'hate_speech', 'intoxication', 'weapons', 'unsafe_job_conditions', 'unexpected_people', 'unexpected_location', 'off_platform_pressure', 'personal_information_request', 'repeated_unwanted_contact', 'inappropriate_images', 'child_safety_concern', 'adult_safety_concern', 'identity_mismatch', 'impersonation', 'fake_document', 'account_sharing', 'payment_threat', 'doxxing', 'other_urgent_concern', 'unsafe_meeting', 'inappropriate_content', 'privacy', 'underage_concern', 'payment', 'other']::text[]));

commit;
