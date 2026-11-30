// Shared P6 → Injaz mapping.
// Both connectors (EPPM API and P6 database) produce the same "P6 tables" object T
// (PROJECT, PROJWBS, TASK, TASKPRED, ACTVTYPE, ACTVCODE, TASKACTV, TASKRSRC, RSRC,
// UMEASURE, PROJCOST, CALENDAR — the same tables and columns as an .xer file).
// The functions below are ported from the app (injaz.dc.html: xerModel, xerGuess,
// xerRows, p6Disc, p6NameDisc) so a live sync gives exactly the same result as
// uploading the .xer file on the Import screen, using the same saved choices
// (app_settings key `p6map:<project code>`).
import { inflateSync } from 'node:zlib';

export const ENG = ['CIV', 'ARC', 'LND', 'MEC', 'ELE'];
const ALIAS = { CIVIL: 'CIV', ARCH: 'ARC', ARCHITECTURAL: 'ARC', MECH: 'MEC', MECHANICAL: 'MEC', ELEC: 'ELE', ELECTRICAL: 'ELE', LAND: 'LND', LANDSCAPE: 'LND' };
const P6_DISC = [[/^(st|cv|ci|sc|str)$|^(st|cv|str)[-_ .]|civil|structur|concrete|إنشائ|مدني/i, 'CIV'], [/^(ar|fi)$|^ar[-_ .]|archit|finishing|معمار|تشطيب/i, 'ARC'], [/^(la|ls|lnd)$|landsc|لاندس|زراع/i, 'LND'], [/^(me|mp|pl|hv|fp|ff)$|^(me|mp)[-_ .]|mechan|plumb|hvac|ميكان|صحي|تكييف/i, 'MEC'], [/^(el|lv|ec)$|^el[-_ .]|electr|كهرب/i, 'ELE']];
const P6_NAME = [[/landscap|irrigat|planting|hardscape|softscape|lawn|لاندسكيب|زراع|\bري\b/i, 'LND'], [/plumb|drain|sanitar|hvac|duct|chiller|pump|fire.?fight|sprinkler|water supply|pipe|mechanical|\bac\b|صحي|تكييف|مكافحة|مواسير|صرف|تغذية|ميكان/i, 'MEC'], [/electr|lighting|cable|panel|socket|switch|earthing|lightning|fire alarm|cctv|low current|\bdb\b|كهرب|إنارة|انارة|كابل|لوح/i, 'ELE'], [/block|masonry|plaster|paint|til(e|ing)|ceramic|marble|porcelain|door|window|alumin|gypsum|ceiling|screed|insulat|waterproof|cladding|finish|joinery|skirting|مباني|محار|دهان|بلاط|سيراميك|رخام|بورسلين|أبواب|ابواب|شباب|ألومنيوم|الومنيوم|جبس|عزل|تشطيب/i, 'ARC'], [/excavat|backfill|concrete|footing|foundation|column|slab|beam|rebar|formwork|reinforc|pile|raft|\bpc\b|\brc\b|stair|structur|shoring|حفر|ردم|خرسان|قواعد|أعمدة|اعمدة|سقف|بلاطة|حديد|شدات|سلم/i, 'CIV']];
export const P6_PHASE = /engineer|design|procure|submittal|testing|commission|handover|hand over|t\s*&\s*c\b|تصميم|توريد|اختبار|تشغيل|تسليم|هندس/i;
const NOT_SITE = /provis\w*\s*sum|\bIPCs?\b|price variance|processing fee|steel deduction|take ?off amount|additional scope|مبلغ احتياطي|مستخلص|فروق? أسعار/i;
const SNAG = /snag|ملاحظات التسليم/i;
const P6_SKIP = { TT_Mile: 1, TT_FinMile: 1, TT_LOE: 1, TT_WBS: 1 };

const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const uniq = a => [...new Set(a)];
const d10 = v => String(v || '').slice(0, 10);

export function p6Disc(v) {
  const u = String(v || '').trim(); if (!u) return '';
  const U = u.toUpperCase(); if (ENG.includes(U)) return U; if (ALIAS[U]) return ALIAS[U];
  const m = P6_DISC.find(([re]) => re.test(u)); return m ? m[1] : '';
}
export function p6NameDisc(n) { const m = P6_NAME.find(([re]) => re.test(String(n || ''))); return m ? m[1] : ''; }

