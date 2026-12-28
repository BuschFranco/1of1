# CLAUDE.md — Guía de trabajo para la app 1of1

Instrucciones para modificar o extender **1of1** (app Flutter de básquet: buscador
de canchas + detección/registro de sesiones de juego + perfil/logros). Leé esto **antes**
de tocar código. Está pensado para que cualquier cambio salga sin romper features
existentes.

> **Idioma:** el código, los comentarios y los textos de UI están en **español**.
> Mantené ese estilo (comentarios que explican el *porqué*, no el *qué*).

> **Vocabulario (importante para cualquier texto de UI):** lo que la app detecta
> por GPS es una **sesión de juego** — tu estancia en la cancha, de que llegás a
> que te vas, con un solo cronómetro. Adentro puede haber **varios partidos** y
> entrenamientos, que el usuario carga en el desglose al cerrarla.
>
> | Se refiere a… | Se dice |
> | --- | --- |
> | La estancia detectada, su cronómetro, su entrada en el historial | **sesión de juego** |
> | Un partido individual dentro de esa sesión (desglose, formatos, logros) | **partido** |
> | Un **pickup** (partido agendado con otra gente) | **partido** |
>
> **El resultado de una sesión no se elige: se deriva del marcador.** El sheet
> de cierre (`screens/main_shell.dart`) pregunta cuántos partidos se jugaron y
> cuántos se ganaron, y de ahí sale Victoria / Derrota / Empate. Antes se elegía
> a mano Y se cargaba el marcador aparte, así que se podían contradecir y
> `PlaySession.displayResult` lo tapaba por atrás. Ese getter sigue existiendo
> **solo** para el historial viejo; no lo uses como excusa para volver a pedir
> el resultado a mano.
>
> **Cada modalidad puntúa distinto.** En 1v1 a 4v4 (media cancha) los tiros
> valen **1 y 2**; en 5v5 valen **2 y 3**, más el libre. Por eso el desglose se
> guarda por **valor del tiro** (`u3`/`u2`/`uFT` = puntos anotados en tiros de
> 3, de 2 y de 1) y NO por tipo: "triple" es un nombre equivocado en 3v3. El
> sheet muestra solo los valores que existen según el formato cargado. Si
> escribís UI sobre estos campos, decí "Puntos de 3", nunca "Triples".

> Ojo con la colisión: "sesión" **también** significa la sesión de cuenta
> ("Cerrar sesión", "Tu sesión expiró"). Donde pueda confundirse —permisos,
> legales, avisos sueltos— escribí **"sesión de juego"** completo; "sesión" a
> secas solo dentro del flujo de juego, donde el contexto desambigua.

---

## 0. Ubicación y arranque

- Monorepo: la raíz git es `D:\dev\1of1`. **Todo el código de la app vive
  en `app/`** (este directorio). `backend/` es el gateway NestJS que la app
  consume (la app nunca habla con la base directamente: ver §2).
- Entorno de desarrollo: **Windows + PowerShell**. Hay un shell Bash (Git Bash)
  disponible para scripts POSIX.

### Comandos esenciales (siempre desde `app/`)

```bash
flutter pub get                                             # dependencias
flutter run   --dart-define-from-file=dart_defines.json     # correr en device
flutter build apk --release --dart-define-from-file=dart_defines.json
flutter analyze lib                                         # linter (dejar en 0 issues nuevos)
dart run build_runner build --delete-conflicting-outputs   # regenerar freezed/json (ver §4)
```

- **Secretos:** `dart_defines.json` (`MAPS_API_KEY` + `API_BASE_URL`) **no se
  commitea** (`.gitignore`). Ver `lib/config.template.dart` para el formato.
  Por defecto `API_BASE_URL` apunta al backend de producción (la VPS), así que
  **no hace falta levantar nada local** para correr la app. Si querés trabajar
  contra un backend local: `cd backend && npm run start:dev` y apuntá
  `API_BASE_URL` a la IP LAN de esa PC.
- **Instalar en el device** (adb no está en PATH; usar ruta completa):

  ```bash
  "C:\Android\platform-tools\adb.exe" install -r build/app/outputs/flutter-apk/app-release.apk
  ```

  Si da `INSTALL_FAILED_UPDATE_INCOMPATIBLE` (firma distinta), desinstalá primero:
  `adb uninstall com.buschfranco.oneofone` (se pierden datos locales; las stats se
  vuelven a sembrar desde el perfil del backend al loguear).

### Reglas de commits / push

- Rama principal: `main`. Commiteá/pusheá **solo cuando el usuario lo pida**.
- El remoto muestra un aviso de "repository moved" a
  `https://github.com/BuschFranco/1of1.git`; el push funciona igual por redirección.

---

## 1. Arquitectura en 30 segundos

```
Postgres (Supabase) ◀─Prisma─▶ backend/ (NestJS, JWT) ◀─HTTP─▶ ApiClient ◀── Providers ◀── UI
                                                      ▲
                                            SyncCoordinator (pegamento)
```

- **Estado:** `provider` + `ChangeNotifier`. Todos los providers se registran en
  el `MultiProvider` de [`lib/main.dart`](lib/main.dart).
- **Modelos:** `freezed` + `json_serializable` (solo `Profile`; el resto son
  clases planas). Ver §4.
- **Persistencia local:** `SharedPreferences`, con claves **namespaced por usuario**
  (`base::$userKey`, con `userKey = email.trim().toLowerCase()`) para aislar datos
  entre cuentas en el mismo device.
- **Caché en memoria (stale-while-revalidate):** `ApiCache`
  ([`lib/services/cache/api_cache.dart`](lib/services/cache/api_cache.dart)) evita
  recargar reseñas/publicaciones/rey/clan/puntos/listas cada vez que se reentra a
  una pantalla. Es en memoria (no persiste) y se limpia en el logout. Cómo usarlo,
  qué está cacheado y cuándo se invalida: [`docs/cache.md`](docs/cache.md). Si
  agregás una lectura que se repite al navegar, cacheala ahí en vez de pegar a la
  red cada vez.

