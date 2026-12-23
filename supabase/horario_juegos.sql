-- GachaBirds · juego del día de 12:00 a 12:00 del día siguiente (hora española), y reinicio del juego del 22-12-2026.
-- Pégalo en Supabase → SQL Editor → Run. No toca los datos de las aves ni los premios de los duelos.
-- El reinicio solo se hacía si se pegaba antes de las 12:00 del 23-12-2026. Después ya no borra ninguna respuesta:
-- solo cambia el horario, y se puede pegar más de una vez.
-- (Quien instale el juego de cero no lo necesita: ya va incluido en instalar.sql.)
begin;

-- Reinicio: borra las respuestas de TODOS los jugadores al juego del 22 y saca aves distintas, porque la
-- solución ya se había visto. Los sobres de premio ya ganados no se quitan.
do $$
declare f date := ((now() at time zone public._tz()) - interval '12 hours')::date; t text; vieja text; n int; intento int;
begin
  if to_regprocedure('public._juego_ventana()') is not null then
    raise notice 'El horario ya estaba cambiado: no se reinicia nada.'; return;
  end if;
  if f <> date '2026-12-22' then
    raise notice 'El juego del 22 ya ha cerrado: solo se cambia el horario.'; return;
  end if;
  delete from public.respuestas where fecha = f;
  get diagnostics n = row_count;
  raise notice 'Juego del %: % respuestas borradas', f, n;
  foreach t in array array['silueta', 'canto'] loop
    vieja := null;
    select solucion into vieja from public.juegos_dia where fecha = f and tipo = t;
    for intento in 1..50 loop
      update public.secreto set sal = md5(random()::text || clock_timestamp()::text) || md5(random()::text) where id = 1;
      delete from public.juegos_dia where fecha = f and tipo = t;
      exit when (public._generar_juego(f, t)).solucion is distinct from vieja;
    end loop;
  end loop;
end $$;

update public.config set juego = juego || jsonb_build_object('juegos',
  coalesce(juego->'juegos', '{}'::jsonb) || '{"hora":"12:00","duracion_min":1440}'::jsonb) where id = 1;

-- Juego del día en curso. Si la ventana cruza la medianoche, hasta que cierre sigue siendo el del día anterior.
create or replace function public._juego_ventana(out fecha date, out ini int, out fin int, out ahora int)
language plpgsql stable set search_path = public as $$
declare jc jsonb := _cfg()->'juegos';
begin
  fecha := _hoy(); ahora := _min_ahora();
  ini := split_part(jc->>'hora', ':', 1)::int * 60 + split_part(jc->>'hora', ':', 2)::int;
  fin := ini + (jc->>'duracion_min')::int;
  if ahora + 1440 < fin then fecha := fecha - 1; ahora := ahora + 1440; end if;
end $$;
revoke all on function public._juego_ventana() from public, anon, authenticated;

create or replace function public.juego_hoy(tipo text, prueba boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); f date; m int; ini int; fin int; est text; j juegos_dia; r respuestas;
        adm boolean := _es_admin(u); res jsonb; sol cartas; ant jsonb;
begin
  if tipo not in ('silueta', 'canto') then raise exception 'tipo_invalido'; end if;
  select v.fecha, v.ini, v.fin, v.ahora into f, ini, fin, m from _juego_ventana() v;
  prueba := prueba and adm;
  est := case when prueba then 'abierto' when m < ini then 'antes' when m < fin then 'abierto' else 'cerrado' end;
  select * into r from respuestas where jugador = u and fecha = f and respuestas.tipo = juego_hoy.tipo;
  -- la solución del juego anterior, que ya está cerrado
  select jsonb_build_object('solucion', x.solucion, 'elegida', y.elegida, 'ok', y.ok) into ant
    from juegos_dia x left join respuestas y on y.jugador = u and y.fecha = x.fecha and y.tipo = x.tipo
   where x.fecha = f - 1 and x.tipo = juego_hoy.tipo;
  res := jsonb_build_object('fecha', f, 'tipo', tipo, 'anterior', ant, 'estado', est, 'ini', ini, 'fin', fin, 'ahora', m,
           'respuesta', case when r.jugador is null then null else jsonb_build_object('elegida', r.elegida, 'ok', r.ok) end);
  if est = 'antes' and r.jugador is null then return res; end if;
  j := _generar_juego(f, tipo);
  select * into sol from cartas where id = j.solucion;
  res := res || jsonb_build_object(
    'opciones', (select jsonb_agg(jsonb_build_object('id', x, 'nombre', c.nombre) order by o)
                   from unnest(j.opciones) with ordinality u2(x, o) join cartas c on c.id = x),
    'media', case when tipo = 'silueta' then sol.datos->>'silueta' else sol.datos->'canto'->>'archivo' end);
  if est = 'cerrado' or coalesce(r.ok, false) or prueba then
    res := res || jsonb_build_object('solucion', j.solucion);
  end if;
  return res;
end $$;

create or replace function public.responder_juego(tipo text, carta text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); f date; m int; ini int; fin int; j juegos_dia; ok boolean; premio boolean;
begin
  if tipo not in ('silueta', 'canto') then raise exception 'tipo_invalido'; end if;
  select v.fecha, v.ini, v.fin, v.ahora into f, ini, fin, m from _juego_ventana() v;
  if m < ini or m >= fin then raise exception 'juego_cerrado'; end if;
  perform 1 from perfiles where id = u for update;
  if exists (select 1 from respuestas where jugador = u and fecha = f and respuestas.tipo = responder_juego.tipo) then
    raise exception 'ya_respondido';
  end if;
  j := _generar_juego(f, tipo);
  if carta is null or not (carta = any (j.opciones)) then raise exception 'opcion_invalida'; end if;
  ok := carta = j.solucion;
  insert into respuestas (jugador, fecha, tipo, elegida, ok) values (u, f, tipo, carta, ok);
  -- un solo sobre de premio, y solo si aciertas los dos juegos del día
  premio := ok and (select count(*) from respuestas r where r.jugador = u and r.fecha = f and r.ok) = 2;
  if premio then update perfiles set extras = extras + 1 where id = u; end if;
  return jsonb_build_object('ok', ok, 'premio', premio, 'solucion', case when ok then j.solucion end);
end $$;

commit;

-- Comprobación: tiene que salir 12:00, 1440 y la fecha del juego que está abierto
select juego->'juegos'->>'hora' as hora, juego->'juegos'->>'duracion_min' as minutos, (public._juego_ventana()).fecha as juego_abierto
  from public.config where id = 1;
