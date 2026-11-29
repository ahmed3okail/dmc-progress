// Test doubles: an in-memory Injaz (Supabase REST), a fake P6 EPPM REST API, and a P6-like SQLite database.
import { DatabaseSync } from 'node:sqlite';

const res = (status, body, headers = {}) => ({ ok: status < 300, status, headers: { get: k => headers[k.toLowerCase()] || null }, text: async () => body == null ? '' : JSON.stringify(body) });

// Sample schedule: project DEMO-1, 2 plots, WBS Construction › Plot 1 › Structure, 1 milestone, 1 procurement activity
export const SAMPLE = {
  project: { id: 1001, code: 'DEMO-1', name: 'Sample Tower' },
  wbs: [ // id, parent, name
    [2001, 1001, 'Construction'], [2002, 2001, 'Plot 1'], [2003, 2002, 'Structure'], [2004, 2002, 'Finishes'],
    [2005, 2001, 'Plot 2'], [2006, 2005, 'Structure'], [2007, 1001, 'Procurement'],
  ],
  tasks: [ // id, code, name, wbs, type, status, pctType, ps, pf, durHr, aS, aF, phys, remHr, cost
    [3001, 'A1000', 'Excavation', 2003, 'TT_Task', 'TK_Complete', 'CP_Phys', '2026-10-01 08:00', '2026-10-05 17:00', 40, '2026-10-01 08:00', '2026-10-06 17:00', 100, 0, 5000],
    [3002, 'A1010', 'Raft concrete', 2003, 'TT_Task', 'TK_Active', 'CP_Phys', '2026-10-06 08:00', '2026-10-15 17:00', 64, '2026-10-07 08:00', null, 40, 40, 20000],
    [3003, 'A1020', 'Block work', 2004, 'TT_Task', 'TK_NotStart', 'CP_Drtn', '2026-10-16 08:00', '2026-10-30 17:00', 96, null, null, 0, 96, 8000],
    [3004, 'A2000', 'Excavation plot 2', 2006, 'TT_Task', 'TK_NotStart', 'CP_Phys', '2026-11-01 08:00', '2026-11-05 17:00', 40, null, null, 0, 40, 5000],
    [3005, 'M100', 'Structure complete', 2003, 'TT_FinMile', 'TK_NotStart', 'CP_Phys', '2026-10-15 17:00', '2026-10-15 17:00', 0, null, null, 0, 0, 0],
    [3006, 'P100', 'Procure rebar', 2007, 'TT_Task', 'TK_Active', 'CP_Phys', '2026-09-01 08:00', '2026-09-20 17:00', 120, '2026-09-01 08:00', null, 50, 60, 0],
  ],
  preds: [[3002, 3001], [3003, 3002], [3005, 3002], [3004, 3005]], // succ, pred
  codeType: { id: 4001, name: 'Discipline' },
  codes: [[5001, 'ST', 'Structural'], [5002, 'AR', 'Architectural']],
  assign: [[3001, 5001], [3002, 5001], [3003, 5002], [3004, 5001]],
};

export function fakeEppm(S = SAMPLE) {
  const calls = [];
  const T2 = { TT_Task: 'Task Dependent', TT_FinMile: 'Finish Milestone' }, ST = { TK_Complete: 'Completed', TK_Active: 'In Progress', TK_NotStart: 'Not Started' }, PT = { CP_Phys: 'Physical', CP_Drtn: 'Duration' };
  const iso = v => v ? v.replace(' ', 'T') + ':00' : null;
  const acts = S.tasks.map(t => ({ ObjectId: t[0], Id: t[1], Name: t[2], ProjectObjectId: S.project.id, WBSObjectId: t[3], Type: T2[t[4]], Status: ST[t[5]], PercentCompleteType: PT[t[6]], PlannedStartDate: iso(t[7]), PlannedFinishDate: iso(t[8]), PlannedDuration: t[9], ActualStartDate: iso(t[10]), ActualFinishDate: iso(t[11]), PhysicalPercentComplete: t[12], RemainingDuration: t[13], PlannedTotalCost: t[14] }));
  const fetchImpl = async (url, o = {}) => {
    const u = new URL(url), path = u.pathname.replace(/^\/p6ws\/restapi/, ''), body = o.body ? JSON.parse(o.body) : null;
    calls.push({ method: o.method, path, body, query: u.search });
    if (path === '/login') return o.headers.Authorization ? res(200, null, { 'set-cookie': 'JSESSIONID=abc; Path=/' }) : res(401, { m: 'no' });
    if (!(o.headers.Cookie || '').includes('JSESSIONID=abc')) return res(401, { m: 'not logged in' });
    if (path === '/project') return res(200, [{ ObjectId: S.project.id, Id: S.project.code, Name: S.project.name, DataDate: '2026-11-20T08:00:00' }].filter(p => !u.searchParams.get('Filter') || u.searchParams.get('Filter').includes(p.Id)));
    if (path === '/wbs') return res(200, S.wbs.map(w => ({ ObjectId: w[0], ParentObjectId: w[1], Name: w[2], Code: w[2] })));
    if (path === '/activity' && o.method === 'GET') return res(200, acts);
    if (path === '/activity' && o.method === 'PUT') { body.forEach(b => Object.assign(acts.find(a => a.ObjectId === b.ObjectId), b)); return res(200, body.map(b => b.ObjectId)); }
    if (path === '/relationship') return res(200, S.preds.map(p => ({ SuccessorActivityObjectId: p[0], PredecessorActivityObjectId: p[1], Type: 'Finish to Start', Lag: 0 })));
    if (path === '/activityCodeAssignment') return res(200, S.assign.map(a => { const c = S.codes.find(x => x[0] === a[1]); return { ActivityObjectId: a[0], ActivityCodeTypeObjectId: S.codeType.id, ActivityCodeTypeName: S.codeType.name, ActivityCodeObjectId: c[0], ActivityCodeValue: c[1], ActivityCodeDescription: c[2] }; }));
    if (path === '/logout') return res(200, null);
    return res(404, { m: 'unknown ' + path });
  };
  return { fetchImpl, calls, acts };
}

