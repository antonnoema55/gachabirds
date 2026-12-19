// Genera supabase/02_datos.sql y supabase/instalar.sql a partir de aves/cartas.json.
// Uso: node herramientas/generar-sql.mjs
// Cada vez que se añadan aves o se cambie la configuración del juego, se vuelve a
// ejecutar y se pega 02_datos.sql en el editor SQL de Supabase.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const raiz = join(dirname(fileURLToPath(import.meta.url)), '..');
const d = JSON.parse(readFileSync(join(raiz, 'aves/cartas.json'), 'utf8'));
const lit = v => "'" + String(v).replace(/'/g, "''") + "'";
const json = v => lit(JSON.stringify(v)) + '::jsonb';
// expansiones marcadas con "proximamente": true no salen todavía en los sobres
const proximas = new Set((d.expansiones || []).filter(e => e.proximamente).map(e => e.id));

const filas = d.cartas.map(c =>
  `  (${lit(c.id)}, ${lit(c.set)}, ${lit(c.rareza)}, ${lit(c.nombre)}, ${!proximas.has(c.set)}, ${json(c)})`);

const datos = `-- GachaBirds · datos del juego (generado por herramientas/generar-sql.mjs, no editar a mano)
-- Se puede pegar en Supabase tantas veces como haga falta: actualiza lo que ya existe.

insert into public.config (id, juego, rarezas, expansiones)
values (1, ${json(d.juego)}, ${json(d.rarezas)}, ${json(d.expansiones || [])})
on conflict (id) do update set juego = excluded.juego, rarezas = excluded.rarezas, expansiones = excluded.expansiones;

insert into public.cartas (id, set, rareza, nombre, en_sobres, datos) values
${filas.join(',\n')}
on conflict (id) do update set set = excluded.set, rareza = excluded.rareza, nombre = excluded.nombre,
  en_sobres = excluded.en_sobres, datos = excluded.datos;

-- Duelos abiertos con otro tamaño de equipo que el actual (p. ej. de 3 aves tras pasar a 5): se cancelan
update public.duelos set estado = 'cancelado', actualizado = now()
 where estado = 'abierto' and coalesce(array_length(cartas_a, 1), 0) <> coalesce((select (juego->'duelos'->>'rondas')::int from public.config where id = 1), 3);
`;

writeFileSync(join(raiz, 'supabase/02_datos.sql'), datos);
const esquema = readFileSync(join(raiz, 'supabase/01_esquema.sql'), 'utf8');
// Las aves personalizadas ya completadas también van en la instalación (son updates, se pueden repetir)
const personalizadas = readFileSync(join(raiz, 'supabase/personalizadas.sql'), 'utf8');
writeFileSync(join(raiz, 'supabase/instalar.sql'),
  '-- GachaBirds · instalación completa: pega TODO este archivo en Supabase → SQL Editor → Run\n\n' + esquema + '\n\n' + datos + '\n' + personalizadas);
console.log(`OK: ${d.cartas.length} cartas → supabase/02_datos.sql y supabase/instalar.sql`);
