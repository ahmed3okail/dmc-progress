#!/usr/bin/env node
// Injaz ↔ Primavera P6 connector — runs on the company server (next to self-hosted Supabase).
//   node src/cli.js check                 test both connections, list P6 projects
//   node src/cli.js pull  [--dry-run]     P6 → Injaz
//   node src/cli.js push  [--dry-run]     Injaz → P6 (approved progress)
//   node src/cli.js sync  [--dry-run]     pull then push (what the timer runs)
// Options: --project CODE (only that project), --config path (default ./config.json),
//          --env path (default ./.env), --out file.json (save the full result)
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { eppmClient } from './eppm.js';
import { openDb } from './pmdb.js';
import { injazClient } from './injaz.js';
import { pull, push } from './sync.js';

const args = process.argv.slice(2), cmd = args[0];
const opt = n => { const i = args.indexOf('--' + n); return i >= 0 ? (args[i + 1] && !args[i + 1].startsWith('--') ? args[i + 1] : true) : undefined; };
function loadEnv(p) { if (!existsSync(p)) return; for (const line of readFileSync(p, 'utf8').split(/\r?\n/)) { const m = /^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/.exec(line); if (m && process.env[m[1]] === undefined) process.env[m[1]] = m[2].replace(/^(['"])(.*)\1$/, '$2'); } }

async function main() {
  if (!['check', 'pull', 'push', 'sync'].includes(cmd)) { console.log(readFileSync(new URL(import.meta.url), 'utf8').split('\n').slice(1, 8).join('\n').replace(/^\/\/ ?/gm, '')); process.exit(cmd ? 1 : 0); }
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