### Providers / servicios clave (`lib/services/`)

| Archivo | Rol |
| --- | --- |
| `api/api_client.dart` | **Único** cliente HTTP del backend. JWT (memoria + prefs `session_jwt`) + métodos tipados por dominio. |
| `api/api_config.dart` | `API_BASE_URL` (const de compile-time) + clave del JWT en prefs. |
| `session.dart` | Login/signup/Google (vía `/auth`), perfil, batch (`stageStats` + `flush` → `PATCH /me`), presencia. |
| `courts_provider.dart` | Lista de canchas (`GET /courts`), propuesta, moderación (`/courts/mine`), delete admin. |
| `profiles_provider.dart` | Perfiles públicos (amigos, presencia) — `GET /profiles`. |
| `court_rating_service.dart` | Reseñas: rating con cache + `listReviews/createReview/deleteReview`. |
| `favorites_provider.dart` | Favoritos (local). |
| `friends_service.dart` | Amistades (`/friends`), búsqueda por handle (`/profiles/by-handle`) e invitación por QR. |
| `friend_invite_link.dart` | Link `/amigo/<código>` que abre la cámara del celu al escanear un QR de amistad. |
| `pickups_provider.dart` | Pickups (`/pickups` CRUD + join por código + chats). |
| `play_session_service.dart` | **Núcleo**: detección de partido (GPS/dwell), cronómetro, puntos, logros, historial, notificaciones. |
| `session_alarms.dart` | Arranque/cierre automático del partido en background (AlarmManager, isolates). |
| `sync_coordinator.dart` | Cablea todo: presencia→API, batch, flush de partidos (`POST /matches`), geofences, callbacks. |
| `notifications_service.dart` | Notificaciones locales del sistema. |
| `app_permissions.dart` | Chequeo/pedido de permisos (ubicación, notif, alarmas exactas). |
| `geofence_service.dart` | Geofences del SO por cancha (vía rápida de detección con la app cerrada). |
| `health_service.dart` | Métricas del partido desde Health Connect (pulso, calorías, pasos, distancia). |
| `court_owner_cache.dart` | Clan que conquistó la cancha y rey de la cancha, con cache. |
| `blocked_provider.dart` | Usuarios bloqueados (local). |
| `report_service.dart` | Reporte de contenido/usuarios (abre el cliente de mail). |

### Widgets compartidos que conviene reusar (`lib/widgets/`)

| Archivo | Para qué |
| --- | --- |
| `busy_overlay.dart` | `runBusy()` + `BusySpinner`: feedback de escrituras sin botón propio (ver §3). |
| `pickup_schedule_picker.dart` | `pickPickupDateTime()`: fecha + horarios válidos de la cancha. Lo comparten crear pickup y reprogramarlo desde el chat. |
| `pressable_widget.dart` | Scale-down al presionar. Envolvé con esto, no con `GestureDetector` pelado. |
| `section_title.dart` | Título de sección, con acción opcional a la derecha. |
| `pill_bar.dart` | `PillBar`: fila deslizable de píldoras para elegir una opción; `Pill`, una suelta. |
| `clan_badge.dart` | `PlayerBadge`: insignia, foto o inicial de un jugador. **Única** forma de dibujarla (perfil, amigos, pickups, Jugando ahora). |
| `clan_badge_editor.dart` | Editor de la insignia, a pantalla completa. |
| `friend_qr_sheet.dart` | Hoja con el QR para que otro te agregue. |
| `court_lines.dart` | Líneas de cancha a escala y corte en diagonal (ver §5.1). |
| `court_credit.dart` | "Compartida por…": quién sumó la cancha. |
| `pickup_court_board.dart` | Pizarra con el formato del pickup sobre la cancha. |
| `court_photo_flight.dart` | `CourtPhoto`: foto que vuela de la tarjeta al detalle (ver §5.1). |
| `session_reward_sheet.dart` | Premio al cerrar una sesión: la EXP cuenta y llena la barra de nivel. |
| `under_construction.dart` | `showUnderConstruction()` + badge, para features todavía no operativas. |

- **`SyncCoordinator`** se crea con `lazy: false` en `main.dart`: es donde se
  conectan los callbacks entre servicios. Si agregás un evento nuevo entre
  servicios (p.ej. `onAlgo`), **cableálo acá**, no dentro de la UI.
- La UI **no llama a `ApiClient` directamente**: siempre pasa por un provider.

---

## 2. Backend propio (la app no toca la base directamente)

La app consume la API REST de `backend/` (NestJS) con **JWT propio**; el backend
es quien habla con la base (**Supabase Postgres vía Prisma**). El schema lo
gobiernan las migraciones de Prisma, no código que corre al arrancar. Contratos
completos en `backend/README.md`.

> Queda `backend/src/notion/` de la etapa anterior: es **código muerto**, no está
> registrado en `app.module.ts`. No lo tomes como referencia.

### Cómo funciona la capa de datos

- `lib/services/api/api_client.dart` es el **único** cliente HTTP: métodos
  tipados por endpoint que devuelven JSON plano. Los modelos parsean con
  `fromApi(Map)` (o `fromJson` en `Profile`, cuyas claves coinciden con la
  entidad del backend) y serializan con `toApiJson()`.
- **JWT**: se emite en `/auth/*`, se guarda en memoria (campo **estático**, así
  los servicios instanciados sueltos comparten sesión) y persistido en prefs
  bajo la clave **global** `session_jwt` (no namespaced: el isolate de
  background no conoce el userKey). Expira a los 30 días; ante 401 en
  `GET /me`, `Session` cierra la sesión → pantalla de login.
