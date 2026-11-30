// Injaz side: talks to Supabase (cloud or self-hosted) through its normal REST API,
// signed in as a dedicated Injaz account with the Planning role (e.g. `p6.sync`).
// No service-role key is needed: every write goes through the same RLS policies and
// workflow triggers as a planner using the app, and the audit log shows that account.

export function injazClient(env, fetchImpl = fetch) {
  const url = String(env.INJAZ_URL || '').replace(/\/+$/, '');
  const key = env.INJAZ_KEY; // publishable / anon key (the same one as config.js)
  if (!url || !key) throw new Error('INJAZ_URL and INJAZ_KEY must be set');
  const email = /@/.test(env.INJAZ_USER || '') ? env.INJAZ_USER : `${env.INJAZ_USER}@dmc.local`;
  let token = '', uid = '';
  const call = async (method, path, body, extra = {}) => {
    const h = Object.assign({ apikey: key, Authorization: 'Bearer ' + (token || key), Accept: 'application/json' }, extra);
    if (body !== undefined) h['Content-Type'] = 'application/json';
    const r = await fetchImpl(url + path, { method, headers: h, body: body !== undefined ? JSON.stringify(body) : undefined });
    const txt = await r.text();
    if (!r.ok) throw new Error(`Injaz ${method} ${path.split('?')[0]} → ${r.status} ${txt.slice(0, 300)}`);
    return txt ? JSON.parse(txt) : null;
  };
  const sel = async (table, query) => { const out = []; for (let i = 0; i < 200000; i += 1000) { const rows = await call('GET', `/rest/v1/${table}?${query}`, undefined, { Range: `${i}-${i + 999}`, 'Range-Unit': 'items' }); out.push(...rows); if (rows.length < 1000) break; } return out; };
  const enc = encodeURIComponent;

  return {
    get uid() { return uid; },
    async login() {
      const r = await call('POST', '/auth/v1/token?grant_type=password', { email, password: env.INJAZ_PASSWORD });
      token = r.access_token; uid = r.user && r.user.id;
      const me = await call('GET', `/rest/v1/profiles?select=role,active&id=eq.${uid}`);
      if (!me.length || !me[0].active || !['planner', 'admin'].includes(me[0].role)) throw new Error('The Injaz sync account must be an active Planning (or admin) user');
      return me[0];
    },
    setting: async k => { const r = await call('GET', `/rest/v1/app_settings?select=value&key=eq.${enc(k)}`); return r.length ? r[0].value : null; },
    project: async code => (await call('GET', `/rest/v1/projects?select=id,code,region,work_days&code=eq.${enc(code)}`))[0] || null,
    activities: pid => sel('activities', `select=id,code&project_id=eq.${enc(pid)}`),
    approvedWithUpdates: async pid => sel('progress_updates', `select=activity_id,activities!inner(project_id)&status=eq.approved&activities.project_id=eq.${enc(pid)}`),
    // latest approved progress per activity (not the opening balance — that came from P6)
    approvedProgress: pid => sel('progress_updates', `select=id,activity_id,pct,actual_start,actual_finish,remaining_days,reviewed_at,source,activities!inner(project_id,code)&status=eq.approved&source=neq.opening&activities.project_id=eq.${enc(pid)}&order=reviewed_at.asc`),
    pushedLog: pid => sel('p6_push_log', `select=update_id&project_id=eq.${enc(pid)}`),
    async upsert(table, rows, onConflict) {
      for (let i = 0; i < rows.length; i += 500) await call('POST', `/rest/v1/${table}${onConflict ? '?on_conflict=' + onConflict : ''}`, rows.slice(i, i + 500), { Prefer: 'resolution=merge-duplicates,return=minimal' });
    },
    async insert(table, rows) { for (let i = 0; i < rows.length; i += 500) await call('POST', `/rest/v1/${table}`, rows.slice(i, i + 500), { Prefer: 'return=minimal' }); },
    async insertOne(table, row) { const r = await call('POST', `/rest/v1/${table}`, row, { Prefer: 'return=representation' }); return r && r[0]; },
    async patch(table, filter, row) { await call('PATCH', `/rest/v1/${table}?${filter}`, row, { Prefer: 'return=minimal' }); },
  };
}