// Working weekdays (0=Sun…6=Sat) from a P6 calendar's clndr_data
// The P6 database keeps clndr_data as a BLOB (sometimes zlib-compressed); an .xer has it as text.
export function calText(d) {
  if (d == null) return '';
  if (typeof d === 'string') return d;
  if (d instanceof Uint8Array || (d && d.buffer instanceof ArrayBuffer)) {
    let b = Buffer.from(d.buffer ? new Uint8Array(d.buffer, d.byteOffset || 0, d.byteLength) : d);
    if (b[0] === 0x78) { try { b = inflateSync(b); } catch { /* not compressed */ } }
    const t = b.toString('utf8'); return t.includes('DaysOfWeek') ? t : b.toString('utf16le');
  }
  return String(d);
}
export function calWD(d) {
  d = calText(d); const i = d.indexOf('DaysOfWeek'); if (i < 0) return '';
  let seg = d.slice(i); const j = seg.search(/VIEW|Exceptions/); if (j > 0) seg = seg.slice(0, j);
  const pos = []; for (let n = 1; n <= 7; n++) { const m = new RegExp('\\(0\\|\\|' + n + '\\(\\)\\(').exec(seg); pos.push(m ? m.index : -1); }
  if (pos.some(x => x < 0)) return '';
  let o = ''; for (let n = 0; n < 7; n++) { const end = n < 6 ? pos[n + 1] : seg.length; if (/\(s\|/.test(seg.slice(pos[n], end))) o += n; }
  return o.length && o.length < 7 ? o : '';
}

function taskPct(x) {
  const n = k => Number(x[k]) || 0;
  if (x.complete_pct_type === 'CP_Drtn' && n('target_drtn_hr_cnt') > 0 && x.remain_drtn_hr_cnt != null && x.remain_drtn_hr_cnt !== '')
    return clamp((n('target_drtn_hr_cnt') - n('remain_drtn_hr_cnt')) / n('target_drtn_hr_cnt') * 100, 0, 100);
  if (x.complete_pct_type === 'CP_Units') { const tw = n('target_work_qty') + n('target_equip_qty'), aw = n('act_work_qty') + n('act_equip_qty'); if (tw > 0) return clamp(aw / tw * 100, 0, 100); }
  return n('phys_complete_pct');
}

// P6 tables → model (same shape as the app's xerModel)
export function buildModel(T) {
  const proj = T.PROJECT || [], wbs = {}, types = {}, codes = {}, ta = {}, um = {}, rs = {}, rq = {};
  (T.PROJWBS || []).forEach(w => wbs[w.wbs_id] = w);
  (T.ACTVTYPE || []).forEach(x => types[x.actv_code_type_id] = { id: String(x.actv_code_type_id), name: x.actv_code_type, vals: {} });
  (T.ACTVCODE || []).forEach(c => codes[c.actv_code_id] = c);
  (T.UMEASURE || []).forEach(u => um[u.unit_id] = u.unit_abbrev);
  (T.RSRC || []).forEach(r => rs[r.rsrc_id] = r);
  (T.TASKACTV || []).forEach(x => {
    const c = codes[x.actv_code_id]; if (!c) return;
    (ta[x.task_id] = ta[x.task_id] || {})[x.actv_code_type_id] = c.short_name || c.actv_code_name;
    const ty = types[x.actv_code_type_id]; if (ty) ty.vals[c.short_name || c.actv_code_name] = c.actv_code_name || c.short_name;
  });
  const cost = {}, lab = {};
  (T.TASKRSRC || []).forEach(x => {
    const c = Number(x.target_cost) || 0; if (c > 0) cost[x.task_id] = (cost[x.task_id] || 0) + c;
    const r = rs[x.rsrc_id]; if (r && r.rsrc_type === 'RT_Labor') { const q = Number(x.target_qty) || 0; if (q > 0) lab[x.task_id] = (lab[x.task_id] || 0) + q; }
    if (r && r.rsrc_type === 'RT_Mat') { const q = Number(x.target_qty) || 0; if (q > 0) { const o = rq[x.task_id] = rq[x.task_id] || { q: 0, u: um[r.unit_id] || '' }; o.q += q; } }
  });
  (T.PROJCOST || []).forEach(x => { const c = Number(x.target_cost) || 0; if (c > 0) cost[x.task_id] = (cost[x.task_id] || 0) + c; });
  const pathOf = id => { const out = []; let w = wbs[id], n = 0; while (w && w.proj_node_flag !== 'Y' && n < 30) { out.unshift(w.wbs_name || w.wbs_short_name); w = wbs[w.parent_wbs_id]; n++; } return out; };
  const cal = {}, calN = {}, calS = {}; (T.CALENDAR || []).forEach(c => { cal[c.clndr_id] = calWD(c.clndr_data); calN[c.clndr_id] = c.clndr_name || String(c.clndr_id); if (!cal[c.clndr_id]) calS[c.clndr_id] = calText(c.clndr_data).replace(/\s+/g, ' ').slice(0, 160); });
  const pc = {};
  proj.forEach(p => {
    const root = (T.PROJWBS || []).find(w => w.proj_id === p.proj_id && w.proj_node_flag === 'Y');
    // the calendar most construction activities use (milestones and engineering / procurement / T&C don't count)
    const cn = {}; (T.TASK || []).forEach(x => { if (x.proj_id === p.proj_id && x.clndr_id && !P6_SKIP[x.task_type] && !P6_PHASE.test(pathOf(x.wbs_id).join(' '))) cn[x.clndr_id] = (cn[x.clndr_id] || 0) + 1; });
    const top = Object.keys(cn).sort((a, b) => cn[b] - cn[a])[0] || p.clndr_id;
    pc[p.proj_id] = { key: p.proj_id, code: p.proj_short_name, name: root ? root.wbs_name : (p.proj_name || p.proj_short_name), wd: p.work_days || cal[top] || cal[p.clndr_id] || '', dataDate: d10(p.last_recalc_date || p.next_data_date || ''),
      cals: Object.keys(cn).sort((a, b) => cn[b] - cn[a]).map(id => ({ id, name: calN[id] || id, wd: cal[id] || '', n: cn[id], read: id in cal, sample: calS[id] || '' })) };
  });
  const byId = {}, all = T.TASK || []; all.forEach(x => byId[x.task_id] = x);
  const preds = {};
  (T.TASKPRED || []).forEach(r => { const p = byId[r.pred_task_id]; if (p && !P6_SKIP[p.task_type] && byId[r.task_id] && p.proj_id === byId[r.task_id].proj_id) (preds[r.task_id] = preds[r.task_id] || []).push(p.task_code); });
  const skipped = all.filter(x => P6_SKIP[x.task_type]).length;
  const tasks = all.filter(x => !P6_SKIP[x.task_type]).map(x => ({
    id: String(x.task_id), proj: pc[x.proj_id] || { code: x.proj_id, name: x.proj_id }, code: x.task_code, name: x.task_name, wbs: pathOf(x.wbs_id),
    ps: x.target_start_date || x.early_start_date, pf: x.target_end_date || x.early_end_date,
    days: Math.max(1, Math.round((Number(x.target_drtn_hr_cnt) || 8) / 8)),
    aS: x.act_start_date || '', aF: x.act_end_date || '',
    pt: x.complete_pct_type === 'CP_Drtn' ? 'D' : x.complete_pct_type === 'CP_Units' ? 'U' : 'P',
    pct: x.status_code === 'TK_NotStart' ? '' : x.status_code === 'TK_Complete' ? '100' : String(Math.round(taskPct(x))),
    status: x.status_code || '', remHr: x.remain_drtn_hr_cnt == null ? null : Number(x.remain_drtn_hr_cnt),
    codes: ta[x.task_id] || {}, qty: rq[x.task_id] || null, preds: preds[x.task_id] || [], cost: cost[x.task_id] || 0, lab: lab[x.task_id] || 0,
  }));
  const cn = {}; Object.values(types).forEach(x => cn[x.id] = x.vals);
  return { projects: Object.values(pc), tasks, nCost: tasks.filter(x => x.cost > 0).length, nLab: tasks.filter(x => x.lab > 0).length, skipped, rels: (T.TASKPRED || []).length, cn, types: Object.values(types).map(x => ({ id: x.id, name: x.name, vals: Object.keys(x.vals) })) };
}

// Best guess when the project has no saved choices yet (same as the app's xerGuess)
export function guessMap(m) {
  const f = (re, not) => { const x = m.types.find(t => re.test(t.name) && !(not && not.test(t.name))); return x ? 'c:' + x.id : ''; };
  // "Building Types" is the building type, "Building Numbers" the building — don't mix them up
  const g = { disc: f(/discipl|trade|disc\b|تخصص/i), zone: f(/zone|area|phase|منطق|زون/i), bldg: f(/build|plot|block|villa|unit|مبنى|قطع|عمار/i, /type|model|نوع|نموذج/i), btype: f(/type|model|نوع/i), dmap: {} };
  if (!g.disc) { const x = m.types.find(t => t.vals.length && t.vals.filter(v => p6Disc(v)).length >= t.vals.length / 2); if (x) g.disc = 'c:' + x.id; }
  if (!g.disc) { for (let n = 1; n <= 3 && !g.disc; n++) { const v = uniq(m.tasks.map(t => t.wbs[n - 1]).filter(Boolean)); const hit = v.map(p6Disc).filter(Boolean); if (v.length > 1 && hit.length >= v.length * 0.6 && uniq(hit).length > 1) g.disc = 'w:' + n; } }
  if (!g.disc) g.disc = 'n:';
  const wl = (k, re) => { if (g[k]) return; for (let n = 1; n <= 3 && !g[k]; n++) { const src = 'w:' + n; if (['disc', 'zone', 'bldg', 'btype'].some(o => g[o] === src)) continue; const v = m.tasks.map(t => t.wbs[n - 1]).filter(Boolean); if (v.length && v.filter(x => re.test(x)).length >= v.length / 2) g[k] = src; } };
  wl('bldg', /build|plot|villa|block|unit|bldg|مبنى|قطع|فيلا|عمار/i); wl('zone', /zone|area|sector|phase|cluster|منطق|زون|قطاع|مرحل/i); wl('btype', /type|model|نموذج|موديل|نوع/i);
  if (g.btype === g.bldg) g.btype = '';
  g.wb = m.nCost ? 'cost' : 'dur';
  return g;
}

// Saved choices from the app (app_settings p6map:<code>) on top of the guess.
// Code-type sources are kept only if that activity code type still exists.
export function mergeSaved(m, g, saved, over) {
  const n = Object.assign({}, g, { dmap: Object.assign({}, g.dmap) });
  const ok = src => !src || src === 'n:' || /^w:[123]$/.test(src) || (src.slice(0, 2) === 'c:' && m.types.some(x => x.id === src.slice(2)));
  for (const sv of [saved, over]) {
    if (!sv) continue;
    ['disc', 'zone', 'bldg', 'btype'].forEach(k => { if (sv[k] !== undefined && ok(sv[k])) n[k] = sv[k]; });
    Object.assign(n.dmap, sv.dmap || {});
    if (sv.ddef) n.ddef = sv.ddef;
    if (sv.wb) n.wb = sv.wb;
    if (sv.region) n.region = sv.region;
    if (sv.wd) n.wd = sv.wd;
    if (sv.fix) n.fix = Object.assign({}, n.fix || {}, sv.fix); // keyed by activity code
    if (sv.keepPhases !== undefined) n.keepPhases = !!sv.keepPhases;
  }
  return n;
}

const srcVal = (t, src) => { if (!src) return ''; if (src === 'n:') return p6NameDisc(t.name); if (src.slice(0, 2) === 'c:') return t.codes[src.slice(2)] || ''; const k = Number(src.slice(2)); return t.wbs[k - 1] || ''; };
const srcName = (m, src, v) => { if (!v || !src || src.slice(0, 2) !== 'c:') return v; return ((m.cn && m.cn[src.slice(2)]) || {})[v] || v; };
const weightOf = (t, g) => { const b = g.wb || 'dur'; if (b === 'cost' && t.cost > 0) return Math.round(t.cost * 100) / 100; if (b === 'units' && t.lab > 0) return Math.round(t.lab * 100) / 100; return t.days; };

// Model + choices → Injaz rows for ONE P6 project.
// existing: { project: row|null, acts: Map(code → {id}) } from Injaz, so ids stay stable.
export function toInjaz(m, g, p6code, existing) {
  const P = m.projects.find(p => p.code === p6code); if (!P) throw new Error('P6 project not found in data: ' + p6code);
  const pid = existing.project ? existing.project.id : 'P_' + P.code;
  const used = ['zone', 'bldg', 'btype'].map(k => g[k]).filter(v => v && v.slice(0, 2) === 'w:').map(v => Number(v.slice(2)) - 1);
  const FX = g.fix || {};
  const activities = [], opening = [], skipped = [], invalid = [];
  const tasks = m.tasks.filter(t => t.proj.code === P.code);
  const keepCodes = new Set();
  for (const t of tasks) {
    const fx = FX[t.code] || {};
    const dv = g.disc ? srcVal(t, g.disc) : '';
    const known = fx.eng || g.dmap[dv] || p6Disc(dv);
    // activities with no discipline code: money lines are not site work, snagging goes to Architectural (Ahmed 2026-11-30)
    if (!known && NOT_SITE.test(t.name)) { skipped.push({ code: t.code, why: 'not site work (provisional sum / financial)' }); continue; }
    const eng = known || (SNAG.test(t.name) ? 'ARC' : '') || g.ddef || '';
    const ph = P6_PHASE.test(t.wbs.join(' '));
    if (fx.skip) { skipped.push({ code: t.code, why: 'manual' }); continue; }
    if (eng === 'NON') { skipped.push({ code: t.code, why: 'not ours' }); continue; }
    if (ph && !fx.keep && !g.keepPhases) { skipped.push({ code: t.code, why: 'engineering / procurement / T&C phase' }); continue; }
    const wbL = t.wbs.filter((x, i) => !used.includes(i));
    const zone = fx.zone || srcName(m, g.zone, srcVal(t, g.zone)) || '—';
    const btype = srcName(m, g.btype, srcVal(t, g.btype)) || null;
    const bldg = fx.bldg || srcName(m, g.bldg, srcVal(t, g.bldg)) || 'SITE';
    const ps = d10(t.ps), pf = d10(t.pf), w = weightOf(t, g);
    const errs = [];
    if (!ENG.includes(eng)) errs.push('no discipline');
    if (!ps || !pf) errs.push('no planned dates'); else if (pf < ps) errs.push('planned finish before start');
    if (!(w > 0)) errs.push('weight 0');
    if (errs.length) { invalid.push({ code: t.code, name: t.name, errors: errs }); continue; }
    keepCodes.add(t.code);
    const ex = existing.acts.get(t.code);
    const id = ex ? ex.id : 'X_' + P.code + '_' + t.code;
    activities.push({
      id, project_id: pid, code: t.code, name: t.name, name_ar: t.name, wbs: wbL.join(' › ') || '—', zone, building_type: btype, building: bldg,
      planned_start: ps, planned_finish: pf, budget_qty: t.qty ? Math.round(t.qty.q * 100) / 100 : 1, unit: t.qty ? (t.qty.u || 'LS') : 'LS',
      weight: w, discipline: eng, source: 'imported', is_demo: false, pct_type: t.pt || 'P',
      _p6: { key: t.id, pct: t.pct === '' ? 0 : Number(t.pct), aS: d10(t.aS), aF: d10(t.aF), status: t.status, remHr: t.remHr },
      _preds: t.preds,
    });
  }
  // predecessors only to activities that are imported
  for (const a of activities) { const pr = a._preds.filter(c => keepCodes.has(c)); a.predecessors = pr.length ? pr : null; delete a._preds; }
  // Opening balance (P6 actuals) — same rules as the CSV import
  for (const a of activities) {
    const o = a._p6; if (!(o.pct > 0) && !o.aS) continue;
    const pct = o.aF ? 100 : Math.round(o.pct);
    if (!(pct > 0)) continue; // started at 0 % → no opening balance (app warns the same)
    if (!o.aS) { invalid.push({ code: a.code, name: a.name, errors: ['% without actual start (no opening balance)'] }); continue; }
    if (pct >= 100 && !o.aF) { invalid.push({ code: a.code, name: a.name, errors: ['100 % without actual finish (no opening balance)'] }); continue; }
    opening.push({ activity_id: a.id, discipline: a.discipline, pct, qty: Math.round(a.budget_qty * pct) / 100, actual_start: o.aS || null, actual_finish: pct >= 100 ? o.aF : null });
  }
  const project = {
    id: pid, code: P.code, name: P.name || P.code, name_ar: P.name || P.code, location: '—', location_ar: '—',
    region: g.region || (existing.project && existing.project.region) || null, work_days: g.wd || P.wd || null, contract_value: 10, source: 'imported', is_demo: false,
  };
  return { project, activities, opening, skipped, invalid, p6: P, tasks };
}