- `ApiConfig.baseUrl` es **const de compile-time** (dart-define `API_BASE_URL`)
  por la misma razón que antes lo era el token de Notion: los **isolates de
  background** no comparten memoria. El isolate escribe presencia leyendo el
  JWT desde prefs (`_setNotionPresence` en `session_alarms.dart`); si el token
  falta/venció, deja `presence_dirty` y el isolate principal reconcilia.
- Sin `API_BASE_URL` la app degrada a modo offline (listas vacías, sin red).

### Geocoding: la app NO llama a Google, va por el backend

La `MAPS_API_KEY` del `dart_defines.json` sirve **solo para el mapa**: está
restringida a la app Android (package + SHA-1), y esa restricción **no aplica a
los web services** de Google. Una llamada REST a la Geocoding API desde la app
llega con IP y sin firma → `REQUEST_DENIED`, siempre.

Por eso el reverse geocoding (punto → barrio/ciudad) pasa por
`GET /geo/reverse` del backend (`backend/src/geo/geo.module.ts`), que tiene su
**propia** `MAPS_API_KEY` sin restricción de app, cargada como env var del
backend (`/etc/oneofone/oneofone.env` en la VPS).
`GeocodingService` en la app es solo un wrapper de esa llamada.

> Si agregás cualquier otro servicio web de Google (Places, Directions,
> Distance Matrix), va por el backend por la misma razón. No reutilices la key
> del mapa en HTTP directo desde la app: parece que funciona hasta que probás.

### Hosting (producción)

El backend y la base corren en la **VPS de Hetzner** que comparte con Rebound
y el portafolio: `https://api.buschfranco.com` (Cloudflare → Caddy → NestJS en
:3002 → PostgreSQL 16 local). Fotos de canchas en **Cloudflare R2**
(`https://img.buschfranco.com`). `dart_defines.json` apunta a la VPS. Ya no hay
cleartext ni IP LAN: se borró `network_security_config.xml` y su atributo en
`AndroidManifest.xml`. Sin cold start: el servidor no se duerme. Variables del
backend en `/etc/oneofone/oneofone.env` del servidor. Deploy: push a `main` que
toque `backend/` → GitHub Actions compila y publica (migraciones incluidas).
Todo el detalle (scripts, backups, rollback): `backend/README.md` → "VPS".

**Render quedó solo como reenvío** (`render.yaml` → `render-proxy.mjs`): las
versiones ya instaladas tienen grabada `oneofone-backend.onrender.com` y Render
les pasa cada pedido a la VPS. Ese salto sí puede tener el cold start de Render
(30-60 s); por eso los timeouts largos y el modo offline siguen como están.
Supabase ya no se usa (queda hasta apagarlo).

---

## 3. Cómo agregar o cambiar una funcionalidad

### Agregar un campo al perfil del usuario (patrón más común)

1. **Modelo (app)** — agregá el campo a `Profile` en [`lib/data/models.dart`](lib/data/models.dart)
   con `@Default(...)`. El `toJson/fromJson` generado ya viaja por la API.
2. **Backend** — sumá la columna a `backend/prisma/schema.prisma`, corré
   `npx prisma migrate dev --name <algo>` y mapeala en `profileWire` /
   `profilePatchToData` de `backend/src/domain/wire.ts` (ese archivo es el
   traductor entre la fila de Postgres y el JSON que consume la app).
3. **Codegen** — corré `dart run build_runner build --delete-conflicting-outputs`
   (regenera `models.freezed.dart` y `models.g.dart`). Ver §4.
4. **Escritura** — si el usuario lo edita, agregá un setter en `session.dart` que
   haga `copyWith` + marque `_dirty` (se sube en el próximo `flush()`, no pega a la
   red al toque salvo que sea presencia).

### Agregar una pantalla / pestaña

- Las pestañas están en el enum `AppTab` de [`lib/widgets/app_tab_bar.dart`](lib/widgets/app_tab_bar.dart)
  y se ruteán en [`lib/screens/main_shell.dart`](lib/screens/main_shell.dart) (switch
  sobre `_tab`). El **mapa (Home)** queda siempre montado (`Offstage`) para no
  recrear el platform view; el resto se anima con slide.
- El **swipe horizontal** entre pestañas (todas menos el mapa) está en `main_shell`
  (`_handleTabSwipe` + `_swipeTabs`). Si sumás una pestaña, decidí si entra en
  `_swipeTabs`.
- **Filtros del mapa:** `CourtFilters` (`lib/data/court_filters.dart`), guardado
  en `MainShell` y compartido por los chips del mapa y `FiltersScreen`. Las
  opciones salen del catálogo: no se ofrece una que no tenga ninguna cancha.
- **Subpestañas (segmentos):** Social = **Partidos | Noticias**
  (`games_screen.dart`, `news_screen.dart`; los datos vienen de `ScoresModule`
  y `NewsModule` del backend, que le pegan a ESPN/NewsData.io). Perfil =
  **Perfil | Amigos | Crew** (`CrewScreen(embedded: true)`). El índice de cada
  una vive en `main_shell` (`_socialTab`, `_profileTab`) para que el swipe y el
  botón atrás las recorran antes de cambiar de pestaña principal. El puntito de
  actividad de Crew va en el ícono de Perfil.
- **Primer ingreso: bienvenida → permisos → tour, en fila.** Lo ordena
  `MainShell._firstRunSequence`, que arranca cuando se va el loader. No dispares
  diálogos sueltos en el arranque (se pisaban). El tour (coach marks,
  [`lib/widgets/app_tour.dart`](lib/widgets/app_tour.dart)) se ve una vez por
  usuario (`tour_seen::uk`) y se repite desde Perfil → Ajustes → "Ver tutorial".
  Para sumar un paso: colgá una key de `TourKeys` del widget y agregá el
  `TourStep` en `_tourSteps`. Un paso cuyo elemento no está en pantalla se
  saltea solo. Crear, Social y Perfil tienen además un tour corto propio la
  primera vez que se entra a cada una (`_tabTourSteps`, flag `tour_seen_<tab>::uk`),
  recién después del tour principal.
  Si el elemento puede estar fuera de pantalla (Perfil), el paso lleva
  `scroll:` y el tour baja hasta encontrarlo; la key va AFUERA de
  `RevealOnScroll`. En los textos, "1of1" se pinta como logo y "EXP" en acento.
