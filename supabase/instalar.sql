-- GachaBirds · instalación completa: pega TODO este archivo en Supabase → SQL Editor → Run

-- =====================================================================
-- GachaBirds · esquema de la base de datos (Supabase / PostgreSQL)
--
-- Todas las reglas del juego viven aquí, en el servidor: el sobre diario,
-- los juegos del día (de 00:00 a 00:00), los duelos, los cambios y los puntos. Los
-- jugadores solo pueden leer lo que les toca y solo pueden cambiar cosas
-- llamando a estas funciones, así nadie puede hacer trampas desde el móvil.
--
-- Se puede ejecutar varias veces sin romper nada.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- Tablas
-- ---------------------------------------------------------------------

-- Configuración del juego (sale de aves/cartas.json → "juego", "rarezas", "expansiones")
create table if not exists public.config (
  id          int primary key default 1 check (id = 1),
  juego       jsonb not null,
  rarezas     jsonb not null,
  expansiones jsonb not null default '[]'
);

-- Cartas oficiales (sale de aves/cartas.json → "cartas")
create table if not exists public.cartas (
  id         text primary key,
  set        text not null,
  rareza     text not null,
  nombre     text not null,
  en_sobres  boolean not null default true,  -- false = expansión que aún no sale en los sobres
  datos      jsonb not null                  -- la carta completa, con medidas, foto, canto…
);

-- Semilla secreta para que nadie pueda adivinar los juegos del día
create table if not exists public.secreto (
  id  int primary key default 1 check (id = 1),
  sal text not null default encode(gen_random_bytes(24), 'hex')
);
insert into public.secreto (id) values (1) on conflict do nothing;

-- Un perfil por cuenta
create table if not exists public.perfiles (
  id            uuid primary key references auth.users (id) on delete cascade,
  alias         text check (alias is null or char_length(alias) between 2 and 20),
  es_admin      boolean not null default false,
  extras        int not null default 0 check (extras >= 0),  -- sobres de premio sin abrir
  ultimo_diario date,                                        -- día en que abrió el sobre diario
  creado        timestamptz not null default now()
);
create unique index if not exists perfiles_alias_unico on public.perfiles (lower(alias));
alter table public.perfiles add column if not exists monedas int not null default 0 check (monedas >= 0);
alter table public.perfiles add column if not exists equipos jsonb not null default '[null,null,null]';  -- 3 equipos guardados para duelos

alter table public.perfiles add column if not exists extras_duelo int not null default 0 check (extras_duelo >= 0);  -- sobres de duelo (5 cartas) sin abrir

-- Aves personalizadas (premio del top semanal)
create table if not exists public.personalizadas (
  id        text primary key default 'P-' || substr(md5(random()::text), 1, 10),
  dueno     uuid not null references public.perfiles (id) on delete cascade,
  nombre    text not null,
  pendiente boolean not null default true,   -- true = «en preparación»
  datos     jsonb not null default '{}',     -- mismos campos que una carta normal
  creado    timestamptz not null default now()
);

-- Pajarera de cada jugador
create table if not exists public.coleccion (
  jugador  uuid not null references public.perfiles (id) on delete cascade,
  carta    text not null references public.cartas (id),
  cantidad int  not null default 0 check (cantidad >= 0),
  primary key (jugador, carta)
);
-- cuándo consiguió el jugador esa ave por primera vez (para ordenar la Pajarera)
alter table public.coleccion add column if not exists adquirida timestamptz not null default now();

-- Puntos por semana (para el top semanal)
create table if not exists public.puntos (
  jugador uuid not null references public.perfiles (id) on delete cascade,
  semana  text not null,                     -- p. ej. 2026-S51
  puntos  int  not null default 0,
  primary key (jugador, semana)
);

-- Juegos del día: se generan solos la primera vez que alguien los pide
create table if not exists public.juegos_dia (
  fecha    date not null,
  tipo     text not null check (tipo in ('silueta', 'canto')),
  solucion text not null references public.cartas (id),
  opciones text[] not null,
  primary key (fecha, tipo)
);

create table if not exists public.respuestas (
  jugador uuid not null references public.perfiles (id) on delete cascade,
  fecha   date not null,
  tipo    text not null,
  elegida text not null,
  ok      boolean not null,
  creado  timestamptz not null default now(),
  primary key (jugador, fecha, tipo)
);

-- Tienda: 3 cartas al día, iguales para todos (se generan solas la primera vez que alguien las pide)
create table if not exists public.tienda_dia (
  fecha  date primary key,
  cartas text[] not null
);

-- Qué carta de la tienda ha comprado cada jugador cada día (cada uno puede comprar cada carta una vez)
create table if not exists public.tienda_compras (
  jugador uuid not null references public.perfiles (id) on delete cascade,
  fecha   date not null,
  carta   text not null references public.cartas (id),
  creado  timestamptz not null default now(),
  primary key (jugador, fecha, carta)
);

-- Duelos al mejor de 5 (tantas rondas como aves por equipo)
create table if not exists public.duelos (
  id         uuid primary key default gen_random_uuid(),
  estado     text not null default 'abierto' check (estado in ('abierto', 'jugando', 'fin', 'cancelado')),
  a          uuid not null references public.perfiles (id) on delete cascade,
  b          uuid references public.perfiles (id) on delete cascade,
  cartas_a   text[] not null,
  cartas_b   text[] not null default '{}',
  cats       text[] not null default '{}',   -- categorías de cada ronda
  rondas     jsonb not null default '[]',    -- rondas ya resueltas
  ganador    text,                           -- id del ganador o 'empate'
  cobrado_en timestamptz,                    -- cuándo cobró el premio el ganador
  creado     timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
create index if not exists duelos_creado on public.duelos (creado desc);
alter table public.duelos add column if not exists bot boolean not null default false;
alter table public.duelos add column if not exists premio text;  -- qué premio cobró el ganador: puntos, sobre o monedas
alter table public.duelos add column if not exists premio_puntos int;  -- puntos que dio el premio, si eligió puntos (vacío en los antiguos: eran 2)
alter table public.duelos add column if not exists invitado uuid references public.perfiles (id) on delete cascade;  -- revancha: solo él puede aceptar  -- true = contra el bot (b queda vacío)

-- Cartas elegidas en cada ronda. Nadie puede leerlas: así el rival no ve
-- tu carta hasta que el servidor resuelve la ronda.
create table if not exists public.duelo_jugadas (
  duelo   uuid not null references public.duelos (id) on delete cascade,
  ronda   int  not null,
  jugador uuid not null,
  carta   text not null,
  primary key (duelo, ronda, jugador)
);

-- Cambios de cartas repetidas
create table if not exists public.cambios (
  id      uuid primary key default gen_random_uuid(),
  estado  text not null default 'abierto' check (estado in ('abierto', 'completado', 'cancelado')),
  de      uuid not null references public.perfiles (id) on delete cascade,
  doy     text not null references public.cartas (id),
  rareza  text not null,
  pido    text references public.cartas (id),
  b       uuid references public.perfiles (id) on delete set null,
  recibe  text references public.cartas (id),
  creado  timestamptz not null default now()
);
create index if not exists cambios_creado on public.cambios (creado desc);

-- ---------------------------------------------------------------------
-- Seguridad: lectura limitada y ninguna escritura directa
-- ---------------------------------------------------------------------
alter table public.config         enable row level security;
alter table public.cartas         enable row level security;
alter table public.secreto        enable row level security;
alter table public.perfiles       enable row level security;
alter table public.personalizadas enable row level security;
alter table public.coleccion      enable row level security;
alter table public.puntos         enable row level security;
alter table public.juegos_dia     enable row level security;
alter table public.respuestas     enable row level security;
alter table public.duelos         enable row level security;
alter table public.duelo_jugadas  enable row level security;
alter table public.cambios        enable row level security;
alter table public.tienda_dia     enable row level security;
alter table public.tienda_compras enable row level security;

drop policy if exists "leer config" on public.config;
create policy "leer config" on public.config for select to anon, authenticated using (true);
drop policy if exists "leer cartas" on public.cartas;
create policy "leer cartas" on public.cartas for select to anon, authenticated using (true);
drop policy if exists "leer mi perfil" on public.perfiles;
create policy "leer mi perfil" on public.perfiles for select to authenticated using (id = auth.uid());
drop policy if exists "leer personalizadas" on public.personalizadas;
create policy "leer personalizadas" on public.personalizadas for select to authenticated using (true);
drop policy if exists "leer mi coleccion" on public.coleccion;
create policy "leer mi coleccion" on public.coleccion for select to authenticated using (jugador = auth.uid());
drop policy if exists "leer puntos" on public.puntos;
create policy "leer puntos" on public.puntos for select to authenticated using (true);
drop policy if exists "leer mis respuestas" on public.respuestas;
create policy "leer mis respuestas" on public.respuestas for select to authenticated using (jugador = auth.uid());
drop policy if exists "leer duelos" on public.duelos;
create policy "leer duelos" on public.duelos for select to authenticated using (true);
drop policy if exists "leer mis compras" on public.tienda_compras;
create policy "leer mis compras" on public.tienda_compras for select to authenticated using (jugador = auth.uid());
drop policy if exists "leer cambios" on public.cambios;
create policy "leer cambios" on public.cambios for select to authenticated using (true);
-- secreto, juegos_dia y duelo_jugadas: sin políticas = nadie puede leerlas.

-- Permisos de lectura explícitos (las políticas de arriba deciden qué filas)
grant usage on schema public to anon, authenticated;
grant select on public.config, public.cartas to anon, authenticated;
grant select on public.perfiles, public.personalizadas, public.coleccion, public.puntos,
                public.respuestas, public.cambios, public.tienda_compras to authenticated;
-- Duelos: las manos (cartas_a, cartas_b) no se pueden leer; cada uno ve la suya con ver_duelo()
revoke select on public.duelos from anon, authenticated;
grant select (id, estado, a, b, bot, invitado, premio, cats, rondas, ganador, cobrado_en, creado, actualizado) on public.duelos to authenticated;

-- ---------------------------------------------------------------------
-- Ayudas internas
-- ---------------------------------------------------------------------
create or replace function public._cfg() returns jsonb
language sql stable set search_path = public as $$ select juego from config where id = 1 $$;

create or replace function public._tz() returns text
language sql stable set search_path = public as $$ select coalesce(_cfg()->>'zona_horaria', 'Europe/Madrid') $$;

create or replace function public._hoy() returns date
language sql stable set search_path = public as $$ select (now() at time zone _tz())::date $$;

create or replace function public._min_ahora() returns int
language sql stable set search_path = public as $$
  select (extract(hour from now() at time zone _tz()) * 60 + extract(minute from now() at time zone _tz()))::int
$$;

-- Juego del día en curso: fecha en que abre y, en minutos desde las 00:00 de esa fecha, cuándo abre, cuándo
-- cierra y qué hora es. Si la ventana cruza la medianoche, hasta que cierre sigue siendo el juego del día anterior.
create or replace function public._juego_ventana(out fecha date, out ini int, out fin int, out ahora int)
language plpgsql stable set search_path = public as $$
declare jc jsonb := _cfg()->'juegos';
begin
  fecha := _hoy(); ahora := _min_ahora();
  ini := split_part(jc->>'hora', ':', 1)::int * 60 + split_part(jc->>'hora', ':', 2)::int;
  fin := ini + (jc->>'duracion_min')::int;
  if ahora + 1440 < fin then fecha := fecha - 1; ahora := ahora + 1440; end if;
end $$;

-- Semana ISO con el mismo formato que el juego: 2026-S51
create or replace function public._semana(d date) returns text
language sql immutable as $$ select to_char(d, 'IYYY') || '-S' || to_char(d, 'IW') $$;

-- Número entre 0 y 1 a partir de un texto (igual para todos con la misma semilla)
create or replace function public._azar(s text) returns double precision
language sql immutable as $$
  select (('x' || lpad(substr(md5(s), 1, 8), 16, '0'))::bit(64)::bigint)::double precision / 4294967296.0
$$;

-- Puntos de cada rareza según lo difícil que es que salga en el sobre diario
create or replace function public._puntos_rareza(r text) returns int
language plpgsql stable set search_path = public as $$
declare prob jsonb := _cfg()->'sobre'->'prob'; pc_r numeric; pc_comun numeric;
begin
  -- si el juego fija los puntos de cada rareza ("puntos" en cartas.json), se usan esos
  if _cfg()->'puntos' ? r then return (_cfg()->'puntos'->>r)::int; end if;
  select coalesce((prob->>r)::numeric, 0) / greatest(1, count(*)) into pc_r from cartas where rareza = r and en_sobres;
  select coalesce((prob->>'comun')::numeric, 0) / greatest(1, count(*)) into pc_comun from cartas where rareza = 'comun' and en_sobres;
  if pc_r is null or pc_r = 0 then return 0; end if;
  return greatest(1, round(pc_comun / pc_r))::int;
end $$;

create or replace function public._puntos_carta(c text) returns int
language sql stable set search_path = public as $$ select coalesce((select _puntos_rareza(rareza) from cartas where id = c), 0) $$;

create or replace function public._sumar(uid uuid, n int) returns void
language sql set search_path = public as $$
  insert into puntos (jugador, semana, puntos) values (uid, _semana(_hoy()), n)
  on conflict (jugador, semana) do update set puntos = puntos.puntos + excluded.puntos
$$;

-- Saca una carta al azar según las probabilidades de un sobre
create or replace function public._tirar(prob jsonb) returns text
language plpgsql volatile set search_path = public as $$
declare tot numeric; x numeric; r record; rz text; carta text;
begin
  select sum(value::numeric) into tot from jsonb_each_text(prob);
  x := random() * tot;
  for r in select e->>'id' as id from config, jsonb_array_elements(rarezas) with ordinality t(e, i) order by i loop
    x := x - coalesce((prob->>r.id)::numeric, 0);
    if x < 0 then rz := r.id; exit; end if;
  end loop;
  if rz is null then select rarezas->0->>'id' into rz from config; end if;
  select id into carta from cartas where rareza = rz and en_sobres order by random() limit 1;
  return carta;
end $$;

-- Lo parecidas que son dos aves (tamaño, peso y forma) para que la silueta sea difícil
create or replace function public._parecido(a jsonb, b jsonb) returns double precision
language sql immutable as $$
  select
    power(ln(greatest(1, coalesce(nullif((a->>'longitud_cm')::float, 0), 1))) - ln(greatest(1, coalesce(nullif((b->>'longitud_cm')::float, 0), 1))), 2) * 2
  + power(ln(greatest(1, coalesce(nullif((a->>'peso_g')::float, 0), 1))) - ln(greatest(1, coalesce(nullif((b->>'peso_g')::float, 0), 1))), 2) * 0.6
  + power(ln(coalesce(nullif((a->>'envergadura_cm')::float, 0), 1) / coalesce(nullif((a->>'longitud_cm')::float, 0), 1))
        - ln(coalesce(nullif((b->>'envergadura_cm')::float, 0), 1) / coalesce(nullif((b->>'longitud_cm')::float, 0), 1)), 2) * 3
  + case when split_part(a->>'cientifico', ' ', 1) = split_part(b->>'cientifico', ' ', 1) then -0.3 else 0 end
$$;

-- Genera (una sola vez) el juego de un día
create or replace function public._generar_juego(f date, t text) returns public.juegos_dia
language plpgsql volatile set search_path = public as $$
declare j juegos_dia; s text; sol cartas; nops int; ops text[];
begin
  select * into j from juegos_dia where fecha = f and tipo = t;
  if found then return j; end if;
  select sal into s from secreto where id = 1;
  nops := coalesce((_cfg()->'juegos'->>'opciones')::int, 6);
  select * into sol from cartas
   where (t = 'silueta' and datos ? 'silueta') or (t = 'canto' and datos ? 'canto')
   order by _azar(s || f || t || id) limit 1;
  if sol.id is null then raise exception 'sin_cartas_para_juego'; end if;
  if t = 'silueta' then
    -- las opciones son las aves más parecidas a la solución
    select array_agg(id) into ops from (
      select id from (select id from cartas where id <> sol.id order by _parecido(sol.datos, datos), id limit nops + 2) cerca
      order by _azar(s || f || t || 'op' || id) limit nops - 1) z;
  else
    select array_agg(id) into ops from (
      select id from cartas where id <> sol.id order by _azar(s || f || t || 'op' || id) limit nops - 1) z;
  end if;
  ops := ops || sol.id;
  select array_agg(x order by _azar(s || f || t || 'mezcla' || x)) into ops from unnest(ops) x;
  insert into juegos_dia (fecha, tipo, solucion, opciones) values (f, t, sol.id, ops) on conflict do nothing;
  select * into j from juegos_dia where fecha = f and tipo = t;
  return j;
end $$;

create or replace function public._uid() returns uuid
language plpgsql stable set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'sin_sesion'; end if;
  return u;
end $$;

create or replace function public._es_admin(u uuid) returns boolean
language sql stable set search_path = public as $$ select coalesce((select es_admin from perfiles where id = u), false) $$;

create or replace function public._tiene_carta(u uuid, c text) returns boolean
language sql stable set search_path = public as $$
  select exists (select 1 from coleccion where jugador = u and carta = c and cantidad > 0)
      or exists (select 1 from personalizadas where id = c and dueno = u and not pendiente)
$$;

create or replace function public._valor(c text, campo text) returns numeric
language sql stable set search_path = public as $$
  select coalesce(
    (select (datos->>campo)::numeric from cartas where id = c),
    (select (datos->>campo)::numeric from personalizadas where id = c),
    0)
$$;

-- Crea el perfil automáticamente al registrarse
create or replace function public._nuevo_perfil() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into perfiles (id) values (new.id) on conflict do nothing;
  return new;
end $$;

drop trigger if exists gachabirds_nuevo_perfil on auth.users;
create trigger gachabirds_nuevo_perfil after insert on auth.users
  for each row execute function public._nuevo_perfil();

insert into public.perfiles (id) select id from auth.users on conflict do nothing;

-- ---------------------------------------------------------------------
-- Funciones que usa la app
-- ---------------------------------------------------------------------

-- Todo lo que la app necesita saber del jugador al entrar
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

create or replace function public.poner_alias(nuevo text) returns text
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); v text := btrim(regexp_replace(coalesce(nuevo, ''), '\s+', ' ', 'g'));
begin
  if char_length(v) < 2 then raise exception 'alias_corto'; end if;
  if char_length(v) > 20 then raise exception 'alias_largo'; end if;
  begin
    update perfiles set alias = v where id = u;
  exception when unique_violation then
    raise exception 'alias_ocupado';
  end;
  return v;
end $$;

-- Lista de jugadores (solo id y nombre)
create or replace function public.lista_jugadores() returns table (id uuid, alias text)
language sql stable security definer set search_path = public as $$
  select id, alias from perfiles where auth.uid() is not null
$$;

-- Abre el sobre diario ('diario'), un sobre de premio ('extra') o un sobre de duelo ('duelo')
-- Saca las cartas de un sobre, las mete en la pajarera y suma los puntos
create or replace function public._abrir_cartas(u uuid, cfg jsonb) returns jsonb
language plpgsql volatile set search_path = public as $$
declare c text; nueva boolean; pts int; tot int := 0; res jsonb := '[]';
begin
  for i in 1 .. (cfg->>'cartas')::int loop
    c := _tirar(cfg->'prob');
    nueva := not exists (select 1 from coleccion where jugador = u and carta = c and cantidad > 0);
    -- solo da puntos un ave que aún no tenías; las repetidas no suman
    insert into coleccion (jugador, carta, cantidad) values (u, c, 1)
      on conflict (jugador, carta) do update set cantidad = coleccion.cantidad + 1, adquirida = case when coleccion.cantidad = 0 then now() else coleccion.adquirida end;
    pts := case when nueva then _puntos_carta(c) else 0 end;
    tot := tot + pts;
    res := res || jsonb_build_object('id', c, 'nueva', nueva, 'puntos', pts);
  end loop;
  perform _sumar(u, tot);
  return jsonb_build_object('cartas', res, 'puntos', tot);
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

-- ---------- tienda y monedas ----------
-- Precio de una carta en la tienda (valor de mercado) según su rareza
create or replace function public._precio(c text) returns int
language sql stable set search_path = public as $$
  select coalesce((_cfg()->'tienda'->'precios'->>(select rareza from cartas where id = c))::int, 0)
$$;

-- Genera (una sola vez) las cartas de la tienda de un día: mismas probabilidades que los sobres, sin las rarezas excluidas
create or replace function public._generar_tienda(f date) returns text[]
language plpgsql volatile set search_path = public as $$
declare t tienda_dia; s text; tc jsonb := _cfg()->'tienda'; prob jsonb := _cfg()->'sobre'->'prob'; n int;
        tot numeric; x numeric; r record; rz text; c text; res text[] := '{}'; intento int := 0;
begin
  select * into t from tienda_dia where fecha = f;
  if found then return t.cartas; end if;
  select sal into s from secreto where id = 1;
  n := coalesce((tc->>'cartas')::int, 3);
  -- quita las rarezas que no salen en la tienda
  select coalesce(jsonb_object_agg(key, value), '{}') into prob from jsonb_each(prob)
   where not (coalesce(tc->'sin_rarezas', '[]') ? key);
  select sum(value::numeric) into tot from jsonb_each_text(prob);
  while coalesce(array_length(res, 1), 0) < n and intento < 50 loop
    intento := intento + 1;
    x := _azar(s || f || 'tienda-rareza' || intento) * tot; rz := null;
    for r in select e->>'id' as id from config, jsonb_array_elements(rarezas) with ordinality q(e, i) order by i loop
      x := x - coalesce((prob->>r.id)::numeric, 0);
      if x < 0 then rz := r.id; exit; end if;
    end loop;
    if rz is null then continue; end if;
    select id into c from cartas where rareza = rz and en_sobres and not (id = any (res))
     order by _azar(s || f || 'tienda-carta' || intento || id) limit 1;
    if c is not null then res := res || c; end if;
  end loop;
  insert into tienda_dia (fecha, cartas) values (f, res) on conflict do nothing;
  select cartas into res from tienda_dia where fecha = f;
  return res;
end $$;

create or replace function public.tienda_hoy() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); f date := _hoy(); cs text[];
begin
  cs := _generar_tienda(f);
  return jsonb_build_object(
    'fecha', f,
    'monedas', (select monedas from perfiles where id = u),
    'cartas', (select coalesce(jsonb_agg(jsonb_build_object('id', x, 'precio', _precio(x),
                 'comprada', exists (select 1 from tienda_compras t where t.jugador = u and t.fecha = f and t.carta = x)) order by o), '[]')
                 from unnest(cs) with ordinality q(x, o)));
end $$;

create or replace function public.comprar_carta(carta text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); f date := _hoy(); precio int; nueva boolean; pts int;
begin
  if carta is null or not (carta = any (_generar_tienda(f))) then raise exception 'no_esta_en_tienda'; end if;
  precio := _precio(carta);
  perform 1 from perfiles where id = u for update;
  insert into tienda_compras (jugador, fecha, carta) values (u, f, carta) on conflict do nothing;
  if not found then raise exception 'ya_comprada'; end if;
  update perfiles set monedas = monedas - precio where id = u and monedas >= precio;
  if not found then raise exception 'sin_monedas'; end if;
  nueva := not exists (select 1 from coleccion c where c.jugador = u and c.carta = comprar_carta.carta and cantidad > 0);
  insert into coleccion (jugador, carta, cantidad) values (u, carta, 1)
    on conflict on constraint coleccion_pkey do update set cantidad = coleccion.cantidad + 1, adquirida = case when coleccion.cantidad = 0 then now() else coleccion.adquirida end;
  pts := case when nueva then _puntos_carta(carta) else 0 end;  -- las repetidas no suman
  perform _sumar(u, pts);
  return jsonb_build_object('cartas', jsonb_build_array(jsonb_build_object('id', carta, 'nueva', nueva, 'puntos', pts)), 'puntos', pts);
