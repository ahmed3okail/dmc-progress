// Path 1 — P6 EPPM (web version on a server): Oracle's P6 REST API (/p6ws/restapi).
// Reads projects, WBS, activities, relationships and activity codes and turns them into
// the same "P6 tables" the database path and the .xer import use, so one mapping serves all.
// Writes approved progress back with PUT /activity (only when P6_WRITE=yes).
//
// Field names follow Oracle's P6 EPPM REST API documentation (versions 20.x–24.x).
// IT should run `node src/cli.js check` once: it prints the API's answers so any field
// that is named differently on their version shows up before the first real sync.

const TYPE = { 'Task Dependent': 'TT_Task', 'Resource Dependent': 'TT_Rsrc', 'Level of Effort': 'TT_LOE', 'Start Milestone': 'TT_Mile', 'Finish Milestone': 'TT_FinMile', 'WBS Summary': 'TT_WBS' };
const STATUS = { 'Not Started': 'TK_NotStart', 'In Progress': 'TK_Active', Completed: 'TK_Complete' };
const PCT = { Physical: 'CP_Phys', Duration: 'CP_Drtn', Units: 'CP_Units' };
const ACT_FIELDS = ['ObjectId', 'Id', 'Name', 'ProjectObjectId', 'WBSObjectId', 'Type', 'Status', 'PercentCompleteType', 'PlannedStartDate', 'PlannedFinishDate', 'PlannedDuration', 'RemainingDuration', 'ActualStartDate', 'ActualFinishDate', 'PhysicalPercentComplete', 'PlannedLaborUnits', 'ActualLaborUnits', 'PlannedNonLaborUnits', 'ActualNonLaborUnits', 'PlannedTotalCost', 'CalendarObjectId'];
const d16 = v => v ? String(v).replace('T', ' ').slice(0, 16) : '';

