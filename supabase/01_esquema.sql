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