- **Herramientas de admin** (botón de debug del mapa, solo admins): modo prueba
  de ubicación, diagnóstico, probar notificación y borrar datos locales
  (`services/dev_reset.dart`, reinicia el proceso vía `restartApp` en
  `MainActivity`) para volver a probar lo que sale una sola vez.
- **Solo vertical:** `screenOrientation="portrait"` en el manifest y
  `setPreferredOrientations` en `main.dart`. No hay layouts horizontales.
- **Cerrar algo desde código: solo si es la ruta actual, y una vez.** Un pop de más
  le llega a `MainShell` como un "atrás" y **minimiza la app** (pasaba al terminar
  los permisos de Salud). Patrón: `PermissionsModal._close`. El tour es un overlay,
  no una ruta: el atrás lo cierra `MainShell` con `closeAppTourOnBack`. Test:
  `first_run_back_test.dart`.
- **Restauración de estado:** Samsung mata el proceso seguido con la app atrás.
  `MaterialApp` tiene `restorationScopeId` y `MainShell` guarda pestaña y
  subpestañas (`RestorationMixin`), así que al volver seguís donde estabas. Si
  el usuario cierra la app a mano, arranca en su pestaña de inicio. Una
  subpestaña nueva que valga la pena recordar se suma en `_saveTabs`.

### Escrituras: SIEMPRE con feedback de carga

Toda operación que cree, modifique o borre algo en el server tiene que mostrar que
está en curso. El backend duerme (cold start de 30-60 s), así que sin feedback el
usuario toca dos veces y se duplica la operación.

- Si la acción tiene un **botón propio**: spinner dentro del botón + `onTap: null`
  mientras vuela (patrón de `auth_screen`, `pickup_create_screen`).
- Si **no** tiene botón (menú contextual, fila de un sheet, algo que cierra la
  pantalla al terminar): `runBusy(context, action)` de
  [`lib/widgets/busy_overlay.dart`](lib/widgets/busy_overlay.dart) — overlay
  bloqueante que resuelve navigator y messenger **antes** de empezar, así se puede
  cerrar aunque el árbol se desmonte. `BusySpinner` es el spinner de la app.
  - **La navegación no va adentro de `runBusy`**: con el overlay arriba del stack,
    un `Navigator.pop` cerraría el overlay en vez de la pantalla. Que la acción
    devuelva si salió bien y navegá afuera (ver `_confirmDelete` del chat).
- Escrituras **locales** (SharedPreferences: favoritos, privacidad, cosméticos, el
  resultado del partido) son instantáneas y **no** llevan loader.
- El chat de pickups usa **mensaje optimista**: la burbuja aparece en gris con
  "Enviando" y se reemplaza por la real al confirmar (`ChatMessage.pending`).

### Modo offline

Quien **ya inició sesión en el celu** puede usar la app sin internet. Si al
arrancar `GET /me` falla por red, timeout o 5xx, `Session` **no desloguea**:
entra con el perfil cacheado y `Session.offline = true` (solo el 401 manda al
login). Una instalación nueva igual necesita conectarse una vez.

- **Se detecta en vivo**, no solo al arrancar. Dos señales, cableadas en
  `SyncCoordinator`: el SO (`connectivity_plus`: sin wifi/datos por 2 s →
  `Session.goOffline()`) y las requests (`ApiClient.onNetworkError` ante
  `SocketException`/`ClientException`, que cubre el wifi sin internet). **Un
  timeout NO cuenta**: es el cold start de Render, no falta de red. Para salir:
  vuelve la red del SO, cualquier request responde (`onNetworkOk`), vuelta a
  primer plano, la píldora, o el reintento cada 30 s en primer plano; todos
  pasan por `Session.reconnect()`.
- **Cortarse la red no te saca de donde estás** (decisión de producto): se
  avisa con un SnackBar y lo que necesita red se bloquea al querer *entrar*
  (`_selectTab`, `requireOnline` antes de abrir chat o crear pickup). Si sumás
  una pantalla que necesita red, poné `requireOnline` donde se abre.
- **`GET /me` no bloquea el arranque.** Con perfil y JWT cacheados se entra
  directo al mapa y la verificación corre en paralelo (`_Root` solo espera
  `restoring`, y `SyncCoordinator` arranca el tracking sin esperar `verifying`).
  Antes el splash esperaba la respuesta: con Render dormido eran 4 s. Por eso
  el modo offline puede llegar con el shell ya montado (`MainShell` saca al
  usuario de una pestaña bloqueada). Tampoco se espera un GPS fresco: el loader
  se libera con la última posición conocida.

- **Qué funciona:** mapa y lista de canchas (catálogo cacheado en `courts_cache`),
  detección y registro de sesiones con su puntuación (siempre fue local), y el
  Perfil con lo guardado en el celu (amigos, perfiles y ranking cacheados, ver
  `docs/cache.md` → "Caché persistente").
- **Qué se bloquea:** las pestañas Crear y Social (`_offlineBlocked` en
  `main_shell.dart`), y dentro de las permitidas lo que necesita red:
  reseñas/publicaciones/partidas/rey/clan en el detalle de cancha, ranking y
  reseñas del mapa, buscador de lugares, cambiar handle, agregar/quitar amigos,
  ranking por rango de fechas, eliminar cuenta y cerrar sesión. Para una acción
  nueva que necesite red usá `requireOnline(context)` (`widgets/offline_pill.dart`).
