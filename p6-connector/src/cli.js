#!/usr/bin/env node
// Injaz ↔ Primavera P6 connector — runs on the company server (next to self-hosted Supabase).
//   node src/cli.js check                 test both connections, list P6 projects
//   node src/cli.js pull  [--dry-run]     P6 → Injaz
//   node src/cli.js push  [--dry-run]     Injaz → P6 (approved progress)
//   node src/cli.js sync  [--dry-run]     pull then push (what the timer runs)
//   node src/cli.js peek --file p6.db [--project CODE]   read P6 only (no Injaz, nothing written) → peek-<CODE>.csv
// Options: --project CODE (only that project), --config path (default ./config.json),
//          --env path (default ./.env), --out file.json (save the full result)
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { eppmClient } from './eppm.js';
import { openDb } from './pmdb.js';
import { injazClient } from './injaz.js';
import { pull, push } from './sync.js';
import { buildModel, guessMap, toInjaz } from './model.js';

const args = process.argv.slice(2), cmd = args[0];
const opt = n => { const i = args.indexOf('--' + n); return i >= 0 ? (args[i + 1] && !args[i + 1].startsWith('--') ? args[i + 1] : true) : undefined; };
function loadEnv(p) { if (!existsSync(p)) return; for (const line of readFileSync(p, 'utf8').split(/\r?\n/)) { const m = /^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/.exec(line); if (m && process.env[m[1]] === undefined) process.env[m[1]] = m[2].replace(/^(['"])(.*)\1$/, '$2'); } }

// Read-only look at a P6 database (e.g. a COPY of the stand-alone SQLite file) without Injaz.
async function peek(env) {
  if (opt('file')) {
    let f = String(opt('file'));
    // Windows hides extensions, so a renamed copy often ends in ".db.db"
    if (!existsSync(f)) { const alt = [f + '.db', f.replace(/\.db$/i, '')].find(x => existsSync(x)); if (alt) { console.log('Using ' + alt); f = alt; } else throw new Error('File not found: ' + f + '  (check the name with:  dir "' + f.replace(/[\\/][^\\/]*$/, '') + '")'); }
    Object.assign(env, { P6_DB_KIND: 'sqlite', P6_DB_FILE: f });
  }
  env.P6_DB_WRITE = 'no';
  const p6 = await openDb(env);
  try {
    const list = await p6.listProjects();
    console.log(`P6 database opened (${env.P6_DB_KIND}, read-only): ${list.length} projects`);
    list.forEach(p => console.log('  ' + p.proj_short_name));
    const code = opt('project'); if (!code) { console.log('\nNext: add  --project <one of the codes above>'); return; }
    const m = buildModel(await p6.readProject(code)), g = guessMap(m);
    const r = toInjaz(m, Object.assign({}, g, { region: 'test' }), code, { project: null, acts: new Map() });
    const P = m.projects.find(p => p.code === code);
    console.log(`\nProject ${code} "${P.name}"  working days: ${P.wd ? P.wd.split('').map(i => ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][i]).join(' ') : '(all 7)'}  data date: ${P.dataDate || '-'}`);
    const DN = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'], wdTxt = w => w ? DN.filter((_, i) => w.includes(String(i))).join(' ') : 'all 7 days (or not readable)';
    (P.cals || []).forEach(c => { console.log(`  calendar "${c.name}": ${c.n} activities, working days: ${c.read ? wdTxt(c.wd) : 'calendar not found'}`); if (c.read && !c.wd && c.sample) console.log(`    data starts: ${c.sample}`); });
    console.log(`  activities read: ${m.tasks.length + m.skipped}  milestones/LOE/summary skipped: ${m.skipped}  relationships: ${m.rels}`);
    console.log(`  activity code types: ${m.types.map(t => t.name).join(', ') || '(none)'}`);
    const src = v => !v ? '-' : v === 'n:' ? 'activity name' : v.startsWith('w:') ? 'WBS level ' + v.slice(2) : 'code "' + ((m.types.find(t => t.id === v.slice(2)) || {}).name || v) + '"';
    console.log(`  guessed:  discipline = ${src(g.disc)}  |  zone = ${src(g.zone)}  |  building = ${src(g.bldg)}  |  building type = ${src(g.btype)}  |  weight = ${g.wb}`);
    const cnt = (a, k) => Object.entries(a.reduce((o, x) => (o[x[k]] = (o[x[k]] || 0) + 1, o), {})).sort((a, b) => b[1] - a[1]);
    console.log(`  by discipline: ${cnt(r.activities, 'discipline').map(([k, n]) => k + ' ' + n).join(', ')}`);
    console.log(`  buildings: ${cnt(r.activities, 'building').length}  (e.g. ${cnt(r.activities, 'building').slice(0, 5).map(x => x[0]).join(', ')})`);
    const why = cnt(r.skipped, 'why'), errs = {}; r.invalid.forEach(x => x.errors.forEach(e => errs[e] = (errs[e] || 0) + 1));
    if (why.length) console.log(`  left out: ${why.map(([k, n]) => k + ' ' + n).join(', ')}`);
    if (r.invalid.length) console.log(`  errors: ${Object.entries(errs).map(([k, n]) => k + ' ' + n).join(', ')}`);
    console.log(`  → would import ${r.activities.length}, left out ${r.skipped.length}, with errors ${r.invalid.length}, opening balances ${r.opening.length}`);
    const q = v => { v = v == null ? '' : String(v); return /[",\n]/.test(v) ? '"' + v.replace(/"/g, '""') + '"' : v; };
    const cols = ['status', 'note', 'code', 'name', 'discipline', 'zone', 'building_type', 'building', 'wbs', 'planned_start', 'planned_finish', 'weight', 'pct_type', 'p6_pct', 'actual_start', 'actual_finish', 'predecessors'];
    const rows = r.activities.map(a => ['OK', '', a.code, a.name, a.discipline, a.zone, a.building_type, a.building, a.wbs, a.planned_start, a.planned_finish, a.weight, a.pct_type, a._p6.pct, a._p6.aS, a._p6.aF, (a.predecessors || []).join(';')])
      .concat(r.invalid.map(x => ['ERROR', x.errors.join('; '), x.code, x.name]), r.skipped.map(x => ['LEFT OUT', x.why, x.code]));
    const f = opt('out') || `peek-${code.replace(/[^\w.-]+/g, '_')}.csv`;
    writeFileSync(f, '\ufeff' + [cols].concat(rows).map(x => x.map(q).join(',')).join('\r\n'));
    console.log(`\nSaved ${f} — open it in Excel and compare with P6.`);
  } finally { await p6.close(); }
}

async function main() {
  if (cmd === 'peek') { loadEnv(opt('env') || '.env'); return peek(process.env); }
  if (!['check', 'pull', 'push', 'sync'].includes(cmd)) { console.log(readFileSync(new URL(import.meta.url), 'utf8').split('\n').slice(1, 9).join('\n').replace(/^\/\/ ?/gm, '')); process.exit(cmd ? 1 : 0); }
  loadEnv(opt('env') || '.env');
  const env = process.env;
  const cfg = JSON.parse(readFileSync(opt('config') || 'config.json', 'utf8'));
  const mode = cfg.mode; // "eppm" or "db"
  if (opt('project')) cfg.projects = cfg.projects.filter(p => p.p6 === opt('project'));
  if (!cfg.projects?.length) throw new Error('No projects in config.json (or --project not found)');
  const p6 = mode === 'eppm' ? eppmClient(env) : mode === 'db' ? await openDb(env) : null;
  if (!p6) throw new Error('config.json "mode" must be "eppm" or "db"');
  const inj = injazClient(env), dry = !!opt('dry-run');
  try {
    if (p6.login) await p6.login();
    const me = await inj.login();
    if (cmd === 'check') {
      const list = await p6.listProjects();
      console.log(`Injaz: signed in (role ${me.role}).  P6 (${mode}): ${list.length} projects visible.`);
      for (const pc of cfg.projects) { const f = list.find(x => x.proj_short_name === pc.p6); console.log(`  ${pc.p6}: ${f ? 'found in P6' : 'NOT FOUND in P6'}`); }
      return;
    }
    const out = {};
    if (cmd === 'pull' || cmd === 'sync') out.pull = await pull({ p6, inj, cfg, mode, dry });
    if (cmd === 'push' || cmd === 'sync') out.push = await push({ p6, inj, cfg, mode, dry, env });
    if (opt('out')) writeFileSync(opt('out'), JSON.stringify(out, null, 2));
    const failed = [...(out.pull || []), ...(out.push || [])].filter(r => !r.ok);
    if (failed.length) process.exitCode = 2;
  } finally { await p6.close(); }
}
main().catch(e => { console.error('ERROR:', e.message); process.exit(1); });
