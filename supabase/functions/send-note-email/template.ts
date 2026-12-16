// The email wording for a new note. Pure functions (no network, no Deno), so they can be tested with Node.
// The note text is NEVER part of the email: it only says that a note exists and links to it.

export type Recipient = {
  user_id: string
  email: string
  first_name: string
  audience: 'athlete' | 'staff'
  path: string
}

export type NotePayload = {
  type: 'note'
  note_id: string
  kind: 'note' | 'question'
  sender_name: string
  recipients: Recipient[]
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/
const MAX_RECIPIENTS = 20

export const escapeHtml = (s: string) =>
  s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;')

const str = (v: unknown, max: number) => (typeof v === 'string' ? v.trim().slice(0, max) : '')

/** Checks what the database sent. Returns the payload, or the reason it was refused. */
export function parsePayload(input: unknown): { ok: true; value: NotePayload } | { ok: false; error: string } {
  if (typeof input !== 'object' || input === null) return { ok: false, error: 'body must be an object' }
  const p = input as Record<string, unknown>
  if (p.type !== 'note') return { ok: false, error: 'unknown type' }
  if (typeof p.note_id !== 'string' || !UUID.test(p.note_id)) return { ok: false, error: 'bad note_id' }
  const kind = p.kind === 'question' ? 'question' : 'note'
  const sender = str(p.sender_name, 120)
  if (!sender) return { ok: false, error: 'missing sender_name' }
  if (!Array.isArray(p.recipients) || p.recipients.length === 0 || p.recipients.length > MAX_RECIPIENTS) {
    return { ok: false, error: 'recipients must be 1 to ' + MAX_RECIPIENTS }
  }
  const recipients: Recipient[] = []
  for (const raw of p.recipients) {
    const r = (raw ?? {}) as Record<string, unknown>
    const email = str(r.email, 254)
    const path = str(r.path, 200)
    if (typeof r.user_id !== 'string' || !UUID.test(r.user_id)) return { ok: false, error: 'bad recipient user_id' }
    if (!EMAIL.test(email)) return { ok: false, error: 'bad recipient email' }
    // A path inside the app only: never another site.
    if (!path.startsWith('/') || path.startsWith('//') || path.includes('\\') || /[\s<>"']/.test(path)) {
      return { ok: false, error: 'bad recipient path' }
    }
    recipients.push({
      user_id: r.user_id,
      email,
      first_name: str(r.first_name, 80) || 'there',
      audience: r.audience === 'staff' ? 'staff' : 'athlete',
      path,
    })
  }
  return { ok: true, value: { type: 'note', note_id: p.note_id, kind, sender_name: sender, recipients } }
}

export function renderNoteEmail(
  payload: Pick<NotePayload, 'kind' | 'sender_name'>,
  recipient: Pick<Recipient, 'first_name' | 'path'>,
  appUrl: string,
): { subject: string; html: string; text: string } {
  const what = payload.kind === 'question' ? 'question' : 'note'
  const link = appUrl.replace(/\/+$/, '') + recipient.path
  const subject = `New ${what} from ${payload.sender_name} - Rockets College Recruiting`
  const line = `${payload.sender_name} sent you a new ${what} in Rockets College Recruiting.`
  const privacy = 'For privacy, the message is not included in this email. Sign in to read it and reply.'
  const text = [
    `Hi ${recipient.first_name},`,
    '',
    line,
    '',
    `Open it here: ${link}`,
    '',
    privacy,
    '',
    'You get this email because you have a Rockets College Recruiting account.',
  ].join('\n')
  const html = `<div style="font-family:Arial,Helvetica,sans-serif;font-size:16px;line-height:1.5;color:#111">
<p>Hi ${escapeHtml(recipient.first_name)},</p>
<p>${escapeHtml(line)}</p>
<p><a href="${escapeHtml(link)}" style="display:inline-block;padding:10px 16px;background:#111;color:#fff;text-decoration:none;border-radius:4px">Open the ${what}</a></p>
<p style="color:#555;font-size:14px">${escapeHtml(privacy)}</p>
<p style="color:#555;font-size:14px">You get this email because you have a Rockets College Recruiting account.</p>
</div>`
  return { subject, html, text }
}
