import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { eppmClient } from '../src/eppm.js';
import { openDb } from '../src/pmdb.js';
import { injazClient } from '../src/injaz.js';
import { pull, push } from '../src/sync.js';
import { buildModel } from '../src/model.js';
import { fakeEppm, fakeP6Db, fakeInjaz } from './fakes.js';

const quiet = () => {};
const INJ_ENV = { INJAZ_URL: 'https://injaz.test', INJAZ_KEY: 'pk', INJAZ_USER: 'p6.sync', INJAZ_PASSWORD: 'ok' };
const cfg = (extra = {}) => Object.assign({ projects: [{ p6: 'DEMO-1', region: 'nc' }], push: { enabled: true } }, extra);

async function setupEppm(injOpts) {
  const E = fakeEppm(), I = fakeInjaz(injOpts);
  const p6 = eppmClient({ EPPM_URL: 'https://p6.test/p6ws/restapi', EPPM_USER: 'u', EPPM_PASSWORD: 'p' }, E.fetchImpl);
  const inj = injazClient(INJ_ENV, I.fetchImpl);
  await p6.login(); await inj.login();
  return { E, I, p6, inj };
}
async function setupDb(write) {
  const file = join(mkdtempSync(join(tmpdir(), 'p6db-')), 'p6.db'); fakeP6Db(file);
  const env = { P6_DB_KIND: 'sqlite', P6_DB_FILE: file, P6_DB_WRITE: write ? 'yes' : 'no' };
  const I = fakeInjaz(), p6 = await openDb(env), inj = injazClient(INJ_ENV, I.fetchImpl); await inj.login();
  return { I, p6, inj, env, file };
}
// what both paths must produce from the same sample schedule
function checkPulled(db) {
  const a = Object.fromEntries(db.activities.map(x => [x.code, x]));
  assert.deepEqual(Object.keys(a).sort(), ['A1000', 'A1010', 'A1020', 'A2000'], 'milestone + procurement left out');
  assert.equal(a.A1000.id, 'X_DEMO-1_A1000');
  assert.equal(a.A1000.discipline, 'CIV'); assert.equal(a.A1020.discipline, 'ARC');
  assert.equal(a.A1000.building, 'Plot 1'); assert.equal(a.A2000.building, 'Plot 2');
  assert.equal(a.A1010.weight, 20000, 'weight = planned cost');
  assert.equal(a.A1020.pct_type, 'D');
  assert.equal(a.A1010.planned_start, '2026-10-06'); assert.equal(a.A1010.planned_finish, '2026-10-15');
  assert.deepEqual(a.A1010.predecessors, ['A1000']);
  assert.equal(a.A2000.predecessors, null, 'predecessor through a milestone is dropped (same as the .xer import)');
  assert.equal(db.projects.length, 1); assert.equal(db.projects[0].region, 'nc');
  const op = db.progress_updates.filter(u => u.source === 'opening');
  assert.equal(op.length, 2, 'opening balance for the done + in-progress activities');
  const o1 = op.find(u => u.activity_id === 'X_DEMO-1_A1000'), o2 = op.find(u => u.activity_id === 'X_DEMO-1_A1010');
  assert.equal(o1.pct, 100); assert.equal(o1.actual_finish, '2026-10-06');
  assert.equal(o2.pct, 40); assert.equal(o2.actual_start, '2026-10-07'); assert.equal(o2.status, 'approved');
  assert.ok(db.project_locations.length === 2);
}

test('EPPM path: pull builds the same activities as the .xer import', async () => {
  const { I, p6, inj } = await setupEppm({ settings: { 'p6map:DEMO-1': { disc: 'c:4001', bldg: 'w:2', zone: '', wb: 'cost' } } });
  const r = await pull({ p6, inj, cfg: cfg(), mode: 'eppm', log: quiet });
  assert.ok(r[0].ok, r[0].error); checkPulled(I.db);
  assert.equal(I.db.p6_sync_runs.length, 1);
  // second pull: no duplicates, no new opening balance
  await pull({ p6, inj, cfg: cfg(), mode: 'eppm', log: quiet });
  assert.equal(I.db.activities.length, 4); assert.equal(I.db.progress_updates.length, 2);
});

test('DB path (P6 Professional, SQLite stand-alone): same result + working days from the calendar', async () => {
  const { I, p6, inj } = await setupDb(false);
  I.db.app_settings.push({ key: 'p6map:DEMO-1', value: { disc: 'c:4001', bldg: 'w:2', wb: 'cost' } });
  const r = await pull({ p6, inj, cfg: cfg(), mode: 'db', log: quiet });
  assert.ok(r[0].ok, r[0].error); checkPulled(I.db);
  assert.equal(I.db.projects[0].work_days, '01234', 'Sun–Thu from CALENDAR');
  assert.ok(!I.db.activities.some(a => a.code === 'DEL1'), 'deleted P6 rows ignored');
  await p6.close();
});