- **Reconectar:** `Session.reconnect()`. Lo disparan el botón flotante
  `OfflinePill` (en el mapa reemplaza al buscador; en el resto, arriba de la
  barra de pestañas), la vuelta a primer plano (`SyncCoordinator`) y cualquier
  `POST /matches` que responda. Al reconectar, `SyncCoordinator._onReconnected`
  sube TODO lo pendiente al toque (`_flushAll`) en vez de esperar el timer.
- **Nada de lo hecho offline se pierde:** las ediciones del perfil se persisten
  (`session_dirty`) y, al volver, se superponen al perfil que trae `/me`
  (`Session._withPending`) antes de subirse. Favoritos/bloqueados cambiados
  offline no se "unen" con la lista del servidor (volverían los quitados): gana
  la local. `POST /matches` es idempotente por `(email, endedAt)` en el backend,
  así que reintentar un lote nunca duplica ranking ni puntos de clan.

### Analytics (Firebase)

Toda acción importante nueva lleva su evento vía `AnalyticsService.event(...)`
(`lib/services/analytics_service.dart`), en el punto donde la acción **se
completó** y **sin datos personales** en los parámetros. Lista de eventos,
reglas y cómo probarlos: [`docs/analytics.md`](docs/analytics.md).

### Amigos por QR

La app solo **muestra** el QR; lo escanea la cámara del celu del otro (sin
permiso de cámara, decisión de producto). El QR es un link
`https://api.buschfranco.com/amigo/<código>`, firmado por el backend y válido 10
minutos: al aceptarlo quedan amigos **los dos**. La firma no es opcional: sin
ella cualquiera podría meterse en la lista de otro y ver dónde juega.

- Con la app instalada Android la abre directo (App Links). Sin la app, el
  backend redirige a Play Store; después de instalarla hay que escanear de nuevo.
- Android lo permite solo si la firma instalada está en `APP_CERTS`
  (`backend/src/friends/friends.module.ts`). Van dos: la clave de subida y la de
  **Play App Signing**. Si falta la segunda, a quien bajó la app de Play el QR lo
  manda a la tienda en vez de abrirla.
- `MainShell` consume `pendingFriendInvite` cuando terminó el primer ingreso y
  siempre pide confirmación.

### Insignia de clan

Forma, dibujo del fondo, símbolo y borde de letras viajan juntos en
`Profile.badgeStyle` (`clave=valor;…`, ver `data/badge_style.dart`). Una opción
nueva se suma a su lista ahí y se dibuja en `clan_badge.dart`, sin tocar la base.
Los `id` no se renombran: están guardados en los perfiles. El backend solo
acepta letras, números, `=` y `;`, hasta 200 caracteres.

Lo bloqueado por nivel **se puede probar** en el editor pero no equipar
(decisión de producto); lo que ya estaba equipado no se le saca a nadie. Toda
insignia tiene que leerse a 38 px, que es como se ve en los pickups.

### Notificaciones a OTROS usuarios: no hay push

**No existe canal server→cliente** (nada de FCM; `notifications_service.dart` es
100% local). Un aviso que dependa de otro usuario —invitación a un pickup, pickup
reprogramado— se resuelve por *polling* y dispara **cuando el otro abre la app**
(patrón de `PickupsProvider.pollRescheduled` + `SyncCoordinator`). No prometas
inmediatez en la UI; si algún día hace falta, es infra nueva (Firebase + tabla de
tokens + endpoint).

### Puntos, logros, niveles, detección de partido

- Todo vive en [`lib/services/play_session_service.dart`](lib/services/play_session_service.dart).
  Constantes clave arriba del archivo: `radiusMeters`, `dwellThreshold` (6 min para
  arrancar), `exitGrace` (6 min para cerrar), `minMatch` (13 min mínimo para contar),
  `multiplierCap`/`maxMultiplier` (multiplicador por duración), `pointsTimeCap` (3 h),
  `gpsJitterGrace` (tolerancia GPS). Cambiá números **acá** y no dupliques la lógica.
- **Horario de las canchas:** en una cancha cerrada por horario NO se detecta la
  llegada (no arranca la permanencia), ni con la app abierta (`nearOpen` en el
  loop de ubicación) ni en background (`_nearestCourtInRadius` y
  `seedDwellForCourt` leen `open`/`close` en minutos del caché
  `courts_geo_cache`). Una sesión o permanencia ya empezada sigue aunque la
  cancha cierre en el medio. Sin horario cargado cuenta como abierta. La regla
  es `courtOpenAt` en `data/courts.dart` (pura, la comparten los dos isolates,
  con test). En el mapa el radio de las cerradas va en azul frío
  (`AppColors.closedZone`) y el cronómetro avisa "… está cerrada · abre a las".
- Cambios en cómo se puntúa → `resolvePending()`. El multiplicador solo afecta los
  **puntos por tiempo**, no los bonus (resultado/racha/cancha nueva).
- Catálogos de logros/títulos/niveles: `lib/data/achievements.dart`,
  `lib/data/cosmetics.dart`.

### Rating por período y TEMPORADAS (importante)

- El ranking del perfil (StatBox "Rating" → `_showRanking` en `profile_screen.dart`)
  se puede filtrar por **Semana / Mes / Temporada / Total**. Getters de puntos por
  período en `play_session_service.dart`: `pointsThisWeek`, `pointsThisMonth`,
  `pointsSeason`.
- **Temporada = SEMESTRE de calendario**, NO una ventana móvil de 6 meses. Hay dos
  temporadas por año: **1 ene – 30 jun** y **1 jul – 31 dic**. La fuente única del
  corte es `PlaySessionService.seasonStart([now])` (devuelve el 1/1 o el 1/7 del año
  en curso); la usan tanto el getter `pointsSeason` como la UI del ranking. Si cambiás
  la definición de temporada, cambiala **solo ahí**.
