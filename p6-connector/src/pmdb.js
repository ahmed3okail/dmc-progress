// Path 2 — P6 Professional: read (and, only if allowed, write) the P6 database directly.
// P6 Professional keeps its data in a database whose tables have the same names and
// columns as an .xer file (PROJECT, PROJWBS, TASK, TASKPRED, ...):
//   - enterprise install : Oracle or Microsoft SQL Server (schema usually `admuser` / `dbo`)
//   - stand-alone install: SQLite file on the planner's PC (P6 18+; older ones used SQL Server Express / Oracle XE)
// Reading is safe. Writing straight into TASK is NOT supported by Oracle and skips P6's own
// checks, so it is OFF unless P6_WRITE=yes and P6_DB_WRITE=yes; after a write the planner
// opens the project in P6 and runs Schedule (F9).

const TABLES = ['PROJECT', 'PROJWBS', 'TASK', 'TASKPRED', 'TASKACTV', 'ACTVTYPE', 'ACTVCODE', 'TASKRSRC', 'RSRC', 'UMEASURE', 'PROJCOST', 'CALENDAR'];
const pad = n => String(n).padStart(2, '0');
const fmtDate = d => `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`;
const norm = row => { const o = {}; for (const [k, v] of Object.entries(row)) o[k.toLowerCase()] = v instanceof Date ? fmtDate(v) : (typeof v === 'bigint' ? Number(v) : v); return o; };
const chunk = (a, n) => { const out = []; for (let i = 0; i < a.length; i += n) out.push(a.slice(i, i + n)); return out; };

