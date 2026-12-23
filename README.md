# GachaBirds como app propia

Esta es la versión de GachaBirds que funciona fuera de Claude: cada jugador entra con su correo y su contraseña, y la partida se guarda en un servidor propio (Supabase). Se publica como web en Vercel y se puede instalar en el móvil como una app.

## Qué hay en el repositorio

| Carpeta | Para qué sirve |
|---|---|
| `aves/` | Todas las cartas (`cartas.json`), fotos, siluetas y cantos. Es la fuente de las aves. |
| `app/` | La app: la misma interfaz, conectada a Supabase e instalable en el móvil. |
| `supabase/` | La base de datos y todas las reglas del juego. |
| `herramientas/` | Dos programas pequeños: uno construye la app y otro prepara el SQL de las cartas. |

Todas las reglas las comprueba el servidor: el sobre diario (uno al día, hora española), los juegos de silueta y canto (uno nuevo cada día a las 00:00), los duelos (la carta del rival se queda en secreto hasta que los dos habéis elegido), los cambios y los puntos. Cambiar la hora del móvil o tocar el código en el navegador no sirve para hacer trampas.

## Paso 1 · Crear la base de datos (una sola vez)

1. Entra en tu proyecto de Supabase.
2. En el menú de la izquierda abre **SQL Editor** y pulsa **New query**.
3. Abre el archivo [`supabase/instalar.sql`](supabase/instalar.sql), copia **todo** su contenido, pégalo y pulsa **Run**. Tiene que terminar con «Success».

## Paso 2 · Permitir que la gente se registre sin correo de confirmación

El servicio de correo que trae Supabase gratis solo envía correos a los miembros de tu equipo de Supabase, así que de momento quitamos la confirmación por correo:

1. Ve a **Authentication → Sign In / Providers → Email**.
2. Desactiva **Confirm email** y guarda.

Más adelante se puede conectar un servicio de correo (por ejemplo Resend, que es gratis para pocos correos) para recuperar contraseñas o entrar con un enlace mágico.

## Paso 3 · Publicar la web en Vercel

1. Entra en [vercel.com](https://vercel.com) con tu cuenta de GitHub.
2. Pulsa **Add New → Project** y elige el repositorio `gachabirds`. Si no aparece, pulsa *Adjust GitHub App Permissions* y dale acceso.
3. No cambies nada más: el archivo `vercel.json` ya le dice cómo construirla. Pulsa **Deploy**.
4. En un minuto tendrás una dirección del tipo `https://gachabirds.vercel.app`. Esa es tu app.

Cada vez que se cambie algo en la rama `main` de GitHub, Vercel vuelve a publicarla solo.

## Paso 4 · Hacerte administrador

1. Abre tu app, pulsa **Crear cuenta** con tu correo y elige tu nombre de jugador.
2. En Supabase, abre otra vez el **SQL Editor** y ejecuta esto, con tu correo:

```sql
update public.perfiles set es_admin = true
 where id = (select id from auth.users where email = 'TU_CORREO_AQUÍ');
```

Como administrador ves el **modo prueba** (abrir sobres y jugar a los juegos cuando quieras, sin guardar) y el panel para crear **aves personalizadas** en el Top semanal.

## Instalarla en el móvil

- **Android (Chrome):** abre la dirección y toca *Instalar app* o *Añadir a pantalla de inicio*.
- **iPhone (Safari):** abre la dirección, toca el botón de compartir y luego *Añadir a pantalla de inicio*.

## Tienda y repucoins

- **Tienda:** 3 cartas al día, iguales para todos y elegidas al azar con las probabilidades de los sobres (sin nacheira). Cada jugador puede comprar cada carta una vez. También se venden los dos sobres.
- **Repucoins** (la moneda del juego, con un zorzal real): se ganan vendiendo repetidas (a mitad de precio) y, cuando ya se han cobrado los 5 premios de duelo del día, con cada victoria.
- Precios, probabilidades y repucoins por victoria están en `aves/cartas.json` → `juego` (`sobre.precio`, `sobre_suelto.precio`, `tienda`, `duelos.monedas_victoria`). Si se cambian, se vuelve a pegar `supabase/instalar.sql`.

## Horario de los juegos del día

Los juegos de silueta y canto cambian cada día a las 00:00, hora española, como el sobre diario, y duran todo el día. Quien acierta los dos gana un sobre de premio de 5 cartas (`sobre_extra`). Se cambia en `aves/cartas.json` → `juego.juegos` (`hora` y `duracion_min`, como mucho 1440).

## Premios de los duelos

En las 5 primeras victorias de cada día el ganador elige entre 7 puntos o un sobre de duelo de 5 cartas, que se abre en la pestaña Sobres. A partir de ahí, cada victoria da repucoins. Se cambia en `aves/cartas.json` → `juego` (`duelos.puntos_victoria`, `duelos.premios_por_dia`, `sobre_duelo`).

## Duelos contra el bot

Con 5 cartas elegidas se puede jugar contra el bot. Cada una de las 5 aves del bot tiene un 50 % de probabilidad de ser de las mejores en alguna categoría al azar; el resto son aves cualesquiera. En cada ronda compara los datos de sus aves y saca la que más le conviene, contando con las categorías que aún pueden salir. Solo conoce la categoría de la ronda en curso y las ya jugadas, igual que un jugador. Para hacerlo más fácil o más difícil se añade `juego.duelos.bot_especialistas` en `aves/cartas.json` (de 0 a 1; si no está, 0.5). Lo que da ganarle se cambia en `aves/cartas.json` → `juego.duelos.bot_premio` (`normal`, `repucoins` o `ninguno`).

## Añadir aves nuevas o expansiones

1. Se añaden a `aves/cartas.json` (con su foto, silueta y canto), como hasta ahora.
2. Se ejecuta `node herramientas/generar-sql.mjs`, que actualiza `supabase/02_datos.sql`.
3. Se pega `supabase/02_datos.sql` en el SQL Editor de Supabase y se pulsa Run. Las cartas que ya existían se actualizan, no se borra nada.

Si una expansión tiene `"proximamente": true` en `cartas.json`, sus cartas se cargan pero todavía no salen en los sobres.

## Completar un ave personalizada

Cuando creas un ave personalizada desde el Top semanal, aparece como «en preparación». Para completarla se rellenan sus datos (foto, medidas, peso, citas…) con un `update` en Supabase, por ejemplo:

```sql
update public.personalizadas
   set pendiente = false,
       datos = '{"cientifico":"…","img":"https://…","envergadura_cm":30,"peso_g":40,"citas_ebird_europa":1000,"longitud_cm":20}'
 where nombre = 'Nombre del ave';
```

## Cosas que quedan para más adelante

- Correo propio para recuperar contraseñas y entrar con enlace mágico.
- Dominio propio (por ejemplo `gachabirds.es`), que se conecta en Vercel → Settings → Domains.
- Ocultar el nombre de los archivos de siluetas y cantos: ahora, igual que en el juego original, alguien muy listo podría mirar el nombre del archivo para saber la solución.
- Empaquetarla para Google Play y App Store (con Capacitor o con una TWA en Android).
- Traer las partidas del juego de Claude: cada jugador empieza de cero en la app.

## Probarla en tu ordenador

```bash
node herramientas/construir-app.mjs
npx serve dist
```
