// The request handling for send-note-email, separate from Deno so Node can test it.
import { parsePayload, renderNoteEmail } from './template.ts'

export type Env = {
  EMAIL_WEBHOOK_SECRET?: string
  RESEND_API_KEY?: string
  EMAIL_FROM?: string
  APP_URL?: string
}

type Fetch = (
  url: string,
  init: { method: string; headers: Record<string, string>; body: string },
) => Promise<{ ok: boolean; status: number; text?: () => Promise<string> }>

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

/** Same answer in the same time, however many leading characters match. */
export function safeEqual(a: string, b: string): boolean {
  let diff = a.length ^ b.length
  const n = Math.max(a.length, b.length)
  for (let i = 0; i < n; i++) diff |= (a.charCodeAt(i) || 0) ^ (b.charCodeAt(i) || 0)
  return diff === 0
}

/** Why Resend refused (its error name and message), with anything that looks like an address removed. */
async function resendReason(res: { text?: () => Promise<string> }): Promise<string> {
  try {
    const raw = res.text ? await res.text() : ''
    let reason = raw
    try {
      const j = JSON.parse(raw) as { name?: unknown; message?: unknown }
      reason = [j.name, j.message].filter((x) => typeof x === 'string').join(': ') || raw
    } catch {
      // not JSON: keep the text
    }
    return reason.replace(/[^\s<>"']+@[^\s<>"']+/g, '[address]').slice(0, 300)
  } catch {
    return ''
  }
}

export async function handle(req: Request, env: Env, doFetch: Fetch): Promise<Response> {
  if (req.method !== 'POST') return json(405, { error: 'POST only' })
  if (!env.EMAIL_WEBHOOK_SECRET || !env.RESEND_API_KEY || !env.EMAIL_FROM || !env.APP_URL) {
    return json(500, { error: 'function is not configured' })
  }
  if (!safeEqual(req.headers.get('x-webhook-secret') ?? '', env.EMAIL_WEBHOOK_SECRET)) {
    return json(401, { error: 'not allowed' })
  }

  let body: unknown
  try {
    body = await req.json()
  } catch {
    return json(400, { error: 'body is not JSON' })
  }
  const parsed = parsePayload(body)
  if (!parsed.ok) return json(400, { error: parsed.error })
  const payload = parsed.value

  // Results carry ids only, never addresses: the database keeps this answer for a few hours.
  const results: { user_id: string; sent: boolean; status: number; error?: string }[] = []
  for (const r of payload.recipients) {
    const mail = renderNoteEmail(payload, r, env.APP_URL)
    let status = 0
    let sent = false
    let error: string | undefined
    try {
      const res = await doFetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${env.RESEND_API_KEY}`,
          'Content-Type': 'application/json',
          // A repeat of the same request never sends a second email.
          'Idempotency-Key': `note-${payload.note_id}-${r.user_id}`,
        },
        body: JSON.stringify({ from: env.EMAIL_FROM, to: [r.email], subject: mail.subject, html: mail.html, text: mail.text }),
      })
      status = res.status
      sent = res.ok
      if (!res.ok) error = await resendReason(res)
    } catch {
      status = 0
      error = 'could not reach Resend'
    }
    results.push(error ? { user_id: r.user_id, sent, status, error } : { user_id: r.user_id, sent, status })
  }
  return json(results.every((x) => x.sent) ? 200 : 502, { results })
}
