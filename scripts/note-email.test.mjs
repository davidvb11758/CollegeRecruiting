import assert from 'node:assert/strict'
import { test } from 'node:test'
import { handle, safeEqual } from '../supabase/functions/send-note-email/handler.ts'
import { escapeHtml, parsePayload, renderNoteEmail } from '../supabase/functions/send-note-email/template.ts'

const ENV = { EMAIL_WEBHOOK_SECRET: 'shh', RESEND_API_KEY: 're_test', EMAIL_FROM: 'Rockets <no-reply@example.org>', APP_URL: 'https://app.example.org/' }
const U1 = '11111111-1111-4111-8111-111111111111'
const U2 = '22222222-2222-4222-8222-222222222222'
const NOTE = '33333333-3333-4333-8333-333333333333'
const payload = (over = {}) => ({
  type: 'note', note_id: NOTE, kind: 'note', sender_name: 'Coach Kim',
  recipients: [{ user_id: U1, email: 'parent@example.com', first_name: 'Pat', audience: 'athlete', path: '/notes' }],
  ...over,
})
const post = (body, headers = { 'x-webhook-secret': 'shh' }) =>
  new Request('https://f.example/send', { method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body) })

test('safeEqual compares whole strings', () => {
  assert.equal(safeEqual('abc', 'abc'), true)
  assert.equal(safeEqual('abc', 'abd'), false)
  assert.equal(safeEqual('abc', 'abcd'), false)
  assert.equal(safeEqual('', 'x'), false)
})

test('the email links to the note and never contains the note text', () => {
  const m = renderNoteEmail({ kind: 'note', sender_name: 'Coach Kim' }, { first_name: 'Pat', path: '/notes' }, 'https://app.example.org/')
  assert.equal(m.subject, 'New note from Coach Kim - Rockets College Recruiting')
  assert.match(m.text, /https:\/\/app\.example\.org\/notes/)
  assert.match(m.html, /href="https:\/\/app\.example\.org\/notes"/)
  assert.match(m.text, /message is not included/)
  const q = renderNoteEmail({ kind: 'question', sender_name: 'Sam' }, { first_name: 'Pat', path: '/notes' }, 'https://x.org')
  assert.match(q.subject, /^New question from Sam/)
})

test('names are escaped in the HTML', () => {
  const m = renderNoteEmail({ kind: 'note', sender_name: '<script>x</script> & Co' }, { first_name: '"><img>', path: '/notes' }, 'https://x.org')
  assert.ok(!m.html.includes('<script>'))
  assert.ok(!m.html.includes('<img>'))
  assert.equal(escapeHtml(`<&>"'`), '&lt;&amp;&gt;&quot;&#39;')
})

test('a bad payload is refused', () => {
  assert.equal(parsePayload(null).ok, false)
  assert.equal(parsePayload(payload({ type: 'other' })).ok, false)
  assert.equal(parsePayload(payload({ note_id: 'nope' })).ok, false)
  assert.equal(parsePayload(payload({ sender_name: '  ' })).ok, false)
  assert.equal(parsePayload(payload({ recipients: [] })).ok, false)
  assert.equal(parsePayload(payload({ recipients: Array(21).fill(payload().recipients[0]) })).ok, false)
  const bad = (r) => parsePayload(payload({ recipients: [{ ...payload().recipients[0], ...r }] })).ok
  assert.equal(bad({ email: 'not-an-email' }), false)
  assert.equal(bad({ user_id: 'x' }), false)
  assert.equal(bad({ path: 'https://evil.example/' }), false)
  assert.equal(bad({ path: '//evil.example' }), false)
  assert.equal(bad({ path: '/a b' }), false)
  assert.equal(bad({}), true)
})

test('refuses a wrong method, a missing secret and a wrong secret', async () => {
  const never = async () => assert.fail('must not call Resend')
  assert.equal((await handle(new Request('https://f.example/', { method: 'GET' }), ENV, never)).status, 405)
  assert.equal((await handle(post(payload(), {}), ENV, never)).status, 401)
  assert.equal((await handle(post(payload(), { 'x-webhook-secret': 'wrong' }), ENV, never)).status, 401)
  assert.equal((await handle(post(payload()), { ...ENV, RESEND_API_KEY: '' }, never)).status, 500)
})

test('refuses a body that is not valid', async () => {
  const never = async () => assert.fail('must not call Resend')
  assert.equal((await handle(post(payload({ recipients: [] })), ENV, never)).status, 400)
  const notJson = new Request('https://f.example/', { method: 'POST', headers: { 'x-webhook-secret': 'shh' }, body: '{oops' })
  assert.equal((await handle(notJson, ENV, never)).status, 400)
})

test('sends one email per recipient through Resend, with the right fields', async () => {
  const calls = []
  const res = await handle(
    post(payload({ recipients: [...payload().recipients, { user_id: U2, email: 'kim@example.com', first_name: 'Kim', audience: 'staff', path: `/staff/athlete/${U1}/notes` }] })),
    ENV,
    async (url, init) => { calls.push({ url, init }); return { ok: true, status: 200 } },
  )
  assert.equal(res.status, 200)
  assert.equal(calls.length, 2)
  assert.equal(calls[0].url, 'https://api.resend.com/emails')
  assert.equal(calls[0].init.headers.Authorization, 'Bearer re_test')
  assert.equal(calls[0].init.headers['Idempotency-Key'], `note-${NOTE}-${U1}`)
  const sent = JSON.parse(calls[1].init.body)
  assert.deepEqual(sent.to, ['kim@example.com'])
  assert.equal(sent.from, ENV.EMAIL_FROM)
  assert.match(sent.text, new RegExp(`https://app\\.example\\.org/staff/athlete/${U1}/notes`))
  const answer = JSON.stringify(await res.json())
  assert.ok(!answer.includes('@'), 'the answer carries no email addresses')
})

test('a failed send is reported as an error, and the others still go out', async () => {
  let n = 0
  const res = await handle(
    post(payload({ recipients: [...payload().recipients, { user_id: U2, email: 'kim@example.com', first_name: 'Kim', audience: 'staff', path: '/notes' }] })),
    ENV,
    async () => (++n === 1 ? { ok: false, status: 422 } : { ok: true, status: 200 }),
  )
  assert.equal(res.status, 502)
  assert.equal(n, 2)
  const out = await res.json()
  assert.deepEqual(out.results.map((r) => r.sent), [false, true])
})

test('the answer says why Resend refused, without any address', async () => {
  const res = await handle(
    post(payload()),
    ENV,
    async () => ({ ok: false, status: 422, text: async () => JSON.stringify({ name: 'validation_error', message: 'Invalid `from` field. Got no-reply@bad for parent@example.com' }) }),
  )
  const out = await res.json()
  assert.equal(out.results[0].status, 422)
  assert.match(out.results[0].error, /^validation_error: Invalid `from` field/)
  assert.ok(!out.results[0].error.includes('@'), 'no address in the reason')
  const plain = await handle(post(payload()), ENV, async () => ({ ok: false, status: 500, text: async () => 'oops' }))
  assert.equal((await plain.json()).results[0].error, 'oops')
})

test('a network error is a failure, not a crash', async () => {
  const res = await handle(post(payload()), ENV, async () => { throw new Error('offline') })
  assert.equal(res.status, 502)
})
