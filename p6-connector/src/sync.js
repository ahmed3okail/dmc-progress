// Sync logic, the same for both P6 paths.
//   pull : P6 → Injaz  (projects, WBS, activities, planned dates, weights, logic; P6 actuals once as opening balance)
//   push : Injaz → P6  (latest APPROVED progress per activity: actual start / finish, % or remaining duration)
// Loop safety: after the first pull, P6 progress is never pulled again (Injaz is the source of
// actual progress); pushes only send approved updates not sent before (table p6_push_log).
import { buildModel, guessMap, mergeSaved, toInjaz } from './model.js';

const OPEN_NOTE = 'Opening balance from P6 · رصيد افتتاحي من P6';
const uid = p => p + Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const today = () => new Date().toISOString().slice(0, 10);
const prevCut = (dow, d = new Date()) => { const x = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate())); do { x.setUTCDate(x.getUTCDate() - 1); } while (x.getUTCDay() !== dow); return x.toISOString().slice(0, 10); };

async function logRun(inj, run, dry) { if (dry) return; try { await inj.insert('p6_sync_runs', [run]); } catch (e) { run.logError = String(e.message || e); } }

export async function pull({ p6, inj, cfg, mode, dry, log = console.log }) {
  const results = [];
  const cutDow = Number(await inj.setting('cutoff_dow') ?? 4);
  for (const pc of cfg.projects) {
    const code = pc.p6, started = new Date().toISOString();
    try {
      const T = await p6.readProject(code);
      const m = buildModel(T);
      const saved = await inj.setting('p6map:' + code);
      const g = mergeSaved(m, guessMap(m), saved, pc.map ? Object.assign({}, pc.map, { region: pc.region, wd: pc.workDays }) : { region: pc.region, wd: pc.workDays });
      const exP = await inj.project(code);
      const exActs = exP ? await inj.activities(exP.id) : [];
      const r = toInjaz(m, g, code, { project: exP, acts: new Map(exActs.map(a => [a.code, a])) });
      if (!r.project.region) throw new Error(`Project ${code} has no region: choose it once in the app (Import › Projects & regions) or set "region" in config.json`);
      const acts = r.activities.map(a => { const o = Object.assign({}, a); delete o._p6; return o; });
      const inP6 = new Set(acts.map(a => a.code)), notInP6 = exActs.filter(a => !inP6.has(a.code)).map(a => a.code);
      let opening = [];
      if (pc.opening !== false && cfg.pull?.opening !== false) {
        const has = exP ? new Set((await inj.approvedWithUpdates(exP.id)).map(x => x.activity_id)) : new Set();
        const ts = prevCut(cutDow) + 'T12:00:00Z', now = new Date().toISOString();
        opening = r.opening.filter(o => !has.has(o.activity_id)).map(o => Object.assign({
          id: uid('U'), remarks: OPEN_NOTE, status: 'approved', source: 'opening', photos: [], created_at: ts, submitted_at: ts, reviewed_at: ts, reviewer_role: 'PL',
          log: [{ at: now.slice(0, 16).replace('T', ' '), ev: 'approved', by: 'PL' }],
        }, o));
      }
      const sum = { project: code, mode, activities: acts.length, new: acts.filter(a => !exActs.some(x => x.id === a.id)).length, opening: opening.length, skipped: r.skipped.length, invalid: r.invalid.length, notInP6: notInP6.length, p6Skipped: m.skipped };
      log(`[pull] ${code}: ${acts.length} activities (${sum.new} new), ${opening.length} opening balances, ${r.skipped.length} left out, ${r.invalid.length} with errors, ${notInP6.length} in Injaz but not in P6${dry ? '  (dry run — nothing written)' : ''}`);
      if (!dry) {
        if (!exP) await inj.insert('projects', [r.project]);
        else { const patch = {}; if (r.project.work_days && r.project.work_days !== exP.work_days) patch.work_days = r.project.work_days; if (pc.region && pc.region !== exP.region) patch.region = pc.region; if (Object.keys(patch).length) await inj.patch('projects', 'id=eq.' + encodeURIComponent(exP.id), patch); }
        await inj.upsert('activities', acts, 'id');
        const locs = {}; acts.forEach(a => { locs[a.project_id + '|' + a.zone + '|' + a.building] = { project_id: a.project_id, zone: a.zone, building: a.building }; });
        await inj.upsert('project_locations', Object.values(locs), 'project_id,zone,building');
        if (opening.length) await inj.insert('progress_updates', opening);
        await inj.insert('schedule_imports', [{ file_name: `p6-${mode}:${code}`, row_count: acts.length }]);
      }
      const run = { started_at: started, finished_at: new Date().toISOString(), mode, direction: 'pull', project_code: code, dry_run: !!dry, ok: true, summary: Object.assign({}, sum, { invalidList: r.invalid.slice(0, 50), notInP6List: notInP6.slice(0, 50) }) };
      await logRun(inj, run, dry); results.push({ ok: true, sum, invalid: r.invalid, skipped: r.skipped, notInP6, preview: dry ? { project: r.project, activities: acts.slice(0, 5), opening: opening.slice(0, 5) } : undefined });
    } catch (e) {
      log(`[pull] ${code}: FAILED — ${e.message}`);
      await logRun(inj, { started_at: started, finished_at: new Date().toISOString(), mode, direction: 'pull', project_code: code, dry_run: !!dry, ok: false, error: String(e.message || e).slice(0, 2000) }, dry);
      results.push({ ok: false, project: code, error: e.message });
    }
  }
  return results;
}