test('no saved choices: guesses discipline code + building level', async () => {
  const { I, p6, inj } = await setupEppm();
  const r = await pull({ p6, inj, cfg: cfg(), mode: 'eppm', log: quiet });
  assert.ok(r[0].ok, r[0].error);
  const a = Object.fromEntries(I.db.activities.map(x => [x.code, x]));
  assert.equal(a.A1000.discipline, 'CIV'); assert.equal(a.A1000.building, 'Plot 1');
});

test('dry run writes nothing; missing region is refused', async () => {
  const { I, p6, inj } = await setupEppm();
  await pull({ p6, inj, cfg: cfg(), mode: 'eppm', dry: true, log: quiet });
  assert.equal(I.db.activities.length, 0); assert.equal(I.db.p6_sync_runs.length, 0);
  const r = await pull({ p6, inj, cfg: { projects: [{ p6: 'DEMO-1' }] }, mode: 'eppm', log: quiet });
  assert.equal(r[0].ok, false); assert.match(r[0].error, /region/);
});

test('sync account must be Planning or admin', async () => {
  const I = fakeInjaz({ role: 'site' });
  await assert.rejects(injazClient(INJ_ENV, I.fetchImpl).login(), /Planning/);
});

function approve(I, code, pct, extra = {}) {
  const id = 'U_' + code + '_' + pct;
  I.db.progress_updates.push(Object.assign({ id, activity_id: 'X_DEMO-1_' + code, pct, status: 'approved', source: 'user', reviewed_at: '2026-11-2' + pct % 10 + 'T10:00:00Z', actual_start: null, actual_finish: null }, extra));
  return id;
}

test('EPPM push: only new approved progress, never lowers P6, never twice', async () => {
  const { E, I, p6, inj } = await setupEppm({ settings: { 'p6map:DEMO-1': { disc: 'c:4001', bldg: 'w:2', wb: 'cost' } } });
  await pull({ p6, inj, cfg: cfg(), mode: 'eppm', log: quiet });
  approve(I, 'A1010', 75, { actual_start: '2026-10-07' });
  approve(I, 'A2000', 30, { actual_start: '2026-11-02' });
  approve(I, 'A1020', 20, { actual_start: '2026-10-20', remaining_days: 8 });
  // engineer reported less than P6 already has → skipped
  approve(I, 'A1000', 90, { actual_start: '2026-10-01' });

  // writing is off without P6_WRITE=yes
  let r = await push({ p6, inj, cfg: cfg(), mode: 'eppm', env: {}, log: quiet });
  assert.equal(r[0].sum.dry, true); assert.equal(E.calls.filter(c => c.method === 'PUT').length, 0);

  r = await push({ p6, inj, cfg: cfg(), mode: 'eppm', env: { P6_WRITE: 'yes' }, log: quiet });
  assert.ok(r[0].ok, r[0].error);
  assert.equal(r[0].sum.conflicts, 1);
  const put = E.calls.find(c => c.method === 'PUT').body;
  const by = Object.fromEntries(put.map(b => [E.acts.find(a => a.ObjectId === b.ObjectId).Id, b]));
  assert.equal(by.A1010.PhysicalPercentComplete, 75);
  assert.equal(by.A2000.ActualStartDate, '2026-11-02T08:00:00');
  assert.equal(by.A1020.RemainingDuration, 64, 'duration-type: remaining days × 8 h');
  assert.equal(by.A1020.PhysicalPercentComplete, undefined);
  assert.ok(!by.A1000);
  assert.equal(I.db.p6_push_log.length, 3);
  // run again: nothing new to send
  r = await push({ p6, inj, cfg: cfg(), mode: 'eppm', env: { P6_WRITE: 'yes' }, log: quiet });
  assert.equal(r[0].sum.toUpdate, 0);
});

test('DB push: off unless P6_DB_WRITE=yes; then updates TASK', async () => {
  const { I, p6, inj, file } = await setupDb(true);
  I.db.app_settings.push({ key: 'p6map:DEMO-1', value: { disc: 'c:4001', bldg: 'w:2', wb: 'cost' } });
  await pull({ p6, inj, cfg: cfg(), mode: 'db', log: quiet });
  approve(I, 'A1010', 100, { actual_start: '2026-10-07', actual_finish: '2026-11-18' });
  let r = await push({ p6, inj, cfg: cfg(), mode: 'db', env: { P6_WRITE: 'yes' }, log: quiet });
  assert.equal(r[0].sum.dry, true);
  r = await push({ p6, inj, cfg: cfg(), mode: 'db', env: { P6_WRITE: 'yes', P6_DB_WRITE: 'yes' }, log: quiet });
  assert.equal(r[0].sum.written, 1);
  const T = await p6.readProject('DEMO-1'); const t = T.TASK.find(x => x.task_code === 'A1010');
  assert.equal(t.status_code, 'TK_Complete'); assert.equal(t.phys_complete_pct, 100); assert.equal(t.act_end_date, '2026-11-18 17:00'); assert.equal(t.remain_drtn_hr_cnt, 0);
  assert.equal(buildModel(T).tasks.find(x => x.code === 'A1010').pct, '100');
  await p6.close(); void file;
});
