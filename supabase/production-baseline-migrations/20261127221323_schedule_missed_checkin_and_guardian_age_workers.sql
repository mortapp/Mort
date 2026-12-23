select cron.schedule('mort-missed-job-checkins', '* * * * *', $c$select private.escalate_missed_job_checkins_worker();$c$);
select cron.schedule('mort-guardian-age-transitions', '*/15 * * * *', $c$select private.apply_guardian_age_transitions();$c$);
-- Emergency stop: select cron.unschedule('mort-missed-job-checkins'); select cron.unschedule('mort-guardian-age-transitions');
