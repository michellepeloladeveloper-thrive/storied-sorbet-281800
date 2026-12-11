// Eventflo API: the only code that talks to Netlify Database.
// Staff requests must carry a Netlify Identity token and belong to someone on the team (ems_members).
// Guests (RSVP links, public registration) can only call the narrow guest functions defined in the migration.
import { getDatabase } from '@netlify/database';

// Modern (non-Lambda) Netlify Function: Netlify injects the database connection automatically.
// NETLIFY_DB_URL is used explicitly when present, as a fallback.
let db;
const pool = () => (db ||= (process.env.NETLIFY_DB_URL ? getDatabase({ connectionString: process.env.NETLIFY_DB_URL }) : getDatabase())).pool;
const q = async (text, params = []) => (await pool().query(text, params)).rows;
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' } });
const deny = (message = 'You don’t have permission to do that.') => ({ data: null, error: { message, code: '42501' } });

/* ---------- Who is calling? ---------- */
const tokenCache = new Map();
async function userEmail(req) {
  const h = req.headers.get('authorization');
  if (!h || !/^Bearer\s+\S+/.test(h)) return null;
  const hit = tokenCache.get(h);
  if (hit && hit.exp > Date.now()) return hit.email;
  // Fall back to asking Netlify Identity directly whether the token is valid
  const base = new URL(req.url).origin;
  try {
    const r = await fetch(`${base}/.netlify/identity/user`, { headers: { authorization: h } });
    if (!r.ok) return null;
    const j = await r.json();
    const email = j && j.email ? String(j.email).toLowerCase() : null;
    if (email) { tokenCache.set(h, { email, exp: Date.now() + 60_000 }); if (tokenCache.size > 500) tokenCache.clear(); }
    return email;
  } catch { return null; }
}
const roleOf = async email => (await q('select role from ems_members where email = $1', [email]))[0]?.role || null;

/* ---------- Guest functions (no sign-in) ---------- */
const GUEST_RPC = {
  ems_guest_get: ['p_tok'],
  ems_guest_respond: ['p_tok', 'p_resp'],
  ems_public_get: ['p_event'],
  ems_public_register: ['p_event', 'p_vals', 'p_resp'],
  ems_guest_upload: ['p_tok', 'p_field', 'p_data'],
  ems_survey_get: ['p_pub', 'p_tok'],
  ems_survey_submit: ['p_pub', 'p_tok', 'p_answers', 'p_meta'],
};
const JSON_ARGS = new Set(['p_resp', 'p_vals', 'p_answers', 'p_meta']);
async function guestRpc(name, p) {
  const args = GUEST_RPC[name];
  const params = args.map(a => JSON_ARGS.has(a) ? JSON.stringify(p[a] ?? {}) : (p[a] == null ? null : String(p[a])));
  const ph = args.map((a, i) => `$${i + 1}${JSON_ARGS.has(a) ? '::jsonb' : '::text'}`).join(', ');
  try {
    const rows = await q(`select public.${name}(${ph}) as r`, params);
    return { data: rows[0] ? rows[0].r : null, error: null };
  } catch (e) { return { data: null, error: { message: e.message } }; }
}