export function fakeP6Db(file, S = SAMPLE) {
  const db = new DatabaseSync(file);
  db.exec(`
    create table PROJECT (proj_id int, proj_short_name text, clndr_id int, last_recalc_date text, delete_session_id int);
    create table PROJWBS (wbs_id int, proj_id int, parent_wbs_id int, proj_node_flag text, wbs_short_name text, wbs_name text, delete_session_id int);
    create table TASK (task_id int, proj_id int, wbs_id int, clndr_id int, task_code text, task_name text, task_type text, status_code text, complete_pct_type text,
      target_start_date text, target_end_date text, target_drtn_hr_cnt real, remain_drtn_hr_cnt real, act_start_date text, act_end_date text, phys_complete_pct real,
      target_work_qty real, act_work_qty real, target_equip_qty real, act_equip_qty real, update_date text, update_user text, delete_session_id int);
    create table TASKPRED (task_pred_id int, task_id int, pred_task_id int, proj_id int, pred_proj_id int, pred_type text, delete_session_id int);
    create table TASKACTV (task_id int, actv_code_type_id int, actv_code_id int, proj_id int, delete_session_id int);
    create table ACTVTYPE (actv_code_type_id int, actv_code_type text);
    create table ACTVCODE (actv_code_id int, actv_code_type_id int, short_name text, actv_code_name text);
    create table TASKRSRC (taskrsrc_id int, task_id int, proj_id int, rsrc_id int, target_qty real, target_cost real, delete_session_id int);
    create table RSRC (rsrc_id int, rsrc_type text, unit_id int);
    create table UMEASURE (unit_id int, unit_abbrev text);
    create table PROJCOST (cost_item_id int, task_id int, proj_id int, target_cost real, delete_session_id int);
    create table CALENDAR (clndr_id int, clndr_data text);`);
  const ins = (t, cols, rows) => { const st = db.prepare(`insert into ${t} (${cols}) values (${cols.split(',').map(() => '?').join(',')})`); rows.forEach(r => st.run(...r)); };
  const P = S.project;
  ins('PROJECT', 'proj_id,proj_short_name,clndr_id,last_recalc_date', [[P.id, P.code, 9, '2026-11-20 08:00']]);
  ins('PROJWBS', 'wbs_id,proj_id,parent_wbs_id,proj_node_flag,wbs_short_name,wbs_name', [[P.id, P.id, null, 'Y', P.code, P.name]].concat(S.wbs.map(w => [w[0], P.id, w[1], 'N', w[2], w[2]])));
  ins('TASK', 'task_id,proj_id,wbs_id,clndr_id,task_code,task_name,task_type,status_code,complete_pct_type,target_start_date,target_end_date,target_drtn_hr_cnt,act_start_date,act_end_date,phys_complete_pct,remain_drtn_hr_cnt',
    S.tasks.map(t => [t[0], P.id, t[3], 9, t[1], t[2], t[4], t[5], t[6], t[7], t[8], t[9], t[10], t[11], t[12], t[13]]));
  // a deleted task that must be ignored
  ins('TASK', 'task_id,proj_id,wbs_id,task_code,task_name,task_type,status_code,target_start_date,target_end_date,target_drtn_hr_cnt,delete_session_id', [[3999, P.id, 2003, 'DEL1', 'Deleted', 'TT_Task', 'TK_NotStart', '2026-10-01', '2026-10-02', 8, 77]]);
  ins('TASKPRED', 'task_pred_id,task_id,pred_task_id,proj_id,pred_proj_id', S.preds.map((p, i) => [i + 1, p[0], p[1], P.id, P.id]));
  ins('ACTVTYPE', 'actv_code_type_id,actv_code_type', [[S.codeType.id, S.codeType.name]]);
  ins('ACTVCODE', 'actv_code_id,actv_code_type_id,short_name,actv_code_name', S.codes.map(c => [c[0], S.codeType.id, c[1], c[2]]));
  ins('TASKACTV', 'task_id,actv_code_type_id,actv_code_id,proj_id', S.assign.map(a => [a[0], S.codeType.id, a[1], P.id]));
  ins('PROJCOST', 'cost_item_id,task_id,proj_id,target_cost', S.tasks.filter(t => t[14] > 0).map((t, i) => [i + 1, t[0], P.id, t[14]]));
  // Sun–Thu working (Fri + Sat off) in P6's clndr_data format
  const day = (n, on) => `(0||${n}()(${on ? '(0||0(s|08:00|f|16:00)())' : ''}))`;
  ins('CALENDAR', 'clndr_id,clndr_data', [[9, `(0||CalendarData()((0||DaysOfWeek()(${[1, 2, 3, 4, 5, 6, 7].map(n => day(n, n <= 5)).join('')}))(0||VIEW(ShowTotal|Y)())`]]);
  db.close();
}