- Los puntos por período de **amigos** salen del backend (`GET /matches/ranking`,
  que agrupa y suma por email server-side sobre la tabla `matches`). Se escribe con
  staging+flush offline-resiliente: `resolvePending()` encola en
  `pending_matches::$userKey` y `SyncCoordinator._flushPendingMatches()` sube el
  lote con `POST /matches` (los ítems con `ok:false` quedan en el buffer).
  Mis propios puntos del período salen del historial local (frescos), los de amigos de
  esa tabla — así no hay doble conteo. "Total" sigue usando el acumulado `Profile.points`.

### Background / notificaciones (leer antes de tocar)

- **Referencia completa del sistema de detección** (estados, capas de
  background, reconciliación, gotchas, cómo verificarlo en la calle):
  [`docs/deteccion-partidos.md`](docs/deteccion-partidos.md).
- Samsung y otros fabricantes **matan** el proceso y el foreground-service. El
  arranque/cierre automático del partido con la app cerrada se hace con
  **alarmas exactas del SO** (`android_alarm_manager_plus`) en
  [`lib/services/session_alarms.dart`](lib/services/session_alarms.dart), con
  callbacks `@pragma('vm:entry-point')` que corren en un **isolate de background**.
- Esos isolates **no comparten memoria** con el principal: se comunican por
  `SharedPreferences` + `IsolateNameServer` (puerto). Si cambiás el estado
  persistido del partido, actualizá **ambos** lados (servicio principal + alarmas).
- Las notificaciones que requieren acción del usuario abren la app; los botones que
  ejecutan lógica usan `showsUserInterface: true` (si no, en background el handler
  es no-op).
- **Constantes duplicadas a propósito**: `session_alarms.dart` tiene copias de
  algunas constantes (`_kRadiusMeters`, `_kMinMatchSeconds`, …) porque el isolate no
  puede leer las del servicio. Si cambiás una, **cambiá su gemela**.
- **Aviso de reenganche** ("hace 2 días que no jugás"): alarma periódica
  inexacta (`kAlarmNudgeId`, cada 4 h) que solo lee prefs y muestra la
  notificación entre las 18 y las 22, escalonada 2/5/10 días con tope. Vive en
  `session_alarms.dart` porque `notifications_service.dart` **no sabe programar
  notificaciones** (no hay `zonedSchedule` ni `timezone`): la única forma de
  despertar la app en dos días es una alarma del SO. Su estado
  (`play_last_session`, `play_nudge_*`) lo deja masticado el isolate principal —
  el callback NO puede parsear `play_log`. Detalle en §5.6 de
  `docs/deteccion-partidos.md`.
- **No volver a pedir `USE_EXACT_ALARM`**: Play lo reserva para apps de alarma o
  calendario. Las alarmas exactas dependen de `SCHEDULE_EXACT_ALARM`, que el
  usuario puede no haber dado, así que toda one-shot va por `_oneShotAt` y se
  cancela con `_cancelOneShot` (deciden exacta/inexacta y dejan registro, visible
  en debug → "Diagnóstico de background"). Ver §8.6 de `docs/deteccion-partidos.md`.
- ⚠️ **El radar de respaldo tiene que seguir siendo `AndroidAlarmManager.periodic`.**
  Convertirlo en una cadena de one-shots exactas (donde cada callback programa el
  siguiente) **ya rompió la detección en background una vez**, y el fallo es mudo:
  el plugin invoca los callbacks sin `await`, así que el wakelock se suelta y el
  tick puede truncarse antes de reprogramar; y `exact: true` se descarta en
  silencio cuando falta el permiso. Con `periodic` el schedule lo mantiene
  Android. El porqué completo, en §8.4 de `docs/deteccion-partidos.md` — leelo
  antes de tocar esto.

### Textos legales: están en DOS lugares y se desincronizan

La política de privacidad y los términos viven **duplicados**: en la app
([`lib/data/legal_content.dart`](lib/data/legal_content.dart)) y en la web
(`web/src/i18n/es.json` y `en.json`, claves `privacy` / `terms` /
`deleteAccount`). La de la web es la URL que se carga en Play Console, y ya se
quedó atrás una vez: llegó a faltar la mitad de los datos de salud que la app
pide en el manifest. **Cualquier cambio en uno obliga a cambiar el otro**, y a
actualizar la fecha (`kLegalLastUpdated` en la app, `updated` en los tres
documentos de la web). Si sumás un permiso `health.READ_*`, además hay que
actualizar `docs/play-store/data-safety.md` y el formulario de Seguridad de datos
de Play Console.

### Permisos

- Política de pedidos (decisión de producto, jul 2026):
  - **Notificaciones**: diálogo directo del sistema UNA vez, en el primer
    arranque tras login/registro (`PermissionsModal.showOnceIfNeeded`). Si el
    usuario acepta, la fila ni aparece en el modal.
  - **Ubicación**: se pide EN CONTEXTO — al tocar "mi ubicación" en el mapa
    (`_goToMyLocation`) o desde el switch del modal (que encadena con
    "Permitir todo el tiempo" tras la divulgación destacada).
  - El **modal de permisos** ([`lib/widgets/permissions_modal.dart`](lib/widgets/permissions_modal.dart))
    en su flujo automático muestra SOLO lo que falta; abierto a mano desde el
    perfil muestra todo como panel de gestión.
  - Fuera de esos puntos, **no agregues auto-requests** en
    `initState`/`onMapCreated`/etc. La divulgación destacada de Google Play es
    obligatoria antes de pedir background ("Permitir siempre").

---

## 4. Codegen (freezed / json_serializable)

- Archivos generados: `lib/data/models.freezed.dart`, `lib/data/models.g.dart`.
  **No se editan a mano.**
