-- Recalcula los puntos de ESTA semana de cada jugador a partir de las aves distintas que tiene
-- (cada ave cuenta una vez, según su rareza; las repetidas no suman).
-- Ojo: los puntos de premios de duelo cobrados antes de este cambio se pierden, porque no se guardaba el tipo de premio.
-- Desde ahora se suman también los premios de duelo cobrados como puntos (columna duelos.premio).
insert into public.puntos (jugador, semana, puntos)
select p.id, public._semana(public._hoy()),
       coalesce((select sum(public._puntos_carta(c.carta)) from public.coleccion c where c.jugador = p.id and c.cantidad > 0), 0)
     + coalesce((select count(*) * coalesce((public._cfg()->'duelos'->>'puntos_victoria')::int, 2) from public.duelos d
                  where d.ganador = p.id::text and d.premio = 'puntos'
                    and public._semana((d.cobrado_en at time zone public._tz())::date) = public._semana(public._hoy())), 0)
  from public.perfiles p
on conflict (jugador, semana) do update set puntos = excluded.puntos
returning (select alias from public.perfiles where id = jugador) as jugador, puntos;
