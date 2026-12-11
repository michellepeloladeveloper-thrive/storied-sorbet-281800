// Eventflo email delivery: sends real email through Resend or Brevo and checks delivery status.
// Configure in Netlify → Site configuration → Environment variables, then redeploy:
//   EMAIL_FROM        e.g.  Eventflo <events@yourdomain.com>   (an address/domain verified with your provider)
//   RESEND_API_KEY    or    BREVO_API_KEY                        (one provider; Resend is used if both are set)
//   EMAIL_ACCESS_CODE (no-login version only) a code staff enter in Administration → Email delivery
const MODE = 'login'; // 'login' | 'nologin' (set by the build)
const MAX_BATCH = 50;

const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' } });
const env = k => (process.env[k] || '').trim();

function provider() {
  if (env('RESEND_API_KEY')) return 'resend';
  if (env('BREVO_API_KEY')) return 'brevo';
  return null;
}
function parseFrom(s) {
  const m = String(s || '').match(/^\s*(?:"?([^"<]*?)"?\s*)?<\s*([^>\s]+@[^>\s]+)\s*>\s*$/);
  if (m) return { name: (m[1] || '').trim(), email: m[2] };
  return /^[^\s@]+@[^\s@]+$/.test(String(s || '').trim()) ? { name: '', email: String(s).trim() } : null;
}
function configError() {
  const p = provider(), from = parseFrom(env('EMAIL_FROM'));
  if (!p) return 'No email provider is configured. In Netlify, add RESEND_API_KEY (or BREVO_API_KEY) and EMAIL_FROM under Site configuration → Environment variables, then redeploy.';
  if (!from) return 'EMAIL_FROM is missing or invalid. Set it to a sender your provider has verified, for example: Eventflo <events@yourdomain.com>. Then redeploy.';
  if (MODE === 'nologin' && !env('EMAIL_ACCESS_CODE')) return 'EMAIL_ACCESS_CODE is not set. Add it in Netlify (any private code your team will enter in Eventflo), then redeploy.';
  return null;
}

/* ---------- Who may send ---------- */
async function allowed(req) {
  if (MODE === 'nologin') {
    const code = req.headers.get('x-eventflo-code') || '';
    return code && env('EMAIL_ACCESS_CODE') && code === env('EMAIL_ACCESS_CODE') ? true : 'The email access code is missing or wrong. Enter it in Administration → Email delivery.';
  }
  const h = req.headers.get('authorization');
  if (!h || !/^Bearer\s+\S+/.test(h)) return 'Please sign in again.';
  let email = null;
  try {
    const r = await fetch(`${new URL(req.url).origin}/.netlify/identity/user`, { headers: { authorization: h } });
    if (r.ok) email = String((await r.json()).email || '').toLowerCase();
  } catch { }
  if (!email) return 'Your session has expired. Please sign in again.';
  try {
    const { getDatabase } = await import('@netlify/database');
    const db = process.env.NETLIFY_DB_URL ? getDatabase({ connectionString: process.env.NETLIFY_DB_URL }) : getDatabase();
    const res = await db.pool.query('select role from ems_members where email = $1', [email]);
    const role = res.rows[0]?.role;
    if (!['admin', 'manager'].includes(role)) return 'Only administrators and event managers can send email.';
  } catch (e) { return 'Couldn’t check your access: ' + e.message; }
  return true;
}

