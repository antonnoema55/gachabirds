-- Aves personalizadas ya completadas (se pegan en Supabase → SQL Editor).
-- Medidas: valores medios de la especie (longitud y huevos por puesta: Storchová & Hořák 2018). Citas: registros en Europa del conjunto
-- eBird Observation Dataset en GBIF, igual que las cartas normales.

-- Malvasía cabeciblanca, para «Prueba» (2026-12-19)
update public.personalizadas
   set pendiente = false,
       datos = '{
         "cientifico": "Oxyura leucocephala",
         "nombre_en": "White-headed Duck",
         "img": "img/P-malvasia-cabeciblanca.jpg",
         "foto": {"autor": "Looby Loo Loo", "licencia": "CC BY 4.0", "fuente": "https://www.inaturalist.org/photos/651632388"},
         "longitud_cm": 45.5,
         "huevos_puesta": 5.5,
         "envergadura_cm": 66,
         "peso_g": 700,
         "citas_ebird_europa": 32659,
         "habitat": ["humedal"]
       }'::jsonb
 where nombre ilike 'malvas%a cabeciblanca'
returning id, nombre, pendiente;
