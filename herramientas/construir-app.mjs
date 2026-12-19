// Construye la app en dist/: copia app/ y las cartas, fotos, siluetas y cantos de aves/.
// Uso: node herramientas/construir-app.mjs  (Vercel lo ejecuta solo en cada cambio)
import { cpSync, rmSync, mkdirSync, writeFileSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const raiz = join(dirname(fileURLToPath(import.meta.url)), '..');
const dist = join(raiz, 'dist');
rmSync(dist, { recursive: true, force: true });
mkdirSync(dist);
cpSync(join(raiz, 'app'), dist, { recursive: true });
for (const x of ['cartas.json', 'img', 'siluetas', 'cantos', 'CREDITOS.md']) cpSync(join(raiz, 'aves', x), join(dist, x), { recursive: true });

// Si en Vercel están puestas las variables, mandan sobre app/config.js
const { SUPABASE_URL, SUPABASE_ANON_KEY } = process.env;
if (SUPABASE_URL && SUPABASE_ANON_KEY) {
  writeFileSync(join(dist, 'config.js'), `window.GACHABIRDS_CONFIG=${JSON.stringify({ url: SUPABASE_URL, anonKey: SUPABASE_ANON_KEY })};\n`);
}
// Nueva versión del service worker en cada construcción, para que los móviles se actualicen
const sw = join(dist, 'sw.js');
writeFileSync(sw, readFileSync(sw, 'utf8').replace("'gb-v1'", `'gb-${Date.now().toString(36)}'`));
console.log('App construida en dist/');
