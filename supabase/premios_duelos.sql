-- GachaBirds · premios de los duelos: en las 5 primeras victorias del día, 7 puntos o un sobre de 5 cartas
-- Pégalo en Supabase → SQL Editor → Run. Se puede ejecutar más de una vez. No toca los datos de las aves.
-- (Quien instale el juego de cero no lo necesita: ya va incluido en instalar.sql.)
begin;

alter table public.perfiles add column if not exists extras_duelo int not null default 0 check (extras_duelo >= 0);  -- sobres de duelo (5 cartas) sin abrir
alter table public.duelos add column if not exists premio_puntos int;  -- puntos que dio el premio, si eligió puntos (vacío en los antiguos: eran 2)

update public.config set juego = jsonb_set(juego, '{duelos,puntos_victoria}', '7')
  || jsonb_build_object('sobre_duelo', '{"nombre":"Sobre de duelo","cartas":5,"prob":{"comun":62,"rareza":26,"historica":9,"nacheira":3},"portada":"img/EU-047.jpg"}'::jsonb)
 where id = 1;

create or replace function public.mi_estado() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); p perfiles; f date := _hoy();
begin
  insert into perfiles (id) values (u) on conflict do nothing;
  select * into p from perfiles where id = u;
  return jsonb_build_object(
    'alias', p.alias,
    'es_admin', p.es_admin,
    'extras', p.extras,
    'extras_duelo', p.extras_duelo,
    'monedas', p.monedas,
    'equipos', _equipos(u),
    'diario_abierto', p.ultimo_diario = f,
    'owned', coalesce((select jsonb_object_agg(carta, cantidad) from coleccion where jugador = u and cantidad > 0), '{}'),
    'adquiridas', coalesce((select jsonb_object_agg(carta, floor(extract(epoch from adquirida) * 1000)) from coleccion where jugador = u and cantidad > 0), '{}'),
    'puntos_semana', coalesce((select puntos from puntos where jugador = u and semana = _semana(f)), 0),
    'hoy', f,
    'semana', _semana(f),
    'semana_ant', _semana(f - 7),
    'ahora_ms', floor(extract(epoch from now()) * 1000),
    'puntos_rareza', (select jsonb_object_agg(e->>'id', _puntos_rareza(e->>'id')) from config, jsonb_array_elements(rarezas) e)
  );
end $$;

create or replace function public.abrir_sobre(tipo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); p perfiles; cfg jsonb;
begin
  select * into p from perfiles where id = u for update;
  if not found then raise exception 'sin_perfil'; end if;
  if tipo = 'diario' then
    if p.ultimo_diario = _hoy() then raise exception 'diario_ya_abierto'; end if;
    cfg := _cfg()->'sobre';
    update perfiles set ultimo_diario = _hoy() where id = u;
  elsif tipo = 'extra' then
    if p.extras < 1 then raise exception 'sin_sobres_premio'; end if;
    cfg := _cfg()->'sobre_extra';
    update perfiles set extras = extras - 1 where id = u;
  elsif tipo = 'duelo' then
    if p.extras_duelo < 1 then raise exception 'sin_sobres_premio'; end if;
    cfg := coalesce(_cfg()->'sobre_duelo', _cfg()->'sobre');
    update perfiles set extras_duelo = extras_duelo - 1 where id = u;
  else
    raise exception 'tipo_invalido';
  end if;
  return _abrir_cartas(u, cfg);
end $$;

create or replace function public.cobrar_premio(duelo uuid, tipo text) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); d duelos; n int; pts int; dc jsonb := _cfg()->'duelos';
begin
  perform 1 from perfiles where id = u for update;
  select * into d from duelos where id = duelo for update;
  if not found or d.estado <> 'fin' or d.ganador is distinct from u::text then raise exception 'no_has_ganado'; end if;
  if d.cobrado_en is not null then raise exception 'ya_cobrado'; end if;
  if d.bot then
    -- premio contra el bot según cartas.json → duelos.bot_premio: 'ninguno', 'repucoins' o 'normal'
    if coalesce(dc->>'bot_premio', 'ninguno') = 'ninguno' then raise exception 'sin_premio_bot'; end if;
    if dc->>'bot_premio' = 'repucoins' then
      if tipo <> 'monedas' then raise exception 'tipo_invalido'; end if;
      update perfiles set monedas = monedas + coalesce((dc->>'bot_repucoins')::int, 5) where id = u;
      update duelos set cobrado_en = now(), premio = tipo where id = d.id;
      return;
    end if;
  end if;
  select count(*) into n from duelos
   where ganador = u::text and cobrado_en is not null and premio is distinct from 'monedas' and (cobrado_en at time zone _tz())::date = _hoy();
  if n >= coalesce((dc->>'premios_por_dia')::int, 5) then
    -- agotados los premios del día: cada victoria da monedas
    if tipo <> 'monedas' then raise exception 'limite_premios'; end if;
    update perfiles set monedas = monedas + coalesce((dc->>'monedas_victoria')::int, 10) where id = u;
  elsif tipo = 'monedas' then raise exception 'aun_quedan_premios';
  elsif tipo = 'puntos' then
    pts := coalesce((dc->>'puntos_victoria')::int, 7);
    perform _sumar(u, pts);
  elsif tipo = 'sobre' then update perfiles set extras_duelo = extras_duelo + 1 where id = u;
  else raise exception 'tipo_invalido'; end if;
  update duelos set cobrado_en = now(), premio = tipo, premio_puntos = pts where id = d.id;
end $$;

commit;

-- Comprobación: tiene que salir 7 y 5
select juego->'duelos'->>'puntos_victoria' as puntos, juego->'sobre_duelo'->>'cartas' as cartas_sobre from public.config where id = 1;
