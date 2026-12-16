-- Email when a note is added (private.notify_note_email). The web request to the mail function is queued by pg_net only when the
-- transaction commits, and every test rolls back, so nothing is ever really sent from here.
-- Run AS the signed-in people. Who is told: a coordinator's note -> the athlete; an athlete's note -> the assigned coordinators.
begin;

create schema if not exists tests;

create function tests.set_up_mail() returns void language plpgsql as $f$
begin
  insert into private.secret_setting (key, value) values ('email_function_url', 'http://127.0.0.1:9/send-note-email'), ('email_function_secret', 'test-secret')
  on conflict (key) do update set value = excluded.value;
end;
$f$;

create function tests.test_a_note_saves_and_is_logged_when_mail_is_not_set_up() returns setof text language plpgsql as $f$
declare
  ua uuid; v_a uuid;
begin
  perform tests.world();
  ua := tests.gid('user_a'); v_a := tests.gid('athlete_a');
  return next is(tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'Hello')$q$, v_a)), 1::bigint, 'the note saves');
  return next is((select array_agg(status) from private.email_log where athlete_id = v_a), array['not_configured'], 'and the log says mail is not set up');
  return next is((select count(*) from private.email_log where request_id is not null), 0::bigint, 'no request was queued');
end;
$f$;

create function tests.test_an_athletes_note_is_emailed_to_the_assigned_coordinators_only() returns setof text language plpgsql as $f$
declare
  ua uuid; us uuid; ut uuid; v_a uuid; v_n uuid;
begin
  perform tests.world(); perform tests.set_up_mail();
  ua := tests.gid('user_a'); us := tests.gid('staff_s'); ut := tests.gid('staff_t'); v_a := tests.gid('athlete_a');

  return next is(tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, kind, body) values (%L, 'question', 'Can you check my list?')$q$, v_a)), 1::bigint, 'the athlete sends a question');
  select id into v_n from public.athlete_note where athlete_id = v_a;
  return next is((select array_agg(recipient_user_id) from private.email_log where note_id = v_n and status = 'queued'), array[us],
    'one email is queued, for the assigned coordinator');
  return next ok(not exists (select 1 from private.email_log where note_id = v_n and recipient_user_id in (ut, ua)),
    'not for an unassigned coordinator, and not for the sender');
  return next ok((select request_id from private.email_log where note_id = v_n and status = 'queued') is not null, 'and it carries the web request id');
  return next is((select count(*) from net.http_request_queue), 1::bigint, 'exactly one web request is waiting to go out');
end;
$f$;

create function tests.test_a_coordinators_note_is_emailed_to_the_athlete() returns setof text language plpgsql as $f$
declare
  ua uuid; us uuid; v_a uuid; v_n uuid;
begin
  perform tests.world(); perform tests.set_up_mail();
  ua := tests.gid('user_a'); us := tests.gid('staff_s'); v_a := tests.gid('athlete_a');
  return next is(tests.q_affected(us, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'Nice work on the list')$q$, v_a)), 1::bigint, 'the coordinator adds a note');
  select id into v_n from public.athlete_note where athlete_id = v_a;
  return next is((select array_agg(recipient_user_id) from private.email_log where note_id = v_n and status = 'queued'), array[ua], 'the athlete''s login is emailed');
  return next is((select count(*) from private.email_log where note_id = v_n), 1::bigint, 'and nobody else');
end;
$f$;

create function tests.test_an_administrators_note_goes_to_the_athlete_not_to_the_coordinators() returns setof text language plpgsql as $f$
declare
  ua uuid; ux uuid; v_a uuid; v_n uuid;
begin
  perform tests.world(); perform tests.set_up_mail();
  ua := tests.gid('user_a'); ux := tests.gid('admin_x'); v_a := tests.gid('athlete_a');
  perform tests.q_affected(ux, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'From the administrator')$q$, v_a));
  select id into v_n from public.athlete_note where athlete_id = v_a;
  return next is((select array_agg(recipient_user_id) from private.email_log where note_id = v_n and status = 'queued'), array[ua], 'only the athlete is emailed');
end;
$f$;

create function tests.test_a_burst_of_notes_sends_one_email_per_quarter_hour() returns setof text language plpgsql as $f$
declare
  ua uuid; us uuid; v_a uuid;