/* ---------- Staff queries (a small, whitelisted query language) ---------- */
const TABLES = {
  ems_docs: { cols: 'key, data, version', filt: ['key', 'version'], order: 'key' },
  ems_members: { cols: 'email, role', filt: ['email'], order: 'email' },
};
const ROLES = ['admin', 'manager', 'checkin', 'viewer'];
const WRITERS = ['admin', 'manager', 'checkin'];
function whereSql(filters, not, params, t) {
  const parts = [];
  for (const f of filters) {
    if (!Array.isArray(f) || !t.filt.includes(f[0])) throw new Error('Unsupported filter');
    params.push(f[0] === 'email' ? String(f[1]).toLowerCase() : f[1]); parts.push(`${f[0]} = $${params.length}`);
  }
  if (not) {
    if (!Array.isArray(not) || not[0] !== 'key') throw new Error('Unsupported filter');
    params.push(String(not[1]).replace(/[\\%_]/g, m => '\\' + m) + '%'); parts.push(`key not like $${params.length}`);
  }
  return parts.length ? 'where ' + parts.join(' and ') : '';
}
async function runQuery(b, email, role) {
  const t = TABLES[b.table]; if (!t) return deny('Unknown table');
  const act = b.action; let filters = Array.isArray(b.filters) ? b.filters : [];
  if (!['select', 'update', 'upsert', 'delete'].includes(act)) return deny('Unknown action');
  if (b.table === 'ems_docs') {
    if (!role) return deny('Your account isn’t on the team.');
    if (act !== 'select' && !WRITERS.includes(role)) return deny('You have view-only access.');
    if (act === 'delete' && !['admin', 'manager'].includes(role)) return deny();
  } else if (act === 'select') {
    if (role !== 'admin') filters = [['email', email]];
  } else if (role !== 'admin') return deny('Only administrators can change team access.');
  const params = [];
  if (act === 'select') {
    const rows = await q(`select ${t.cols} from ${b.table} ${whereSql(filters, b.not, params, t)} order by ${t.order}`, params);
    return { data: b.single ? (rows[0] || null) : rows, error: null };
  }
  if (act === 'delete') {
    if (!filters.length) return deny('A delete needs a filter');
    await q(`delete from ${b.table} ${whereSql(filters, null, params, t)}`, params);
    return { data: null, error: null };
  }
  const p = b.payload || {};
  if (b.table === 'ems_docs') {
    if (act === 'update') {
      if (!filters.some(f => f[0] === 'key')) return deny('An update needs a key');
      params.push(JSON.stringify(p.data), +p.version);
      const rows = await q(`update ems_docs set data = $1::jsonb, version = $2, updated_at = now() ${whereSql(filters, null, params, t)} returning version`, params);
      return { data: rows, error: null };
    }
    if (!/^[A-Za-z0-9_-]{1,160}$/.test(String(p.key || ''))) return deny('Invalid record key');
    await q(`insert into ems_docs (key, data, version, updated_at) values ($1, $2::jsonb, $3, now())
             on conflict (key) do update set data = excluded.data, version = excluded.version, updated_at = now()`, [p.key, JSON.stringify(p.data), +p.version || 1]);
    return { data: null, error: null };
  }
  const em = String(p.email || '').toLowerCase().trim();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(em) || !ROLES.includes(p.role)) return deny('Invalid team member');
  if (act === 'update') { await q('update ems_members set role = $1 where email = $2', [p.role, em]); return { data: null, error: null }; }
  await q('insert into ems_members (email, role) values ($1, $2) on conflict (email) do update set role = excluded.role', [em, p.role]);
  return { data: null, error: null };
}

/* ---------- Entry point ---------- */
export default async (req) => {
  if (req.method !== 'POST') return json(405, { error: { message: 'Method not allowed' } });
  let b; try { b = JSON.parse((await req.text()) || '{}'); } catch { return json(400, { error: { message: 'Invalid request' } }); }
  try {
    if (b.op === 'rpc' && GUEST_RPC[b.name]) return json(200, await guestRpc(b.name, b.params || {}));
    const email = await userEmail(req);
    if (!email) return json(401, { data: null, error: { message: 'Please sign in again.', code: '401' } });
    if (b.op === 'rpc' && b.name === 'ems_bootstrap') {
      // The first person to sign in to an empty workspace becomes the administrator
      await q(`insert into ems_members (email, role) select $1, 'admin' where not exists (select 1 from ems_members) on conflict do nothing`, [email]);
      return json(200, { data: await roleOf(email), error: null });
    }
    const role = await roleOf(email);
    if (b.op === 'q') return json(200, await runQuery(b, email, role));
    if (!role) return json(200, deny('Your account isn’t on the team.'));
    if (b.op === 'list') {
      const rows = await q(`select key, version, octet_length(data::text) as size from ems_docs where key not like 'file-%' order by key`);
      return json(200, { data: rows.map(r => ({ ...r, size: +r.size })), error: null });
    }
    if (b.op === 'getmany') {
      const keys = (Array.isArray(b.keys) ? b.keys : []).slice(0, 200).map(String);
      return json(200, { data: keys.length ? await q('select key, data, version from ems_docs where key = any($1::text[])', [keys]) : [], error: null });
    }
    if (b.op === 'changes') {
      const now = +(await q('select (extract(epoch from clock_timestamp()) * 1000)::bigint as n'))[0].n;
      if (b.since == null) return json(200, { data: [], now, error: null });
      const rows = await q(`select key, version from ems_docs where updated_at > to_timestamp($1::double precision / 1000) and key not like 'file-%'`, [+b.since]);
      return json(200, { data: rows, now, error: null });
    }
    return json(400, { error: { message: 'Unknown operation' } });
  } catch (e) {
    console.error('Eventflo API error', e);
    return json(500, { data: null, error: { message: /relation .* does not exist/.test(e.message) ? 'The database isn’t set up yet. Redeploy so Netlify applies the migration.'
      : /not been configured to use Netlify Database/.test(e.message) ? 'Netlify Database isn’t connected to this site yet. In Netlify, open the site’s Database page and check a database exists, then trigger a new deploy from GitHub (not drag and drop). See README.md.'
      : 'Server error: ' + e.message } });
  }
};