export async function push({ p6, inj, cfg, mode, dry, env, log = console.log }) {
  const results = [];
  const allowed = cfg.push?.enabled === true && env.P6_WRITE === 'yes' && (mode !== 'db' || env.P6_DB_WRITE === 'yes');
  const realDry = dry || !allowed;
  if (!dry && !allowed) log('[push] writing to P6 is OFF (needs push.enabled=true in config.json and P6_WRITE=yes' + (mode === 'db' ? ' and P6_DB_WRITE=yes' : '') + ') — showing what would be sent');
  for (const pc of cfg.projects) {
    const code = pc.p6, started = new Date().toISOString();
    try {
      const exP = await inj.project(code); if (!exP) throw new Error(`Project ${code} is not in Injaz yet — run pull first`);
      const m = buildModel(await p6.readProject(code));
      const tk = new Map(m.tasks.filter(t => t.proj.code === code).map(t => [t.code, t]));
      const ups = await inj.approvedProgress(exP.id);
      const last = new Map(); ups.forEach(u => last.set(u.activity_id, u)); // ordered by reviewed_at → keeps the latest
      const sent = new Set((await inj.pushedLog(exP.id)).map(x => x.update_id));
      const rows = [], logRows = [], conflicts = [], missing = [];
      for (const u of last.values()) {
        if (sent.has(u.id)) continue;
        const acode = u.activities.code, t = tk.get(acode);
        if (!t) { missing.push(acode); continue; }
        const p6pct = t.pct === '' ? 0 : Number(t.pct), pct = Math.round(Number(u.pct) || 0);
        const aS = u.actual_start || (pct > 0 ? String(t.aS || '').slice(0, 10) || String(u.reviewed_at).slice(0, 10) : '');
        const aF = pct >= 100 ? (u.actual_finish || String(u.reviewed_at).slice(0, 10)) : '';
        if (p6pct > pct && !cfg.push?.overwriteHigher) { conflicts.push({ code: acode, p6: p6pct, injaz: pct }); continue; }
        const same = p6pct === pct && String(t.aS || '').slice(0, 10) === aS && String(t.aF || '').slice(0, 10) === aF;
        const lr = { update_id: u.id, project_id: exP.id, activity_id: u.activity_id, pct, actual_start: aS || null, actual_finish: aF || null, target: mode, result: same ? 'same' : 'pushed' };
        logRows.push(lr); if (same) continue;
        rows.push({ key: t.id, code: acode, aS, aF, pct, pt: t.pt, remDays: u.remaining_days, p6pct });
      }
      log(`[push] ${code}: ${rows.length} activities to update in P6, ${conflicts.length} skipped (P6 already higher), ${missing.length} not found in P6${realDry ? '  (dry run — nothing written)' : ''}`);
      let written = 0;
      if (!realDry && rows.length) written = await p6.writeProgress(rows, 'injaz');
      if (!realDry && logRows.length) await inj.insert('p6_push_log', logRows);
      const sum = { project: code, mode, toUpdate: rows.length, written, conflicts: conflicts.length, missing: missing.length, dry: realDry };
      await logRun(inj, { started_at: started, finished_at: new Date().toISOString(), mode, direction: 'push', project_code: code, dry_run: realDry, ok: true, summary: Object.assign({}, sum, { conflictList: conflicts.slice(0, 50), missingList: missing.slice(0, 50) }) }, realDry);
      results.push({ ok: true, sum, rows, conflicts, missing });
    } catch (e) {
      log(`[push] ${code}: FAILED — ${e.message}`);
      await logRun(inj, { started_at: started, finished_at: new Date().toISOString(), mode, direction: 'push', project_code: code, dry_run: realDry, ok: false, error: String(e.message || e).slice(0, 2000) }, realDry);
      results.push({ ok: false, project: code, error: e.message });
    }
  }
  return results;
}

export { today };