- Después de tocar `@freezed` en `models.dart` **siempre** corré:
  `dart run build_runner build --delete-conflicting-outputs`.
- Si el build de codegen falla, suele ser por un `@Default` mal tipado o un import
  faltante. Los mapeos `fromApi`/`toApiJson` de los modelos planos (Court, Review,
  Friend, Pickup, CrewChat, CourtPost, PostComment, ChatMessage) son
  **manuales**: actualizalos vos (y su gemelo en `backend/src/domain/wire.ts`).

---

## 5. Rebranding (cambiar nombre / colores / identidad) sin romper nada

El branding está centralizado. Seguí este checklist en orden.

### 5.1 Colores y tipografía (bajo riesgo)

- **Todo el color y la tipografía** salen de [`lib/theme/app_theme.dart`](lib/theme/app_theme.dart):
  - `AppColors`. La paleta está **alineada con el sitio web**
    (`web/src/styles/tokens.css`): azules muy oscuros, no negro puro. La rampa de
    superficies, de más oscura a más clara, es
    `lilac` #080E18 → `bg` #0D141E → `bgElev` #141B26 → `card`/`panel` #1A202A.
    - `lilac` es el fondo de **Canchas y Social**, más oscuro que `bg` a propósito.
    - `bgElev` es un paso **intermedio** entre `bg` y `card`: los modales se
      pintan con `bgElev` y sus secciones con `card`, así que igualarlos aplana
      los sheets y los diálogos.
    - Acento `accent` #FF6B1A (idéntico al del sitio) / `accentDark`; estados
      `open`/`busy`/`closed`; borde `line` #2B3444.
    - `sun`/`red`/`cream`/`olive`/`blush` son **aliases históricos** de `bg` y
      `charcoal`/`paper`/`glass` de `bgElev`: se conservan para no romper
      call-sites, pero ya no tienen color propio.
    - `lineWarm`, `inkVariant`, `inkMuted` existen pero **todavía no se usan**:
      son los tokens cálidos del sitio, para una pasada futura. La jerarquía
      secundaria de la app se sigue expresando con `AppColors.white(op)`.
  - **Lenguaje visual** (dic 2026, el mismo que la web). Aplicado en mapa,
    filtros, lista y detalle de canchas, Crear, crear pickup y Perfil (con Amigos,
    Crew, notificaciones, gráficos, detalle de sesión y sus hojas); las pantallas
    que faltan (ingreso, chat de pickup, Social) todavía tienen restos del anterior.
    - Titulares en Anton (`displayTitle`), grandes y **sin halo ni sombra**. Sin
      etiqueta chica arriba del título.
    - Texto normal en minúscula: nada de MAYÚSCULAS espaciadas en rótulos. Mínimo
      13 px, y el texto secundario no baja de `AppColors.white(0.65)`.
    - Sobre naranja va `AppColors.onAccent` (oscuro), nunca blanco: no contrasta.
    - El naranja es para la acción principal, lo elegido y lo destacado; un ícono
      cualquiera va en blanco.
    - Marcas de identidad: las líneas de cancha (`CourtLinesPainter`) y el corte en
      diagonal (`SlantClipper`), SOLO en fotos y bloques de color. Los controles
      son píldoras de 44 px o más. La foto grande del detalle no se corta: se
      funde con el fondo en degradé (decisión de producto).
    - Secciones separadas por aire y `SectionTitle`, no por cajas apiladas. Los
      formularios usan `hairlineField`.
    - **Animaciones**: solo si explican algo (de dónde viene, qué cambió) o
      premian. Transiciones por debajo de 450 ms, sin rebotes; la única larga es
      `SessionRewardSheet`, y se saltea tocando. Todas respetan
      `MediaQuery.disableAnimations`. La foto que vuela al detalle no es un
      `Hero` (el detalle es una capa de `MainShell`, no una ruta): si sumás otra
      lista de canchas, usá `CourtPhoto` con tag `<pestaña>:<id>`.
    - `AppFx.ambientShadow()` es para lo que flota sobre el mapa. Los halos
      (`accentGlow`, `inkGlow`) y `hardShadow` quedan solo por las pantallas
      viejas: no los uses en algo nuevo.
  - `AppText`, con un helper por rol tipográfico. Las tres familias son **las
    mismas que la web** (`web/src/styles/tokens.css`) y están **bundleadas** en
    `assets/fonts/` (no se bajan en runtime):

    | Helper | Familia | Rol |
    | --- | --- | --- |
    | `AppText.display()` | Anton | titulares |
    | `AppText.archivo()` | Anybody | etiquetas y títulos de sección |
    | `AppText.grotesk()` | Archivo Narrow | texto corrido |

  - **Anybody y Archivo Narrow son fuentes variables**: el `fontWeight` solo no
    mueve el trazo, hace falta el eje `wght` vía `fontVariations`. Los helpers
    ya mandan las dos cosas; si escribís un `TextStyle` a mano con esas
    familias, acordate de la variación o vas a ver todo en peso 400.
  - **Anton viene en un solo peso** (400) y sin itálica: pasarle `weight` no
    cambia nada.
  - `GoogleFonts` sigue en uso **solo** para las fuentes cosméticas de clan que
    elige el usuario (`clanFontStyle` en `lib/data/cosmetics.dart`), no para la
    tipografía de la app.
- Cambiá los valores ahí y se propaga a toda la app. **No** hay colores hardcodeados
  sueltos que valga la pena migrar salvo tints puntuales (buscá `Color(0x...)` en
  `profile_screen.dart` si querés afinar).

### 5.2 Nombre visible ("1of1")

El string `"1of1"` aparece como marca en varios lugares. Al renombrar, cambiá
**todos**:

