# send-note-email

Sends the "you have a new note" email. The database calls it (through `pg_net`) each time a row is added to `athlete_note`:

- a **coordinator's** note emails the **athlete's login** (usually the parent);
- an **athlete's** note emails the **coordinators assigned** to that athlete.

The email only says a note exists and links to it. **The note text is never put in an email** (records about minors). Notes cannot be edited, so only new notes send email. One email per person per athlete per 15 minutes: later notes in that window are not emailed separately (the first email's link opens the full conversation).

Who decides what: the trigger `private.notify_note_email()` (migration `20261216100000_note_email_notifications`) picks the recipients, applies the 15-minute limit and logs every decision. This function only checks the request and sends. A mail problem never stops a note from being saved.

## One-time setup (per environment: DEV now, PROD at go-live)

1. **Resend**: the club's domain must be verified (the launch checklist item for password reset is the same step). Create a **new API key** for this function (separate from the one used for Supabase's own auth emails, so either can be rotated alone).
2. **Pick a secret**: any long random string (for example 40+ characters). Call it `<SECRET>`.
3. **Function secrets** (Supabase dashboard → Edge Functions → Secrets, or `npx supabase secrets set NAME=value --project-ref <ref>`):

   | Name | Value |
   |---|---|
   | `RESEND_API_KEY` | the new Resend key |
   | `EMAIL_FROM` | `Rockets College Recruiting <no-reply@your-verified-domain>` |
   | `APP_URL` | the live address of the app, no trailing slash (the Cloudflare URL) |
   | `EMAIL_WEBHOOK_SECRET` | `<SECRET>` |

4. **Deploy**: `npm run functions:deploy` (needs `npx supabase login` and the project linked: `npm run db:link:dev`). It deploys without the Supabase login-token check, because the database sends none; the shared secret is the check.
5. **Apply the migration**: `npm run db:push` (if not already).
6. **Tell the database where the function is** (SQL Editor, run once; the second value must equal `<SECRET>`):

   ```sql
   insert into private.secret_setting (key, value) values
     ('email_function_url',    'https://<project-ref>.supabase.co/functions/v1/send-note-email'),
     ('email_function_secret', '<SECRET>')
   on conflict (key) do update set value = excluded.value;
   ```

   Until this is done, notes work as before and the log says `not_configured`. To switch email off again, delete those two rows.

7. **Try it** (DEV): sign in as a test athlete with an assigned coordinator, add a note, and check the coordinator's inbox (and spam). Then:

   ```sql
   select * from admin.email_activity order by created_at desc limit 20;
   ```

   `status`: `queued` (handed to the function; `http_status` 200 means Resend accepted it), `throttled` (inside the 15 minutes), `no_recipient` (nobody assigned, or the account is switched off), `not_configured`, `failed` (see `detail`). The function's answer is kept for about six hours; Resend's dashboard keeps the full history.

Never put the Resend key or the secret in the app, in git, or in chat. If either is exposed, rotate it (new Resend key → `supabase secrets set`; new secret → function secret and the `secret_setting` row).

## Adding another email later

Add a new `type` in `template.ts` (`parsePayload` and a render function), a branch in `handler.ts`, and a trigger in a new migration that queues the same kind of request and logs to `private.email_log`. Add Node tests in `scripts/note-email.test.mjs` and database tests under `supabase/tests`.

## Tests

- `npm run test:scripts`: the function's wording, validation, secret check and Resend call (with Resend faked).
- `npm run db:test` / `npm run db:dryrun:tests`: file `68_note_email` checks the trigger.