begin
  perform tests.world(); perform tests.set_up_mail();
  ua := tests.gid('user_a'); us := tests.gid('staff_s'); v_a := tests.gid('athlete_a');

  perform tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'one')$q$, v_a));
  perform tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'two')$q$, v_a));
  perform tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'three')$q$, v_a));
  return next is((select count(*) from private.email_log where status = 'queued'), 1::bigint, 'three notes in a row queue one email');
  return next is((select count(*) from private.email_log where status = 'throttled'), 2::bigint, 'the other two are logged as throttled');
  return next is((select count(*) from net.http_request_queue), 1::bigint, 'and only one web request is made');

  -- a note from the other direction is a different recipient and is not held back
  perform tests.q_affected(us, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'reply')$q$, v_a));
  return next is((select count(*) from private.email_log where status = 'queued' and recipient_user_id = ua), 1::bigint, 'the athlete is still told of the reply');

  -- after 15 minutes the next note is emailed again
  update private.email_log set created_at = now() - interval '16 minutes' where status = 'queued' and recipient_user_id = us;
  perform tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'four')$q$, v_a));
  return next is((select count(*) from private.email_log where status = 'queued' and recipient_user_id = us), 2::bigint, 'a later note is emailed again');
end;
$f$;

create function tests.test_nobody_is_emailed_when_there_is_nobody_to_tell() returns setof text language plpgsql as $f$
declare
  ub uuid; us uuid; ua uuid; v_a uuid; v_b uuid;
begin
  perform tests.world(); perform tests.set_up_mail();
  ua := tests.gid('user_a'); ub := (select user_id from public.athlete where id = tests.gid('athlete_b')); us := tests.gid('staff_s');
  v_a := tests.gid('athlete_a'); v_b := tests.gid('athlete_b');

  -- athlete B has no coordinator assigned
  return next is(tests.q_affected(ub, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'Anyone there?')$q$, v_b)), 1::bigint, 'a note with no coordinator still saves');
  return next is((select array_agg(status) from private.email_log where athlete_id = v_b), array['no_recipient'], 'and is logged as having no recipient');

  -- a disabled coordinator is not emailed
  update public.app_user set status = 'disabled' where user_id = us;
  insert into public.athlete_note (athlete_id, sender, sender_user_id, body) values (v_a, 'athlete', ua, 'while the coordinator is off');
  return next ok(not exists (select 1 from private.email_log where athlete_id = v_a and recipient_user_id = us), 'a switched-off coordinator is not emailed');
  return next is((select count(*) from private.email_log where athlete_id = v_a and status = 'no_recipient'), 1::bigint, 'it is logged as nobody to tell');
end;
$f$;

create function tests.test_a_mail_failure_never_stops_the_note() returns setof text language plpgsql as $f$
declare
  ua uuid; v_a uuid;
begin
  perform tests.world(); perform tests.set_up_mail();
  ua := tests.gid('user_a'); v_a := tests.gid('athlete_a');
  -- make the trigger fail part way: it cannot write a "queued" row
  alter table private.email_log add constraint boom check (status <> 'queued');

  return next is(tests.q_affected(ua, format($q$insert into public.athlete_note (athlete_id, body) values (%L, 'Still saved')$q$, v_a)), 1::bigint, 'the note saves even though mail failed');
  return next is((select count(*) from public.athlete_note where athlete_id = v_a), 1::bigint, 'and is there');
  return next is((select array_agg(status) from private.email_log where athlete_id = v_a), array['failed'], 'the failure is logged, with no half-written queued rows');
  return next ok((select error from private.email_log where athlete_id = v_a) is not null, 'with the reason');
end;
$f$;

create function tests.test_the_mail_log_is_closed_to_the_app() returns setof text language plpgsql as $f$
begin
  return next ok(not has_table_privilege('authenticated', 'private.email_log', 'select'), 'signed-in users cannot read the mail log');
  return next ok(not has_table_privilege('anon', 'private.email_log', 'select'), 'nor can anonymous visitors');
  return next ok(not has_function_privilege('authenticated', 'private.notify_note_email()', 'execute'), 'nobody can call the trigger function directly');
  return next ok(not has_schema_privilege('authenticated', 'admin', 'usage'), 'the admin view of the log is out of reach of the app');
end;
$f$;

select * from runtests('tests'::name);

rollback;
