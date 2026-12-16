// Edge Function: send-note-email. Called by the database (pg_net) when a note is added. See README.md.
// Deployed WITHOUT the Supabase JWT check (the database sends no JWT); the shared secret in x-webhook-secret is the check.
import { handle } from './handler.ts'

Deno.serve((req) =>
  handle(req, Deno.env.toObject(), (url, init) => fetch(url, init)),
)
