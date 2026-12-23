-- GachaBirds · bot de los duelos un poco más difícil: elige mejor qué carta sacar y le tocan más a menudo aves buenas en alguna categoría.
-- Pégalo en Supabase → SQL Editor → Run. Se puede pegar más de una vez. Solo cambia las funciones del bot:
-- no toca los datos de las aves, los premios, los juegos del día ni la configuración.
-- (Quien instale el juego de cero no lo necesita: ya va incluido en instalar.sql.)
begin;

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

-- Las ayudas internas no se pueden llamar desde la app
revoke all on function public._bot_fuerza() from public, anon, authenticated;
revoke all on function public._bot_mano(int) from public, anon, authenticated;
revoke all on function public._bot_elige(public.duelos, int) from public, anon, authenticated;
revoke all on function public.crear_duelo_bot(text[]) from public, anon;
grant execute on function public.crear_duelo_bot(text[]) to authenticated;

commit;
