# Formulario "Seguridad de los datos" (Data Safety) — Play Console

Guía para completar el cuestionario de Play Console (Política de la app →
Seguridad de los datos), basada en lo que la app realmente recopila (revisé el
código: permisos declarados, endpoints del backend, campos del perfil).

**Importante:** este formulario lo completa Google directamente en Play
Console con un wizard de preguntas — acá te dejo las respuestas ya resueltas
para que las tipees ahí. Nadie más que vos puede enviarlo (queda asociado a tu
cuenta de desarrollador).

> **Cargado en Play Console el 26/12/2026** con las respuestas de abajo.

## ¿Recopila o comparte datos del usuario?

**Sí.**

## Cifrado en tránsito

**Sí** — todo el tráfico va por HTTPS (API en la VPS detrás de Cloudflare).

## ¿El usuario puede pedir que se borren sus datos?

**Sí, por dos vías** (Play exige que exista una accesible sin instalar la app):
- **In-app**: botón "Eliminar cuenta" (Perfil → Ajustes) — borra al instante.
- **Web**: `https://buschfranco.github.io/1of1/eliminar-cuenta` (+ `/en/` en
  inglés) — para quien no tenga la app instalada, con instrucciones de pedirlo
  por email. Esta es la URL que va en Play Console → App content → Delete
  account. Ambas describen lo mismo que borra el backend (`ProfilesService.
  deleteAccount`, que borra de verdad desde la 1.2.5): perfil, historial,
  reseñas, publicaciones, amistades, pickups/chats y mensajes. Las copias de
  seguridad vencen a los 90 días.

## Tipos de datos a declarar

Todo: se recopila, **no se comparte**, no es "temporal".

| Categoría | Dato | ¿Opcional? | Propósito |
|---|---|---|---|
| Ubicación | Aproximada y precisa (se envían para el mapa y las rutas; no se guardan) | Sí | Funcionalidad |
| Información personal | Nombre, email, ID de usuario | No | Funcionalidad, gestión de cuentas |
| Información personal | Teléfono | Sí | Funcionalidad |
| Información personal | Otra información (fecha de nacimiento, obligatoria al registrarse; ciudad) | No | Funcionalidad, cumplimiento (edad mínima) |
| Fotos | Avatar de Google y fotos de cancha | Sí | Funcionalidad |
| Mensajes | Otros mensajes (chat de pickups) | Sí | Funcionalidad |
| Actividad | Interacciones con la app | No | Funcionalidad, análisis |
| Actividad | Otro contenido del usuario (reseñas, publicaciones, comentarios) | Sí | Funcionalidad |
| Actividad | Otras acciones (sesiones de juego, "me gusta") | No | Funcionalidad |
| IDs | ID de instancia de Firebase Analytics | No | Análisis |

**Salud: NO se declara como recopilada.** Para Google "recopilar" es sacar el
dato del dispositivo, y la salud nunca sale del teléfono (`toSyncJson` y la lista
blanca de `backend/src/sync`). Si algún día se sube, hay que declararla.

> ⚠️ **Esta lista tiene que coincidir con `AndroidManifest.xml` y con la política de
> privacidad publicada.** Google contrasta las tres cosas al revisar el permiso de
> Health Connect, y un dato que la app lee pero la política no nombra es causa
> conocida de rechazo. Si agregás un `health.READ_*`, actualizá **también** el
> formulario de Seguridad de datos en Play Console (vive allá, no en este repo).

**Sobre "compartir con terceros":** usamos Hetzner (servidor), Cloudflare (red y fotos)
y Google (Maps, Sign-In, Firebase Analytics) como **proveedores de servicio** para operar la app,
no como terceros a quienes se "comparten" los datos con fines propios de ellos
— esa es la distinción que hace el formulario de Google. Si tenés dudas al
completarlo, la guía oficial lo aclara: un proveedor que solo procesa datos en
tu nombre no cuenta como "compartir datos" en el sentido del formulario.

## Salud, ubicación en segundo plano y servicio en primer plano

Van en declaraciones aparte. Textos y guion del video:
[`declaraciones-permisos.md`](declaraciones-permisos.md).