end $$;

-- Compra un sobre con monedas ('diario' = el de 5 cartas, 'extra' = el de 1) y lo abre
create or replace function public.comprar_sobre(tipo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); cfg jsonb; precio int;
begin
  if tipo = 'diario' then cfg := _cfg()->'sobre'; elsif tipo = 'extra' then cfg := coalesce(_cfg()->'sobre_suelto', _cfg()->'sobre_extra');  -- el de 1 carta
  else raise exception 'tipo_invalido'; end if;
  precio := (cfg->>'precio')::int;
  if precio is null or precio <= 0 then raise exception 'no_se_vende'; end if;
  update perfiles set monedas = monedas - precio where id = u and monedas >= precio;
  if not found then raise exception 'sin_monedas'; end if;
  return _abrir_cartas(u, cfg);
end $$;

-- Vende una carta repetida por la mitad de su valor de mercado
create or replace function public.vender_carta(carta text) returns int
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); gana int;
begin
  gana := floor(_precio(carta) * coalesce((_cfg()->'tienda'->>'venta')::numeric, 0.5))::int;
  if gana <= 0 then raise exception 'carta_invalida'; end if;
  update coleccion c set cantidad = cantidad - 1 where c.jugador = u and c.carta = vender_carta.carta and cantidad >= 2;
  if not found then raise exception 'no_repetida'; end if;
  update perfiles set monedas = monedas + gana where id = u;
  return gana;
end $$;

-- Estado del juego del día ('silueta' o 'canto'). Con prueba = true, un admin lo ve abierto siempre.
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

-- ---------- duelos ----------
-- Cada equipo tiene tantas aves como rondas tiene el duelo (5)
create or replace function public._tam_mano() returns int
language sql stable set search_path = public as $$
  select coalesce((_cfg()->'duelos'->>'rondas')::int, 3)
$$;

create or replace function public._mano_valida(u uuid, mano text[]) returns boolean
language sql stable set search_path = public as $$
  select coalesce(array_length(mano, 1), 0) = _tam_mano()
     and (select count(distinct x) from unnest(mano) x) = _tam_mano()
     and (select bool_and(_tiene_carta(u, x)) from unnest(mano) x)
$$;

drop function if exists public.crear_duelo(text[]);
create or replace function public.crear_duelo(mano text[], invitado uuid default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); nid uuid;
begin
  if not _mano_valida(u, mano) then raise exception 'mano_invalida'; end if;
  if (select count(*) from duelos where a = u and estado = 'abierto') >= 3 then raise exception 'demasiados_duelos_abiertos'; end if;
  if invitado = u then raise exception 'duelo_propio'; end if;
  insert into duelos (a, cartas_a, invitado) values (u, mano, crear_duelo.invitado) returning id into nid;
  return nid;
end $$;

create or replace function public.unirse_duelo(duelo uuid, mano text[]) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); d duelos; cs text[]; n int;
begin
  select * into d from duelos where id = duelo for update;
  if not found or d.estado <> 'abierto' or d.b is not null then raise exception 'duelo_no_libre'; end if;
  n := coalesce(array_length(d.cartas_a, 1), _tam_mano());
  if d.a = u then raise exception 'duelo_propio'; end if;
  if d.invitado is not null and d.invitado <> u then raise exception 'duelo_no_libre'; end if;
  if not _mano_valida(u, mano) then raise exception 'mano_invalida'; end if;
  select array_agg(id) into cs from (
    -- una categoría por ronda y, si el juego tiene desempate, una más para la ronda de desempate
    select e->>'id' as id from jsonb_array_elements(_cfg()->'duelos'->'categorias') e order by random()
     limit n + case when coalesce((_cfg()->'duelos'->>'desempate')::boolean, false) then 1 else 0 end) z;
  update duelos set b = u, cartas_b = mano, cats = cs, estado = 'jugando', actualizado = now() where id = duelo;
end $$;

create or replace function public.cancelar_duelo(duelo uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid();
begin
  update duelos set estado = 'cancelado', actualizado = now() where id = duelo and a = u and estado = 'abierto';
  if not found then raise exception 'no_se_puede_cancelar'; end if;
end $$;

-- Eliges carta para la ronda actual. Cuando los dos habéis elegido, se resuelve.
create or replace function public.jugar_carta(duelo uuid, carta text) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); d duelos; lado text; mano text[]; r int; ca text; cb text; cat jsonb; va numeric; vb numeric; g int;
        wa int; wb int; n int; rs jsonb; quedan int;
begin
  select * into d from duelos where id = duelo for update;
  if not found or d.estado <> 'jugando' then raise exception 'duelo_no_activo'; end if;
  n := coalesce(array_length(d.cartas_a, 1), _tam_mano());  -- rondas = aves por equipo (los duelos antiguos eran de 3)
  if u = d.a then lado := 'a'; mano := d.cartas_a;
  elsif u = d.b then lado := 'b'; mano := d.cartas_b;
  else raise exception 'no_eres_jugador'; end if;
  r := jsonb_array_length(d.rondas);
  if not (carta = any (mano)) then raise exception 'carta_no_en_mano'; end if;
  -- en las rondas normales cada carta se usa una vez; en la de desempate vale cualquiera del equipo
  if r < n and exists (select 1 from jsonb_array_elements(d.rondas) e where e->>('c' || lado) = carta) then raise exception 'carta_usada'; end if;
  insert into duelo_jugadas (duelo, ronda, jugador, carta) values (duelo, r, u, carta) on conflict do nothing;
  if not found then raise exception 'ya_elegida'; end if;

  select j.carta into ca from duelo_jugadas j where j.duelo = d.id and j.ronda = r and j.jugador = d.a;
  if d.bot then cb := _bot_elige(d, r);  -- el bot elige sin saber qué has sacado tú
  else select j.carta into cb from duelo_jugadas j where j.duelo = d.id and j.ronda = r and j.jugador = d.b; end if;
  rs := d.rondas;
  if ca is not null and cb is not null then
    select e into cat from jsonb_array_elements(_cfg()->'duelos'->'categorias') e where e->>'id' = d.cats[r + 1];
    va := _valor(ca, cat->>'campo');
    vb := _valor(cb, cat->>'campo');
    g := case when va = vb then 0 when (cat->>'gana' = 'mayor') = (va > vb) then 1 else 2 end;
    rs := rs || jsonb_build_array(jsonb_build_object('cat', cat->>'id', 'ca', ca, 'cb', cb, 'va', va, 'vb', vb, 'g', g));
    select count(*) filter (where (e->>'g')::int = 1), count(*) filter (where (e->>'g')::int = 2) into wa, wb from jsonb_array_elements(rs) e;
    quedan := n - jsonb_array_length(rs);
    -- se acaba antes si uno ya no puede ser alcanzado (al mejor de n), o al llegar a n rondas sin empate, o tras el desempate
    if (quedan > 0 and abs(wa - wb) > quedan) or jsonb_array_length(rs) > n
       or (quedan = 0 and (wa <> wb or coalesce(array_length(d.cats, 1), 0) <= n)) then
      update duelos set rondas = rs, estado = 'fin', actualizado = now(),
        ganador = case when wa > wb then d.a::text when wb > wa then coalesce(d.b::text, 'bot') else 'empate' end
       where id = d.id;
      perform _repucoins_auto(d.id);
      return;
    end if;
  end if;
  update duelos set rondas = rs, actualizado = now() where id = d.id;
end $$;

-- Equipos predeterminados para duelos: 3 huecos, cada uno {"nombre": "...", "cartas": [5 cartas]} o null
create or replace function public._equipos(u uuid) returns jsonb
language plpgsql stable set search_path = public as $$
declare e jsonb; res jsonb := '[]'; x jsonb;
begin
  select coalesce(equipos, '[]') into e from perfiles where id = u;
  for i in 0 .. 2 loop
    x := e->i;
    if x is null or jsonb_typeof(x) = 'null' then res := res || 'null'::jsonb;
    elsif jsonb_typeof(x) = 'array' then res := res || jsonb_build_array(jsonb_build_object('nombre', 'Equipo ' || (i + 1), 'cartas', x));  -- formato antiguo
    else res := res || jsonb_build_array(x); end if;
  end loop;
  return res;
end $$;

-- Guarda las cartas de un equipo (o lo borra, con mano vacía). El nombre es opcional.
drop function if exists public.guardar_equipo(int, text[]);
create or replace function public.guardar_equipo(hueco int, mano text[], nombre text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); e jsonb; n text;
begin
  if hueco not between 1 and 3 then raise exception 'hueco_invalido'; end if;
  perform 1 from perfiles where id = u for update;
  e := _equipos(u);
  if coalesce(array_length(mano, 1), 0) = 0 then
    e := jsonb_set(e, array[(hueco - 1)::text], 'null'::jsonb);
  else
    if not _mano_valida(u, mano) then raise exception 'mano_invalida'; end if;
    n := left(btrim(coalesce(nullif(btrim(nombre), ''), e->(hueco - 1)->>'nombre', 'Equipo ' || hueco)), 24);
    e := jsonb_set(e, array[(hueco - 1)::text], jsonb_build_object('nombre', n, 'cartas', to_jsonb(mano)));
  end if;
  update perfiles set equipos = e where id = u;
  return e;
end $$;

create or replace function public.renombrar_equipo(hueco int, nombre text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); e jsonb; n text := left(btrim(coalesce(nombre, '')), 24);
begin
  if hueco not between 1 and 3 then raise exception 'hueco_invalido'; end if;
  if n = '' then raise exception 'falta_nombre'; end if;
  perform 1 from perfiles where id = u for update;
  e := _equipos(u);
  if jsonb_typeof(e->(hueco - 1)) <> 'object' then raise exception 'equipo_vacio'; end if;
  e := jsonb_set(e, array[(hueco - 1)::text, 'nombre'], to_jsonb(n));
  update perfiles set equipos = e where id = u;
  return e;
end $$;

-- ---------- bot ----------
-- Lo buena que es cada ave en cada categoría de los duelos: parte de las aves del juego a las que gana (0 a 1, un empate cuenta la mitad)
create or replace function public._bot_fuerza() returns table (cid text, carta text, p numeric)
language sql stable set search_path = public as $$
  with v as (select e->>'id' as cid, c.id as carta,
                    case when e->>'gana' = 'mayor' then 1 else -1 end * coalesce((c.datos->>(e->>'campo'))::numeric, 0) as val
               from jsonb_array_elements(_cfg()->'duelos'->'categorias') e cross join cartas c)
  select v.cid, v.carta,
         (rank() over (partition by v.cid order by v.val) - 1 + 0.5 * count(*) over (partition by v.cid, v.val))
           / count(*) over (partition by v.cid)
    from v
$$;

-- Reparte n aves distintas al bot. Cada una tiene un 50 % (duelos.bot_especialistas) de salir entre las que ganan
-- al menos al 80 % de las aves en una categoría al azar; el resto son aves cualesquiera. No mira las categorías del duelo.
create or replace function public._bot_mano(n int) returns text[]
language plpgsql volatile set search_path = public as $$
declare res text[] := '{}'; x text; k text; prob numeric := coalesce((_cfg()->'duelos'->>'bot_especialistas')::numeric, 0.5);
begin
  while cardinality(res) < n loop
    x := null;
    if random() < prob then
      select e->>'id' into k from jsonb_array_elements(_cfg()->'duelos'->'categorias') e order by random() limit 1;
      select f.carta into x from _bot_fuerza() f where f.cid = k and f.p >= 0.8 and f.carta <> all (res) order by random() limit 1;
    end if;
    if x is null then select id into x from cartas where id <> all (res) order by random() limit 1; end if;
    exit when x is null;
    res := res || x;
  end loop;
  return res;
end $$;

-- Elige la carta del bot para la ronda r. Solo sabe lo mismo que un jugador: la categoría de esta ronda y las que ya han salido.
-- Para cada carta suma lo que vale ahora y lo que podría hacer el resto del equipo en las categorías que aún pueden salir,
-- así gasta pronto las que solo sirven para esta y guarda las que harán falta después.
create or replace function public._bot_elige(d public.duelos, r int) returns text
language plpgsql volatile set search_path = public as $$
declare n int := coalesce(array_length(d.cartas_b, 1), _tam_mano()); cact text := d.cats[r + 1]; libres text[]; res text; guardar boolean;
begin
  if r < n then
    select array_agg(x) into libres from unnest(d.cartas_b) x
     where not exists (select 1 from jsonb_array_elements(d.rondas) e where e->>'cb' = x);
  else
    libres := d.cartas_b;  -- desempate: vale cualquiera
  end if;
  guardar := r < n - 1 and array_length(libres, 1) > 1;
  -- al cuadrado: el rival también saca lo mejor que tiene, así que una carta mediana gana pocas veces
  with f as materialized (select b.cid, b.carta, b.p * b.p as w from _bot_fuerza() b where b.carta = any (libres)),
       resto as (select l.x as sale, f.cid, f.w, row_number() over (partition by l.x, f.cid order by f.w desc) as puesto
                   from unnest(libres) l(x) join f on f.carta <> l.x
                  where f.cid <> all (d.cats[1:r + 1])),
       futuro as (select sale, cid, sum(w * case puesto when 1 then 1 when 2 then 0.6 when 3 then 0.35 else 0.2 end) as v
                    from resto group by sale, cid)
  select l into res from unnest(libres) l
   order by coalesce((select w from f where f.cid = cact and f.carta = l), 0)
          + case when guardar then coalesce((select avg(v) from futuro where sale = l), 0) else 0 end
          + random() * 0.02 desc
   limit 1;
  return res;
end $$;

