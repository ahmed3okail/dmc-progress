import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import fs from 'fs';
const db = new PGlite({ extensions: { pgcrypto } });
const files = process.argv.slice(2);
for (const f of files) {
  let sql = fs.readFileSync(f, 'utf8');
  if (f.endsWith('00_full_schema_new_project.sql')) sql = sql.replace(/create extension[^;]*;/g, '');
  try { const r = await db.exec(sql); 
    const last = r[r.length-1]; if (f.includes('test')) console.log(JSON.stringify(last?.rows, null, 0).replace(/\},\{/g,'}\n{'));
    else console.log('OK', f.split('/').pop()); }
  catch (e) { console.log('FAIL', f.split('/').pop(), e.message, e.position||''); if (f.includes('test')||f.includes('38')) process.exit(1); }
}
