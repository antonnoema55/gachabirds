-- Aves personalizadas ya completadas (se pegan en Supabase → SQL Editor).
-- Medidas: valores medios de la especie (longitud y huevos por puesta: Storchová & Hořák 2018). Citas: registros en Europa del conjunto
-- eBird Observation Dataset en GBIF, igual que las cartas normales.

-- Malvasía cabeciblanca de «Prueba»: retirada el 2026-12-22, ahora es la carta normal EU-133
delete from public.personalizadas
 where nombre ilike 'malvas%a cabeciblanca'
returning id, nombre;

-- Avutarda común, ave elegida por el top 1 de la semana pasada (2026-12-22)
update public.personalizadas
   set pendiente = false,
       datos = '{
         "cientifico": "Otis tarda",
         "nombre_en": "Great Bustard",
         "img": "img/P-avutarda-comun.jpg",
         "foto": {
           "autor": "David Pereira",
           "licencia": "CC BY 4.0",
           "fuente": "https://www.inaturalist.org/photos/605418032"
         },
         "longitud_cm": 90,
         "huevos_puesta": 2.5,
         "envergadura_cm": 225,
         "peso_g": 11975,
         "citas_ebird_europa": 40670,
         "habitat": [
           "pradera"
         ],
         "regiones": [
           "Europa",
           "Asia"
         ],
         "canto": {
           "archivo": "cantos/P-avutarda-comun.mp3",
           "autor": "Lars Lachmann",
           "licencia": "CC BY-NC-SA 4.0",
           "fuente": "https://xeno-canto.org/721832",
           "xc": "XC721832"
         },
         "silueta": "siluetas/P-avutarda-comun.png"
       }'::jsonb
 where nombre ilike 'avutarda%'
returning id, nombre, pendiente;
