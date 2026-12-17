# Launch checklist (WP10 sign-off)

`[x]` = done and checked by an automated test or script (how to re-run it is shown). `[ ]` = needs the administrator. Tick each box and date it before sharing the link with families.

## Security

- [x] Row-level security is on for every table; every view runs with the caller's rights; signed-out users have no access to anything; signed-in users have only the reviewed grants; role, status and ownership columns cannot be written from the app. Re-run: `npm run db:test` (file `70_security_audit`). It fails if a later change loosens any of this.
- [x] Who-can-see-what behaviour (athlete, coordinator, other coordinator, administrator, signed-out) is tested. Re-run: `npm run db:test` (files 20, 30, 50, 60).
- [x] The four acceptance walkthroughs of the plan (athlete from sign-up to a logged email; coordinator on assigned athletes; the athlete sees the coordinator's edit; the attack checks) pass through the real roles. Re-run: `npm run db:test` (file `80_walkthroughs`).
- [x] No Supabase service or secret key in the app or the repo: checked on every push by CI (source files) and by `npm run check:bundle` after a build (the finished site). The only key the site holds is the public one.
- [ ] Cloudflare → Settings → Build → Build variables hold only `VITE_SUPABASE_URL` and the **publishable** key (not the secret key). Add `&& npm run check:bundle` to the build command so a bad build cannot deploy.
- [ ] Supabase → Project Settings → API (Data API): exposed schemas are `public` only (never `private` or `auth`).
- [ ] Supabase Auth settings applied as in `supabase/auth-settings.md`: Confirm email **off**, minimum password 8, anonymous sign-ins off, Site URL and the `/reset-password` redirect set to the live address.
- [ ] Password reset works end to end (Resend domain verified, SMTP saved in Supabase, a real reset email received and the link opens the app's reset page).
- [ ] The shared sign-up code is set, and a new sign-up with a wrong code is refused.
- [ ] The Resend key and database password exist only in their own dashboards (not in chat, files or the repo).

## Note emails

- [x] The trigger, the 15-minute limit, the "a mail error never blocks a note" rule and the log are tested. Re-run: `npm run db:test` (file `68_note_email`) and `npm run test:scripts` (the function).
- [x] Confirmed working on DEV by the administrator (Dec 2026).
- [ ] Resend domain `recruiting.iowarockets.com` verified, `EMAIL_FROM` is `Rockets College Recruiting <no-reply@recruiting.iowarockets.com>`, and the Resend key is allowed for that domain.
- [ ] On PROD at go-live, repeat the setup in `supabase/functions/send-note-email/README.md`: push the migration, deploy the function, set the four function secrets (new random `EMAIL_WEBHOOK_SECRET`; `APP_URL` is the live address), run the `secret_setting` insert with PROD's own function address, then add a note each way and check `admin.email_activity`.
- [ ] Tell families and coordinators to mark the first email "not spam" (the guides say so).

## Backups and recovery

- [x] Export and restore rehearsal built and proved on DEV: `npm run backup:data`, then `npm run backup:check -- backups/<folder>`. The first rehearsal restored all 24 tables identically; a deliberately damaged copy was detected.
- [ ] Take a fresh export just before launch, copy it to encrypted storage, and run the rehearsal on it (PASSED).
- [ ] Put a weekly reminder in your calendar for the backup and the 10-minute log look (see the runbook).
- [ ] Optional but recommended: a full restore test into a scratch Supabase project (the runbook's disaster steps), to prove the part the rehearsal cannot: signing up again and restoring by email.

## Monitoring

- [x] A crashed screen shows a plain message and a Reload button instead of a blank page (tested).
- [ ] Decide whether to add online error reporting (for example Sentry's free plan). It is not built: it would send technical details of every error to an outside service, so it is your call. Without it, errors are found in the browser console and in the Supabase logs during the weekly look.
- [ ] Do the first weekly look at Supabase logs now, so you know what normal looks like.

## Quality

- [x] Accessibility baseline: 28 automated checks (labels, roles, landmarks, ids, form errors) over every main screen for families and staff. Re-run: `cd app && npm test`.
- [x] Colour contrast measured for the black-and-gold theme (2026-10-27): every text and background pair passes WCAG AA (lowest text pair 7.4:1, red error text on charcoal; body text 17:1, gold 13 to 15:1, black on gold buttons 15:1); input outlines are 3.5:1. Card borders (1.5:1) are decoration only.
- [x] Layout has no fixed widths; the page is built for 360px; main buttons and inputs are 44px tall. The built site is split so only staff download the staff screens.
- [ ] Hand pass on a real phone (iPhone Safari and Android Chrome) and keyboard pass on a computer, using the steps at the end of the runbook. Note anything found.
- [ ] Dry run (week 0): two or three friendly families try sign-up to a list of five colleges and a logged activity on their own phones, without help, using the task table in `PILOT-PLAYBOOK.md`. Blockers fixed (test first), stopwatch task near 10 minutes.

## Data and operations

- [x] Admin functions for creating a team, promoting staff, assigning, switching accounts off and deleting (in the `admin` schema, tested by `67_admin_functions.test.sql`; no app or API role can use them, `70_security_audit.test.sql`), and read-only scripts for export, history and pilot measures, with a script check. Re-run: `npm run db:test` and `npm run admin:check`.
- [ ] In the Supabase dashboard (DEV now, PROD at launch): **Project Settings → Data API → Exposed schemas** does NOT list `admin`. A test cannot check this setting.
- [x] `08_pilot_measures.sql` reads the pilot's success measures (and four safety checks) from the data, with no names; checked on made-up users. Re-run: `node scripts/admin-scripts-check.mjs 08`.
- [ ] Coordinators promoted (`admin.promote_to_staff`) and assigned their athletes (the administrator's **Assignments** screen, or `admin.assign_athletes`); each has signed in once and seen the roster. At least one administrator login exists (`admin.promote_to_staff` with `account_role => 'admin'`).
- [ ] A 30-minute briefing with the coordinators using `guides/COORDINATOR-GUIDE.md`; each makes one real college correction in week one.
- [ ] The family guide (`guides/FAMILY-GUIDE.md`) is sent with the link.
- [ ] Decide what to do with the test accounts and test colleges' data (delete with `admin.delete_athlete`, or keep as demo accounts).

## Freeze (from launch day)

- [ ] Write the launch date here: ________. From that day: no database resets, no edits to applied migrations, schema changes only by the steps in the runbook (backup first, dry run, push, test).
- [ ] `main` stays deployable. Fixes go in small commits; each push redeploys the site.
