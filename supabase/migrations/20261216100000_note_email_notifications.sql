-- Email when a note is added: a coordinator's note emails the athlete's login; an athlete's note emails the coordinators
-- assigned to them. (Notes cannot be edited, so there is no "updated" email.)
--
-- How it works
--   1. A new row in athlete_note fires private.notify_note_email() (after insert, so it can never block or undo the note).
--   2. The trigger works out who should be told, skips anyone who already got an email for this athlete in the last
--      15 minutes, and queues ONE asynchronous web request (pg_net) to the Edge Function `send-note-email`.
--   3. The function sends the email through Resend. The email says a note exists and links to it; the note text is never
--      put in an email (these are records about minors).
--   4. Every decision is written to private.email_log (queued, throttled, no_recipient, not_configured, failed).
--
-- Nothing is configured by this migration. The function address and its shared secret are stored by the administrator in
-- private.secret_setting (see supabase/functions/send-note-email/README.md). Until they are, notes work exactly as before and
-- the log says "not_configured".
--
-- To see what happened:  select * from admin.email_activity order by created_at desc limit 50;

create extension if not exists pg_net;

-- ---------------------------------------------------------------------------------------------
-- The log. Closed to every API role, like private.secret_setting; the owner reads it in the dashboard.
-- Holds ids only (no email addresses, no note text).
-- ---------------------------------------------------------------------------------------------
create table private.email_log (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  kind text not null default 'note',
  note_id uuid references public.athlete_note (id) on delete cascade,
  athlete_id uuid references public.athlete (id) on delete cascade,
  recipient_user_id uuid references auth.users (id) on delete cascade,
  status text not null check (status in ('queued', 'throttled', 'no_recipient', 'not_configured', 'failed')),
  request_id bigint,
  error text
);

create index email_log_recent_idx on private.email_log (recipient_user_id, athlete_id, created_at desc);
create index email_log_note_idx on private.email_log (note_id);

revoke all on table private.email_log from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- The trigger. SECURITY DEFINER because the person adding the note cannot read other people's email addresses.
-- Any error is caught and logged: a mail problem must never stop a note from being saved.
-- ---------------------------------------------------------------------------------------------
create function private.notify_note_email() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_window constant interval := interval '15 minutes';
  v_url text;
  v_secret text;
  v_athlete_name text;
  v_sender_name text;
  v_recipients jsonb := '[]'::jsonb;
  v_candidates integer := 0;
  r record;
  v_request bigint;
begin
  begin
    select s.value into v_url from private.secret_setting s where s.key = 'email_function_url';
    select s.value into v_secret from private.secret_setting s where s.key = 'email_function_secret';
    if nullif(btrim(v_url), '') is null or nullif(btrim(v_secret), '') is null then
      insert into private.email_log (note_id, athlete_id, status) values (new.id, new.athlete_id, 'not_configured');
      return new;
    end if;

    select a.first_name || ' ' || a.last_name into v_athlete_name from public.athlete a where a.id = new.athlete_id;

    if new.sender = 'staff' then
      v_sender_name := coalesce(
        (select nullif(btrim(sp.first_name || ' ' || sp.last_name), '') from public.staff_profile sp where sp.user_id = new.sender_user_id),
        'Your coordinator');
    else
      v_sender_name := v_athlete_name;
    end if;

    -- Who is told: the athlete's login for a coordinator's note; the assigned coordinators for an athlete's note.
    -- Only active accounts with an email address.
    for r in
      select a.user_id as user_id, u.email::text as email, a.first_name as first_name, 'athlete'::text as audience,
             '/notes'::text as path
        from public.athlete a
        join public.app_user au on au.user_id = a.user_id and au.status = 'active'
        join auth.users u on u.id = a.user_id
       where new.sender = 'staff' and a.id = new.athlete_id and nullif(btrim(u.email), '') is not null
      union all
      select s.staff_user_id, u.email::text, coalesce(nullif(btrim(sp.first_name), ''), 'there'), 'staff',
             '/staff/athlete/' || new.athlete_id::text || '/notes'
        from public.athlete_staff_assignment s
        join public.staff_profile sp on sp.user_id = s.staff_user_id
        join public.app_user au on au.user_id = s.staff_user_id and au.status = 'active'
        join auth.users u on u.id = s.staff_user_id
       where new.sender = 'athlete' and s.athlete_id = new.athlete_id and nullif(btrim(u.email), '') is not null
         and s.staff_user_id <> new.sender_user_id
    loop
      v_candidates := v_candidates + 1;
      if exists (
        select 1 from private.email_log l
         where l.recipient_user_id = r.user_id and l.athlete_id = new.athlete_id
           and l.status = 'queued' and l.created_at > now() - c_window
      ) then
        insert into private.email_log (note_id, athlete_id, recipient_user_id, status)
        values (new.id, new.athlete_id, r.user_id, 'throttled');
      else
        insert into private.email_log (note_id, athlete_id, recipient_user_id, status)
        values (new.id, new.athlete_id, r.user_id, 'queued');
        v_recipients := v_recipients || jsonb_build_array(jsonb_build_object(
          'user_id', r.user_id, 'email', r.email, 'first_name', r.first_name, 'audience', r.audience, 'path', r.path));
      end if;
    end loop;

    if v_candidates = 0 then
      insert into private.email_log (note_id, athlete_id, status) values (new.id, new.athlete_id, 'no_recipient');
      return new;
    end if;

    if jsonb_array_length(v_recipients) > 0 then
      v_request := net.http_post(
        url := v_url,
        body := jsonb_build_object(
          'type', 'note',
          'note_id', new.id,
          'kind', new.kind,
          'sender_name', v_sender_name,
          'recipients', v_recipients),
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-webhook-secret', v_secret),
        timeout_milliseconds := 10000);
      update private.email_log set request_id = v_request where note_id = new.id and status = 'queued';
    end if;
  exception when others then
    -- The block above is undone; keep only the fact that it failed.
    insert into private.email_log (note_id, athlete_id, status, error) values (new.id, new.athlete_id, 'failed', left(sqlerrm, 500));
  end;
  return new;
end;
$$;

revoke all on function private.notify_note_email() from public, anon, authenticated;

create trigger notify_note_email after insert on public.athlete_note
for each row execute function private.notify_note_email();

-- ---------------------------------------------------------------------------------------------
-- For the administrator: what was decided, and what the mail function answered.
-- The answer (http_status, response) is kept by pg_net for only about six hours; the Resend dashboard keeps the long history.
-- ---------------------------------------------------------------------------------------------
create view admin.email_activity with (security_invoker = true) as
select
  l.created_at,
  l.kind,
  l.status,
  u.email::text as recipient,
  a.first_name || ' ' || a.last_name as about_athlete,
  r.status_code as http_status,
  coalesce(l.error, r.error_msg, left(r.content, 300)) as detail
from private.email_log l
left join auth.users u on u.id = l.recipient_user_id
left join public.athlete a on a.id = l.athlete_id
left join net._http_response r on r.id = l.request_id;