- `lib/main.dart` → `MaterialApp(title: ...)`.
- `lib/widgets/app_loader.dart` → texto del loader de arranque.
- Notificaciones y textos: `play_session_service.dart` (`notificationTitle`),
  `session_alarms.dart`, `sync_coordinator.dart`, `geofence_service.dart`,
  `permissions_modal.dart`. (Buscá `1of1` en `lib/`.)
- Nombre de la app en el launcher:
  - Android: `android:label` en `android/app/src/main/AndroidManifest.xml`.
  - iOS: `CFBundleDisplayName` / `CFBundleName` en `ios/Runner/Info.plist`.

> El nombre de la clase raíz `OneOfOneApp` es interno: renombrarla es cosmético y
> opcional (si lo hacés, ajustá el import/uso en `main.dart`).

### 5.3 Package / applicationId (alto riesgo — cambia identidad de instalación)

Hoy es `com.buschfranco.oneofone` (el histórico `com.example.triplesapp` se
migró para cumplir requisitos de las tiendas). Cambiarlo de nuevo es opcional y
**rompe la actualización in-place** (hay que desinstalar).
Si lo hacés, cambiá **de forma consistente**:

- `android/app/build.gradle` → `namespace` y `applicationId`.
- Carpeta del `MainActivity.kt`:
  `android/app/src/main/kotlin/com/buschfranco/oneofone/MainActivity.kt` (mover a
  la ruta del package nuevo y actualizar el `package` del archivo).
- iOS: `PRODUCT_BUNDLE_IDENTIFIER` en `ios/Runner.xcodeproj/project.pbxproj`.
- El `name:` de `pubspec.yaml` (`triplesapp`) afecta los imports
  `package:triplesapp/...`; si lo cambiás, hay que actualizar **todos** los imports.
  **Recomendación:** salvo necesidad real, no toques `pubspec name` ni el package —
  el costo/riesgo es alto y el usuario ya no ve ese identificador.

### 5.4 Íconos / assets

- Ícono de app: assets nativos en `android/app/src/main/res/mipmap-*` e
  `ios/Runner/Assets.xcassets`. El glyph in-app es `lib/widgets/bball_glyph.dart`.

---

## 6. Convenciones y gotchas

- **`flutter analyze lib` está en CERO issues.** Mantenelo así: cualquier cosa
  que aparezca es de tu cambio, no ruido preexistente.
- **google_maps_flutter_android está pineado a `2.19.7`** en `pubspec.yaml`: la
  2.19.8 migró a Pigeon/Kotlin y **rompe el build**. No lo actualices sin verificar.
- **Windows/adb:** `adb` no está en PATH; usá la ruta completa (§0).
- **Respaldo en el servidor:** todo estado local que el usuario NO pueda
  reconstruir tiene que respaldarse en el backend, o reinstalar la app lo borra
  (ya pasó). El historial de sesiones, las rachas pasadas, los favoritos y los
  bloqueados viajan por `/sync/*` (`backend/src/sync`, `SyncCoordinator._syncHistory`).
  **La excepción son los datos de salud**: nunca salen del teléfono, y el servidor
  además los descarta con una lista blanca. Si agregás un campo a una sesión,
  decidí si viaja y actualizá `PlaySession.toSyncJson` **y** la lista blanca de
  `sanitizeSessionData`; hay un test que falla si se cuela salud.
- **Salud: solo wearables.** `HealthService` descarta todo lo que escribió el
  propio teléfono en Health Connect (`_phoneOrigins`: el conteo de Android,
  Play Services, Google Fit): en un partido el celu queda en el bolso. Si el
  reloj no manda calorías, se estiman desde su pulso (Keytel) con el peso y el
  sexo del usuario, que son opcionales y se guardan SOLO en el celu
  (`Session.setBody`).
- **Las estadísticas del perfil son por mes** (`data/stats_period.dart`): por
  defecto el mes en curso, y `PillBar` deja ver el total o un mes anterior.
  El mismo período manda en "Estadísticas de juego" y en "Estado". Salen del
  historial local (hasta 500 sesiones, `kMaxLocalSessions`). La salud no se respalda: al conectar
  Salud o restaurar el historial, `_backfillHealth` la vuelve a leer de Health
  Connect usando el horario de cada sesión, pero 30 días es el tope que da
  Android; los meses más viejos quedan sin "Estado" tras reinstalar.
- **Datos por usuario:** cualquier estado local nuevo debe ir namespaced por
  `userKey` (patrón `base::$userKey`) para no filtrarse entre cuentas. Al cerrar
  sesión, limpialo (`resetForLogout` / `clearForLogout`).
- **Batch, no spam:** las escrituras de stats van por `stageStats()` + `flush()`
  (cada ~2 min / al pausar / al cerrar), no una petición por evento. La presencia
  "Jugando" sí se escribe al instante (con reintento vía `_dirty`).
- **Fallback offline:** si el backend falla o no hay `API_BASE_URL`, la app
  degrada a listas vacías/mock y no debe crashear. Mantené ese comportamiento (try/catch que preserva el fallback).
- **Isolates de background:** `Date.now()`/red/estado compartido se manejan distinto
  ahí. Si algo "no anda con la app cerrada pero sí abierta", el problema está en el
  isolate (§3).

---

## 7. Checklist antes de dar por terminado un cambio

1. `flutter analyze lib` → 0 issues nuevos.
2. Si tocaste `@freezed` → corriste `build_runner` y compila.
3. Si agregaste un campo de la BD → está en `fromApi`/`toApiJson` (app), en
   `prisma/schema.prisma` con su migración corrida, y en `domain/wire.ts`.
4. Si tocaste estado del partido → revisaste el **servicio principal y**
   `session_alarms.dart` (isolate), y las constantes gemelas.
5. Estado local nuevo → namespaced por usuario y limpiado en logout.
6. `flutter build apk --release --dart-define-from-file=dart_defines.json` compila.
7. Commit/push **solo si el usuario lo pidió**.