export async function openDb(env) {
  const kind = (env.P6_DB_KIND || '').toLowerCase();
  const schema = env.P6_DB_SCHEMA ? env.P6_DB_SCHEMA + '.' : '';
  let softDel = (env.P6_DB_SOFT_DELETE || 'yes') !== 'no'; // P6 marks deleted rows with delete_session_id
  let q, close;
  if (kind === 'sqlite') {
    const { DatabaseSync } = await import('node:sqlite');
    const db = new DatabaseSync(env.P6_DB_FILE, { readOnly: env.P6_DB_WRITE !== 'yes' });
    q = async (sql, p = []) => db.prepare(sql).all(...p).map(norm);
    q.run = async (sql, p = []) => db.prepare(sql).run(...p).changes;
    close = async () => db.close();
  } else if (kind === 'sqlserver' || kind === 'mssql') {
    const mssql = (await import('mssql')).default;
    const pool = await mssql.connect({ server: env.P6_DB_HOST, port: Number(env.P6_DB_PORT || 1433), database: env.P6_DB_NAME, user: env.P6_DB_USER, password: env.P6_DB_PASSWORD, options: { encrypt: env.P6_DB_ENCRYPT !== 'no', trustServerCertificate: env.P6_DB_TRUST_CERT === 'yes' } });
    const exec = async (sql, p) => { const r = pool.request(); let i = 0; p.forEach((v, k) => r.input('p' + k, v)); return r.query(sql.replace(/\?/g, () => '@p' + i++)); };
    q = async (sql, p = []) => (await exec(sql, p)).recordset.map(norm);
    q.run = async (sql, p = []) => (await exec(sql, p)).rowsAffected[0];
    close = async () => pool.close();
  } else if (kind === 'oracle') {
    const oracledb = (await import('oracledb')).default;
    const conn = await oracledb.getConnection({ user: env.P6_DB_USER, password: env.P6_DB_PASSWORD, connectString: env.P6_DB_CONNECT || `${env.P6_DB_HOST}:${env.P6_DB_PORT || 1521}/${env.P6_DB_NAME}` });
    const ora = sql => { let i = 0; return sql.replace(/\?/g, () => ':' + (++i)); };
    q = async (sql, p = []) => (await conn.execute(ora(sql), p, { outFormat: oracledb.OUT_FORMAT_OBJECT })).rows.map(norm);
    q.run = async (sql, p = []) => (await conn.execute(ora(sql), p, { autoCommit: true })).rowsAffected;
    close = async () => conn.close();
  } else throw new Error('P6_DB_KIND must be sqlite, sqlserver or oracle');
  const T = n => schema + n;
  // some installs have no delete_session_id column: detect it instead of failing
  if (softDel) { try { await q(`select delete_session_id from ${T('PROJECT')} where 1=0`); } catch { softDel = false; } }
  const live = softDel ? ' and delete_session_id is null' : '';

  return {
    kind,
    // real projects only (P6 keeps EPS nodes in PROJECT with project_flag = 'N')
    async listProjects() { try { return await q(`select proj_id, proj_short_name from ${T('PROJECT')} where project_flag = 'Y'${live}`); } catch { return q(`select proj_id, proj_short_name from ${T('PROJECT')} where 1=1${live}`); } },
    // All P6 tables for one project, filtered to what that project uses
    async readProject(code) {
      const P = await q(`select * from ${T('PROJECT')} where proj_short_name = ?${live}`, [code]);
      if (!P.length) throw new Error('P6 project not found: ' + code);
      const pid = P[0].proj_id, by = n => q(`select * from ${T(n)} where proj_id = ?${live}`, [pid]);
      const out = { PROJECT: P, PROJWBS: await by('PROJWBS'), TASK: await by('TASK'), TASKPRED: await by('TASKPRED'), TASKACTV: await by('TASKACTV'), TASKRSRC: await by('TASKRSRC'), PROJCOST: await by('PROJCOST') };
      const inList = async (table, col, ids) => { const rows = []; for (const c of chunk([...new Set(ids.filter(v => v != null))], 500)) rows.push(...await q(`select * from ${T(table)} where ${col} in (${c.map(() => '?').join(',')})`, c)); return rows; };
      out.ACTVCODE = await inList('ACTVCODE', 'actv_code_id', out.TASKACTV.map(x => x.actv_code_id));
      out.ACTVTYPE = await inList('ACTVTYPE', 'actv_code_type_id', out.TASKACTV.map(x => x.actv_code_type_id));
      out.RSRC = await inList('RSRC', 'rsrc_id', out.TASKRSRC.map(x => x.rsrc_id));
      out.UMEASURE = await inList('UMEASURE', 'unit_id', out.RSRC.map(x => x.unit_id));
      out.CALENDAR = await inList('CALENDAR', 'clndr_id', out.TASK.map(x => x.clndr_id).concat([P[0].clndr_id]));
      return out;
    },
    // Write progress back (only when allowed). rows: {key (task_id), aS, aF, pct, pt, remDays}
    async writeProgress(rows, who) {
      let n = 0;
      for (const r of rows) {
        const status = r.aF ? 'TK_Complete' : r.aS ? 'TK_Active' : 'TK_NotStart';
        const sets = ['status_code = ?', 'act_start_date = ?', 'act_end_date = ?', 'update_date = ?', 'update_user = ?'];
        const vals = [status, r.aS ? new Date(r.aS + 'T08:00:00Z') : null, r.aF ? new Date(r.aF + 'T17:00:00Z') : null, new Date(), String(who || 'injaz').slice(0, 30)];
        if (kind === 'sqlite') for (const i of [1, 2, 3]) if (vals[i]) vals[i] = fmtDate(vals[i]); // SQLite stores text
        if (r.pt === 'P') { sets.push('phys_complete_pct = ?'); vals.push(r.pct); }
        if (r.aF) { sets.push('remain_drtn_hr_cnt = ?'); vals.push(0); }
        else if (r.pt === 'D' && r.remDays != null) { sets.push('remain_drtn_hr_cnt = ?'); vals.push(r.remDays * 8); }
        n += await q.run(`update ${T('TASK')} set ${sets.join(', ')} where task_id = ?`, [...vals, r.key]);
      }
      return n;
    },
    close,
  };
}
export { TABLES };