// In-memory Injaz: enough of Supabase Auth + PostgREST for the connector
export function fakeInjaz({ role = 'planner', settings = {}, cutoffDow = 4 } = {}) {
  const db = { projects: [], activities: [], project_locations: [], progress_updates: [], schedule_imports: [], p6_sync_runs: [], p6_push_log: [], app_settings: Object.entries(Object.assign({ cutoff_dow: cutoffDow }, settings)).map(([key, value]) => ({ key, value })) };
  const me = { id: 'u-p6sync', role, active: true };
  const eq = (v, s) => s.startsWith('eq.') ? String(v) === decodeURIComponent(s.slice(3)) : s.startsWith('neq.') ? String(v) !== decodeURIComponent(s.slice(4)) : true;
  const fetchImpl = async (url, o = {}) => {
    const u = new URL(url), p = u.pathname, q = u.searchParams, body = o.body ? JSON.parse(o.body) : null;
    if (p === '/auth/v1/token') return body.password === 'ok' ? res(200, { access_token: 'tok', user: { id: me.id } }) : res(400, { error: 'invalid_grant' });
    if (o.headers.Authorization !== 'Bearer tok') return res(401, { message: 'JWT required' });
    const t = p.replace('/rest/v1/', '');
    if (t === 'profiles') return res(200, [{ role: me.role, active: me.active }]);
    if (!db[t]) return res(404, { message: 'no table ' + t });
    if (o.method === 'GET') {
      const range = (o.headers.Range || '0-999').split('-').map(Number);
      let rows = db[t].slice();
      for (const [k, v] of q) {
        if (['select', 'order', 'on_conflict'].includes(k)) continue;
        if (k.startsWith('activities.')) { const f = k.slice(11); rows = rows.filter(r => { const a = db.activities.find(x => x.id === r.activity_id); return a && eq(a[f], v); }); continue; }
        rows = rows.filter(r => eq(r[k], v));
      }
      if ((q.get('select') || '').includes('activities!inner')) rows = rows.map(r => Object.assign({}, r, { activities: db.activities.find(x => x.id === r.activity_id) }));
      if (q.get('order') === 'reviewed_at.asc') rows.sort((a, b) => String(a.reviewed_at).localeCompare(String(b.reviewed_at)));
      return res(200, rows.slice(range[0], range[1] + 1));
    }
    if (o.method === 'POST') {
      const keys = (q.get('on_conflict') || '').split(',').filter(Boolean);
      for (const r of body) {
        if (t === 'progress_updates' && r.source === 'opening') { // mirror the DB trigger rule
          if (db.progress_updates.some(x => x.activity_id === r.activity_id && x.status === 'approved')) return res(400, { message: 'Activity already has approved progress' });
          r.by_user = me.id;
        }
        if (t === 'p6_push_log' && db.p6_push_log.some(x => x.update_id === r.update_id)) return res(409, { message: 'duplicate key' });
        const i = keys.length ? db[t].findIndex(x => keys.every(k => x[k] === r[k])) : -1;
        if (i >= 0) db[t][i] = Object.assign({}, db[t][i], r); else db[t].push(Object.assign({}, r));
      }
      return res(201, null);
    }
    if (o.method === 'PATCH') { for (const r of db[t]) if ([...q].every(([k, v]) => eq(r[k], v))) Object.assign(r, body); return res(204, null); }
    return res(405, null);
  };
  return { fetchImpl, db, me };
}