/* ---------- Providers ---------- */
async function sendOne(m, from) {
  const name = m.fromName || from.name;
  try {
    if (provider() === 'resend') {
      const r = await fetch('https://api.resend.com/emails', {
        method: 'POST', headers: { authorization: 'Bearer ' + env('RESEND_API_KEY'), 'content-type': 'application/json' },
        body: JSON.stringify({ from: name ? `${name.replace(/[<>"]/g, '')} <${from.email}>` : from.email, to: [m.to], subject: m.subject, html: m.html, text: m.text, ...(m.replyTo ? { reply_to: m.replyTo } : {}) })
      });
      const j = await r.json().catch(() => ({}));
      if (!r.ok) return { ok: false, error: `Resend ${r.status}: ${j.message || j.name || 'request rejected'}` };
      return { ok: true, id: 'resend:' + j.id };
    }
    const r = await fetch('https://api.brevo.com/v3/smtp/email', {
      method: 'POST', headers: { 'api-key': env('BREVO_API_KEY'), 'content-type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({ sender: { email: from.email, ...(name ? { name } : {}) }, to: [{ email: m.to, ...(m.toName ? { name: m.toName } : {}) }], subject: m.subject, htmlContent: m.html, textContent: m.text, ...(m.replyTo ? { replyTo: { email: m.replyTo } } : {}) })
    });
    const j = await r.json().catch(() => ({}));
    if (!r.ok) return { ok: false, error: `Brevo ${r.status}: ${j.message || j.code || 'request rejected'}` };
    return { ok: true, id: 'brevo:' + j.messageId };
  } catch (e) { return { ok: false, error: 'Couldn’t reach the email provider: ' + e.message }; }
}
// Map the provider's latest event to an Eventflo status: sent | delivered | bounced | failed
async function checkOne(pid) {
  const [p, id] = String(pid).split(/:(.+)/);
  try {
    if (p === 'resend' && env('RESEND_API_KEY')) {
      const r = await fetch('https://api.resend.com/emails/' + encodeURIComponent(id), { headers: { authorization: 'Bearer ' + env('RESEND_API_KEY') } });
      if (!r.ok) return { pid, s: null };
      const ev = (await r.json()).last_event || '';
      const s = ['delivered', 'opened', 'clicked'].includes(ev) ? 'delivered' : ev === 'bounced' ? 'bounced' : ['failed', 'canceled', 'complained'].includes(ev) ? 'failed' : 'sent';
      return { pid, s, detail: ev };
    }
    if (p === 'brevo' && env('BREVO_API_KEY')) {
      const r = await fetch('https://api.brevo.com/v3/smtp/statistics/events?limit=50&messageId=' + encodeURIComponent(id), { headers: { 'api-key': env('BREVO_API_KEY'), accept: 'application/json' } });
      if (!r.ok) return { pid, s: null };
      const evs = ((await r.json()).events || []).map(x => x.event);
      const s = evs.some(x => ['hardBounces', 'softBounces', 'invalid'].includes(x)) ? 'bounced' : evs.some(x => ['blocked', 'error', 'spam'].includes(x)) ? 'failed' : evs.some(x => ['delivered', 'opened', 'clicks', 'uniqueOpened'].includes(x)) ? 'delivered' : 'sent';
      return { pid, s, detail: evs.join(', ') };
    }
  } catch { }
  return { pid, s: null };
}

export default async (req) => {
  if (req.method !== 'POST') return json(405, { error: 'Method not allowed' });
  let b; try { b = JSON.parse((await req.text()) || '{}'); } catch { return json(400, { error: 'Invalid request' }); }
  const cfgErr = configError();
  if (b.op === 'config') return json(200, { configured: !cfgErr, provider: provider(), from: parseFrom(env('EMAIL_FROM'))?.email || null, error: cfgErr });
  if (cfgErr) return json(503, { error: cfgErr, code: 'not_configured' });
  const ok = await allowed(req);
  if (ok !== true) return json(403, { error: ok, code: 'forbidden' });
  if (b.op === 'send') {
    const list = Array.isArray(b.messages) ? b.messages.slice(0, MAX_BATCH) : [];
    const from = parseFrom(env('EMAIL_FROM'));
    const results = [];
    for (const m of list) {
      if (!m || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(m.to || ''))) { results.push({ key: m?.key, ok: false, error: 'Invalid recipient address' }); continue; }
      if (!m.subject || !(m.html || m.text)) { results.push({ key: m.key, ok: false, error: 'Message has no subject or body' }); continue; }
      results.push({ key: m.key, ...(await sendOne(m, from)) });
    }
    return json(200, { results });
  }
  if (b.op === 'check') {
    const ids = Array.isArray(b.ids) ? b.ids.slice(0, 100) : [];
    const out = []; for (const id of ids) out.push(await checkOne(id));
    return json(200, { results: out });
  }
  return json(400, { error: 'Unknown operation' });
};