-- Duelo contra el bot: el bot lleva tantas aves como el jugador (5), repartidas por _bot_mano
create or replace function public.crear_duelo_bot(mano text[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); nid uuid; mb text[]; cs text[]; n int := _tam_mano();
begin
  if not _mano_valida(u, mano) then raise exception 'mano_invalida'; end if;
  mb := _bot_mano(n);
  select array_agg(id) into cs from (
    select e->>'id' as id from jsonb_array_elements(_cfg()->'duelos'->'categorias') e order by random()
     limit n + case when coalesce((_cfg()->'duelos'->>'desempate')::boolean, false) then 1 else 0 end) z;
  insert into duelos (a, cartas_a, bot, cartas_b, cats, estado) values (u, mano, true, mb, cs, 'jugando') returning id into nid;
  return nid;
end $$;

-- Si el ganador ya ha cobrado hoy sus premios de duelo, se le dan los repucoins al momento, sin elegir
create or replace function public._repucoins_auto(did uuid) returns void
language plpgsql volatile set search_path = public as $$
declare d duelos; g uuid; n int; dc jsonb := _cfg()->'duelos';
begin
  select * into d from duelos where id = did;
  if d.estado <> 'fin' or d.ganador is null or d.ganador in ('empate', 'bot') or d.cobrado_en is not null then return; end if;
  if d.bot and coalesce(dc->>'bot_premio', 'ninguno') <> 'normal' then return; end if;
  g := d.ganador::uuid;
  perform 1 from perfiles where id = g for update;
  select count(*) into n from duelos
   where ganador = g::text and id <> did and cobrado_en is not null and premio is distinct from 'monedas'
     and (cobrado_en at time zone _tz())::date = _hoy();
  if n < coalesce((dc->>'premios_por_dia')::int, 5) then return; end if;  -- aún puede elegir premio
  update perfiles set monedas = monedas + coalesce((dc->>'monedas_victoria')::int, 10) where id = g;
  update duelos set cobrado_en = now(), premio = 'monedas' where id = did;
end $$;

-- Datos del duelo + si tú y tu rival ya habéis elegido carta en la ronda actual
create or replace function public.ver_duelo(duelo uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u uuid := _uid(); d duelos; r int; otro uuid; mia text;
begin
  select * into d from duelos where id = duelo;
  if not found then return null; end if;
  r := jsonb_array_length(d.rondas);
  otro := case when u = d.a then d.b else d.a end;
  select carta into mia from duelo_jugadas j where j.duelo = d.id and j.ronda = r and j.jugador = u;
  -- sin las manos: solo se devuelve la tuya; del rival solo se ven las cartas ya jugadas (en rondas)
  return (to_jsonb(d) - 'cartas_a' - 'cartas_b') || jsonb_build_object(
    'mi_mano', case when u = d.a then d.cartas_a when u = d.b then d.cartas_b end,
    'mi_eleccion', case when u in (d.a, d.b) then mia end,
    'rival_eligio', exists (select 1 from duelo_jugadas j where j.duelo = d.id and j.ronda = r and j.jugador = otro));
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

create or replace function public.premios_hoy() returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from duelos
   where ganador = auth.uid()::text and cobrado_en is not null and premio is distinct from 'monedas' and (cobrado_en at time zone _tz())::date = _hoy()
$$;

-- ---------- cambios ----------
create or replace function public.publicar_cambio(doy text, pido text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); rz text; nid uuid;
begin
  select rareza into rz from cartas where id = doy;
  if rz is null then raise exception 'carta_invalida'; end if;
  if pido is not null and (pido = doy or (select rareza from cartas where id = pido) is distinct from rz) then raise exception 'misma_rareza'; end if;
  update coleccion set cantidad = cantidad - 1 where jugador = u and carta = doy and cantidad >= 2;
  if not found then raise exception 'no_repetida'; end if;
  insert into cambios (de, doy, rareza, pido) values (u, doy, rz, pido) returning id into nid;
  return nid;
end $$;

create or replace function public.aceptar_cambio(cambio uuid, doy text default null) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); x cambios; mia text;
begin
  select * into x from cambios where id = cambio for update;
  if not found or x.estado <> 'abierto' then raise exception 'cambio_no_disponible'; end if;
  if x.de = u then raise exception 'cambio_propio'; end if;
  mia := coalesce(x.pido, doy);
  if mia is null or mia = x.doy or (select rareza from cartas where id = mia) is distinct from x.rareza then raise exception 'misma_rareza'; end if;
  update coleccion set cantidad = cantidad - 1 where jugador = u and carta = mia and cantidad >= 2;
  if not found then raise exception 'no_repetida'; end if;
  insert into coleccion (jugador, carta, cantidad) values (u, x.doy, 1)
    on conflict (jugador, carta) do update set cantidad = coleccion.cantidad + 1, adquirida = case when coleccion.cantidad = 0 then now() else coleccion.adquirida end;
  insert into coleccion (jugador, carta, cantidad) values (x.de, mia, 1)
    on conflict (jugador, carta) do update set cantidad = coleccion.cantidad + 1, adquirida = case when coleccion.cantidad = 0 then now() else coleccion.adquirida end;
  update cambios set estado = 'completado', b = u, recibe = mia where id = x.id;
end $$;

create or replace function public.cancelar_cambio(cambio uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); x cambios;
begin
  select * into x from cambios where id = cambio for update;
  if not found or x.de <> u or x.estado <> 'abierto' then raise exception 'no_se_puede_cancelar'; end if;
  update cambios set estado = 'cancelado' where id = x.id;
  insert into coleccion (jugador, carta, cantidad) values (u, x.doy, 1)
    on conflict (jugador, carta) do update set cantidad = coleccion.cantidad + 1, adquirida = case when coleccion.cantidad = 0 then now() else coleccion.adquirida end;
end $$;

-- ---------- top semanal ----------
create or replace function public.top_semanal(sem text) returns table (jugador uuid, alias text, puntos int)
language sql stable security definer set search_path = public as $$
  select p.jugador, f.alias, p.puntos from puntos p join perfiles f on f.id = p.jugador
   where p.semana = sem and p.puntos > 0 and auth.uid() is not null
   order by p.puntos desc, f.alias
   limit 100
$$;

-- ---------- solo admin ----------
create or replace function public.crear_personalizada(jugador uuid, nombre text) returns text
language plpgsql security definer set search_path = public as $$
declare u uuid := _uid(); nid text;
begin
  if not _es_admin(u) then raise exception 'solo_admin'; end if;
  if coalesce(btrim(nombre), '') = '' then raise exception 'falta_nombre'; end if;
  insert into personalizadas (dueno, nombre) values (jugador, btrim(nombre)) returning id into nid;
  return nid;
end $$;

-- ---------------------------------------------------------------------
-- Permisos: las ayudas internas no se pueden llamar desde la app
-- ---------------------------------------------------------------------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in (
              '_cfg','_tz','_hoy','_min_ahora','_juego_ventana','_semana','_azar','_puntos_rareza','_puntos_carta','_sumar','_tirar',
              '_parecido','_generar_juego','_uid','_es_admin','_tiene_carta','_valor','_nuevo_perfil','_mano_valida','_tam_mano',
              'mi_estado','poner_alias','lista_jugadores','abrir_sobre','juego_hoy','responder_juego','crear_duelo',
              'unirse_duelo','cancelar_duelo','jugar_carta','ver_duelo','cobrar_premio','premios_hoy','publicar_cambio',
              'aceptar_cambio','cancelar_cambio','top_semanal','crear_personalizada',
              '_abrir_cartas','_precio','_generar_tienda','_bot_elige','_bot_fuerza','_bot_mano','crear_duelo_bot','_repucoins_auto','guardar_equipo','renombrar_equipo','_equipos','tienda_hoy','comprar_carta','comprar_sobre','vender_carta')
  loop
    execute format('revoke all on function %s from public', f.sig);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke all on function %s from anon', f.sig); end if;
    if left(f.proname, 1) = '_' then
      if exists (select 1 from pg_roles where rolname = 'authenticated') then execute format('revoke all on function %s from authenticated', f.sig); end if;
    else
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;

-- Avisos en tiempo real de duelos y cambios
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin alter publication supabase_realtime add table public.duelos; exception when duplicate_object then null; end;
    begin alter publication supabase_realtime add table public.cambios; exception when duplicate_object then null; end;
  end if;
end $$;


-- GachaBirds · datos del juego (generado por herramientas/generar-sql.mjs, no editar a mano)
-- Se puede pegar en Supabase tantas veces como haga falta: actualiza lo que ya existe.

insert into public.config (id, juego, rarezas, expansiones)
values (1, '{"zona_horaria":"Europe/Madrid","sobre":{"nombre":"Sobre diario","cartas":5,"prob":{"comun":62,"rareza":26,"historica":9,"nacheira":3},"portada":"img/EU-049.jpg","precio":100},"sobre_extra":{"nombre":"Sobre de premio","cartas":5,"prob":{"comun":62,"rareza":26,"historica":9,"nacheira":3},"portada":"img/EU-008.jpg"},"sobre_suelto":{"nombre":"Sobre de 1 carta","cartas":1,"prob":{"comun":62,"rareza":26,"historica":9,"nacheira":3},"precio":20},"sobre_duelo":{"nombre":"Sobre de duelo","cartas":5,"prob":{"comun":62,"rareza":26,"historica":9,"nacheira":3},"portada":"img/EU-047.jpg"},"juegos":{"hora":"00:00","duracion_min":1440,"opciones":6},"duelos":{"puntos_victoria":7,"premios_por_dia":5,"rondas":5,"categorias":[{"id":"envergadura","nombre":"Envergadura superior","campo":"envergadura_cm","unidad":"cm","gana":"mayor"},{"id":"envergadura_inf","nombre":"Envergadura inferior","campo":"envergadura_cm","unidad":"cm","gana":"menor"},{"id":"peso","nombre":"Peso superior","campo":"peso_g","unidad":"g","gana":"mayor"},{"id":"peso_inf","nombre":"Peso inferior","campo":"peso_g","unidad":"g","gana":"menor"},{"id":"citas","nombre":"Citas en eBird","campo":"citas_ebird_europa","unidad":"citas","gana":"mayor"},{"id":"esquiva","nombre":"La más esquiva","campo":"citas_ebird_europa","unidad":"citas","gana":"menor"},{"id":"longitud","nombre":"Longitud superior","campo":"longitud_cm","unidad":"cm","gana":"mayor"},{"id":"longitud_inf","nombre":"Longitud inferior","campo":"longitud_cm","unidad":"cm","gana":"menor"},{"id":"huevos","nombre":"Más huevos por puesta","campo":"huevos_puesta","unidad":"huevos","gana":"mayor"},{"id":"huevos_inf","nombre":"Menos huevos por puesta","campo":"huevos_puesta","unidad":"huevos","gana":"menor"}],"monedas_victoria":10,"desempate":true,"bot_premio":"normal"},"nombre":"GachaBirds","tienda":{"cartas":3,"sin_rarezas":["nacheira"],"precios":{"comun":10,"rareza":25,"historica":60,"nacheira":150},"venta":0.5},"puntos":{"comun":1,"rareza":2,"historica":4,"nacheira":7}}'::jsonb, '[{"id":"comun","nombre":"Común","color":"#8fa37a"},{"id":"rareza","nombre":"Rareza","color":"#3d8bff"},{"id":"historica","nombre":"Histórica","color":"#c0782e"},{"id":"nacheira","nombre":"Nacheira","color":"#e8c547"}]'::jsonb, '[{"id":"europa","nombre":"Aves de Europa","juego":"GachaBirds"}]'::jsonb)
on conflict (id) do update set juego = excluded.juego, rarezas = excluded.rarezas, expansiones = excluded.expansiones;

insert into public.cartas (id, set, rareza, nombre, en_sobres, datos) values
  ('EU-001', 'europa', 'rareza', 'Abejaruco europeo', true, '{"id":"EU-001","set":"europa","nombre":"Abejaruco europeo","nombre_en":"European Bee-Eater","cientifico":"Merops apiaster","rareza":"rareza","rango_citas":90,"citas_ebird_europa":324892,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":38,"arte":{"forma":"martin","cabeza":"#8a3a1e","dorso":"#d0a830","vientre":"#3ab0b8","pico":"#1a1a1a","acento":"#f2e04a"},"img":"img/EU-001.jpg","foto":{"autor":"Davide","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/650692802"},"longitud_cm":28,"peso_g":56,"canto":{"archivo":"cantos/EU-001.mp3","autor":"Paul van Nuys","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1136050","xc":"XC1136050"},"silueta":"siluetas/EU-001.png","huevos_puesta":6.5}'::jsonb),
  ('EU-002', 'europa', 'rareza', 'Abejero europeo', true, '{"id":"EU-002","set":"europa","nombre":"Abejero europeo","nombre_en":"European Honey Buzzard","cientifico":"Pernis apivorus","rareza":"rareza","rango_citas":118,"citas_ebird_europa":116892,"habitat":["bosque"],"regiones":["Europa","Asia","África"],"envergadura_cm":134,"arte":{"forma":"rapaz","cabeza":"#7a8088","dorso":"#5a4a3a","vientre":"#e8dcc8","pico":"#2a2a2a","acento":"#f2c81a"},"img":"img/EU-002.jpg","foto":{"autor":"Istvan Sipos","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/664345362"},"longitud_cm":56,"peso_g":962,"canto":{"archivo":"cantos/EU-002.mp3","autor":"FREDERIC Lionel","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/914246","xc":"XC914246"},"silueta":"siluetas/EU-002.png","huevos_puesta":2}'::jsonb),
  ('EU-003', 'europa', 'comun', 'Acentor común', true, '{"id":"EU-003","set":"europa","nombre":"Acentor común","nombre_en":"Dunnock","cientifico":"Prunella modularis","rareza":"comun","rango_citas":34,"citas_ebird_europa":1167403,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":20,"arte":{"forma":"pajaro","cabeza":"#6e7480","dorso":"#7a5a3e","vientre":"#8a8a90","pico":"#2a2a2a","acento":"#b08a6a"},"img":"img/EU-003.jpg","foto":{"autor":"Mathew Robinson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605034355"},"longitud_cm":14.5,"peso_g":21,"canto":{"archivo":"cantos/EU-003.mp3","autor":"Robin et Julien SOURIOU","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1087125","xc":"XC1087125"},"silueta":"siluetas/EU-003.png","huevos_puesta":5}'::jsonb),
  ('EU-004', 'europa', 'comun', 'Agateador europeo', true, '{"id":"EU-004","set":"europa","nombre":"Agateador europeo","nombre_en":"Short-Toed Treecreeper","cientifico":"Certhia brachydactyla","rareza":"comun","rango_citas":67,"citas_ebird_europa":600015,"habitat":["bosque"],"regiones":["Europa"],"envergadura_cm":20,"arte":{"forma":"trepador","cabeza":"#7a6048","dorso":"#7a6048","vientre":"#ece6dc","pico":"#3a3026","acento":"#c8b08a"},"img":"img/EU-004.jpg","foto":{"autor":"Paulo Martins","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/96931395"},"longitud_cm":12.5,"peso_g":9.3,"canto":{"archivo":"cantos/EU-004.mp3","autor":"Lars Burnus","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1083073","xc":"XC1083073"},"huevos_puesta":6.5}'::jsonb),
  ('EU-005', 'europa', 'historica', 'Aguilucho cenizo', true, '{"id":"EU-005","set":"europa","nombre":"Aguilucho cenizo","nombre_en":"Montagu''s Harrier","cientifico":"Circus pygargus","rareza":"historica","rango_citas":127,"citas_ebird_europa":83767,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":113,"arte":{"forma":"rapaz","cabeza":"#9aa4ae","dorso":"#8a949e","vientre":"#e0e4e8","pico":"#2a2a2a","acento":"#f2c81a"},"img":"img/EU-005.jpg","foto":{"autor":"euqirneto","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/642844820"},"longitud_cm":45,"peso_g":340,"canto":{"archivo":"cantos/EU-005.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/471468","xc":"XC471468"},"silueta":"siluetas/EU-005.png","huevos_puesta":3.8}'::jsonb),
  ('EU-006', 'europa', 'rareza', 'Aguja colinegra', true, '{"id":"EU-006","set":"europa","nombre":"Aguja colinegra","nombre_en":"Black-Tailed Godwit","cientifico":"Limosa limosa","rareza":"rareza","rango_citas":89,"citas_ebird_europa":345905,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":76,"arte":{"forma":"limicola","cabeza":"#c46a3a","dorso":"#7a6a58","vientre":"#c8743e","pico":"#d49a7a","acento":"#1a1a1a"},"img":"img/EU-006.jpg","foto":{"autor":"Africa Gomez","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605905937"},"longitud_cm":42,"peso_g":343,"canto":{"archivo":"cantos/EU-006.mp3","autor":"Juho Könönen","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1102013","xc":"XC1102013"},"silueta":"siluetas/EU-006.png","huevos_puesta":4}'::jsonb),
  ('EU-007', 'europa', 'rareza', 'Alcatraz atlántico', true, '{"id":"EU-007","set":"europa","nombre":"Alcatraz atlántico","nombre_en":"Northern Gannet","cientifico":"Morus bassanus","rareza":"rareza","rango_citas":93,"citas_ebird_europa":273437,"habitat":["humedal"],"regiones":["Norteamérica","Europa","África"],"envergadura_cm":173,"arte":{"forma":"gaviota","cabeza":"#f2e0a0","dorso":"#ffffff","vientre":"#ffffff","pico":"#a8b0b8","acento":"#141414"},"img":"img/EU-007.jpg","foto":{"autor":"miked2000","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/625444391"},"longitud_cm":93.5,"peso_g":3067,"canto":{"archivo":"cantos/EU-007.mp3","autor":"Sonothèque ADVL","licencia":"CC0","fuente":"https://xeno-canto.org/1143445","xc":"XC1143445"},"huevos_puesta":1}'::jsonb),
  ('EU-008', 'europa', 'rareza', 'Alcaudón dorsirrojo', true, '{"id":"EU-008","set":"europa","nombre":"Alcaudón dorsirrojo","nombre_en":"Red-Backed Shrike","cientifico":"Lanius collurio","rareza":"rareza","rango_citas":104,"citas_ebird_europa":207905,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":26,"arte":{"forma":"pajaro","cabeza":"#8a96a4","dorso":"#a05a3a","vientre":"#ecdcd4","pico":"#1a1a1a","acento":"#141414"},"img":"img/EU-008.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/660843658"},"longitud_cm":17,"peso_g":34,"canto":{"archivo":"cantos/EU-008.mp3","autor":"Francesco Sottile","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1107315","xc":"XC1107315"},"silueta":"siluetas/EU-008.png","huevos_puesta":5}'::jsonb),
  ('EU-009', 'europa', 'rareza', 'Alcotán europeo', true, '{"id":"EU-009","set":"europa","nombre":"Alcotán europeo","nombre_en":"Eurasian Hobby","cientifico":"Falco subbuteo","rareza":"rareza","rango_citas":112,"citas_ebird_europa":170689,"habitat":["bosque","pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":75,"arte":{"forma":"halcon","cabeza":"#1e2228","dorso":"#3a4048","vientre":"#e8e0d4","pico":"#2a2a2a","acento":"#c8502a"},"img":"img/EU-009.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/386723050"},"longitud_cm":33,"peso_g":237,"canto":{"archivo":"cantos/EU-009.mp3","autor":"Jochem verweij","licencia":"CC BY-SA 4.0","fuente":"https://xeno-canto.org/902417","xc":"XC902417"},"silueta":"siluetas/EU-009.png","huevos_puesta":2.9}'::jsonb),
  ('EU-010', 'europa', 'comun', 'Arrendajo euroasiático', true, '{"id":"EU-010","set":"europa","nombre":"Arrendajo euroasiático","nombre_en":"Eurasian Jay","cientifico":"Garrulus glandarius","rareza":"comun","rango_citas":32,"citas_ebird_europa":1204707,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":56,"arte":{"forma":"cuervo","cabeza":"#c8a890","dorso":"#b8988a","vientre":"#d0b4a0","pico":"#1a1a1a","acento":"#2a6ad8"},"img":"img/EU-010.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/606178979"},"longitud_cm":34.5,"peso_g":167,"canto":{"archivo":"cantos/EU-010.mp3","autor":"Alexandra Vasilevskaya","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1087951","xc":"XC1087951"},"huevos_puesta":6}'::jsonb),
  ('EU-011', 'europa', 'historica', 'Avetorillo común', true, '{"id":"EU-011","set":"europa","nombre":"Avetorillo común","nombre_en":"Common Little Bittern","cientifico":"Ixobrychus minutus","rareza":"historica","rango_citas":134,"citas_ebird_europa":58540,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":49,"arte":{"forma":"garza","cabeza":"#1a1a1a","dorso":"#2a2a26","vientre":"#e0c89a","pico":"#e0b84a","acento":"#c8a878"},"img":"img/EU-011.jpg","foto":{"autor":"Alexey Yakovlev","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/710545873"},"longitud_cm":35.5,"peso_g":149,"canto":{"archivo":"cantos/EU-011.mp3","autor":"Ernesto Occhiato","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1188425","xc":"XC1188425"},"silueta":"siluetas/EU-011.png","huevos_puesta":5.5}'::jsonb),
  ('EU-012', 'europa', 'rareza', 'Azor común', true, '{"id":"EU-012","set":"europa","nombre":"Azor común","nombre_en":"Northern Goshawk","cientifico":"Accipiter gentilis","rareza":"rareza","rango_citas":120,"citas_ebird_europa":109844,"habitat":["bosque"],"regiones":["Norteamérica","Europa","Asia"],"envergadura_cm":106,"arte":{"forma":"rapaz","cabeza":"#4a5460","dorso":"#4a5460","vientre":"#e8e4dc","pico":"#2a2a2a","acento":"#e8901a"},"img":"img/EU-012.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/604756868"},"longitud_cm":55,"peso_g":1146,"canto":{"archivo":"cantos/EU-012.mp3","autor":"Leon Brüniger","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1077683","xc":"XC1077683"},"silueta":"siluetas/EU-012.png","huevos_puesta":3.5}'::jsonb),
  ('EU-013', 'europa', 'rareza', 'Buitre leonado', true, '{"id":"EU-013","set":"europa","nombre":"Buitre leonado","nombre_en":"Griffon Vulture","cientifico":"Gyps fulvus","rareza":"rareza","rango_citas":85,"citas_ebird_europa":378993,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":252,"arte":{"forma":"buitre","cabeza":"#e8dcc8","dorso":"#9a7448","vientre":"#b08a5e","pico":"#c8c0a8","acento":"#ffffff"},"img":"img/EU-013.jpg","foto":{"autor":"David Pereira","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/616887986"},"longitud_cm":97.5,"peso_g":9500,"canto":{"archivo":"cantos/EU-013.mp3","autor":"brickegickel","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1002369","xc":"XC1002369"},"huevos_puesta":1}'::jsonb),
  ('EU-014', 'europa', 'comun', 'Busardo ratonero', true, '{"id":"EU-014","set":"europa","nombre":"Busardo ratonero","nombre_en":"Common Buzzard","cientifico":"Buteo buteo","rareza":"comun","rango_citas":21,"citas_ebird_europa":1845157,"habitat":["bosque","pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":123,"arte":{"forma":"rapaz","cabeza":"#6a4a30","dorso":"#5a3e2a","vientre":"#e4d4b8","pico":"#2a2a2a","acento":"#e8c64a"},"img":"img/EU-014.jpg","foto":{"autor":"Nick Blewden","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605062434"},"longitud_cm":54,"peso_g":881,"canto":{"archivo":"cantos/EU-014.mp3","autor":"Tiziano Beretti","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1082865","xc":"XC1082865"},"huevos_puesta":3}'::jsonb),
  ('EU-015', 'europa', 'historica', 'Buscarla unicolor', true, '{"id":"EU-015","set":"europa","nombre":"Buscarla unicolor","nombre_en":"Savi''s Warbler","cientifico":"Locustella luscinioides","rareza":"historica","rango_citas":131,"citas_ebird_europa":61769,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":20,"arte":{"forma":"pajaro","cabeza":"#7a5e44","dorso":"#7a5e44","vientre":"#d8ccb8","pico":"#3a3026","acento":"#a08a6a"},"img":"img/EU-015.jpg","foto":{"autor":"Alexander Naumov","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/505109544"},"longitud_cm":14,"peso_g":15.6,"canto":{"archivo":"cantos/EU-015.mp3","autor":"Michael John O Mahony","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1091929","xc":"XC1091929"},"silueta":"siluetas/EU-015.png","huevos_puesta":5}'::jsonb),
  ('EU-016', 'europa', 'nacheira', 'Búho nival', true, '{"id":"EU-016","set":"europa","nombre":"Búho nival","nombre_en":"Snowy Owl","cientifico":"Bubo scandiacus","rareza":"nacheira","rango_citas":159,"citas_ebird_europa":1187,"habitat":["pradera","humedal"],"regiones":["Norteamérica","Europa","Asia"],"envergadura_cm":138,"arte":{"forma":"buho","cabeza":"#ffffff","dorso":"#f4f4f0","vientre":"#ffffff","pico":"#1a1a1a","acento":"#f2c81a"},"img":"img/EU-016.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/334328037"},"longitud_cm":59.5,"peso_g":2120,"canto":{"archivo":"cantos/EU-016.mp3","autor":"Tero Linjama","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/343145","xc":"XC343145"},"silueta":"siluetas/EU-016.png","huevos_puesta":6}'::jsonb),
  ('EU-017', 'europa', 'rareza', 'Camachuelo común', true, '{"id":"EU-017","set":"europa","nombre":"Camachuelo común","nombre_en":"Bullfinch","cientifico":"Pyrrhula pyrrhula","rareza":"rareza","rango_citas":77,"citas_ebird_europa":458706,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":24,"arte":{"forma":"pajaro","cabeza":"#161616","dorso":"#8a8f98","vientre":"#e0603a","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-017.jpg","foto":{"autor":"Рустам Сафаргалиев","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/611407361"},"longitud_cm":16,"peso_g":31,"canto":{"archivo":"cantos/EU-017.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1083703","xc":"XC1083703"},"silueta":"siluetas/EU-017.png","huevos_puesta":4.5}'::jsonb),
  ('EU-018', 'europa', 'comun', 'Carbonero común', true, '{"id":"EU-018","set":"europa","nombre":"Carbonero común","nombre_en":"Great Tit","cientifico":"Parus major","rareza":"comun","rango_citas":3,"citas_ebird_europa":3404165,"habitat":["bosque"],"regiones":["Europa","Asia","Oceanía"],"envergadura_cm":24,"arte":{"forma":"pajaro","cabeza":"#141414","dorso":"#6a7a4a","vientre":"#f2d23a","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-018.jpg","foto":{"autor":"Wolfgang Bacher","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/618718840"},"longitud_cm":14,"peso_g":18.9,"canto":{"archivo":"cantos/EU-018.mp3","autor":"Jes","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1074795","xc":"XC1074795"},"silueta":"siluetas/EU-018.png","huevos_puesta":10}'::jsonb),
  ('EU-019', 'europa', 'comun', 'Carbonero garrapinos', true, '{"id":"EU-019","set":"europa","nombre":"Carbonero garrapinos","nombre_en":"Coal Tit","cientifico":"Periparus ater","rareza":"comun","rango_citas":55,"citas_ebird_europa":791878,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":19,"arte":{"forma":"pajaro","cabeza":"#161616","dorso":"#6c7480","vientre":"#e8dcc8","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-019.jpg","foto":{"autor":"Wolfgang Bacher","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/648494607"},"longitud_cm":11.5,"peso_g":9.8,"canto":{"archivo":"cantos/EU-019.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1075336","xc":"XC1075336"},"silueta":"siluetas/EU-019.png","huevos_puesta":8.5}'::jsonb),
  ('EU-020', 'europa', 'historica', 'Carraca europea', true, '{"id":"EU-020","set":"europa","nombre":"Carraca europea","nombre_en":"European Roller","cientifico":"Coracias garrulus","rareza":"historica","rango_citas":139,"citas_ebird_europa":39569,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":70,"arte":{"forma":"martin","cabeza":"#3ab0c8","dorso":"#8a5a3a","vientre":"#5ac0d0","pico":"#1a1a1a","acento":"#1a3a9a"},"img":"img/EU-020.jpg","foto":{"autor":"Sam Schaack","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/664999042"},"longitud_cm":31,"peso_g":142,"canto":{"archivo":"cantos/EU-020.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1052187","xc":"XC1052187"},"huevos_puesta":4}'::jsonb),
  ('EU-021', 'europa', 'historica', 'Cascanueces', true, '{"id":"EU-021","set":"europa","nombre":"Cascanueces","nombre_en":"Eurasian Nutcracker","cientifico":"Nucifraga caryocatactes","rareza":"historica","rango_citas":140,"citas_ebird_europa":36715,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":55,"arte":{"forma":"cuervo","cabeza":"#4a3424","dorso":"#4a3424","vientre":"#6a4c36","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-021.jpg","foto":{"autor":"Alexey Yakovlev","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/751054315"},"longitud_cm":32.5,"peso_g":198,"canto":{"archivo":"cantos/EU-021.mp3","autor":"Дмитрий К","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/984693","xc":"XC984693"},"silueta":"siluetas/EU-021.png","huevos_puesta":3.5}'::jsonb),
  ('EU-022', 'europa', 'comun', 'Cigüeña blanca', true, '{"id":"EU-022","set":"europa","nombre":"Cigüeña blanca","nombre_en":"White Stork","cientifico":"Ciconia ciconia","rareza":"comun","rango_citas":66,"citas_ebird_europa":611093,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":160,"arte":{"forma":"garza","cabeza":"#ffffff","dorso":"#141414","vientre":"#ffffff","pico":"#d8302a","acento":"#d8302a"},"img":"img/EU-022.jpg","foto":{"autor":"Istvan Sipos","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/612393120"},"longitud_cm":107.5,"peso_g":3341,"canto":{"archivo":"cantos/EU-022.mp3","autor":"Jan Erik Kikkert","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1088360","xc":"XC1088360"},"silueta":"siluetas/EU-022.png","huevos_puesta":4}'::jsonb),
  ('EU-023', 'europa', 'comun', 'Cisne vulgar', true, '{"id":"EU-023","set":"europa","nombre":"Cisne vulgar","nombre_en":"Mute Swan","cientifico":"Cygnus olor","rareza":"comun","rango_citas":30,"citas_ebird_europa":1340151,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":220,"arte":{"forma":"cisne","cabeza":"#ffffff","dorso":"#f4f4f4","vientre":"#ffffff","pico":"#e8642a","acento":"#1a1a1a"},"img":"img/EU-023.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/604896136"},"longitud_cm":152.5,"peso_g":12300,"canto":{"archivo":"cantos/EU-023.mp3","autor":"Alain Malengreau","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1073753","xc":"XC1073753"},"silueta":"siluetas/EU-023.png","huevos_puesta":5.8}'::jsonb),
  ('EU-024', 'europa', 'rareza', 'Cogujada montesina', true, '{"id":"EU-024","set":"europa","nombre":"Cogujada montesina","nombre_en":"Thekla''s Lark","cientifico":"Galerida theklae","rareza":"rareza","rango_citas":116,"citas_ebird_europa":143361,"habitat":["pradera"],"regiones":["Europa","África"],"envergadura_cm":34,"arte":{"forma":"pajaro","cabeza":"#9a8460","dorso":"#8a7454","vientre":"#e4d8c4","pico":"#5a5048","acento":"#5a4430"},"img":"img/EU-024.jpg","foto":{"autor":"djhird","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/669460097"},"longitud_cm":17,"peso_g":37,"canto":{"archivo":"cantos/EU-024.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1040631","xc":"XC1040631"},"silueta":"siluetas/EU-024.png","huevos_puesta":3.5}'::jsonb),
  ('EU-025', 'europa', 'historica', 'Colimbo ártico', true, '{"id":"EU-025","set":"europa","nombre":"Colimbo ártico","nombre_en":"Black-Throated Diver","cientifico":"Gavia arctica","rareza":"historica","rango_citas":133,"citas_ebird_europa":59282,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":120,"arte":{"forma":"pato","cabeza":"#8a929a","dorso":"#1d1f22","vientre":"#ffffff","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-025.jpg","foto":{"autor":"Guy Babineau","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/396087402"},"longitud_cm":65.5,"peso_g":3355,"canto":{"archivo":"cantos/EU-025.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1031218","xc":"XC1031218"},"silueta":"siluetas/EU-025.png","huevos_puesta":2}'::jsonb),
  ('EU-026', 'europa', 'comun', 'Colirrojo tizón', true, '{"id":"EU-026","set":"europa","nombre":"Colirrojo tizón","nombre_en":"Black Redstart","cientifico":"Phoenicurus ochruros","rareza":"comun","rango_citas":42,"citas_ebird_europa":1013564,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":24,"arte":{"forma":"pajaro","cabeza":"#2b2b30","dorso":"#3a3a40","vientre":"#3b3b42","pico":"#1a1a1a","acento":"#d9562a"},"img":"img/EU-026.jpg","foto":{"autor":"Africa Gomez","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605427126"},"longitud_cm":14.5,"peso_g":16.2,"canto":{"archivo":"cantos/EU-026.mp3","autor":"Дмитрий К","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1092528","xc":"XC1092528"},"silueta":"siluetas/EU-026.png","huevos_puesta":5}'::jsonb),
  ('EU-027', 'europa', 'rareza', 'Combatiente', true, '{"id":"EU-027","set":"europa","nombre":"Combatiente","nombre_en":"Ruff","cientifico":"Calidris pugnax","rareza":"rareza","rango_citas":95,"citas_ebird_europa":271314,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":56,"arte":{"forma":"limicola","cabeza":"#a06a3a","dorso":"#7a5a40","vientre":"#e0d0bc","pico":"#c8803a","acento":"#2a2a2a"},"img":"img/EU-027.jpg","foto":{"autor":"Yann Geshors","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/619927446"},"longitud_cm":28,"peso_g":193,"canto":{"archivo":"cantos/EU-027.mp3","autor":"Lars Edenius","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/903292","xc":"XC903292"},"huevos_puesta":4}'::jsonb),
  ('EU-028', 'europa', 'comun', 'Corneja cenicienta', true, '{"id":"EU-028","set":"europa","nombre":"Corneja cenicienta","nombre_en":"Hooded Crow","cientifico":"Corvus cornix","rareza":"comun","rango_citas":37,"citas_ebird_europa":1079060,"habitat":["pradera","humedal"],"regiones":["Europa","Asia"],"envergadura_cm":99,"arte":{"forma":"cuervo","cabeza":"#141414","dorso":"#9a9a9e","vientre":"#a4a4a8","pico":"#141414","acento":"#141414"},"img":"img/EU-028.jpg","foto":{"autor":"Steve Mayo","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/658622045"},"longitud_cm":46,"peso_g":556,"canto":{"archivo":"cantos/EU-028.mp3","autor":"Johannes Worona","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1074688","xc":"XC1074688"},"silueta":"siluetas/EU-028.png","huevos_puesta":4.5}'::jsonb),
  ('EU-029', 'europa', 'comun', 'Corneja negra', true, '{"id":"EU-029","set":"europa","nombre":"Corneja negra","nombre_en":"Carrion Crow","cientifico":"Corvus corone","rareza":"comun","rango_citas":10,"citas_ebird_europa":2649507,"habitat":["pradera","humedal"],"regiones":["Europa","Asia"],"envergadura_cm":92,"arte":{"forma":"cuervo","cabeza":"#141418","dorso":"#18181c","vientre":"#1c1c22","pico":"#141414","acento":"#3a3a50"},"img":"img/EU-029.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605461297"},"longitud_cm":46,"peso_g":556,"canto":{"archivo":"cantos/EU-029.mp3","autor":"Tiziano Beretti","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1151696","xc":"XC1151696"},"silueta":"siluetas/EU-029.png","huevos_puesta":4.5}'::jsonb),
  ('EU-030', 'europa', 'rareza', 'Correlimos gordo', true, '{"id":"EU-030","set":"europa","nombre":"Correlimos gordo","nombre_en":"Red Knot","cientifico":"Calidris canutus","rareza":"rareza","rango_citas":119,"citas_ebird_europa":111830,"habitat":["humedal"],"regiones":["Norteamérica","Centroamérica","Sudamérica","Europa","Asia","África","Oceanía"],"envergadura_cm":50,"arte":{"forma":"limicola","cabeza":"#c8703a","dorso":"#6a5a4a","vientre":"#d07a44","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-030.jpg","foto":{"autor":"Yehor Yatsiuk","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/671037374"},"longitud_cm":24,"peso_g":148,"canto":{"archivo":"cantos/EU-030.mp3","autor":"Sonothèque ADVL","licencia":"CC0","fuente":"https://xeno-canto.org/1088498","xc":"XC1088498"},"silueta":"siluetas/EU-030.png","huevos_puesta":3.5}'::jsonb),
  ('EU-031', 'europa', 'rareza', 'Cuco común', true, '{"id":"EU-031","set":"europa","nombre":"Cuco común","nombre_en":"Common Cuckoo","cientifico":"Cuculus canorus","rareza":"rareza","rango_citas":79,"citas_ebird_europa":417777,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":57,"arte":{"forma":"pajaro","cabeza":"#7a8088","dorso":"#6e747c","vientre":"#ece8de","pico":"#3a3a2a","acento":"#e8b43a"},"img":"img/EU-031.jpg","foto":{"autor":"Christophe Boebion","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/662267843"},"longitud_cm":33,"peso_g":116,"canto":{"archivo":"cantos/EU-031.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1101394","xc":"XC1101394"},"silueta":"siluetas/EU-031.png","huevos_puesta":9.2}'::jsonb),
  ('EU-032', 'europa', 'nacheira', 'Curruca de Moltoni', true, '{"id":"EU-032","set":"europa","nombre":"Curruca de Moltoni","nombre_en":"Moltoni''s Warbler","cientifico":"Sylvia subalpina","rareza":"nacheira","rango_citas":155,"citas_ebird_europa":3267,"habitat":["pradera"],"regiones":["Europa","África"],"envergadura_cm":17,"arte":{"forma":"pajaro","cabeza":"#7a8088","dorso":"#7a8088","vientre":"#d8a8a0","pico":"#2a2a2a","acento":"#c8202a"},"img":"img/EU-032.jpg","foto":{"autor":"Mourad Harzallah","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/399524569"},"longitud_cm":12,"peso_g":9.5,"canto":{"archivo":"cantos/EU-032.mp3","autor":"Daniel Hinckley","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1104028","xc":"XC1104028"},"huevos_puesta":3.5}'::jsonb),
  ('EU-033', 'europa', 'rareza', 'Curruca zarcerilla', true, '{"id":"EU-033","set":"europa","nombre":"Curruca zarcerilla","nombre_en":"Lesser Whitethroat","cientifico":"Sylvia curruca","rareza":"rareza","rango_citas":107,"citas_ebird_europa":193430,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":18,"arte":{"forma":"pajaro","cabeza":"#7a8088","dorso":"#8a7a6a","vientre":"#ece8e0","pico":"#2a2a2a","acento":"#3a3a3a"},"img":"img/EU-033.jpg","foto":{"autor":"Johannes Volkmer","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/640592452"},"longitud_cm":13,"peso_g":12.4,"canto":{"archivo":"cantos/EU-033.mp3","autor":"Vincent Palomares","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1100170","xc":"XC1100170"},"silueta":"siluetas/EU-033.png","huevos_puesta":5}'::jsonb),
  ('EU-034', 'europa', 'rareza', 'Escribano cerillo', true, '{"id":"EU-034","set":"europa","nombre":"Escribano cerillo","nombre_en":"Yellowhammer","cientifico":"Emberiza citrinella","rareza":"rareza","rango_citas":73,"citas_ebird_europa":567583,"habitat":["bosque","pradera"],"regiones":["Europa","Asia"],"envergadura_cm":26,"arte":{"forma":"pajaro","cabeza":"#f2d01a","dorso":"#9a6a3a","vientre":"#f0cc2a","pico":"#8a8a8a","acento":"#a05a3a"},"img":"img/EU-034.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/608638671"},"longitud_cm":16.2,"peso_g":27,"canto":{"archivo":"cantos/EU-034.mp3","autor":"Astrid Cervantes","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1083942","xc":"XC1083942"},"silueta":"siluetas/EU-034.png","huevos_puesta":4}'::jsonb),
  ('EU-035', 'europa', 'historica', 'Escribano nival', true, '{"id":"EU-035","set":"europa","nombre":"Escribano nival","nombre_en":"Snow Bunting","cientifico":"Plectrophenax nivalis","rareza":"historica","rango_citas":135,"citas_ebird_europa":56613,"habitat":["pradera","humedal"],"regiones":["Norteamérica","Europa","Asia"],"envergadura_cm":35,"arte":{"forma":"pajaro","cabeza":"#ffffff","dorso":"#141414","vientre":"#ffffff","pico":"#e8c87a","acento":"#c8a070"},"img":"img/EU-035.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/608626431"},"longitud_cm":16.5,"peso_g":39,"canto":{"archivo":"cantos/EU-035.mp3","autor":"bert de bruin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1143779","xc":"XC1143779"},"silueta":"siluetas/EU-035.png","huevos_puesta":5}'::jsonb),
  ('EU-036', 'europa', 'comun', 'Estornino pinto', true, '{"id":"EU-036","set":"europa","nombre":"Estornino pinto","nombre_en":"Common Starling","cientifico":"Sturnus vulgaris","rareza":"comun","rango_citas":16,"citas_ebird_europa":2028426,"habitat":["pradera","humedal"],"regiones":["Europa","Asia"],"envergadura_cm":38,"arte":{"forma":"pajaro","cabeza":"#1c2a24","dorso":"#1e2422","vientre":"#2a2030","pico":"#e0c03a","acento":"#e8e0c0"},"img":"img/EU-036.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605619894"},"longitud_cm":21.5,"peso_g":83,"canto":{"archivo":"cantos/EU-036.mp3","autor":"Cureau Hervé","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1071178","xc":"XC1071178"},"silueta":"siluetas/EU-036.png","huevos_puesta":5}'::jsonb),
  ('EU-037', 'europa', 'rareza', 'Flamenco común', true, '{"id":"EU-037","set":"europa","nombre":"Flamenco común","nombre_en":"Greater Flamingo","cientifico":"Phoenicopterus roseus","rareza":"rareza","rango_citas":105,"citas_ebird_europa":203033,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":152,"arte":{"forma":"flamenco","cabeza":"#f0c4c8","dorso":"#f0b8c0","vientre":"#f4d0d4","pico":"#e48aa0","acento":"#d0203a"},"img":"img/EU-037.jpg","foto":{"autor":"Giorgio Zavattoni","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/618893142"},"longitud_cm":135,"peso_g":3579,"canto":{"archivo":"cantos/EU-037.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1166698","xc":"XC1166698"},"silueta":"siluetas/EU-037.png","huevos_puesta":1}'::jsonb),
  ('EU-038', 'europa', 'comun', 'Gallineta común', true, '{"id":"EU-038","set":"europa","nombre":"Gallineta común","nombre_en":"Common Moorhen","cientifico":"Gallinula chloropus","rareza":"comun","rango_citas":28,"citas_ebird_europa":1423831,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":53,"arte":{"forma":"rascon","cabeza":"#2a2c34","dorso":"#4a4a36","vientre":"#30323a","pico":"#d42a1a","acento":"#f2d23a"},"img":"img/EU-038.jpg","foto":{"autor":"Africa Gomez","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605662682"},"longitud_cm":33.5,"peso_g":359,"canto":{"archivo":"cantos/EU-038.mp3","autor":"Daniel Goris","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1082218","xc":"XC1082218"},"silueta":"siluetas/EU-038.png","huevos_puesta":7}'::jsonb),
  ('EU-039', 'europa', 'historica', 'Garcilla cangrejera', true, '{"id":"EU-039","set":"europa","nombre":"Garcilla cangrejera","nombre_en":"Squacco Heron","cientifico":"Ardeola ralloides","rareza":"historica","rango_citas":132,"citas_ebird_europa":59437,"habitat":["humedal"],"regiones":["Europa","África"],"envergadura_cm":86,"arte":{"forma":"garza","cabeza":"#d8b88a","dorso":"#c8a47a","vientre":"#ffffff","pico":"#7a9ab8","acento":"#f2d23a"},"img":"img/EU-039.jpg","foto":{"autor":"Sam Schaack","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/664997051"},"longitud_cm":45.5,"peso_g":291,"canto":{"archivo":"cantos/EU-039.mp3","autor":"Dimitri","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1133221","xc":"XC1133221"},"silueta":"siluetas/EU-039.png","huevos_puesta":5}'::jsonb),
  ('EU-040', 'europa', 'comun', 'Garza real', true, '{"id":"EU-040","set":"europa","nombre":"Garza real","nombre_en":"Grey Heron","cientifico":"Ardea cinerea","rareza":"comun","rango_citas":15,"citas_ebird_europa":2077442,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":185,"arte":{"forma":"garza","cabeza":"#e8e8e8","dorso":"#8a929a","vientre":"#dcdcdc","pico":"#e0b84a","acento":"#1a1a1a"},"img":"img/EU-040.jpg","foto":{"autor":"Gregory Wheeler","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605131465"},"longitud_cm":94,"peso_g":1505,"canto":{"archivo":"cantos/EU-040.mp3","autor":"Sonothèque ADVL","licencia":"CC0","fuente":"https://xeno-canto.org/1088491","xc":"XC1088491"},"silueta":"siluetas/EU-040.png","huevos_puesta":4.5}'::jsonb),
  ('EU-041', 'europa', 'comun', 'Gavilán común', true, '{"id":"EU-041","set":"europa","nombre":"Gavilán común","nombre_en":"Eurasian Sparrowhawk","cientifico":"Accipiter nisus","rareza":"comun","rango_citas":65,"citas_ebird_europa":615469,"habitat":["bosque"],"regiones":["Europa","Asia","África"],"envergadura_cm":65,"arte":{"forma":"rapaz","cabeza":"#5a6470","dorso":"#5a6470","vientre":"#e8d8c4","pico":"#2a2a2a","acento":"#f2c81a"},"img":"img/EU-041.jpg","foto":{"autor":"Graeme Baxter","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/471557798"},"longitud_cm":33,"peso_g":264,"canto":{"archivo":"cantos/EU-041.mp3","autor":"Lars Berglund","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/924517","xc":"XC924517"},"silueta":"siluetas/EU-041.png","huevos_puesta":4.5}'::jsonb),
  ('EU-042', 'europa', 'historica', 'Gaviota de Audouin', true, '{"id":"EU-042","set":"europa","nombre":"Gaviota de Audouin","nombre_en":"Audouin''s Gull","cientifico":"Ichthyaetus audouinii","rareza":"historica","rango_citas":128,"citas_ebird_europa":83402,"habitat":["humedal"],"regiones":["Europa","África"],"envergadura_cm":125,"arte":{"forma":"gaviota","cabeza":"#ffffff","dorso":"#b8c2cc","vientre":"#ffffff","pico":"#c8202a","acento":"#222222"},"img":"img/EU-042.jpg","foto":{"autor":"Luis Ferreira","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/687474463"},"longitud_cm":50,"peso_g":678,"canto":{"archivo":"cantos/EU-042.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/471729","xc":"XC471729"},"silueta":"siluetas/EU-042.png","huevos_puesta":2.5}'::jsonb),
  ('EU-043', 'europa', 'comun', 'Gaviota reidora', true, '{"id":"EU-043","set":"europa","nombre":"Gaviota reidora","nombre_en":"Black-Headed Gull","cientifico":"Chroicocephalus ridibundus","rareza":"comun","rango_citas":12,"citas_ebird_europa":2355070,"habitat":["humedal"],"regiones":["Norteamérica","Europa","Asia","África"],"envergadura_cm":102,"arte":{"forma":"gaviota","cabeza":"#4a2e26","dorso":"#c3ccd4","vientre":"#ffffff","pico":"#b0222a","acento":"#222222"},"img":"img/EU-043.jpg","foto":{"autor":"Mathew Robinson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605647193"},"longitud_cm":35.5,"peso_g":295,"canto":{"archivo":"cantos/EU-043.mp3","autor":"Francesco Sottile","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1072746","xc":"XC1072746"},"silueta":"siluetas/EU-043.png","huevos_puesta":2.5}'::jsonb),
  ('EU-044', 'europa', 'comun', 'Gorrión común', true, '{"id":"EU-044","set":"europa","nombre":"Gorrión común","nombre_en":"House Sparrow","cientifico":"Passer domesticus","rareza":"comun","rango_citas":8,"citas_ebird_europa":2847608,"habitat":["pradera"],"regiones":["Europa","Asia"],"envergadura_cm":24,"arte":{"forma":"pajaro","cabeza":"#8a8e96","dorso":"#8a5a34","vientre":"#c8c4bc","pico":"#1a1a1a","acento":"#1a1a1a"},"img":"img/EU-044.jpg","foto":{"autor":"Ethan","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605187560"},"longitud_cm":14.5,"peso_g":30,"canto":{"archivo":"cantos/EU-044.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1082761","xc":"XC1082761"},"huevos_puesta":4.5}'::jsonb),
  ('EU-045', 'europa', 'comun', 'Gorrión molinero', true, '{"id":"EU-045","set":"europa","nombre":"Gorrión molinero","nombre_en":"Eurasian Tree Sparrow","cientifico":"Passer montanus","rareza":"comun","rango_citas":60,"citas_ebird_europa":696323,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","Oceanía"],"envergadura_cm":21,"arte":{"forma":"pajaro","cabeza":"#7a3e22","dorso":"#8a6040","vientre":"#dcd4c4","pico":"#1a1a1a","acento":"#1a1a1a"},"img":"img/EU-045.jpg","foto":{"autor":"Рустам Сафаргалиев","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605018363"},"longitud_cm":14,"peso_g":23,"canto":{"archivo":"cantos/EU-045.mp3","autor":"Andrew McCafferty","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1077467","xc":"XC1077467"},"huevos_puesta":5}'::jsonb),
  ('EU-046', 'europa', 'historica', 'Halcón de Eleonor', true, '{"id":"EU-046","set":"europa","nombre":"Halcón de Eleonor","nombre_en":"Eleonora''s Falcon","cientifico":"Falco eleonorae","rareza":"historica","rango_citas":146,"citas_ebird_europa":13226,"habitat":["humedal"],"regiones":["Europa","África"],"envergadura_cm":95,"arte":{"forma":"halcon","cabeza":"#2a2a30","dorso":"#30303a","vientre":"#c87a4a","pico":"#2a2a2a","acento":"#f2d23a"},"img":"img/EU-046.jpg","foto":{"autor":"Caroline Quinn","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/402515284"},"longitud_cm":38,"peso_g":388,"canto":{"archivo":"cantos/EU-046.mp3","autor":"Wim Jacobs","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/854570","xc":"XC854570"},"silueta":"siluetas/EU-046.png","huevos_puesta":2.5}'::jsonb),
  ('EU-047', 'europa', 'comun', 'Jilguero europeo', true, '{"id":"EU-047","set":"europa","nombre":"Jilguero europeo","nombre_en":"European Goldfinch","cientifico":"Carduelis carduelis","rareza":"comun","rango_citas":11,"citas_ebird_europa":2565443,"habitat":["bosque","pradera"],"regiones":["Europa","Asia"],"envergadura_cm":23,"arte":{"forma":"pajaro","cabeza":"#d42a2a","dorso":"#a07a54","vientre":"#ece4d8","pico":"#e8dcc8","acento":"#f2d01a"},"img":"img/EU-047.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/651344755"},"longitud_cm":12,"peso_g":15.5,"canto":{"archivo":"cantos/EU-047.mp3","autor":"David Gustafsson","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1101931","xc":"XC1101931"},"huevos_puesta":5}'::jsonb),
  ('EU-048', 'europa', 'comun', 'Lavandera blanca', true, '{"id":"EU-048","set":"europa","nombre":"Lavandera blanca","nombre_en":"White Wagtail","cientifico":"Motacilla alba","rareza":"comun","rango_citas":13,"citas_ebird_europa":2336107,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":28,"arte":{"forma":"pajaro","cabeza":"#ffffff","dorso":"#7a7e86","vientre":"#ffffff","pico":"#1a1a1a","acento":"#141414"},"img":"img/EU-048.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605461158"},"longitud_cm":18,"peso_g":21,"canto":{"archivo":"cantos/EU-048.mp3","autor":"Jon Sparshott","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1089961","xc":"XC1089961"},"silueta":"siluetas/EU-048.png","huevos_puesta":5.5}'::jsonb),
  ('EU-049', 'europa', 'comun', 'Martín pescador', true, '{"id":"EU-049","set":"europa","nombre":"Martín pescador","nombre_en":"Common Kingfisher","cientifico":"Alcedo atthis","rareza":"comun","rango_citas":71,"citas_ebird_europa":585158,"habitat":["humedal"],"regiones":["Europa","Asia","Oceanía"],"envergadura_cm":26,"arte":{"forma":"martin","cabeza":"#1a7ab8","dorso":"#1fa0c8","vientre":"#e8762a","pico":"#1a1a1a","acento":"#ffffff"},"img":"img/EU-049.jpg","foto":{"autor":"Andrew Cunnington","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/604485726"},"longitud_cm":16.5,"peso_g":45,"canto":{"archivo":"cantos/EU-049.mp3","autor":"bert de bruin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1074107","xc":"XC1074107"},"silueta":"siluetas/EU-049.png","huevos_puesta":6.5}'::jsonb),
  ('EU-050', 'europa', 'comun', 'Milano real', true, '{"id":"EU-050","set":"europa","nombre":"Milano real","nombre_en":"Red Kite","cientifico":"Milvus milvus","rareza":"comun","rango_citas":58,"citas_ebird_europa":724968,"habitat":["bosque","pradera","humedal"],"regiones":["Europa"],"envergadura_cm":157,"arte":{"forma":"rapaz","cabeza":"#d8d4d0","dorso":"#a0482a","vientre":"#b85a34","pico":"#3a3a3a","acento":"#f2c81a"},"img":"img/EU-050.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/608053488"},"longitud_cm":63,"peso_g":1119,"canto":{"archivo":"cantos/EU-050.mp3","autor":"Chèvremont Fabian","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1097115","xc":"XC1097115"},"silueta":"siluetas/EU-050.png","huevos_puesta":2}'::jsonb),
  ('EU-051', 'europa', 'historica', 'Mirlo acuático', true, '{"id":"EU-051","set":"europa","nombre":"Mirlo acuático","nombre_en":"White-Throated Dipper","cientifico":"Cinclus cinclus","rareza":"historica","rango_citas":122,"citas_ebird_europa":95345,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":28,"arte":{"forma":"pajaro","cabeza":"#6a3e2a","dorso":"#2a2a2e","vientre":"#ffffff","pico":"#1a1a1a","acento":"#8a4a2a"},"img":"img/EU-051.jpg","foto":{"autor":"Alexey Yakovlev","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/607759123"},"longitud_cm":18,"peso_g":65,"canto":{"archivo":"cantos/EU-051.mp3","autor":"Dag Österlund","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1086333","xc":"XC1086333"},"huevos_puesta":4.5}'::jsonb),
  ('EU-052', 'europa', 'comun', 'Mirlo común', true, '{"id":"EU-052","set":"europa","nombre":"Mirlo común","nombre_en":"Common Blackbird","cientifico":"Turdus merula","rareza":"comun","rango_citas":1,"citas_ebird_europa":4163350,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":36,"arte":{"forma":"pajaro","cabeza":"#121212","dorso":"#141414","vientre":"#1a1a1a","pico":"#f2a20c","acento":"#f2a20c"},"img":"img/EU-052.jpg","foto":{"autor":"Africa Gomez","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/607141485"},"longitud_cm":24.5,"peso_g":98,"canto":{"archivo":"cantos/EU-052.mp3","autor":"Tony Rinaud","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1101696","xc":"XC1101696"},"huevos_puesta":4}'::jsonb),
  ('EU-053', 'europa', 'comun', 'Mito común', true, '{"id":"EU-053","set":"europa","nombre":"Mito común","nombre_en":"Long-Tailed Tit","cientifico":"Aegithalos caudatus","rareza":"comun","rango_citas":33,"citas_ebird_europa":1174081,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":18,"arte":{"forma":"pajaro","cabeza":"#ffffff","dorso":"#1a1a1a","vientre":"#e8d0d0","pico":"#1a1a1a","acento":"#d8a0a8"},"img":"img/EU-053.jpg","foto":{"autor":"Рустам Сафаргалиев","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605281654"},"longitud_cm":14,"peso_g":8.5,"canto":{"archivo":"cantos/EU-053.mp3","autor":"Lars Edenius","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1075871","xc":"XC1075871"},"huevos_puesta":10}'::jsonb),
  ('EU-054', 'europa', 'rareza', 'Mochuelo europeo', true, '{"id":"EU-054","set":"europa","nombre":"Mochuelo europeo","nombre_en":"Little Owl","cientifico":"Athene noctua","rareza":"rareza","rango_citas":111,"citas_ebird_europa":171836,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":56,"arte":{"forma":"buho","cabeza":"#7a5e42","dorso":"#6e5440","vientre":"#d8c8a8","pico":"#c8c06a","acento":"#f2d23a"},"img":"img/EU-054.jpg","foto":{"autor":"Jason Thompson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/632202892"},"longitud_cm":22,"peso_g":158,"canto":{"archivo":"cantos/EU-054.mp3","autor":"Luca Baghino","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1107632","xc":"XC1107632"},"silueta":"siluetas/EU-054.png","huevos_puesta":3.5}'::jsonb),
  ('EU-055', 'europa', 'comun', 'Mosquitero común', true, '{"id":"EU-055","set":"europa","nombre":"Mosquitero común","nombre_en":"Common Chiffchaff","cientifico":"Phylloscopus collybita","rareza":"comun","rango_citas":18,"citas_ebird_europa":1963535,"habitat":["bosque","humedal"],"regiones":["Europa","África"],"envergadura_cm":20,"arte":{"forma":"pajaro","cabeza":"#8a8a5a","dorso":"#868a5c","vientre":"#e8e4c4","pico":"#3a3a2a","acento":"#d8d4a0"},"img":"img/EU-055.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/608775708"},"longitud_cm":10.5,"peso_g":8.2,"canto":{"archivo":"cantos/EU-055.mp3","autor":"Jacobo Ramil Millarengo","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1071008","xc":"XC1071008"},"huevos_puesta":5.5}'::jsonb),
  ('EU-056', 'europa', 'rareza', 'Oropéndola europea', true, '{"id":"EU-056","set":"europa","nombre":"Oropéndola europea","nombre_en":"Eurasian Golden Oriole","cientifico":"Oriolus oriolus","rareza":"rareza","rango_citas":100,"citas_ebird_europa":253082,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":46,"arte":{"forma":"pajaro","cabeza":"#f2c81a","dorso":"#1a1a1a","vientre":"#f2c81a","pico":"#c8504a","acento":"#1a1a1a"},"img":"img/EU-056.jpg","foto":{"autor":"José Antonio León Mangado","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/645457619"},"longitud_cm":24,"peso_g":71,"canto":{"archivo":"cantos/EU-056.mp3","autor":"Brian Elwell","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1104227","xc":"XC1104227"},"huevos_puesta":3.5}'::jsonb),
  ('EU-057', 'europa', 'nacheira', 'Paíño de Wilson', true, '{"id":"EU-057","set":"europa","nombre":"Paíño de Wilson","nombre_en":"Wilson''s Storm Petrel","cientifico":"Oceanites oceanicus","rareza":"nacheira","rango_citas":157,"citas_ebird_europa":1496,"habitat":["humedal"],"regiones":["Norteamérica","Centroamérica","Sudamérica","Europa","Asia","África","Oceanía"],"envergadura_cm":38,"arte":{"forma":"gaviota","cabeza":"#262422","dorso":"#2a2826","vientre":"#2a2826","pico":"#141414","acento":"#ffffff"},"img":"img/EU-057.jpg","foto":{"autor":"Paulo Caseirito","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/326891144"},"longitud_cm":17,"peso_g":38,"canto":{"archivo":"cantos/EU-057.mp3","autor":"Hichem MACHOUK","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/622693","xc":"XC622693"},"silueta":"siluetas/EU-057.png","huevos_puesta":1}'::jsonb),
  ('EU-058', 'europa', 'historica', 'Pechiazul', true, '{"id":"EU-058","set":"europa","nombre":"Pechiazul","nombre_en":"Bluethroat","cientifico":"Luscinia svecica","rareza":"historica","rango_citas":121,"citas_ebird_europa":96876,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":22,"arte":{"forma":"pajaro","cabeza":"#7a6650","dorso":"#7a6650","vientre":"#e8e0d0","pico":"#1a1a1a","acento":"#2a5fc4"},"img":"img/EU-058.jpg","foto":{"autor":"Anne-Gael Tissot","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/611716572"},"longitud_cm":14,"peso_g":18.3,"canto":{"archivo":"cantos/EU-058.mp3","autor":"Dimitri","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1087695","xc":"XC1087695"},"huevos_puesta":5.5}'::jsonb),
  ('EU-059', 'europa', 'rareza', 'Perdiz roja', true, '{"id":"EU-059","set":"europa","nombre":"Perdiz roja","nombre_en":"Red-Legged Partridge","cientifico":"Alectoris rufa","rareza":"rareza","rango_citas":92,"citas_ebird_europa":277796,"habitat":["pradera"],"regiones":["Europa"],"envergadura_cm":48,"arte":{"forma":"perdiz","cabeza":"#8a8a90","dorso":"#a08470","vientre":"#c8a080","pico":"#d0202a","acento":"#ffffff"},"img":"img/EU-059.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/607034801"},"longitud_cm":33,"peso_g":516,"canto":{"archivo":"cantos/EU-059.mp3","autor":"Paul van Nuys","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1136060","xc":"XC1136060"},"silueta":"siluetas/EU-059.png","huevos_puesta":13}'::jsonb),
  ('EU-060', 'europa', 'comun', 'Petirrojo europeo', true, '{"id":"EU-060","set":"europa","nombre":"Petirrojo europeo","nombre_en":"European Robin","cientifico":"Erithacus rubecula","rareza":"comun","rango_citas":4,"citas_ebird_europa":3191477,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":22,"arte":{"forma":"pajaro","cabeza":"#e8602a","dorso":"#7a6448","vientre":"#ece6dc","pico":"#2a2a2a","acento":"#e8602a"},"img":"img/EU-060.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605178361"},"longitud_cm":14,"peso_g":18.5,"canto":{"archivo":"cantos/EU-060.mp3","autor":"Astrid Cervantes","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1073191","xc":"XC1073191"},"silueta":"siluetas/EU-060.png","huevos_puesta":5}'::jsonb),
  ('EU-061', 'europa', 'rareza', 'Picamaderos negro', true, '{"id":"EU-061","set":"europa","nombre":"Picamaderos negro","nombre_en":"Black Woodpecker","cientifico":"Dryocopus martius","rareza":"rareza","rango_citas":113,"citas_ebird_europa":168009,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":70,"arte":{"forma":"pico","cabeza":"#d0202a","dorso":"#151515","vientre":"#1a1a1a","pico":"#e6e0c8","acento":"#d0202a"},"img":"img/EU-061.jpg","foto":{"autor":"Рустам Сафаргалиев","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/604756034"},"longitud_cm":46,"peso_g":291,"canto":{"archivo":"cantos/EU-061.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1083706","xc":"XC1083706"},"huevos_puesta":5}'::jsonb),
  ('EU-062', 'europa', 'nacheira', 'Pico dorsiblanco', true, '{"id":"EU-062","set":"europa","nombre":"Pico dorsiblanco","nombre_en":"White-Backed Woodpecker","cientifico":"Dendrocopos leucotos","rareza":"nacheira","rango_citas":147,"citas_ebird_europa":11205,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":39,"arte":{"forma":"pico","cabeza":"#d0202a","dorso":"#141414","vientre":"#ece4dc","pico":"#3a3a3a","acento":"#e88aa0"},"img":"img/EU-062.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/607156077"},"longitud_cm":25,"peso_g":109,"canto":{"archivo":"cantos/EU-062.mp3","autor":"bert de bruin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1093638","xc":"XC1093638"},"huevos_puesta":4}'::jsonb),
  ('EU-063', 'europa', 'rareza', 'Picogordo común', true, '{"id":"EU-063","set":"europa","nombre":"Picogordo común","nombre_en":"Hawfinch","cientifico":"Coccothraustes coccothraustes","rareza":"rareza","rango_citas":97,"citas_ebird_europa":263199,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":30,"arte":{"forma":"pajaro","cabeza":"#c8804a","dorso":"#6a4a30","vientre":"#d8a890","pico":"#8a96a8","acento":"#1a1a1a"},"img":"img/EU-063.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/604763267"},"longitud_cm":18,"peso_g":59,"canto":{"archivo":"cantos/EU-063.mp3","autor":"bert de bruin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1138755","xc":"XC1138755"},"huevos_puesta":4.5}'::jsonb),
  ('EU-064', 'europa', 'comun', 'Pinzón vulgar', true, '{"id":"EU-064","set":"europa","nombre":"Pinzón vulgar","nombre_en":"Common Chaffinch","cientifico":"Fringilla coelebs","rareza":"comun","rango_citas":9,"citas_ebird_europa":2751037,"habitat":["bosque","pradera"],"regiones":["Europa","Asia"],"envergadura_cm":26,"arte":{"forma":"pajaro","cabeza":"#6a7a94","dorso":"#7a5a3e","vientre":"#d08870","pico":"#9aa0a6","acento":"#ffffff"},"img":"img/EU-064.jpg","foto":{"autor":"Graeme Baxter","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/604762164"},"longitud_cm":14.5,"peso_g":24,"canto":{"archivo":"cantos/EU-064.mp3","autor":"Filippo Ceccolini","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1083290","xc":"XC1083290"},"silueta":"siluetas/EU-064.png","huevos_puesta":4.5}'::jsonb),
  ('EU-065', 'europa', 'nacheira', 'Piquituerto lorito', true, '{"id":"EU-065","set":"europa","nombre":"Piquituerto lorito","nombre_en":"Parrot Crossbill","cientifico":"Loxia pytyopsittacus","rareza":"nacheira","rango_citas":151,"citas_ebird_europa":7858,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":30,"arte":{"forma":"pajaro","cabeza":"#b8402a","dorso":"#a03a26","vientre":"#c04a30","pico":"#4a4a4a","acento":"#5a3a2a"},"img":"img/EU-065.jpg","foto":{"autor":"Pål A. Olsvik","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/362681634"},"longitud_cm":17.5,"peso_g":54,"canto":{"archivo":"cantos/EU-065.mp3","autor":"Uku Paal","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1099003","xc":"XC1099003"},"huevos_puesta":3.5}'::jsonb),
  ('EU-066', 'europa', 'comun', 'Pito real', true, '{"id":"EU-066","set":"europa","nombre":"Pito real","nombre_en":"Eurasian Green Woodpecker","cientifico":"Picus viridis","rareza":"comun","rango_citas":62,"citas_ebird_europa":668394,"habitat":["bosque","pradera"],"regiones":["Europa"],"envergadura_cm":48,"arte":{"forma":"pico","cabeza":"#d0202a","dorso":"#6a8a3a","vientre":"#c8d0a0","pico":"#3a3a3a","acento":"#d8e04a"},"img":"img/EU-066.jpg","foto":{"autor":"Dietmar K. L. Moser","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/608375201"},"longitud_cm":32,"peso_g":193,"canto":{"archivo":"cantos/EU-066.mp3","autor":"Daniel Hedenbo","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1091310","xc":"XC1091310"},"huevos_puesta":6}'::jsonb),
  ('EU-067', 'europa', 'rareza', 'Porrón osculado', true, '{"id":"EU-067","set":"europa","nombre":"Porrón osculado","nombre_en":"Common Goldeneye","cientifico":"Bucephala clangula","rareza":"rareza","rango_citas":88,"citas_ebird_europa":347234,"habitat":["bosque","humedal"],"regiones":["Norteamérica","Europa","Asia"],"envergadura_cm":73,"arte":{"forma":"pato","cabeza":"#1e4a3a","dorso":"#1a1a1a","vientre":"#ffffff","pico":"#1a1a1a","acento":"#f2d23a"},"img":"img/EU-067.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605495475"},"longitud_cm":46,"peso_g":964,"canto":{"archivo":"cantos/EU-067.mp3","autor":"Valentin Field","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1082230","xc":"XC1082230"},"silueta":"siluetas/EU-067.png","huevos_puesta":9.5}'::jsonb),
  ('EU-068', 'europa', 'comun', 'Reyezuelo sencillo', true, '{"id":"EU-068","set":"europa","nombre":"Reyezuelo sencillo","nombre_en":"Goldcrest","cientifico":"Regulus regulus","rareza":"comun","rango_citas":61,"citas_ebird_europa":669577,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":15,"arte":{"forma":"pajaro","cabeza":"#6e7a4a","dorso":"#7a8450","vientre":"#e0dcc0","pico":"#1a1a1a","acento":"#f2c81a"},"img":"img/EU-068.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605341248"},"longitud_cm":9,"peso_g":5.5,"canto":{"archivo":"cantos/EU-068.mp3","autor":"Lars Edenius","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1097174","xc":"XC1097174"},"huevos_puesta":10}'::jsonb),
  ('EU-069', 'europa', 'comun', 'Ruiseñor bastardo', true, '{"id":"EU-069","set":"europa","nombre":"Ruiseñor bastardo","nombre_en":"Cetti''s Warbler","cientifico":"Cettia cetti","rareza":"comun","rango_citas":54,"citas_ebird_europa":799171,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":17,"arte":{"forma":"pajaro","cabeza":"#6e4a32","dorso":"#6e4a32","vientre":"#d8d0c4","pico":"#3a3026","acento":"#b08a6a"},"img":"img/EU-069.jpg","foto":{"autor":"Richard Nuttall","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/496654376"},"longitud_cm":13.5,"peso_g":15.6,"canto":{"archivo":"cantos/EU-069.mp3","autor":"Cedric Mroczko","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1074487","xc":"XC1074487"},"huevos_puesta":4.5}'::jsonb),
  ('EU-070', 'europa', 'rareza', 'Ruiseñor común', true, '{"id":"EU-070","set":"europa","nombre":"Ruiseñor común","nombre_en":"Common Nightingale","cientifico":"Luscinia megarhynchos","rareza":"rareza","rango_citas":82,"citas_ebird_europa":400818,"habitat":["bosque","pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":23,"arte":{"forma":"pajaro","cabeza":"#8a6a4e","dorso":"#8a6a4e","vientre":"#e4dccc","pico":"#3a3026","acento":"#b0583a"},"img":"img/EU-070.jpg","foto":{"autor":"euqirneto","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/642489723"},"longitud_cm":16.5,"peso_g":21,"canto":{"archivo":"cantos/EU-070.mp3","autor":"Olivier SWIFT, Hélène CARTAUD","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1101390","xc":"XC1101390"},"silueta":"siluetas/EU-070.png","huevos_puesta":4.5}'::jsonb),
  ('EU-071', 'europa', 'historica', 'Sisón común', true, '{"id":"EU-071","set":"europa","nombre":"Sisón común","nombre_en":"Little Bustard","cientifico":"Tetrax tetrax","rareza":"historica","rango_citas":144,"citas_ebird_europa":24561,"habitat":["pradera"],"regiones":["Europa","Asia"],"envergadura_cm":110,"arte":{"forma":"perdiz","cabeza":"#9a8a6a","dorso":"#a08a5e","vientre":"#ffffff","pico":"#5a5a5a","acento":"#141414"},"img":"img/EU-071.jpg","foto":{"autor":"Светлана Царахова","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/530094365"},"longitud_cm":42.5,"peso_g":975,"canto":{"archivo":"cantos/EU-071.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/932897","xc":"XC932897"},"silueta":"siluetas/EU-071.png","huevos_puesta":3.5}'::jsonb),
  ('EU-072', 'europa', 'comun', 'Somormujo lavanco', true, '{"id":"EU-072","set":"europa","nombre":"Somormujo lavanco","nombre_en":"Great Crested Grebe","cientifico":"Podiceps cristatus","rareza":"comun","rango_citas":45,"citas_ebird_europa":966647,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":65,"arte":{"forma":"pato","cabeza":"#c8642a","dorso":"#4a3e34","vientre":"#ffffff","pico":"#d88a8a","acento":"#1a1a1a"},"img":"img/EU-072.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/608255446"},"longitud_cm":48.5,"peso_g":738,"canto":{"archivo":"cantos/EU-072.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1033541","xc":"XC1033541"},"silueta":"siluetas/EU-072.png","huevos_puesta":4}'::jsonb),
  ('EU-073', 'europa', 'comun', 'Trepador azul', true, '{"id":"EU-073","set":"europa","nombre":"Trepador azul","nombre_en":"Eurasian Nuthatch","cientifico":"Sitta europaea","rareza":"comun","rango_citas":51,"citas_ebird_europa":852868,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":25,"arte":{"forma":"trepador","cabeza":"#6a7a8a","dorso":"#6a7a8a","vientre":"#e0a870","pico":"#2a2a2a","acento":"#1a1a1a"},"img":"img/EU-073.jpg","foto":{"autor":"Jason Thompson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/605364021"},"longitud_cm":14,"peso_g":23,"canto":{"archivo":"cantos/EU-073.mp3","autor":"Lars Edenius","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1077472","xc":"XC1077472"},"huevos_puesta":7}'::jsonb),
  ('EU-074', 'europa', 'nacheira', 'Trepador corso', true, '{"id":"EU-074","set":"europa","nombre":"Trepador corso","nombre_en":"Corsican Nuthatch","cientifico":"Sitta whiteheadi","rareza":"nacheira","rango_citas":160,"citas_ebird_europa":850,"habitat":["bosque"],"regiones":["Europa"],"envergadura_cm":21,"arte":{"forma":"trepador","cabeza":"#141414","dorso":"#6a7a8a","vientre":"#e8dcc8","pico":"#2a2a2a","acento":"#ffffff"},"img":"img/EU-074.jpg","foto":{"autor":"Christoph Moning","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/92960346"},"longitud_cm":12,"peso_g":11.8,"canto":{"archivo":"cantos/EU-074.mp3","autor":"Mark Pearse","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/899175","xc":"XC899175"},"huevos_puesta":6}'::jsonb),
  ('EU-075', 'europa', 'rareza', 'Tórtola europea', true, '{"id":"EU-075","set":"europa","nombre":"Tórtola europea","nombre_en":"European Turtle Dove","cientifico":"Streptopelia turtur","rareza":"rareza","rango_citas":106,"citas_ebird_europa":195812,"habitat":["bosque","pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":51,"arte":{"forma":"paloma","cabeza":"#9aa0aa","dorso":"#b8784a","vientre":"#d8bcb0","pico":"#2a2a2a","acento":"#1a1a1a"},"img":"img/EU-075.jpg","foto":{"autor":"Nico","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/641557194"},"longitud_cm":27,"peso_g":144,"canto":{"archivo":"cantos/EU-075.mp3","autor":"Ian Roberts","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1105940","xc":"XC1105940"},"huevos_puesta":2}'::jsonb),
  ('EU-076', 'europa', 'comun', 'Tórtola turca', true, '{"id":"EU-076","set":"europa","nombre":"Tórtola turca","nombre_en":"Eurasian Collared-Dove","cientifico":"Streptopelia decaocto","rareza":"comun","rango_citas":23,"citas_ebird_europa":1774772,"habitat":["pradera"],"regiones":["Europa","Asia"],"envergadura_cm":52,"arte":{"forma":"paloma","cabeza":"#c8b8a8","dorso":"#bca894","vientre":"#dccabc","pico":"#1a1a1a","acento":"#1a1a1a"},"img":"img/EU-076.jpg","foto":{"autor":"Thomas Barbin","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/619005211"},"longitud_cm":32,"peso_g":196,"canto":{"archivo":"cantos/EU-076.mp3","autor":"Filippo Ceccolini","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1078790","xc":"XC1078790"},"silueta":"siluetas/EU-076.png","huevos_puesta":2}'::jsonb),
  ('EU-077', 'europa', 'comun', 'Urraca común', true, '{"id":"EU-077","set":"europa","nombre":"Urraca común","nombre_en":"Eurasian Magpie","cientifico":"Pica pica","rareza":"comun","rango_citas":5,"citas_ebird_europa":3123531,"habitat":["pradera"],"regiones":["Europa","Asia"],"envergadura_cm":56,"arte":{"forma":"cuervo","cabeza":"#121212","dorso":"#141c2a","vientre":"#ffffff","pico":"#121212","acento":"#2a5a7a"},"img":"img/EU-077.jpg","foto":{"autor":"Jason Thompson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/604469290"},"longitud_cm":45,"peso_g":236,"canto":{"archivo":"cantos/EU-077.mp3","autor":"Thierry THOMAS","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1100082","xc":"XC1100082"},"silueta":"siluetas/EU-077.png","huevos_puesta":6}'::jsonb),
  ('EU-078', 'europa', 'comun', 'Vencejo común', true, '{"id":"EU-078","set":"europa","nombre":"Vencejo común","nombre_en":"Common Swift","cientifico":"Apus apus","rareza":"comun","rango_citas":39,"citas_ebird_europa":1068618,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":46,"arte":{"forma":"vencejo","cabeza":"#2a2826","dorso":"#262422","vientre":"#302e2c","pico":"#1a1a1a","acento":"#e8e4dc"},"img":"img/EU-078.jpg","foto":{"autor":"Mathew Robinson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/641865904"},"longitud_cm":16.5,"peso_g":41,"canto":{"archivo":"cantos/EU-078.mp3","autor":"Bregt Desmet","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/994407","xc":"XC994407"},"silueta":"siluetas/EU-078.png","huevos_puesta":2.5}'::jsonb),
  ('EU-079', 'europa', 'nacheira', 'Águila imperial oriental', true, '{"id":"EU-079","set":"europa","nombre":"Águila imperial oriental","nombre_en":"Eastern Imperial Eagle","cientifico":"Aquila heliaca","rareza":"nacheira","rango_citas":148,"citas_ebird_europa":9442,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":200,"arte":{"forma":"rapaz","cabeza":"#d8b884","dorso":"#3a2a1e","vientre":"#3a2a1e","pico":"#3a3a3a","acento":"#ffffff"},"img":"img/EU-079.jpg","foto":{"autor":"Юрий Носков","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/241794066"},"longitud_cm":77.5,"peso_g":3901,"canto":{"archivo":"cantos/EU-079.mp3","autor":"Kucherenko Volodymyr","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/592676","xc":"XC592676"},"silueta":"siluetas/EU-079.png","huevos_puesta":2.5}'::jsonb),
  ('EU-080', 'europa', 'historica', 'Águila perdicera', true, '{"id":"EU-080","set":"europa","nombre":"Águila perdicera","nombre_en":"Bonelli''s Eagle","cientifico":"Aquila fasciata","rareza":"historica","rango_citas":143,"citas_ebird_europa":28554,"habitat":["bosque","pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":160,"arte":{"forma":"rapaz","cabeza":"#5a4434","dorso":"#4a3a2e","vientre":"#f2ece0","pico":"#3a3a3a","acento":"#e8c64a"},"img":"img/EU-080.jpg","foto":{"autor":"Yann Geshors","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/349844888"},"longitud_cm":68.5,"peso_g":2250,"canto":{"archivo":"cantos/EU-080.mp3","autor":"Bo Shunqi 薄顺奇","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/654036","xc":"XC654036"},"silueta":"siluetas/EU-080.png","huevos_puesta":2}'::jsonb),
  ('EU-081', 'europa', 'comun', 'Ánsar común', true, '{"id":"EU-081","set":"europa","nombre":"Ánsar común","nombre_en":"Greylag Goose","cientifico":"Anser anser","rareza":"comun","rango_citas":38,"citas_ebird_europa":1078682,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":164,"arte":{"forma":"pato","cabeza":"#8a7e70","dorso":"#7a6e62","vientre":"#b0a69a","pico":"#f28a3a","acento":"#ffffff"},"img":"img/EU-081.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/605461045"},"longitud_cm":82.5,"peso_g":3578,"canto":{"archivo":"cantos/EU-081.mp3","autor":"Astrid Cervantes","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1076494","xc":"XC1076494"},"silueta":"siluetas/EU-081.png","huevos_puesta":5}'::jsonb),
  ('EU-082', 'europa', 'rareza', 'Abubilla', true, '{"id":"EU-082","set":"europa","nombre":"Abubilla","nombre_en":"Eurasian Hoopoe","cientifico":"Upupa epops","rareza":"rareza","rango_citas":81,"citas_ebird_europa":410720,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":46,"arte":{"forma":"pajaro","cabeza":"#d09c6e","dorso":"#948068","vientre":"#212526","pico":"#2a2a2a","acento":"#e7a875"},"img":"img/EU-082.jpg","foto":{"autor":"Марина Садыкова","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/277848334"},"longitud_cm":27,"peso_g":67,"canto":{"archivo":"cantos/EU-082.mp3","autor":"Clara Rondeau","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/551446","xc":"XC551446"},"silueta":"siluetas/EU-082.png","huevos_puesta":7.5}'::jsonb),
  ('EU-083', 'europa', 'rareza', 'Agachadiza común', true, '{"id":"EU-083","set":"europa","nombre":"Agachadiza común","nombre_en":"Common Snipe","cientifico":"Gallinago gallinago","rareza":"rareza","rango_citas":74,"citas_ebird_europa":547492,"habitat":["humedal"],"regiones":["Europa","Asia","África","Norteamérica"],"envergadura_cm":45,"arte":{"forma":"limicola","cabeza":"#a08361","dorso":"#85745e","vientre":"#7d7d74","pico":"#2a2a2a","acento":"#b99160"},"img":"img/EU-083.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/657474358"},"longitud_cm":26,"peso_g":120,"canto":{"archivo":"cantos/EU-083.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1168495","xc":"XC1168495"},"silueta":"siluetas/EU-083.png","huevos_puesta":4}'::jsonb),
  ('EU-084', 'europa', 'rareza', 'Aguililla calzada', true, '{"id":"EU-084","set":"europa","nombre":"Aguililla calzada","nombre_en":"Booted Eagle","cientifico":"Hieraaetus pennatus","rareza":"rareza","rango_citas":101,"citas_ebird_europa":251300,"habitat":["bosque"],"regiones":["Europa","Asia","África"],"envergadura_cm":120,"arte":{"forma":"rapaz","cabeza":"#6d5c56","dorso":"#cda983","vientre":"#8b6e5c","pico":"#2a2a2a","acento":"#e5af75"},"img":"img/EU-084.jpg","foto":{"autor":"euqirneto","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/369607289"},"longitud_cm":49,"peso_g":975,"canto":{"archivo":"cantos/EU-084.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/414691","xc":"XC414691"},"silueta":"siluetas/EU-084.png","huevos_puesta":2}'::jsonb),
  ('EU-085', 'europa', 'comun', 'Aguilucho lagunero', true, '{"id":"EU-085","set":"europa","nombre":"Aguilucho lagunero","nombre_en":"Western Marsh Harrier","cientifico":"Circus aeruginosus","rareza":"comun","rango_citas":53,"citas_ebird_europa":811601,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":125,"arte":{"forma":"rapaz","cabeza":"#38312d","dorso":"#41322a","vientre":"#674a34","pico":"#2a2a2a","acento":"#bc8040"},"img":"img/EU-085.jpg","foto":{"autor":"bristolian","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/634400935"},"longitud_cm":52,"peso_g":669,"canto":{"archivo":"cantos/EU-085.mp3","autor":"Sergio Mazzotti","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/716131","xc":"XC716131"},"silueta":"siluetas/EU-085.png","huevos_puesta":5.5}'::jsonb),
  ('EU-086', 'europa', 'comun', 'Alondra común', true, '{"id":"EU-086","set":"europa","nombre":"Alondra común","nombre_en":"Eurasian Skylark","cientifico":"Alauda arvensis","rareza":"comun","rango_citas":48,"citas_ebird_europa":919302,"habitat":["pradera"],"regiones":["Europa","Asia","Oceanía"],"envergadura_cm":33,"arte":{"forma":"pajaro","cabeza":"#ae9d87","dorso":"#918677","vientre":"#73795a","pico":"#2a2a2a","acento":"#aa824c"},"img":"img/EU-086.jpg","foto":{"autor":"Frank Sengpiel","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/280442721"},"longitud_cm":18.5,"peso_g":42,"canto":{"archivo":"cantos/EU-086.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1040599","xc":"XC1040599"},"silueta":"siluetas/EU-086.png","huevos_puesta":4}'::jsonb),
  ('EU-087', 'europa', 'nacheira', 'Alondra ricotí', true, '{"id":"EU-087","set":"europa","nombre":"Alondra ricotí","nombre_en":"Dupont''s Lark","cientifico":"Chersophilus duponti","rareza":"nacheira","rango_citas":156,"citas_ebird_europa":2785,"habitat":["pradera"],"regiones":["Europa","África"],"envergadura_cm":29,"arte":{"forma":"pajaro","cabeza":"#5c5555","dorso":"#5a5a60","vientre":"#6f6e73","pico":"#2a2a2a","acento":"#9d8067"},"img":"img/EU-087.jpg","foto":{"autor":"Christoph Moning","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/724032774"},"longitud_cm":18,"peso_g":39,"canto":{"archivo":"cantos/EU-087.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/730403","xc":"XC730403"},"silueta":"siluetas/EU-087.png","huevos_puesta":3.5}'::jsonb),
  ('EU-088', 'europa', 'historica', 'Ampelis europeo', true, '{"id":"EU-088","set":"europa","nombre":"Ampelis europeo","nombre_en":"Bohemian Waxwing","cientifico":"Bombycilla garrulus","rareza":"historica","rango_citas":137,"citas_ebird_europa":48287,"habitat":["bosque"],"regiones":["Europa","Asia","Norteamérica"],"envergadura_cm":34,"arte":{"forma":"pajaro","cabeza":"#6f6268","dorso":"#808190","vientre":"#5c434c","pico":"#2a2a2a","acento":"#7d432c"},"img":"img/EU-088.jpg","foto":{"autor":"Сергей","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/625413930"},"longitud_cm":18,"peso_g":63,"canto":{"archivo":"cantos/EU-088.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1168242","xc":"XC1168242"},"huevos_puesta":5.5}'::jsonb),
  ('EU-089', 'europa', 'comun', 'Andarríos chico', true, '{"id":"EU-089","set":"europa","nombre":"Andarríos chico","nombre_en":"Common Sandpiper","cientifico":"Actitis hypoleucos","rareza":"comun","rango_citas":68,"citas_ebird_europa":589890,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":40,"arte":{"forma":"limicola","cabeza":"#685847","dorso":"#534637","vientre":"#655e53","pico":"#2a2a2a","acento":"#726148"},"img":"img/EU-089.jpg","foto":{"autor":"Anne Thomson","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/492478328"},"longitud_cm":20,"peso_g":50,"canto":{"archivo":"cantos/EU-089.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/989219","xc":"XC989219"},"silueta":"siluetas/EU-089.png","huevos_puesta":4}'::jsonb),
  ('EU-090', 'europa', 'nacheira', 'Arrendajo funesto', true, '{"id":"EU-090","set":"europa","nombre":"Arrendajo funesto","nombre_en":"Siberian Jay","cientifico":"Perisoreus infaustus","rareza":"nacheira","rango_citas":154,"citas_ebird_europa":4610,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":41,"arte":{"forma":"cuervo","cabeza":"#aa9681","dorso":"#8c7967","vientre":"#a28e62","pico":"#2a2a2a","acento":"#ed9b49"},"img":"img/EU-090.jpg","foto":{"autor":"Andrea Battisti","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/762031007"},"longitud_cm":30.5,"peso_g":92,"canto":{"archivo":"cantos/EU-090.mp3","autor":"Teet Sirotkin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1092406","xc":"XC1092406"},"silueta":"siluetas/EU-090.png","huevos_puesta":3.5}'::jsonb),
  ('EU-091', 'europa', 'comun', 'Avefría europea', true, '{"id":"EU-091","set":"europa","nombre":"Avefría europea","nombre_en":"Northern Lapwing","cientifico":"Vanellus vanellus","rareza":"comun","rango_citas":40,"citas_ebird_europa":1034632,"habitat":["pradera","humedal"],"regiones":["Europa","Asia"],"envergadura_cm":85,"arte":{"forma":"limicola","cabeza":"#454453","dorso":"#5a5756","vientre":"#9c9d65","pico":"#2a2a2a","acento":"#8a6a34"},"img":"img/EU-091.jpg","foto":{"autor":"bristolian","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/513027490"},"longitud_cm":29.5,"peso_g":226,"canto":{"archivo":"cantos/EU-091.mp3","autor":"Paul Kelly","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/897849","xc":"XC897849"},"silueta":"siluetas/EU-091.png","huevos_puesta":4}'::jsonb),
  ('EU-092', 'europa', 'comun', 'Avión común', true, '{"id":"EU-092","set":"europa","nombre":"Avión común","nombre_en":"Western House Martin","cientifico":"Delichon urbicum","rareza":"comun","rango_citas":36,"citas_ebird_europa":1109076,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":28,"arte":{"forma":"vencejo","cabeza":"#67676e","dorso":"#7f7869","vientre":"#726b5d","pico":"#2a2a2a","acento":"#776d5d"},"img":"img/EU-092.jpg","foto":{"autor":"Tomáš Marek","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/506241919"},"longitud_cm":12.5,"peso_g":20,"canto":{"archivo":"cantos/EU-092.mp3","autor":"Beatrix Saadi-Varchmin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1175786","xc":"XC1175786"},"huevos_puesta":4}'::jsonb),
  ('EU-093', 'europa', 'rareza', 'Avión zapador', true, '{"id":"EU-093","set":"europa","nombre":"Avión zapador","nombre_en":"Sand Martin","cientifico":"Riparia riparia","rareza":"rareza","rango_citas":83,"citas_ebird_europa":399062,"habitat":["humedal"],"regiones":["Europa","Asia","África","Norteamérica","Sudamérica"],"envergadura_cm":28,"arte":{"forma":"vencejo","cabeza":"#a38d7e","dorso":"#9b826a","vientre":"#6a584b","pico":"#2a2a2a","acento":"#bd9c7c"},"img":"img/EU-093.jpg","foto":{"autor":"Сергей","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/521889390"},"longitud_cm":12,"peso_g":14,"canto":{"archivo":"cantos/EU-093.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/826720","xc":"XC826720"},"silueta":"siluetas/EU-093.png","huevos_puesta":5}'::jsonb),
  ('EU-094', 'europa', 'rareza', 'Avoceta común', true, '{"id":"EU-094","set":"europa","nombre":"Avoceta común","nombre_en":"Pied Avocet","cientifico":"Recurvirostra avosetta","rareza":"rareza","rango_citas":94,"citas_ebird_europa":272439,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":72,"arte":{"forma":"limicola","cabeza":"#8898a0","dorso":"#787e7f","vientre":"#63625d","pico":"#2a2a2a","acento":"#f1d6ad"},"img":"img/EU-094.jpg","foto":{"autor":"Richard Shirky","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/494234403"},"longitud_cm":43.5,"peso_g":256,"canto":{"archivo":"cantos/EU-094.mp3","autor":"Benjamin Drillat","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/269654","xc":"XC269654"},"silueta":"siluetas/EU-094.png","huevos_puesta":3.5}'::jsonb),
  ('EU-095', 'europa', 'nacheira', 'Barnacla cuellirroja', true, '{"id":"EU-095","set":"europa","nombre":"Barnacla cuellirroja","nombre_en":"Red-Breasted Goose","cientifico":"Branta ruficollis","rareza":"nacheira","rango_citas":150,"citas_ebird_europa":9023,"habitat":["pradera","humedal"],"regiones":["Europa","Asia"],"envergadura_cm":125,"arte":{"forma":"pato","cabeza":"#6f3c2b","dorso":"#743923","vientre":"#2c1d17","pico":"#2a2a2a","acento":"#ad4e23"},"img":"img/EU-095.jpg","foto":{"autor":"Christoph Moning","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/94322294"},"longitud_cm":57,"peso_g":1300,"canto":{"archivo":"cantos/EU-095.mp3","autor":"Michel Veldt","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/769281","xc":"XC769281"},"silueta":"siluetas/EU-095.png","huevos_puesta":6.5}'::jsonb),
  ('EU-096', 'europa', 'historica', 'Bigotudo', true, '{"id":"EU-096","set":"europa","nombre":"Bigotudo","nombre_en":"Bearded Reedling","cientifico":"Panurus biarmicus","rareza":"historica","rango_citas":126,"citas_ebird_europa":85521,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":17,"arte":{"forma":"pajaro","cabeza":"#9e7b5c","dorso":"#73451d","vientre":"#6d431b","pico":"#2a2a2a","acento":"#db9a3e"},"img":"img/EU-096.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/455196212"},"longitud_cm":12.5,"peso_g":15,"canto":{"archivo":"cantos/EU-096.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/784490","xc":"XC784490"},"silueta":"siluetas/EU-096.png","huevos_puesta":6}'::jsonb),
  ('EU-097', 'europa', 'historica', 'Buitre negro', true, '{"id":"EU-097","set":"europa","nombre":"Buitre negro","nombre_en":"Cinereous Vulture","cientifico":"Aegypius monachus","rareza":"historica","rango_citas":123,"citas_ebird_europa":94463,"habitat":["bosque","pradera"],"regiones":["Europa","Asia"],"envergadura_cm":270,"arte":{"forma":"buitre","cabeza":"#0c0c13","dorso":"#0c0c11","vientre":"#0b0b10","pico":"#2a2a2a","acento":"#706a73"},"img":"img/EU-097.jpg","foto":{"autor":"Diego González Dopico","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/652946352"},"longitud_cm":105,"peso_g":10000,"canto":{"archivo":"cantos/EU-097.mp3","autor":"Patrik Åberg","licencia":"CC BY-NC-SA 3.0","fuente":"https://xeno-canto.org/148443","xc":"XC148443"},"silueta":"siluetas/EU-097.png","huevos_puesta":1}'::jsonb),
  ('EU-098', 'europa', 'comun', 'Cernícalo vulgar', true, '{"id":"EU-098","set":"europa","nombre":"Cernícalo vulgar","nombre_en":"Eurasian Kestrel","cientifico":"Falco tinnunculus","rareza":"comun","rango_citas":26,"citas_ebird_europa":1540322,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":75,"arte":{"forma":"halcon","cabeza":"#72623f","dorso":"#725f40","vientre":"#836840","pico":"#2a2a2a","acento":"#856330"},"img":"img/EU-098.jpg","foto":{"autor":"Roy Lowry","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/123418248"},"longitud_cm":33.5,"peso_g":269,"canto":{"archivo":"cantos/EU-098.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1055740","xc":"XC1055740"},"silueta":"siluetas/EU-098.png","huevos_puesta":4.5}'::jsonb),
  ('EU-099', 'europa', 'rareza', 'Charrán común', true, '{"id":"EU-099","set":"europa","nombre":"Charrán común","nombre_en":"Common Tern","cientifico":"Sterna hirundo","rareza":"rareza","rango_citas":80,"citas_ebird_europa":413847,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":85,"arte":{"forma":"gaviota","cabeza":"#bba8b7","dorso":"#f9f9fb","vientre":"#c9c6d1","pico":"#2a2a2a","acento":"#ba4a4f"},"img":"img/EU-099.jpg","foto":{"autor":"Carl Linnér","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/652022666"},"longitud_cm":33,"peso_g":130,"canto":{"archivo":"cantos/EU-099.mp3","autor":"Paul Kelly","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/920553","xc":"XC920553"},"silueta":"siluetas/EU-099.png","huevos_puesta":2.5}'::jsonb),
  ('EU-100', 'europa', 'comun', 'Chochín común', true, '{"id":"EU-100","set":"europa","nombre":"Chochín común","nombre_en":"Eurasian Wren","cientifico":"Troglodytes troglodytes","rareza":"comun","rango_citas":14,"citas_ebird_europa":2078251,"habitat":["bosque"],"regiones":["Europa","Asia","Norteamérica"],"envergadura_cm":15,"arte":{"forma":"pajaro","cabeza":"#827b72","dorso":"#957a5c","vientre":"#695943","pico":"#2a2a2a","acento":"#b2865a"},"img":"img/EU-100.jpg","foto":{"autor":"mcfegan_ian","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/67111187"},"longitud_cm":9.5,"peso_g":10,"canto":{"archivo":"cantos/EU-100.mp3","autor":"Adrien Peillon","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1187722","xc":"XC1187722"},"huevos_puesta":6.5}'::jsonb),
  ('EU-101', 'europa', 'historica', 'Chotacabras europeo', true, '{"id":"EU-101","set":"europa","nombre":"Chotacabras europeo","nombre_en":"Eurasian Nightjar","cientifico":"Caprimulgus europaeus","rareza":"historica","rango_citas":138,"citas_ebird_europa":41667,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":57,"arte":{"forma":"vencejo","cabeza":"#958482","dorso":"#a99b9f","vientre":"#93888f","pico":"#2a2a2a","acento":"#8b6854"},"img":"img/EU-101.jpg","foto":{"autor":"Frank Sengpiel","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/46740601"},"longitud_cm":27,"peso_g":75,"canto":{"archivo":"cantos/EU-101.mp3","autor":"Christian Kerihuel","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1133316","xc":"XC1133316"},"silueta":"siluetas/EU-101.png","huevos_puesta":2}'::jsonb),
  ('EU-102', 'europa', 'rareza', 'Chova piquirroja', true, '{"id":"EU-102","set":"europa","nombre":"Chova piquirroja","nombre_en":"Red-Billed Chough","cientifico":"Pyrrhocorax pyrrhocorax","rareza":"rareza","rango_citas":117,"citas_ebird_europa":124603,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":78,"arte":{"forma":"cuervo","cabeza":"#352d38","dorso":"#47424f","vientre":"#2f2930","pico":"#2a2a2a","acento":"#a74740"},"img":"img/EU-102.jpg","foto":{"autor":"Andy Wilson","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/416320589"},"longitud_cm":39.5,"peso_g":350,"canto":{"archivo":"cantos/EU-102.mp3","autor":"Carlo Fracasso","licencia":"CC0","fuente":"https://xeno-canto.org/919339","xc":"XC919339"},"silueta":"siluetas/EU-102.png","huevos_puesta":4}'::jsonb),
  ('EU-103', 'europa', 'historica', 'Cigüeña negra', true, '{"id":"EU-103","set":"europa","nombre":"Cigüeña negra","nombre_en":"Black Stork","cientifico":"Ciconia nigra","rareza":"historica","rango_citas":130,"citas_ebird_europa":79637,"habitat":["bosque","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":190,"arte":{"forma":"garza","cabeza":"#433c37","dorso":"#231e19","vientre":"#5d5144","pico":"#2a2a2a","acento":"#d76f5f"},"img":"img/EU-103.jpg","foto":{"autor":"Jan Ebr & Ivana Ebrová","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/298877856"},"longitud_cm":97.5,"peso_g":3000,"canto":{"archivo":"cantos/EU-103.mp3","autor":"Francesco Sottile","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/980027","xc":"XC980027"},"silueta":"siluetas/EU-103.png","huevos_puesta":4}'::jsonb),
  ('EU-104', 'europa', 'rareza', 'Cigüeñuela común', true, '{"id":"EU-104","set":"europa","nombre":"Cigüeñuela común","nombre_en":"Black-Winged Stilt","cientifico":"Himantopus himantopus","rareza":"rareza","rango_citas":91,"citas_ebird_europa":301467,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":72,"arte":{"forma":"limicola","cabeza":"#867e74","dorso":"#141414","vientre":"#7e4244","pico":"#2a2a2a","acento":"#b8393d"},"img":"img/EU-104.jpg","foto":{"autor":"Matteo Martini","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/634173809"},"longitud_cm":37.5,"peso_g":210,"canto":{"archivo":"cantos/EU-104.mp3","autor":"Dimitri","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1090919","xc":"XC1090919"},"silueta":"siluetas/EU-104.png","huevos_puesta":4}'::jsonb),
  ('EU-105', 'europa', 'rareza', 'Cogujada común', true, '{"id":"EU-105","set":"europa","nombre":"Cogujada común","nombre_en":"Crested Lark","cientifico":"Galerida cristata","rareza":"rareza","rango_citas":76,"citas_ebird_europa":496432,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":32,"arte":{"forma":"pajaro","cabeza":"#8b6b54","dorso":"#ae886d","vientre":"#cca685","pico":"#2a2a2a","acento":"#e1ae71"},"img":"img/EU-105.jpg","foto":{"autor":"Paulo Caseirito","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/496962212"},"longitud_cm":17,"peso_g":46,"canto":{"archivo":"cantos/EU-105.mp3","autor":"Arjun Dutta","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1027431","xc":"XC1027431"},"silueta":"siluetas/EU-105.png","huevos_puesta":4}'::jsonb),
  ('EU-106', 'europa', 'rareza', 'Collalba gris', true, '{"id":"EU-106","set":"europa","nombre":"Collalba gris","nombre_en":"Northern Wheatear","cientifico":"Oenanthe oenanthe","rareza":"rareza","rango_citas":84,"citas_ebird_europa":384418,"habitat":["pradera"],"regiones":["Europa","Asia","África","Norteamérica"],"envergadura_cm":29,"arte":{"forma":"pajaro","cabeza":"#8f9199","dorso":"#7c7b81","vientre":"#978d82","pico":"#2a2a2a","acento":"#fedbab"},"img":"img/EU-106.jpg","foto":{"autor":"A Emmerson","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/747910458"},"longitud_cm":15,"peso_g":24,"canto":{"archivo":"cantos/EU-106.mp3","autor":"Thierry THOMAS","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1004781","xc":"XC1004781"},"silueta":"siluetas/EU-106.png","huevos_puesta":5.5}'::jsonb),
  ('EU-107', 'europa', 'comun', 'Cormorán grande', true, '{"id":"EU-107","set":"europa","nombre":"Cormorán grande","nombre_en":"Great Cormorant","cientifico":"Phalacrocorax carbo","rareza":"comun","rango_citas":17,"citas_ebird_europa":1966688,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica"],"envergadura_cm":140,"arte":{"forma":"pato","cabeza":"#514e49","dorso":"#25272a","vientre":"#0f131c","pico":"#2a2a2a","acento":"#618092"},"img":"img/EU-107.jpg","foto":{"autor":"Gabriele Vaudano","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/604875206"},"longitud_cm":90,"peso_g":2423,"canto":{"archivo":"cantos/EU-107.mp3","autor":"Sonothèque ADVL","licencia":"CC0","fuente":"https://xeno-canto.org/1059525","xc":"XC1059525"},"huevos_puesta":3.5}'::jsonb),
  ('EU-108', 'europa', 'comun', 'Cuervo grande', true, '{"id":"EU-108","set":"europa","nombre":"Cuervo grande","nombre_en":"Common Raven","cientifico":"Corvus corax","rareza":"comun","rango_citas":50,"citas_ebird_europa":887171,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África","Norteamérica"],"envergadura_cm":130,"arte":{"forma":"cuervo","cabeza":"#20242d","dorso":"#4d4a4e","vientre":"#867770","pico":"#2a2a2a","acento":"#a38678"},"img":"img/EU-108.jpg","foto":{"autor":"vyatka","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/131951903"},"longitud_cm":64,"peso_g":1319,"canto":{"archivo":"cantos/EU-108.mp3","autor":"Miika Silfverberg","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1027616","xc":"XC1027616"},"huevos_puesta":5}'::jsonb),
  ('EU-109', 'europa', 'comun', 'Curruca cabecinegra', true, '{"id":"EU-109","set":"europa","nombre":"Curruca cabecinegra","nombre_en":"Sardinian Warbler","cientifico":"Curruca melanocephala","rareza":"comun","rango_citas":56,"citas_ebird_europa":763180,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":17,"arte":{"forma":"pajaro","cabeza":"#2e2a27","dorso":"#979593","vientre":"#7c746a","pico":"#2a2a2a","acento":"#c99b7b"},"img":"img/EU-109.jpg","foto":{"autor":"Matthieu Gauvain","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/267836699"},"longitud_cm":13.5,"peso_g":12,"canto":{"archivo":"cantos/EU-109.mp3","autor":"Pablo Guillemaud","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1141676","xc":"XC1141676"},"silueta":"siluetas/EU-109.png","huevos_puesta":4}'::jsonb),
  ('EU-110', 'europa', 'comun', 'Curruca capirotada', true, '{"id":"EU-110","set":"europa","nombre":"Curruca capirotada","nombre_en":"Eurasian Blackcap","cientifico":"Sylvia atricapilla","rareza":"comun","rango_citas":24,"citas_ebird_europa":1689242,"habitat":["bosque"],"regiones":["Europa","Asia","África"],"envergadura_cm":22,"arte":{"forma":"pajaro","cabeza":"#6e6557","dorso":"#967f62","vientre":"#7a664f","pico":"#2a2a2a","acento":"#ae936c"},"img":"img/EU-110.jpg","foto":{"autor":"Alexis Lours","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/483153909"},"longitud_cm":13,"peso_g":19.2,"canto":{"archivo":"cantos/EU-110.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/996541","xc":"XC996541"},"silueta":"siluetas/EU-110.png","huevos_puesta":5}'::jsonb),
  ('EU-111', 'europa', 'rareza', 'Cárabo común', true, '{"id":"EU-111","set":"europa","nombre":"Cárabo común","nombre_en":"Tawny Owl","cientifico":"Strix aluco","rareza":"rareza","rango_citas":115,"citas_ebird_europa":154180,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":95,"arte":{"forma":"buho","cabeza":"#6d636f","dorso":"#413840","vientre":"#221e1e","pico":"#2a2a2a","acento":"#998eb0"},"img":"img/EU-111.jpg","foto":{"autor":"A Emmerson","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/94854132"},"longitud_cm":38,"peso_g":574,"canto":{"archivo":"cantos/EU-111.mp3","autor":"Xavier Riera","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1072943","xc":"XC1072943"},"silueta":"siluetas/EU-111.png","huevos_puesta":3.5}'::jsonb),
  ('EU-112', 'europa', 'rareza', 'Eider común', true, '{"id":"EU-112","set":"europa","nombre":"Eider común","nombre_en":"Common Eider","cientifico":"Somateria mollissima","rareza":"rareza","rango_citas":98,"citas_ebird_europa":262727,"habitat":["humedal"],"regiones":["Europa","Norteamérica"],"envergadura_cm":95,"arte":{"forma":"pato","cabeza":"#4a423b","dorso":"#e6efe7","vientre":"#41434a","pico":"#2a2a2a","acento":"#6b593a"},"img":"img/EU-112.jpg","foto":{"autor":"Charlie Farrell","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/133681366"},"longitud_cm":60.5,"peso_g":2218,"canto":{"archivo":"cantos/EU-112.mp3","autor":"Lars Edenius","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/549046","xc":"XC549046"},"silueta":"siluetas/EU-112.png","huevos_puesta":5}'::jsonb),
  ('EU-113', 'europa', 'rareza', 'Espátula común', true, '{"id":"EU-113","set":"europa","nombre":"Espátula común","nombre_en":"Eurasian Spoonbill","cientifico":"Platalea leucorodia","rareza":"rareza","rango_citas":99,"citas_ebird_europa":256371,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":125,"arte":{"forma":"garza","cabeza":"#b6a27b","dorso":"#8e7e65","vientre":"#c5b89e","pico":"#2a2a2a","acento":"#936f46"},"img":"img/EU-113.jpg","foto":{"autor":"Alexis Lours","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/192761722"},"longitud_cm":85,"peso_g":1868,"canto":{"archivo":"cantos/EU-113.mp3","autor":"Tristan Guillebot de Nerville","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/596491","xc":"XC596491"},"silueta":"siluetas/EU-113.png","huevos_puesta":3.5}'::jsonb),
  ('EU-114', 'europa', 'comun', 'Estornino negro', true, '{"id":"EU-114","set":"europa","nombre":"Estornino negro","nombre_en":"Spotless Starling","cientifico":"Sturnus unicolor","rareza":"comun","rango_citas":47,"citas_ebird_europa":920912,"habitat":["pradera"],"regiones":["Europa","África"],"envergadura_cm":40,"arte":{"forma":"pajaro","cabeza":"#756769","dorso":"#30272d","vientre":"#926a53","pico":"#2a2a2a","acento":"#a87855"},"img":"img/EU-114.jpg","foto":{"autor":"euqirneto","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/198067753"},"longitud_cm":22,"peso_g":94,"canto":{"archivo":"cantos/EU-114.mp3","autor":"Nelson Conceição","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1063784","xc":"XC1063784"},"silueta":"siluetas/EU-114.png","huevos_puesta":4.5}'::jsonb),
  ('EU-115', 'europa', 'nacheira', 'Estornino rosado', true, '{"id":"EU-115","set":"europa","nombre":"Estornino rosado","nombre_en":"Rosy Starling","cientifico":"Pastor roseus","rareza":"nacheira","rango_citas":152,"citas_ebird_europa":6364,"habitat":["pradera"],"regiones":["Europa","Asia"],"envergadura_cm":39,"arte":{"forma":"pajaro","cabeza":"#0e1720","dorso":"#616169","vientre":"#48413e","pico":"#2a2a2a","acento":"#305175"},"img":"img/EU-115.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/280008953"},"longitud_cm":21.5,"peso_g":80,"canto":{"archivo":"cantos/EU-115.mp3","autor":"Dimitri","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/417464","xc":"XC417464"},"silueta":"siluetas/EU-115.png","huevos_puesta":4.5}'::jsonb),
  ('EU-116', 'europa', 'comun', 'Focha común', true, '{"id":"EU-116","set":"europa","nombre":"Focha común","nombre_en":"Eurasian Coot","cientifico":"Fulica atra","rareza":"comun","rango_citas":25,"citas_ebird_europa":1542648,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":75,"arte":{"forma":"rascon","cabeza":"#1b1b1e","dorso":"#45454a","vientre":"#403f43","pico":"#2a2a2a","acento":"#c8b3af"},"img":"img/EU-116.jpg","foto":{"autor":"Radu Teodoreanu","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/608623225"},"longitud_cm":37,"peso_g":777,"canto":{"archivo":"cantos/EU-116.mp3","autor":"Olivier SWIFT","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1082830","xc":"XC1082830"},"silueta":"siluetas/EU-116.png","huevos_puesta":8}'::jsonb),
  ('EU-117', 'europa', 'historica', 'Frailecillo atlántico', true, '{"id":"EU-117","set":"europa","nombre":"Frailecillo atlántico","nombre_en":"Atlantic Puffin","cientifico":"Fratercula arctica","rareza":"historica","rango_citas":136,"citas_ebird_europa":51397,"habitat":["humedal"],"regiones":["Europa","Norteamérica"],"envergadura_cm":55,"arte":{"forma":"pato","cabeza":"#43372f","dorso":"#61524d","vientre":"#a97c6f","pico":"#2a2a2a","acento":"#e94e02"},"img":"img/EU-117.jpg","foto":{"autor":"Sebastián Lescano","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/309355083"},"longitud_cm":27.5,"peso_g":472,"canto":{"archivo":"cantos/EU-117.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/432782","xc":"XC432782"},"silueta":"siluetas/EU-117.png","huevos_puesta":1}'::jsonb),
  ('EU-118', 'europa', 'comun', 'Garceta común', true, '{"id":"EU-118","set":"europa","nombre":"Garceta común","nombre_en":"Little Egret","cientifico":"Egretta garzetta","rareza":"comun","rango_citas":41,"citas_ebird_europa":1028889,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica"],"envergadura_cm":95,"arte":{"forma":"garza","cabeza":"#ada9a2","dorso":"#b9b6aa","vientre":"#d6d4c5","pico":"#2a2a2a","acento":"#b8985f"},"img":"img/EU-118.jpg","foto":{"autor":"José Antonio León Mangado","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/521232556"},"longitud_cm":60,"peso_g":555,"canto":{"archivo":"cantos/EU-118.mp3","autor":"Steven Heywood","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1151618","xc":"XC1151618"},"silueta":"siluetas/EU-118.png","huevos_puesta":4}'::jsonb),
  ('EU-119', 'europa', 'comun', 'Garceta grande', true, '{"id":"EU-119","set":"europa","nombre":"Garceta grande","nombre_en":"Great Egret","cientifico":"Ardea alba","rareza":"comun","rango_citas":70,"citas_ebird_europa":586146,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":155,"arte":{"forma":"garza","cabeza":"#444a46","dorso":"#4e5656","vientre":"#717370","pico":"#2a2a2a","acento":"#435262"},"img":"img/EU-119.jpg","foto":{"autor":"Paolo Zucca","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/144684985"},"longitud_cm":93.5,"peso_g":1030,"canto":{"archivo":"cantos/EU-119.mp3","autor":"Erik Hansson","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1045560","xc":"XC1045560"},"silueta":"siluetas/EU-119.png","huevos_puesta":4}'::jsonb),
  ('EU-120', 'europa', 'rareza', 'Garcilla bueyera', true, '{"id":"EU-120","set":"europa","nombre":"Garcilla bueyera","nombre_en":"Western Cattle Egret","cientifico":"Bubulcus ibis","rareza":"rareza","rango_citas":87,"citas_ebird_europa":368706,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":90,"arte":{"forma":"garza","cabeza":"#646b66","dorso":"#c6cbc7","vientre":"#515c56","pico":"#2a2a2a","acento":"#daa593"},"img":"img/EU-120.jpg","foto":{"autor":"gianluigi","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/122721338"},"longitud_cm":50.5,"peso_g":372,"canto":{"archivo":"cantos/EU-120.mp3","autor":"Paul Coiffard","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1172446","xc":"XC1172446"},"silueta":"siluetas/EU-120.png","huevos_puesta":4.5}'::jsonb),
  ('EU-121', 'europa', 'comun', 'Gaviota argéntea', true, '{"id":"EU-121","set":"europa","nombre":"Gaviota argéntea","nombre_en":"Herring Gull","cientifico":"Larus argentatus","rareza":"comun","rango_citas":27,"citas_ebird_europa":1523096,"habitat":["humedal"],"regiones":["Europa","Asia","Norteamérica"],"envergadura_cm":140,"arte":{"forma":"gaviota","cabeza":"#d6d9d4","dorso":"#6a593e","vientre":"#6d684b","pico":"#2a2a2a","acento":"#a26138"},"img":"img/EU-121.jpg","foto":{"autor":"Africa Gomez","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/288451637"},"longitud_cm":61,"peso_g":1149,"canto":{"archivo":"cantos/EU-121.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1042735","xc":"XC1042735"},"huevos_puesta":3}'::jsonb),
  ('EU-122', 'europa', 'nacheira', 'Gaviota marfil', true, '{"id":"EU-122","set":"europa","nombre":"Gaviota marfil","nombre_en":"Ivory Gull","cientifico":"Pagophila eburnea","rareza":"nacheira","rango_citas":158,"citas_ebird_europa":1407,"habitat":["humedal"],"regiones":["Europa","Asia","Norteamérica"],"envergadura_cm":112,"arte":{"forma":"gaviota","cabeza":"#abadcb","dorso":"#c1c4e5","vientre":"#5a575e","pico":"#2a2a2a","acento":"#bbbfe4"},"img":"img/EU-122.jpg","foto":{"autor":"Adam Z. Lendvai","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/291030971"},"longitud_cm":41.5,"peso_g":617,"canto":{"archivo":"cantos/EU-122.mp3","autor":"Stein Ø. Nilsen","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/930192","xc":"XC930192"},"silueta":"siluetas/EU-122.png","huevos_puesta":1.5}'::jsonb),
  ('EU-123', 'europa', 'comun', 'Gaviota patiamarilla', true, '{"id":"EU-123","set":"europa","nombre":"Gaviota patiamarilla","nombre_en":"Yellow-Legged Gull","cientifico":"Larus michahellis","rareza":"comun","rango_citas":43,"citas_ebird_europa":996667,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":140,"arte":{"forma":"gaviota","cabeza":"#bfc0c6","dorso":"#898d9a","vientre":"#6a5e5a","pico":"#2a2a2a","acento":"#94977c"},"img":"img/EU-123.jpg","foto":{"autor":"Kevin Achtmeyer","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/637634715"},"longitud_cm":63,"peso_g":1275,"canto":{"archivo":"cantos/EU-123.mp3","autor":"Dimitri","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/983106","xc":"XC983106"},"silueta":"siluetas/EU-123.png","huevos_puesta":3}'::jsonb),
  ('EU-124', 'europa', 'comun', 'Golondrina común', true, '{"id":"EU-124","set":"europa","nombre":"Golondrina común","nombre_en":"Barn Swallow","cientifico":"Hirundo rustica","rareza":"comun","rango_citas":19,"citas_ebird_europa":1952493,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África","Norteamérica","Sudamérica"],"envergadura_cm":33,"arte":{"forma":"vencejo","cabeza":"#4a5161","dorso":"#887e72","vientre":"#2f251f","pico":"#2a2a2a","acento":"#9b6d31"},"img":"img/EU-124.jpg","foto":{"autor":"Gabi Rusu","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/266866464"},"longitud_cm":18,"peso_g":19,"canto":{"archivo":"cantos/EU-124.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/988212","xc":"XC988212"},"silueta":"siluetas/EU-124.png","huevos_puesta":4.5}'::jsonb),
  ('EU-125', 'europa', 'comun', 'Grajilla occidental', true, '{"id":"EU-125","set":"europa","nombre":"Grajilla occidental","nombre_en":"Eurasian Jackdaw","cientifico":"Coloeus monedula","rareza":"comun","rango_citas":20,"citas_ebird_europa":1872385,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":70,"arte":{"forma":"cuervo","cabeza":"#404141","dorso":"#181819","vientre":"#1c1c1d","pico":"#2a2a2a","acento":"#546d81"},"img":"img/EU-125.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/265012224"},"longitud_cm":33.5,"peso_g":243,"canto":{"archivo":"cantos/EU-125.mp3","autor":"Thierry THOMAS","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1075128","xc":"XC1075128"},"silueta":"siluetas/EU-125.png","huevos_puesta":5}'::jsonb),
  ('EU-126', 'europa', 'rareza', 'Grulla común', true, '{"id":"EU-126","set":"europa","nombre":"Grulla común","nombre_en":"Common Crane","cientifico":"Grus grus","rareza":"rareza","rango_citas":102,"citas_ebird_europa":249036,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":220,"arte":{"forma":"garza","cabeza":"#222025","dorso":"#242124","vientre":"#171718","pico":"#2a2a2a","acento":"#745e50"},"img":"img/EU-126.jpg","foto":{"autor":"Jakob Horz","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/411369320"},"longitud_cm":115,"peso_g":6055,"canto":{"archivo":"cantos/EU-126.mp3","autor":"Lennart Jeppsson","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/895038","xc":"XC895038"},"silueta":"siluetas/EU-126.png","huevos_puesta":2}'::jsonb),
  ('EU-127', 'europa', 'rareza', 'Halcón peregrino', true, '{"id":"EU-127","set":"europa","nombre":"Halcón peregrino","nombre_en":"Peregrine Falcon","cientifico":"Falco peregrinus","rareza":"rareza","rango_citas":103,"citas_ebird_europa":231564,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":100,"arte":{"forma":"halcon","cabeza":"#685c51","dorso":"#766a5d","vientre":"#786c62","pico":"#2a2a2a","acento":"#895e2f"},"img":"img/EU-127.jpg","foto":{"autor":"Tristan Smith","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/543461473"},"longitud_cm":42,"peso_g":1121,"canto":{"archivo":"cantos/EU-127.mp3","autor":"Gil Lissens","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/985566","xc":"XC985566"},"silueta":"siluetas/EU-127.png","huevos_puesta":3.5}'::jsonb),
  ('EU-128', 'europa', 'rareza', 'Herrerillo capuchino', true, '{"id":"EU-128","set":"europa","nombre":"Herrerillo capuchino","nombre_en":"European Crested Tit","cientifico":"Lophophanes cristatus","rareza":"rareza","rango_citas":96,"citas_ebird_europa":270477,"habitat":["bosque"],"regiones":["Europa"],"envergadura_cm":19,"arte":{"forma":"pajaro","cabeza":"#68584b","dorso":"#847674","vientre":"#88786b","pico":"#2a2a2a","acento":"#b89268"},"img":"img/EU-128.jpg","foto":{"autor":"Paulo Caseirito","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/587487408"},"longitud_cm":11.5,"peso_g":11.5,"canto":{"archivo":"cantos/EU-128.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1070802","xc":"XC1070802"},"huevos_puesta":6.5}'::jsonb),
  ('EU-129', 'europa', 'comun', 'Herrerillo común', true, '{"id":"EU-129","set":"europa","nombre":"Herrerillo común","nombre_en":"Eurasian Blue Tit","cientifico":"Cyanistes caeruleus","rareza":"comun","rango_citas":7,"citas_ebird_europa":3026384,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":19,"arte":{"forma":"pajaro","cabeza":"#b7b8d3","dorso":"#baada6","vientre":"#c2b3b7","pico":"#2a2a2a","acento":"#7181b9"},"img":"img/EU-129.jpg","foto":{"autor":"Markus Döring","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/123017622"},"longitud_cm":11.5,"peso_g":11.5,"canto":{"archivo":"cantos/EU-129.mp3","autor":"Susanne Kuijpers","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1089531","xc":"XC1089531"},"silueta":"siluetas/EU-129.png","huevos_puesta":11}'::jsonb),
  ('EU-130', 'europa', 'comun', 'Lavandera cascadeña', true, '{"id":"EU-130","set":"europa","nombre":"Lavandera cascadeña","nombre_en":"Grey Wagtail","cientifico":"Motacilla cinerea","rareza":"comun","rango_citas":64,"citas_ebird_europa":620216,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":26,"arte":{"forma":"pajaro","cabeza":"#858276","dorso":"#b19930","vientre":"#a88826","pico":"#2a2a2a","acento":"#d2b104"},"img":"img/EU-130.jpg","foto":{"autor":"Paul Lewis","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/67621678"},"longitud_cm":18.5,"peso_g":18.1,"canto":{"archivo":"cantos/EU-130.mp3","autor":"Georg Amann","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/708141","xc":"XC708141"},"silueta":"siluetas/EU-130.png","huevos_puesta":5}'::jsonb),
  ('EU-131', 'europa', 'historica', 'Lechuza común', true, '{"id":"EU-131","set":"europa","nombre":"Lechuza común","nombre_en":"Western Barn Owl","cientifico":"Tyto alba","rareza":"historica","rango_citas":129,"citas_ebird_europa":83228,"habitat":["pradera"],"regiones":["Europa","Asia","África","Norteamérica"],"envergadura_cm":90,"arte":{"forma":"buho","cabeza":"#abaeac","dorso":"#b1b5b3","vientre":"#919d9f","pico":"#2a2a2a","acento":"#a9bfd8"},"img":"img/EU-131.jpg","foto":{"autor":"Morgan Caygill","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/701583439"},"longitud_cm":34,"peso_g":395,"canto":{"archivo":"cantos/EU-131.mp3","autor":"Bruno Jonge Poerink","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1086470","xc":"XC1086470"},"silueta":"siluetas/EU-131.png","huevos_puesta":5.5}'::jsonb),
  ('EU-132', 'europa', 'comun', 'Lúgano', true, '{"id":"EU-132","set":"europa","nombre":"Lúgano","nombre_en":"Eurasian Siskin","cientifico":"Spinus spinus","rareza":"comun","rango_citas":72,"citas_ebird_europa":576830,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":22,"arte":{"forma":"pajaro","cabeza":"#856c38","dorso":"#89763e","vientre":"#65613c","pico":"#2a2a2a","acento":"#f8d444"},"img":"img/EU-132.jpg","foto":{"autor":"Pål A. Olsvik","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/293416505"},"longitud_cm":12,"peso_g":14.2,"canto":{"archivo":"cantos/EU-132.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1168263","xc":"XC1168263"},"silueta":"siluetas/EU-132.png","huevos_puesta":4}'::jsonb),
  ('EU-133', 'europa', 'historica', 'Malvasía cabeciblanca', true, '{"id":"EU-133","set":"europa","nombre":"Malvasía cabeciblanca","nombre_en":"White-Headed Duck","cientifico":"Oxyura leucocephala","rareza":"historica","rango_citas":141,"citas_ebird_europa":32659,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":66,"arte":{"forma":"pato","cabeza":"#393c4a","dorso":"#302922","vientre":"#1f1411","pico":"#2a2a2a","acento":"#a3644a"},"img":"img/EU-133.jpg","foto":{"autor":"Jan Ebr & Ivana Ebrová","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/121339375"},"longitud_cm":45.5,"peso_g":837,"canto":{"archivo":"cantos/EU-133.mp3","autor":"João Ferreira Tomás","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1105811","xc":"XC1105811"},"silueta":"siluetas/EU-133.png","huevos_puesta":5.5}'::jsonb),
  ('EU-134', 'europa', 'rareza', 'Milano negro', true, '{"id":"EU-134","set":"europa","nombre":"Milano negro","nombre_en":"Black Kite","cientifico":"Milvus migrans","rareza":"rareza","rango_citas":78,"citas_ebird_europa":425255,"habitat":["bosque","humedal"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":150,"arte":{"forma":"rapaz","cabeza":"#6b5658","dorso":"#80645f","vientre":"#624e4e","pico":"#2a2a2a","acento":"#e3b39d"},"img":"img/EU-134.jpg","foto":{"autor":"Christophe Boebion","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/657212510"},"longitud_cm":57.5,"peso_g":850,"canto":{"archivo":"cantos/EU-134.mp3","autor":"Charlie Bodin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/543648","xc":"XC543648"},"silueta":"siluetas/EU-134.png","huevos_puesta":2.5}'::jsonb),
  ('EU-135', 'europa', 'rareza', 'Morito común', true, '{"id":"EU-135","set":"europa","nombre":"Morito común","nombre_en":"Glossy Ibis","cientifico":"Plegadis falcinellus","rareza":"rareza","rango_citas":110,"citas_ebird_europa":174557,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":95,"arte":{"forma":"garza","cabeza":"#334b56","dorso":"#182a34","vientre":"#46565d","pico":"#2a2a2a","acento":"#5481a4"},"img":"img/EU-135.jpg","foto":{"autor":"Alexander Naumov","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/754857541"},"longitud_cm":60,"peso_g":663,"canto":{"archivo":"cantos/EU-135.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/800221","xc":"XC800221"},"silueta":"siluetas/EU-135.png","huevos_puesta":4}'::jsonb),
  ('EU-136', 'europa', 'comun', 'Ostrero euroasiático', true, '{"id":"EU-136","set":"europa","nombre":"Ostrero euroasiático","nombre_en":"Eurasian Oystercatcher","cientifico":"Haematopus ostralegus","rareza":"comun","rango_citas":57,"citas_ebird_europa":753620,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":83,"arte":{"forma":"limicola","cabeza":"#4d413b","dorso":"#25211e","vientre":"#413932","pico":"#2a2a2a","acento":"#922a13"},"img":"img/EU-136.jpg","foto":{"autor":"Константин Селивёрстов","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/274879938"},"longitud_cm":42.5,"peso_g":510,"canto":{"archivo":"cantos/EU-136.mp3","autor":"Paul Kelly","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1014178","xc":"XC1014178"},"silueta":"siluetas/EU-136.png","huevos_puesta":3}'::jsonb),
  ('EU-137', 'europa', 'comun', 'Paloma torcaz', true, '{"id":"EU-137","set":"europa","nombre":"Paloma torcaz","nombre_en":"Common Wood-Pigeon","cientifico":"Columba palumbus","rareza":"comun","rango_citas":2,"citas_ebird_europa":3837478,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":75,"arte":{"forma":"paloma","cabeza":"#818182","dorso":"#ab9d91","vientre":"#928272","pico":"#2a2a2a","acento":"#96755b"},"img":"img/EU-137.jpg","foto":{"autor":"Roy Lowry","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/124521067"},"longitud_cm":41,"peso_g":497,"canto":{"archivo":"cantos/EU-137.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1101528","xc":"XC1101528"},"silueta":"siluetas/EU-137.png","huevos_puesta":1.5}'::jsonb),
  ('EU-138', 'europa', 'comun', 'Pardillo común', true, '{"id":"EU-138","set":"europa","nombre":"Pardillo común","nombre_en":"Eurasian Linnet","cientifico":"Linaria cannabina","rareza":"comun","rango_citas":35,"citas_ebird_europa":1150635,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":24,"arte":{"forma":"pajaro","cabeza":"#ac9e9a","dorso":"#927b72","vientre":"#5e5d64","pico":"#2a2a2a","acento":"#a07056"},"img":"img/EU-138.jpg","foto":{"autor":"vyatka","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/490174780"},"longitud_cm":13.5,"peso_g":19.6,"canto":{"archivo":"cantos/EU-138.mp3","autor":"Frank X. Moffatt","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1145434","xc":"XC1145434"},"silueta":"siluetas/EU-138.png","huevos_puesta":5}'::jsonb),
  ('EU-139', 'europa', 'comun', 'Pato cuchara', true, '{"id":"EU-139","set":"europa","nombre":"Pato cuchara","nombre_en":"Northern Shoveler","cientifico":"Spatula clypeata","rareza":"comun","rango_citas":59,"citas_ebird_europa":710845,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica"],"envergadura_cm":77,"arte":{"forma":"pato","cabeza":"#394a3e","dorso":"#806047","vientre":"#614127","pico":"#2a2a2a","acento":"#b57134"},"img":"img/EU-139.jpg","foto":{"autor":"Jon J. Laysell","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/384964730"},"longitud_cm":48,"peso_g":692,"canto":{"archivo":"cantos/EU-139.mp3","autor":"David Farrow","licencia":"CC BY-NC-SA 3.0","fuente":"https://xeno-canto.org/37573","xc":"XC37573"},"silueta":"siluetas/EU-139.png","huevos_puesta":10}'::jsonb),
  ('EU-140', 'europa', 'comun', 'Pico picapinos', true, '{"id":"EU-140","set":"europa","nombre":"Pico picapinos","nombre_en":"Great Spotted Woodpecker","cientifico":"Dendrocopos major","rareza":"comun","rango_citas":29,"citas_ebird_europa":1368553,"habitat":["bosque"],"regiones":["Europa","Asia","África"],"envergadura_cm":40,"arte":{"forma":"pico","cabeza":"#7cacc5","dorso":"#8fafc1","vientre":"#400f21","pico":"#2a2a2a","acento":"#890c2b"},"img":"img/EU-140.jpg","foto":{"autor":"Robert Kampf","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/606492390"},"longitud_cm":22.5,"peso_g":75,"canto":{"archivo":"cantos/EU-140.mp3","autor":"Théo Treels","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1095853","xc":"XC1095853"},"silueta":"siluetas/EU-140.png","huevos_puesta":5.5}'::jsonb),
  ('EU-141', 'europa', 'rareza', 'Pigargo europeo', true, '{"id":"EU-141","set":"europa","nombre":"Pigargo europeo","nombre_en":"White-Tailed Eagle","cientifico":"Haliaeetus albicilla","rareza":"rareza","rango_citas":109,"citas_ebird_europa":179362,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":220,"arte":{"forma":"rapaz","cabeza":"#6e6257","dorso":"#8c7765","vientre":"#383734","pico":"#2a2a2a","acento":"#b59271"},"img":"img/EU-141.jpg","foto":{"autor":"Benjamin Schedl","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/613687921"},"longitud_cm":80,"peso_g":5572,"canto":{"archivo":"cantos/EU-141.mp3","autor":"Romuald Mikusek","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1192205","xc":"XC1192205"},"silueta":"siluetas/EU-141.png","huevos_puesta":2}'::jsonb),
  ('EU-142', 'europa', 'comun', 'Porrón moñudo', true, '{"id":"EU-142","set":"europa","nombre":"Porrón moñudo","nombre_en":"Tufted Duck","cientifico":"Aythya fuligula","rareza":"comun","rango_citas":49,"citas_ebird_europa":915420,"habitat":["humedal"],"regiones":["Europa","Asia","Norteamérica"],"envergadura_cm":70,"arte":{"forma":"pato","cabeza":"#121014","dorso":"#262222","vientre":"#191717","pico":"#2a2a2a","acento":"#768193"},"img":"img/EU-142.jpg","foto":{"autor":"Sameer Shaik","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/303429513"},"longitud_cm":43.5,"peso_g":813,"canto":{"archivo":"cantos/EU-142.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1167536","xc":"XC1167536"},"silueta":"siluetas/EU-142.png","huevos_puesta":9.5}'::jsonb),
  ('EU-143', 'europa', 'historica', 'Quebrantahuesos', true, '{"id":"EU-143","set":"europa","nombre":"Quebrantahuesos","nombre_en":"Bearded Vulture","cientifico":"Gypaetus barbatus","rareza":"historica","rango_citas":145,"citas_ebird_europa":20546,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":270,"arte":{"forma":"buitre","cabeza":"#897a65","dorso":"#7f6d57","vientre":"#756754","pico":"#2a2a2a","acento":"#bf975a"},"img":"img/EU-143.jpg","foto":{"autor":"Susan Murphy","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/294058273"},"longitud_cm":107.5,"peso_g":5600,"canto":{"archivo":"cantos/EU-143.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/569323","xc":"XC569323"},"silueta":"siluetas/EU-143.png","huevos_puesta":1.5}'::jsonb),
  ('EU-144', 'europa', 'rareza', 'Rabilargo ibérico', true, '{"id":"EU-144","set":"europa","nombre":"Rabilargo ibérico","nombre_en":"Iberian Magpie","cientifico":"Cyanopica cooki","rareza":"rareza","rango_citas":108,"citas_ebird_europa":179719,"habitat":["bosque"],"regiones":["Europa"],"envergadura_cm":40,"arte":{"forma":"cuervo","cabeza":"#716b70","dorso":"#5f595b","vientre":"#4b413b","pico":"#2a2a2a","acento":"#a68f7e"},"img":"img/EU-144.jpg","foto":{"autor":"euqirneto","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/705982247"},"longitud_cm":34.5,"peso_g":76,"canto":{"archivo":"cantos/EU-144.mp3","autor":"José Carlos Sires","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/293923","xc":"XC293923"},"silueta":"siluetas/EU-144.png","huevos_puesta":6}'::jsonb),
  ('EU-145', 'europa', 'rareza', 'Reyezuelo listado', true, '{"id":"EU-145","set":"europa","nombre":"Reyezuelo listado","nombre_en":"Common Firecrest","cientifico":"Regulus ignicapilla","rareza":"rareza","rango_citas":86,"citas_ebird_europa":371994,"habitat":["bosque"],"regiones":["Europa"],"envergadura_cm":15,"arte":{"forma":"pajaro","cabeza":"#96887b","dorso":"#70716f","vientre":"#55543d","pico":"#2a2a2a","acento":"#ae8403"},"img":"img/EU-145.jpg","foto":{"autor":"Robert Kampf","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/680840254"},"longitud_cm":9,"peso_g":5.3,"canto":{"archivo":"cantos/EU-145.mp3","autor":"Rafael Costas","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1144809","xc":"XC1144809"},"silueta":"siluetas/EU-145.png","huevos_puesta":8.8}'::jsonb),
  ('EU-146', 'europa', 'historica', 'Roquero solitario', true, '{"id":"EU-146","set":"europa","nombre":"Roquero solitario","nombre_en":"Blue Rock-Thrush","cientifico":"Monticola solitarius","rareza":"historica","rango_citas":125,"citas_ebird_europa":85725,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":36,"arte":{"forma":"pajaro","cabeza":"#52504a","dorso":"#524f4a","vientre":"#403528","pico":"#2a2a2a","acento":"#78532d"},"img":"img/EU-146.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/277731160"},"longitud_cm":20,"peso_g":58,"canto":{"archivo":"cantos/EU-146.mp3","autor":"Charlie Bodin","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/554170","xc":"XC554170"},"silueta":"siluetas/EU-146.png","huevos_puesta":4.5}'::jsonb),
  ('EU-147', 'europa', 'comun', 'Tarabilla europea', true, '{"id":"EU-147","set":"europa","nombre":"Tarabilla europea","nombre_en":"European Stonechat","cientifico":"Saxicola rubicola","rareza":"comun","rango_citas":44,"citas_ebird_europa":986685,"habitat":["pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":20,"arte":{"forma":"pajaro","cabeza":"#67573f","dorso":"#786343","vientre":"#4b4138","pico":"#2a2a2a","acento":"#dd9956"},"img":"img/EU-147.jpg","foto":{"autor":"Susanne Vogel","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/265326749"},"longitud_cm":12.5,"peso_g":14.8,"canto":{"archivo":"cantos/EU-147.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/989524","xc":"XC989524"},"silueta":"siluetas/EU-147.png","huevos_puesta":5}'::jsonb),
  ('EU-148', 'europa', 'comun', 'Tarro blanco', true, '{"id":"EU-148","set":"europa","nombre":"Tarro blanco","nombre_en":"Common Shelduck","cientifico":"Tadorna tadorna","rareza":"comun","rango_citas":63,"citas_ebird_europa":645167,"habitat":["humedal"],"regiones":["Europa","Asia"],"envergadura_cm":110,"arte":{"forma":"pato","cabeza":"#251b0f","dorso":"#b79574","vientre":"#b5926b","pico":"#2a2a2a","acento":"#b35716"},"img":"img/EU-148.jpg","foto":{"autor":"Stephen John Davies","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/45709631"},"longitud_cm":62.5,"peso_g":1214,"canto":{"archivo":"cantos/EU-148.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/790753","xc":"XC790753"},"silueta":"siluetas/EU-148.png","huevos_puesta":9}'::jsonb),
  ('EU-149', 'europa', 'historica', 'Torcecuello euroasiático', true, '{"id":"EU-149","set":"europa","nombre":"Torcecuello euroasiático","nombre_en":"Eurasian Wryneck","cientifico":"Jynx torquilla","rareza":"historica","rango_citas":124,"citas_ebird_europa":86937,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":26,"arte":{"forma":"pico","cabeza":"#97827c","dorso":"#917972","vientre":"#574c3b","pico":"#2a2a2a","acento":"#92957d"},"img":"img/EU-149.jpg","foto":{"autor":"Сергей Неклюдов","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/504668472"},"longitud_cm":16.5,"peso_g":40,"canto":{"archivo":"cantos/EU-149.mp3","autor":"Pascal Christe","licencia":"CC BY-SA 4.0","fuente":"https://xeno-canto.org/1096570","xc":"XC1096570"},"silueta":"siluetas/EU-149.png","huevos_puesta":8.5}'::jsonb),
  ('EU-150', 'europa', 'nacheira', 'Treparriscos', true, '{"id":"EU-150","set":"europa","nombre":"Treparriscos","nombre_en":"Wallcreeper","cientifico":"Tichodroma muraria","rareza":"nacheira","rango_citas":149,"citas_ebird_europa":9318,"habitat":["pradera"],"regiones":["Europa","Asia"],"envergadura_cm":30,"arte":{"forma":"trepador","cabeza":"#93979e","dorso":"#62282f","vientre":"#1b1b1e","pico":"#2a2a2a","acento":"#bb122a"},"img":"img/EU-150.jpg","foto":{"autor":"cello caruso-turiello","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/750515798"},"longitud_cm":16.5,"peso_g":17.8,"canto":{"archivo":"cantos/EU-150.mp3","autor":"Thomas ARMAND","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/512329","xc":"XC512329"},"silueta":"siluetas/EU-150.png","huevos_puesta":4.5}'::jsonb),
  ('EU-151', 'europa', 'nacheira', 'Urogallo común', true, '{"id":"EU-151","set":"europa","nombre":"Urogallo común","nombre_en":"Western Capercaillie","cientifico":"Tetrao urogallus","rareza":"nacheira","rango_citas":153,"citas_ebird_europa":6057,"habitat":["bosque"],"regiones":["Europa","Asia"],"envergadura_cm":105,"arte":{"forma":"perdiz","cabeza":"#211d18","dorso":"#3c3733","vientre":"#574733","pico":"#2a2a2a","acento":"#a67848"},"img":"img/EU-151.jpg","foto":{"autor":"Andrew Thompson","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/108174687"},"longitud_cm":73.5,"peso_g":4202,"canto":{"archivo":"cantos/EU-151.mp3","autor":"Aku Kalliomäki","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1161512","xc":"XC1161512"},"huevos_puesta":9}'::jsonb),
  ('EU-152', 'europa', 'comun', 'Verdecillo', true, '{"id":"EU-152","set":"europa","nombre":"Verdecillo","nombre_en":"European Serin","cientifico":"Serinus serinus","rareza":"comun","rango_citas":46,"citas_ebird_europa":947637,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África"],"envergadura_cm":21,"arte":{"forma":"pajaro","cabeza":"#c6ad60","dorso":"#b59c66","vientre":"#a9936a","pico":"#2a2a2a","acento":"#edc800"},"img":"img/EU-152.jpg","foto":{"autor":"euqirneto","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/280564596"},"longitud_cm":11.5,"peso_g":12.3,"canto":{"archivo":"cantos/EU-152.mp3","autor":"David Pennington","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/994999","xc":"XC994999"},"silueta":"siluetas/EU-152.png","huevos_puesta":3.5}'::jsonb),
  ('EU-153', 'europa', 'comun', 'Verderón común', true, '{"id":"EU-153","set":"europa","nombre":"Verderón común","nombre_en":"European Greenfinch","cientifico":"Chloris chloris","rareza":"comun","rango_citas":22,"citas_ebird_europa":1778146,"habitat":["bosque","pradera"],"regiones":["Europa","Asia","África","Oceanía"],"envergadura_cm":27,"arte":{"forma":"pajaro","cabeza":"#7d7438","dorso":"#3b3108","vientre":"#403819","pico":"#2a2a2a","acento":"#cdb22c"},"img":"img/EU-153.jpg","foto":{"autor":"Paulo Martins","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/126969036"},"longitud_cm":15,"peso_g":27,"canto":{"archivo":"cantos/EU-153.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1168717","xc":"XC1168717"},"silueta":"siluetas/EU-153.png","huevos_puesta":5}'::jsonb),
  ('EU-154', 'europa', 'comun', 'Zampullín común', true, '{"id":"EU-154","set":"europa","nombre":"Zampullín común","nombre_en":"Little Grebe","cientifico":"Tachybaptus ruficollis","rareza":"comun","rango_citas":52,"citas_ebird_europa":846459,"habitat":["humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":42,"arte":{"forma":"pato","cabeza":"#4e2e24","dorso":"#52311c","vientre":"#5d4e42","pico":"#2a2a2a","acento":"#b9540d"},"img":"img/EU-154.jpg","foto":{"autor":"Alexis Lours","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/502336384"},"longitud_cm":27,"peso_g":140,"canto":{"archivo":"cantos/EU-154.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1169784","xc":"XC1169784"},"silueta":"siluetas/EU-154.png","huevos_puesta":5}'::jsonb),
  ('EU-155', 'europa', 'comun', 'Zarapito real', true, '{"id":"EU-155","set":"europa","nombre":"Zarapito real","nombre_en":"Eurasian Curlew","cientifico":"Numenius arquata","rareza":"comun","rango_citas":69,"citas_ebird_europa":586829,"habitat":["pradera","humedal"],"regiones":["Europa","Asia","África"],"envergadura_cm":90,"arte":{"forma":"limicola","cabeza":"#938772","dorso":"#8f7e66","vientre":"#b4aea0","pico":"#2a2a2a","acento":"#b09771"},"img":"img/EU-155.jpg","foto":{"autor":"Graeme Baxter","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/627213685"},"longitud_cm":55,"peso_g":788,"canto":{"archivo":"cantos/EU-155.mp3","autor":"Lars Edenius","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1140523","xc":"XC1140523"},"silueta":"siluetas/EU-155.png","huevos_puesta":4}'::jsonb),
  ('EU-156', 'europa', 'comun', 'Zorzal común', true, '{"id":"EU-156","set":"europa","nombre":"Zorzal común","nombre_en":"Song Thrush","cientifico":"Turdus philomelos","rareza":"comun","rango_citas":31,"citas_ebird_europa":1232969,"habitat":["bosque"],"regiones":["Europa","Asia","Oceanía"],"envergadura_cm":35,"arte":{"forma":"pajaro","cabeza":"#735840","dorso":"#705d48","vientre":"#594a3c","pico":"#2a2a2a","acento":"#c18c53"},"img":"img/EU-156.jpg","foto":{"autor":"Charlotte Kirchner","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/487232697"},"longitud_cm":23,"peso_g":76,"canto":{"archivo":"cantos/EU-156.mp3","autor":"David Darrell-Lambert","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1078573","xc":"XC1078573"},"silueta":"siluetas/EU-156.png","huevos_puesta":4}'::jsonb),
  ('EU-157', 'europa', 'rareza', 'Zorzal real', true, '{"id":"EU-157","set":"europa","nombre":"Zorzal real","nombre_en":"Fieldfare","cientifico":"Turdus pilaris","rareza":"rareza","rango_citas":75,"citas_ebird_europa":541086,"habitat":["bosque","pradera"],"regiones":["Europa","Asia"],"envergadura_cm":41,"arte":{"forma":"pajaro","cabeza":"#666159","dorso":"#564d42","vientre":"#615647","pico":"#2a2a2a","acento":"#bb8f57"},"img":"img/EU-157.jpg","foto":{"autor":"Лариса Артемьева","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/189425099"},"longitud_cm":25.5,"peso_g":107,"canto":{"archivo":"cantos/EU-157.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1168002","xc":"XC1168002"},"silueta":"siluetas/EU-157.png","huevos_puesta":5.5}'::jsonb),
  ('EU-158', 'europa', 'historica', 'Águila imperial ibérica', true, '{"id":"EU-158","set":"europa","nombre":"Águila imperial ibérica","nombre_en":"Spanish Imperial Eagle","cientifico":"Aquila adalberti","rareza":"historica","rango_citas":142,"citas_ebird_europa":31355,"habitat":["bosque","pradera"],"regiones":["Europa"],"envergadura_cm":205,"arte":{"forma":"rapaz","cabeza":"#483c37","dorso":"#443831","vientre":"#221f1f","pico":"#2a2a2a","acento":"#6c616f"},"img":"img/EU-158.jpg","foto":{"autor":"antoterryn","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/484557901"},"longitud_cm":80,"peso_g":3000,"canto":{"archivo":"cantos/EU-158.mp3","autor":"Esperanza Poveda","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/401581","xc":"XC401581"},"silueta":"siluetas/EU-158.png","huevos_puesta":2.5}'::jsonb),
  ('EU-159', 'europa', 'rareza', 'Águila pescadora', true, '{"id":"EU-159","set":"europa","nombre":"Águila pescadora","nombre_en":"Osprey","cientifico":"Pandion haliaetus","rareza":"rareza","rango_citas":114,"citas_ebird_europa":155993,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":160,"arte":{"forma":"rapaz","cabeza":"#685c47","dorso":"#8e8f78","vientre":"#6a746d","pico":"#2a2a2a","acento":"#3277c2"},"img":"img/EU-159.jpg","foto":{"autor":"Alexander Naumov","licencia":"CC BY 4.0","fuente":"https://www.inaturalist.org/photos/501938682"},"longitud_cm":56.5,"peso_g":1627,"canto":{"archivo":"cantos/EU-159.mp3","autor":"Stanislas Wroza","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/471930","xc":"XC471930"},"silueta":"siluetas/EU-159.png","huevos_puesta":2.5}'::jsonb),
  ('EU-160', 'europa', 'comun', 'Ánade azulón', true, '{"id":"EU-160","set":"europa","nombre":"Ánade azulón","nombre_en":"Mallard","cientifico":"Anas platyrhynchos","rareza":"comun","rango_citas":6,"citas_ebird_europa":3085838,"habitat":["humedal"],"regiones":["Europa","Asia","África","Oceanía","Norteamérica","Sudamérica"],"envergadura_cm":88,"arte":{"forma":"pato","cabeza":"#534f56","dorso":"#60524b","vientre":"#48413f","pico":"#2a2a2a","acento":"#0d4675"},"img":"img/EU-160.jpg","foto":{"autor":"gianluigi","licencia":"CC0","fuente":"https://www.inaturalist.org/photos/118905458"},"longitud_cm":57.5,"peso_g":1142,"canto":{"archivo":"cantos/EU-160.mp3","autor":"João Ferreira Tomás","licencia":"CC BY-NC-SA 4.0","fuente":"https://xeno-canto.org/1082130","xc":"XC1082130"},"silueta":"siluetas/EU-160.png","huevos_puesta":11}'::jsonb)
on conflict (id) do update set set = excluded.set, rareza = excluded.rareza, nombre = excluded.nombre,
  en_sobres = excluded.en_sobres, datos = excluded.datos;

-- Duelos abiertos con otro tamaño de equipo que el actual (p. ej. de 3 aves tras pasar a 5): se cancelan
update public.duelos set estado = 'cancelado', actualizado = now()
 where estado = 'abierto' and coalesce(array_length(cartas_a, 1), 0) <> coalesce((select (juego->'duelos'->>'rondas')::int from public.config where id = 1), 3);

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
