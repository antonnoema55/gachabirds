-- Aves personalizadas ya completadas (se pegan en Supabase → SQL Editor).
-- Medidas: valores medios de la especie (longitud y huevos por puesta: Storchová & Hořák 2018). Citas: registros en Europa del conjunto
-- eBird Observation Dataset en GBIF, igual que las cartas normales.

-- Malvasía cabeciblanca de «Prueba»: retirada el 2026-12-22, ahora es la carta normal EU-133
delete from public.personalizadas
 where nombre ilike 'malvas%a cabeciblanca'
returning id, nombre;