export function eppmClient(env, fetchImpl = fetch) {
  const base = String(env.EPPM_URL || '').replace(/\/+$/, ''); // e.g. https://p6.company.local/p6ws/restapi
  if (!base) throw new Error('EPPM_URL is not set');
  const basic = 'Basic ' + Buffer.from(`${env.EPPM_USER}:${env.EPPM_PASSWORD}`).toString('base64');
  const pctScale = Number(env.EPPM_PCT_SCALE || 100); // 100 = API takes 0–100; set 1 if it expects 0–1
  let cookie = '';
  const req = async (method, path, body) => {
    const h = { Accept: 'application/json', Authorization: basic };
    if (cookie) h.Cookie = cookie;
    if (body) h['Content-Type'] = 'application/json';
    const r = await fetchImpl(base + path, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
    const sc = r.headers.get('set-cookie'); if (sc) cookie = sc.split(/,(?=\s*[A-Za-z0-9_-]+=)/).map(c => c.split(';')[0].trim()).join('; ');
    const txt = await r.text();
    if (!r.ok) throw new Error(`EPPM ${method} ${path.split('?')[0]} → ${r.status} ${txt.slice(0, 300)}`);
    return txt ? JSON.parse(txt) : null;
  };
  const get = (entity, fields, filter) => req('GET', `/${entity}?Fields=${encodeURIComponent(fields.join(','))}${filter ? '&Filter=' + encodeURIComponent(filter) : ''}`).then(x => Array.isArray(x) ? x : (x ? [x] : []));

  return {
    async login() {
      const db = env.EPPM_DB ? '?DatabaseName=' + encodeURIComponent(env.EPPM_DB) : '';
      // Most versions: POST /login with Basic auth → session cookie. Some take the same value in an `authToken` header.
      const r = await fetchImpl(base + '/login' + db, { method: 'POST', headers: { Authorization: basic, authToken: Buffer.from(`${env.EPPM_USER}:${env.EPPM_PASSWORD}`).toString('base64'), Accept: 'application/json' } });
      const sc = r.headers.get('set-cookie'); if (sc) cookie = sc.split(/,(?=\s*[A-Za-z0-9_-]+=)/).map(c => c.split(';')[0].trim()).join('; ');
      if (!r.ok) throw new Error('EPPM login failed: ' + r.status + ' ' + (await r.text()).slice(0, 200));
    },
    async listProjects() { return (await get('project', ['ObjectId', 'Id', 'Name'])).map(p => ({ proj_id: p.ObjectId, proj_short_name: p.Id })); },
    async readProject(code) {
      const P = await get('project', ['ObjectId', 'Id', 'Name', 'DataDate'], `Id = '${String(code).replace(/'/g, "''")}'`);
      if (!P.length) throw new Error('P6 project not found: ' + code);
      const p = P[0], id = p.ObjectId;
      const W = await get('wbs', ['ObjectId', 'Code', 'Name', 'ParentObjectId', 'ProjectObjectId'], `ProjectObjectId = ${id}`);
      const A = await get('activity', ACT_FIELDS, `ProjectObjectId = ${id}`);
      const R = await get('relationship', ['PredecessorActivityObjectId', 'SuccessorActivityObjectId', 'Type', 'Lag'], `SuccessorProjectObjectId = ${id}`);
      const C = await get('activityCodeAssignment', ['ActivityObjectId', 'ActivityCodeTypeObjectId', 'ActivityCodeTypeName', 'ActivityCodeObjectId', 'ActivityCodeValue', 'ActivityCodeDescription'], `ProjectObjectId = ${id}`);
      const types = {}, codes = {};
      C.forEach(c => { types[c.ActivityCodeTypeObjectId] = { actv_code_type_id: String(c.ActivityCodeTypeObjectId), actv_code_type: c.ActivityCodeTypeName }; codes[c.ActivityCodeObjectId] = { actv_code_id: c.ActivityCodeObjectId, short_name: c.ActivityCodeValue, actv_code_name: c.ActivityCodeDescription }; });
      return {
        PROJECT: [{ proj_id: id, proj_short_name: p.Id, proj_name: p.Name, last_recalc_date: d16(p.DataDate), work_days: env.EPPM_WORK_DAYS || '' }],
        // root node = the project itself (top-level WBS have ParentObjectId = project ObjectId)
        PROJWBS: [{ wbs_id: id, proj_id: id, proj_node_flag: 'Y', wbs_name: p.Name }].concat(W.map(w => ({ wbs_id: w.ObjectId, parent_wbs_id: w.ParentObjectId, proj_id: id, proj_node_flag: 'N', wbs_name: w.Name, wbs_short_name: w.Code }))),
        TASK: A.map(a => ({
          task_id: a.ObjectId, proj_id: id, wbs_id: a.WBSObjectId || id, task_code: a.Id, task_name: a.Name, task_type: TYPE[a.Type] || 'TT_Task', status_code: STATUS[a.Status] || 'TK_NotStart',
          complete_pct_type: PCT[a.PercentCompleteType] || 'CP_Phys', target_start_date: d16(a.PlannedStartDate), target_end_date: d16(a.PlannedFinishDate),
          target_drtn_hr_cnt: a.PlannedDuration, remain_drtn_hr_cnt: a.RemainingDuration, act_start_date: d16(a.ActualStartDate), act_end_date: d16(a.ActualFinishDate),
          phys_complete_pct: a.PhysicalPercentComplete == null ? 0 : Number(a.PhysicalPercentComplete) * (100 / pctScale),
          target_work_qty: a.PlannedLaborUnits, act_work_qty: a.ActualLaborUnits, target_equip_qty: a.PlannedNonLaborUnits, act_equip_qty: a.ActualNonLaborUnits, clndr_id: a.CalendarObjectId,
        })),
        TASKPRED: R.map(r => ({ task_id: r.SuccessorActivityObjectId, pred_task_id: r.PredecessorActivityObjectId, pred_type: r.Type, lag_hr_cnt: r.Lag })),
        ACTVTYPE: Object.values(types), ACTVCODE: Object.values(codes),
        TASKACTV: C.map(c => ({ task_id: c.ActivityObjectId, actv_code_type_id: String(c.ActivityCodeTypeObjectId), actv_code_id: c.ActivityCodeObjectId, proj_id: id })),
        PROJCOST: A.filter(a => Number(a.PlannedTotalCost) > 0).map(a => ({ task_id: a.ObjectId, target_cost: a.PlannedTotalCost })),
        TASKRSRC: [], RSRC: [], UMEASURE: [], CALENDAR: [],
      };
    },
    // rows: {key (ObjectId), aS, aF, pct, pt, remDays}
    async writeProgress(rows) {
      const body = rows.map(r => {
        const o = { ObjectId: /^\d+$/.test(String(r.key)) ? Number(r.key) : r.key };
        if (r.aS) o.ActualStartDate = r.aS + 'T08:00:00';
        if (r.aF) o.ActualFinishDate = r.aF + 'T17:00:00';
        if (r.pt === 'P') o.PhysicalPercentComplete = r.pct * pctScale / 100;
        if (r.aF) o.RemainingDuration = 0; else if (r.pt === 'D' && r.remDays != null) o.RemainingDuration = r.remDays * 8;
        return o;
      });
      let n = 0;
      for (let i = 0; i < body.length; i += 100) { await req('PUT', '/activity', body.slice(i, i + 100)); n += Math.min(100, body.length - i); }
      return n;
    },
    async close() { try { await req('POST', '/logout'); } catch { /* ignore */ } },
  };
}
