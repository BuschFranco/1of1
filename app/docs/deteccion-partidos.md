# Sistema de detección de sesiones de juego

Documento de referencia del **núcleo de la app**: cómo 1of1 detecta que estás
jugando en una cancha, arranca la sesión sola, la cierra sola, y cómo logra
todo eso incluso con la app minimizada, cerrada o con el celu suspendido —
sin rastrear tu ubicación de forma continua.

> **Vocabulario.** Lo que este sistema detecta es una **sesión de juego**: tu
> estancia en la cancha, de que llegás a que te vas, con un solo cronómetro.
> Adentro puede haber **varios partidos** y entrenamientos, que el usuario carga
> en el desglose al cerrarla (`PlaySession.gamesPlayed` / `trainingsDone`).
> En este documento "sesión" es siempre la de juego, nunca la de cuenta.
> El archivo se sigue llamando `deteccion-partidos.md` porque está enlazado
> desde `CLAUDE.md` y desde comentarios del código.

> **Archivos involucrados**
>
> | Archivo | Rol |
> | --- | --- |
> | `lib/services/play_session_service.dart` | Cerebro: estados, dwell, gracia de salida, cronómetro, puntos. Corre en el isolate principal (app viva). |
> | `lib/services/session_alarms.dart` | Alarmas exactas del SO + callbacks en isolate de background (app muerta). |
> | `lib/services/geofence_service.dart` | Geofences del SO (native_geofence): despiertan la app al cruzar el radio de una cancha. |
> | `lib/services/sync_coordinator.dart` | Cablea todo: registra/quita geofences y radar según sesión + preferencia + permiso. |
> | `lib/services/app_permissions.dart` | Chequeo/pedido de permisos (ubicación, "Siempre", notifs, alarmas exactas, batería). |
> | `lib/widgets/permissions_modal.dart` | UI de permisos ("Detección automática" = background). |

---

## 1. La idea en una frase

Si permanecés **≥ 6 minutos** dentro de un radio de **110 m** de una cancha,
la sesión **arranca sola**. Si salís del radio y seguís afuera **6 minutos**
continuos, la sesión **se cierra sola**. Todo lo demás del sistema existe
para que esas dos frases sigan siendo ciertas con la app minimizada, cerrada,
el proceso muerto por el fabricante o el celu en Doze.

## 2. Constantes que gobiernan el sistema

Viven arriba de `play_session_service.dart`. **No dupliques estos números en
otro lado** — con una excepción deliberada, ver §8.1.

| Constante | Valor | Qué controla |
| --- | --- | --- |
| `radiusMeters` | 110 m | Radio de detección alrededor de cada cancha (igual al de las geofences, `kCourtGeofenceRadius`). |
| `dwellThreshold` | 6 min | Permanencia continua dentro del radio para arrancar el partido. |
| `exitGrace` | 6 min | Tiempo continuo fuera del radio para cerrar el partido. |
| `gpsJitterGrace` | 15 s | Tolerancia a saltos de GPS: una lectura suelta fuera (o dentro) del radio no resetea nada hasta sostenerse este tiempo. |
| `dwellSnooze` | 2 h 30 min | "No juego": silencia el detector de ESA cancha (también aplica al DETENER manual). |
| `snoozeExitClear` | 2 min | Lecturas continuas fuera del radio para limpiar el snooze solo (te fuiste de verdad). |
| `minMatch` | 13 min | Duración mínima para que un partido cuente (menos = cancelado, no suma nada). |
| `resumeGapMax` | 3 min | Si el "latido" del partido persistido es más viejo que esto al reabrir, el proceso estuvo muerto: se cierra con el tiempo del último latido en vez de resumir inflado. |
| `endNotifLeadTime` | 3 min | Cuánto antes del cierre automático se avisa "tu partido se cierra pronto". |
| `batteryEndPercent` | 5 % | Batería mínima (sin cargar) antes de cerrar el partido para proteger la info. |
| `pointsTimeCap` | 3 h | El tiempo deja de sumar puntos acá. Es TAMBIÉN el trigger de la pregunta de partido largo "¿Seguís jugando?" (§3.1): mismo número, un solo umbral. |
| `confirmTimeout` | 20 min | Ventana para responder la pregunta de las 3h. Sin respuesta → el partido se CANCELA por completo (sin puntos, sin historial, sin tiempo). |
| `overtimeMax` | 1 h | Yapa máxima tras responder "Sí": a las 4h netas (3h + 1h) el partido se cierra y GUARDA solo. |
| `_sampleEvery` | 10 s | Cadencia del muestreo GPS con la app abierta. |
| `_kRadarEvery` (session_alarms) | 15 min | Cadencia del radar de respaldo en background. Peor caso de demora de detección. |
| `_kWatchdogEvery` (session_alarms) | 30 min | Cadencia del watchdog que revive el radar si dejó de tickear (§8.4.1). |
| `_kRadarStaleAfter` (session_alarms) | 35 min | Sin tick del radar en más de esto, el watchdog lo da por muerto y lo re-arma. |

Además el filtro de calidad: `_evaluate` **descarta** cualquier lectura con
`accuracy > radiusMeters * 1.5` (165 m) — una lectura peor que eso no sirve
para decidir sobre un radio de 110 m.

## 3. Máquina de estados

El servicio está siempre en uno de estos estados (por usuario, namespaced):

```
                 entra al radio                 6 min continuos adentro
   ┌─────────┐ ────────────────▶ ┌──────────┐ ─────────────────────▶ ┌──────────┐
   │  IDLE   │                   │  DWELL   │                        │ PLAYING  │
   │ (nada)  │ ◀──────────────── │ (cuenta  │                        │ (partido │
   └─────────┘   >15s afuera     │regresiva)│                        │ en curso)│
        ▲        (jitter grace)  └──────────┘                        └────┬─────┘
        │                                                                 │ sale del radio
        │                                                            ┌────▼─────┐
        │            vuelve al radio >15s continuos                  │  EXIT    │
        │          ◀───────────────────────────────────────────────  │  GRACE   │
        │                                                            │ (cuenta  │
        │        6 min continuos afuera                              │de cierre)│
        └──────────────────────────────────────────────────────────  └──────────┘
                 → partido queda PENDIENTE DE RESULTADO ("¿Cómo te fue?")
```

- **DWELL**: al entrar al radio, `_beginDwell()` arranca la cuenta regresiva,
  programa la **alarma exacta de arranque** a +6 min y prende el foreground
  service (ver §5.2) para que la cuenta siga aunque minimices.
- **PLAYING**: `_startSession()` es idempotente (si la alarma y el stream
  intentan arrancar el mismo partido, no se duplica). Cancela la alarma de
  arranque y programa la vigilancia periódica de batería.
- **EXIT GRACE**: `_beginExitGrace()` marca desde cuándo estás afuera,
  programa la **alarma exacta de cierre** a +6 min y una **alarma de aviso**
  a -3 min del cierre. Si volvés al radio (15 s continuos adentro), se cancela
  todo y la notif vuelve a "jugando".
- Al cerrar, el partido queda **pendiente de resultado**: la app pregunta
  "¿Cómo te fue?" y recién ahí `resolvePending()` computa puntos, logros,
  historial y lo encola en `pending_matches` para subir con `POST /matches`.
- El sheet de "¿Cómo te fue?" (`_MatchStatsSheet` en `screens/main_shell.dart`)
  va en cuatro pasos: qué hiciste → el marcador → el formato → los puntos. Dos
  reglas que **no** hay que revertir:
  - **El resultado se DERIVA del marcador**, no se elige. Pedirlo a mano y
    cargar las victorias aparte permitía contradecirse, y `displayResult` lo
    tapaba mostrando lo contrario de lo elegido.
  - **Un solo modo de carga de puntos a la vez** (total / por valor de tiro /
    por partido). Antes los tres convivían sin validarse entre sí y se podía
    guardar un total que no cuadraba con su propio desglose.

### 3.1 Partido largo: AWAITING CONFIRM (pregunta de las 3h)

A las **3 h de juego NETO** (`pointsTimeCap` — el mismo umbral donde el tiempo
deja de sumar puntos), PLAYING entra en un sub-estado de pausa forzada:

```
              3h de juego neto               ┌─ "SÍ, SIGO"  → reanuda con 1h de tope:
   ┌──────────┐ ─────────────▶ ┌──────────┐  │   a las 4h netas cierra y GUARDA solo
   │ PLAYING  │                │ AWAITING │──┤   (+ snooze 2:30hs + botón manual)
   │          │                │ CONFIRM  │  ├─ "NO, TERMINÉ" → cierra normal (tiempo
   └──────────┘                │ (pausado)│  │   congelado en 3h) + snooze 2:30hs
                               └──────────┘  └─ sin respuesta en 20 min → cierra y
                                                 GUARDA (tiempo de la pregunta) + snooze
```

- El cronómetro y la detección quedan **congelados** (reutiliza el mecanismo
  de pausa) hasta que el usuario responda — por notificación con botones
  SÍ/NO (`showContinueCheck`, canal con sonido) o por el banner del mapa.
- **"Sí, sigo"**: la espera no cuenta como tiempo jugado; hay **1 h más como
  máximo** (`overtimeMax`). A las 4 h netas el partido se cierra solo, se
  **guarda normal** (pendiente de resultado) y se avisa "llegaste al tiempo
  límite". No se vuelve a preguntar.
- **"No, terminé"**: cierre normal con el tiempo congelado en las 3 h — queda
  pendiente de "¿Cómo te fue?" y suma como cualquier partido.
- **Sin respuesta en 20 min** (`confirmTimeout`): la sesión se **cierra y se
  guarda** con el tiempo congelado en la pregunta (como "No, terminé"), con
  aviso "Cerramos tu sesión de juego". Termina en el momento de la pregunta,
  no a los 20 min, para que salud lea la ventana jugada. Antes se descartaba
  entera y se perdían 3 h de juego (`closeOnTimeout` / `alarmConfirmTimeoutCallback`).
- Los tres desenlaces (límite / No / timeout) aplican el **snooze de 2 h 30 min**
  de la cancha (mismo flujo que "No juego"): el celu sigue en el radio y sin eso
  arrancaría otra cuenta regresiva al instante. Queda el botón **"Iniciar
  partido"** manual en el mapa.
- No se pregunta si hay **gracia de salida** en curso (el partido ya se está
  cerrando) ni durante una **pausa manual** (el umbral es juego neto, la
  pausa lo corre). Todo el flujo funciona con la app cerrada vía las alarmas
  100016/100017/100018 (§5.4) y se reconcilia al reabrir.

Casos especiales:

- **"No juego"** (banner o notificación) y **DETENER manual**: silencian el
  detector de esa cancha por 2 h 30 min (`dwellSnooze`). El arranque queda manual
  ("Iniciar partido") mientras sigas ahí; si te vas 2 min continuos, el snooze
  se limpia solo.
- **Pausa manual**: congela el cronómetro Y la detección (no arranca gracia
  ni cierra nada mientras está pausado).
- **Batería crítica** (≤5 % sin cargar): cierra el partido en curso para no
  perder el registro antes de que el SO mate la app.

### 3.2 Línea de tiempo de un partido (todos los tiempos, de punta a punta)

| Momento | Qué pasa | Tiempo |
| --- | --- | --- |
| **0'** | Entrás al radio de **110 m** → arranca la cuenta regresiva (dwell) + alarma de arranque. | — |
| **0'–6'** | Cuenta regresiva. Un salto de GPS afuera se tolera hasta **15 s** continuos antes de resetearla. | `dwellThreshold` 6 min |
| **6'** | **El partido arranca solo** (ticker, stream, alarma o radar — el que llegue primero; es idempotente). | — |
| en curso | Cronómetro visible; "latido" persistido cada **30 s**; muestreo GPS cada **10 s** (app abierta o FGS); radar cada **15 min** (proceso muerto); chequeo de batería cada ~**20 s** en vivo y cada **15 min** por alarma. | — |
| < 13' | Si el partido termina antes de **13 min**, se descarta: no suma nada. | `minMatch` 13 min |
| salís del radio | Arranca la **gracia de salida**: **6 min** continuos afuera para cerrar. Aviso "se cierra pronto" cuando faltan **3 min**. Si volvés **15 s** continuos adentro, se cancela. La gracia CUENTA como tiempo jugado. | `exitGrace` 6 min · `endNotifLeadTime` 3 min |
| **1:30 h** | El multiplicador de puntos por duración llega a su tope (×1.8). | `multiplierCap` 90 min |
| **3 h netas** | El tiempo deja de sumar puntos Y salta la **pregunta "¿Seguís jugando?"**: el cronómetro se PAUSA hasta que respondas. | `pointsTimeCap` 3 h |
| +20' sin respuesta | Se **cierra y GUARDA** con el tiempo de la pregunta (pendiente de "¿Cómo te fue?") + snooze 2 h 30 min + botón manual. | `confirmTimeout` 20 min |
| respondés "No" | Cierre normal con el tiempo congelado en 3 h (pendiente de "¿Cómo te fue?") + snooze 2 h 30 min + botón manual. | — |
| respondés "Sí" | Reanuda (la espera no cuenta) con **1 h más** como máximo. | `overtimeMax` 1 h |
| **4 h netas** | **Tope duro**: cierra y GUARDA solo + "llegaste al tiempo límite" + snooze 2 h 30 min + botón manual. | 3 h + 1 h |
| tras cerrar/cancelar | La cancha queda silenciada **2 h 30 min** ("No juego"/DETENER/límite/timeout): arranque solo manual. El snooze se limpia si estás **2 min** continuos fuera del radio. | `dwellSnooze` 2 h 30 min · `snoozeExitClear` 2 min |
| al reabrir la app | Si el latido quedó > **3 min** viejo (proceso muerto), se guarda con el tiempo del último latido. Una sesión activa de > **6 h** se guarda hasta el último latido (o la pregunta de 3 h), con tope de 4 h. | `resumeGapMax` 3 min · tope 6 h |
| batería ≤ **5 %** | (Sin cargar) el partido se cierra para proteger el registro. | `batteryEndPercent` |

## 4. Qué NO hace el sistema (decisión de diseño)

**No hay rastreo continuo de GPS en segundo plano.** Lejos de toda cancha y
con la app minimizada/cerrada, **no corre ningún código de la app** y no se
toma ningún fix. Esto es deliberado:

1. **Batería**: el copy del modal lo promete ("No gasta batería extra: solo
   se usa cuando estás en una cancha"). Un stream continuo 24/7 sería
   inaceptable.
2. **Privacidad / política de Google Play**: la divulgación destacada declara
   que solo guardamos *en qué cancha jugaste*, no tus coordenadas. No
   necesitamos el recorrido, solo los cruces de borde.

**Consecuencia visible (y esperada)**: al reabrir la app después de tenerla
minimizada, el puntito azul del mapa "salta" a tu ubicación actual. Eso es la
primera muestra del ticker al volver al frente — **no** es señal de que la
detección en background esté rota. La detección no depende de ese puntito.

## 5. Las cinco capas de detección

Ordenadas de más precisa a más resiliente. Cada capa cubre el modo de falla
de la anterior; la detección funciona si **al menos una** está viva.

### 5.1 Ticker en foreground (app abierta)

`Timer.periodic` de 1 s en el isolate principal. Cada 10 s (`_sampleEvery`)
llama `getCurrentPosition` y pasa el fix a `_evaluate()`. También refresca la
UI de cuentas regresivas y persiste el "latido" del partido cada 30 s. Solo
corre con la app viva; al minimizar, el SO suspende los timers de Flutter.

### 5.2 Foreground service con stream (app minimizada, EN una cancha)

`_startStream()` abre un `getPositionStream` de geolocator con
`ForegroundNotificationConfig`: Android eleva el proceso a **servicio en
primer plano** (con notificación persistente), lo que lo exime de la
suspensión. Config clave en Android: `distanceFilter: 0` +
`intervalDuration: 10s` — updates **por tiempo**, no por distancia, porque el
caso típico del dwell es estar **quieto** en la cancha (con filtro por
distancia no llegaría ningún update y la cuenta nunca se resolvería).

Se prende SOLO cuando tiene sentido (su notificación queda justificada):
- al empezar un dwell (`_beginDwell`), aunque la app esté abierta — así al
  minimizar la cuenta sigue;
- al entrar a la zona de una cancha por geofence (`enterCourtArea`), si la
  detección automática está activa;
- al adoptar un partido/dwell que una alarma arrancó en background.

Se apaga al salir de la zona sin partido en curso (`leaveCourtArea`), al
apagar la preferencia, al cerrar sesión, o cuando `_evaluate` te ve fuera de
toda cancha sin background habilitado. **Si hay partido en curso NO se corta
al salir del radio**: se queda vivo durante la gracia para poder cerrar el
partido de forma confiable.

Nunca pide permisos: si no hay al menos "mientras se usa", retorna sin hacer
nada (los permisos los pide el modal, ver §7).

### 5.3 Geofences del SO (app cerrada — vía rápida)

`GeofenceService.syncCourts()` registra cada cancha con coordenadas (máx 95,
margen bajo el límite de 100 de Android) como geofence en **Google Play
Services**. El SO vigila los bordes con su propio motor de bajo consumo, sin
mantener la app viva ni notificación persistente, y ejecuta
`geofenceTriggered` en un isolate al cruzar un borde
(`notificationResponsiveness: 1 min`).

El callback tiene dos caminos:
- **App viva**: reenvía el evento por `IsolateNameServer` al isolate
  principal → `enterCourtArea()` / `leaveCourtArea()` (prende el FGS o
  arranca la gracia).
- **App muerta, ENTER**: siembra la permanencia (§8.1.2), **cancela la alarma
  de cierre** si estabas en gracia de salida (volviste a tiempo y no hay
  isolate principal que la cancele) y **cancela la confirmación de salida** si
  habías salido hace menos de un minuto (§8.1.4).
- **App muerta, EXIT**: si la salida es de la cancha con permanencia sembrada,
  programa la **confirmación de salida** a 1 min (§8.1.4). El EXIT durante un
  partido en curso lo sigue cubriendo el radar (§5.5).

### 5.4 Alarmas exactas del SO (los momentos críticos, app en cualquier estado)

`android_alarm_manager_plus` con `exact + wakeup + allowWhileIdle +
rescheduleOnReboot` (y fallback a inexacta si el usuario revocó "Alarmas y
recordatorios" en Android 14+). Los callbacks son `@pragma('vm:entry-point')`
y corren en un **isolate de background** a la hora exacta, aunque la app esté
cerrada o el celu en Doze. Cada alarma persiste su "objetivo" en
SharedPreferences para que el callback sepa qué hacer sin memoria compartida.

| Alarma | ID | Cuándo se programa | Qué hace el callback |
| --- | --- | --- | --- |
| **Arranque** | 100011 | Al empezar un dwell, a +6 min | Verifica que sigas en la cancha (best-effort; sin fix arranca igual) → persiste la sesión activa, notifica "¡Arrancó tu partido!", escribe presencia vía `PATCH /me/presence`, arranca vigilancia de batería. |
| **Cierre** | 100012 | Al empezar la gracia, a +6 min | Verifica que sigas afuera (sin fix, cierra: la salida ya se detectó hace 6 min) → mueve la sesión activa a "pendiente de resultado", notifica, limpia presencia. |
| **Aviso** | 100014 | Junto con la de cierre, a -3 min | "Tu partido se cierra en 3 minutos. Volvé a la cancha para seguir jugando." Solo si la gracia sigue vigente y seguís afuera. |
| **Batería** | 100013 | Al arrancar un partido, periódica 15 min | Si el partido sigue y la batería ≤5 % sin cargar, cierra para proteger el registro. |
| **Radar** | 100015 | Ver §5.5 | — |
| **Pregunta 3h** | 100016 | Al arrancar el partido, a +3 h (reprogramada al reanudar una pausa: el umbral es juego neto) | Si el partido sigue (sin gracia ni pregunta previa): estampa `confirmAskedAtMillis` en la sesión activa ("pausa" en background), muestra "¿Seguís jugando?" con SÍ/NO y programa el timeout. |
| **Timeout pregunta** | 100017 | Al preguntar, a +20 min | Si nadie respondió (el flag sigue en la sesión activa): cierra y GUARDA la sesión con el momento de la pregunta como fin, snooze 2 h 30 min de la cancha, notifica "Cerramos tu sesión de juego". |
| **Reenganche** | 100020 | Al loguear y al tocar el switch, **periódica 4 h** | Ver §5.6. **No toma GPS ni red**: solo lee prefs. |
| **Cierre duro 4h** | 100018 | Al responder "Sí", a +1 h de juego neto | Cierra y GUARDA el partido (pendiente de resultado) con el tope como fin, snooze 2 h 30 min, notifica "Llegaste al tiempo límite". |
| **Salida del dwell** | 100021 | Al salir del radio con permanencia sembrada, a +1 min | Confirma con GPS que seguís afuera (sin fix NO cancela) → cancela el arranque pendiente y las dos notificaciones de la permanencia. Ver §8.1.4. |

Detalle importante del arranque en background: la sesión que escribe la
alarma va **sin** `lastSeenMillis` a propósito. Su ausencia le dice a
`_restore()` que ese partido lo arrancó una alarma con el proceso muerto (no
hay latidos que exigir) y debe **resumirlo**, no cerrarlo por "gap".

### 5.5 Radar de respaldo (app muerta — red de seguridad, cada 15 min)

Los fabricantes (Samsung especialmente) matan procesos, estrangulan geofences
y foreground services. El radar es el plan Z: una **alarma periódica del SO**
(`kAlarmRadarId`, cada 15 min, sobrevive reinicios con `rescheduleOnReboot`)
despierta un isolate que toma **UN solo fix** (timeout 8 s) y espeja lo que
haría `_evaluate`. Que sea periódica y no una cadena de one-shots es
deliberado y no negociable: ver §8.4. Un watchdog aparte lo revive si dejó de
tickear (§8.4.1).

- **Sin partido ni dwell sembrado** → si estás dentro del radio de alguna
  cancha (usa el cache `courts_geo_cache` que escribe SyncCoordinator, porque
  el isolate no puede leer el catálogo en memoria), **siembra la
  permanencia**: programa la alarma de arranque a +6 min y muestra la
  notificación de cuenta regresiva. Respeta el snooze de "No juego".
- **Con partido en curso** → si estás fuera del radio y no hay gracia
  programada, **arranca la gracia de salida** (persiste `endsAtMillis` +
  alarma de cierre), igual que `_beginExitGrace`.
- En ambos casos deja el diagnóstico `last_bg_fix_millis` (ver §9) y hace
  ping al isolate principal por si está vivo.

Peor caso de demora de detección con todo lo demás muerto: **15 min** (la
cadencia del radar), + 6 min de dwell = el partido arranca como muy tarde
~21 min después de llegar. La gracia de salida, ídem: cierre como muy tarde
~21 min después de irte, pero el cierre usa `endsAtMillis` como tope así el
tiempo jugado no se infla.

### 5.6 Aviso de reenganche ("hace 2 días que no jugás")

La única notificación que sale **sin que haya pasado nada en la cancha**. Vive
en `session_alarms.dart` por una razón de infraestructura, no de detección:
`notifications_service.dart` solo sabe mostrar notificaciones **inmediatas**
(no hay `zonedSchedule` ni el paquete `timezone`), así que lo único que puede
despertar a la app en dos días es una alarma del SO.

- **Alarma periódica cada 4 h, INEXACTA** (`kAlarmNudgeId`). Inexacta porque no
  hay deadline que cumplir: `exact: true` se descarta en silencio sin el
  permiso y gastaría el presupuesto que sí necesitan las alarmas del ciclo de
  juego. Periódica —y no una cadena de one-shots— por lo mismo que el radar
  (§8.4).
- **Solo dispara entre las 18:00 y las 22:00**, para no sonar de madrugada. El
  período (4 h) es ≤ el largo de la ventana (4 h) **a propósito**: una grilla de
  período `s` cae siempre dentro de una ventana de largo ≥ `s`, así que hay
  garantía de un tick por día caiga donde caiga la grilla. Con 6 h, una grilla
  17/23/05/11 se saltearía el día entero.
- **Escalera con tope**: avisa a los 2, 5 y 10 días, una vez cada uno, y después
  silencio hasta que vuelva a jugar. El mensaje de la última etapa dice que es
  el último.
- El callback es **barato a propósito**: prefs adentro, notificación afuera. Sin
  GPS y sin red, porque el plugin invoca los callbacks sin `await` y todo lo que
  venga después del primer `await` puede truncarse.
- Estado (namespaced, lo deja masticado el isolate principal porque el callback
  no puede parsear las 500 sesiones de `play_log`): `play_last_session` (última
  sesión **registrada**, no la última vez que abrió la app), `play_nudge_stage`,
  `play_nudge_last`, `play_nudge_ctx` (cancha habitual + racha, para
  personalizar) y `play_nudge_enabled` (el switch, en Perfil → Privacidad).
- Se cancela en `cancelAllPlayAlarms()` con el logout, junto con `kBgUserKey`.
- **Temporal:** mientras dure la prueba cerrada de Play, este mismo tick manda el
  recordatorio a testers (`tester_campaign.dart`), que ese día reemplaza al de
  reenganche. Cómo quitarlo: `docs/play-store/prueba-cerrada.md`.

## 6. Reconciliación: cómo se sincronizan los isolates

Los isolates de background **no comparten memoria** con el principal. El
contrato es: **SharedPreferences es la fuente de verdad persistida** (mismas
claves namespaced `base::$userKey` en ambos lados) + un ping best-effort por
`IsolateNameServer` (`oneofone_play_port`).

`reconcileFromPrefs()` corre en el isolate principal al **volver al frente**
(lifecycle `resumed`) y al recibir un ping, y adopta lo que las alarmas hayan
hecho mientras tanto:

1. **Alarma arrancó un partido** que no teníamos → adoptarlo (con su
   cronómetro corrido desde `startMillis`), re-armar el FGS, cancelar la
   alarma de arranque.
2. **Alarma cerró el partido** que creíamos en curso → cerrarlo en memoria.
3. **Quedó un pendiente de resultado** → adoptarlo (dispara "¿Cómo te fue?").
4. **El radar sembró un dwell** → adoptar la cuenta regresiva donde iba (no
   reiniciarla) y prender el FGS.
5. **El background MATÓ un dwell que teníamos en memoria** (confirmó la salida,
   o el arranque abortó) → limpiarlo. El paso 4 solo adopta, nunca limpia: sin
   este, el ticker seguía contando y arrancaba un **partido fantasma** a los
   6 min, y la notificación resucitaba apenas se re-renderizaba. Ver §8.1.4.

En sentido inverso, con la app viva el partido persiste un **latido**
(`_persistActive`) en cada evaluación y cada 30 s del ticker. Al reabrir, si
el latido quedó más viejo que `resumeGapMax` (3 min), el proceso estuvo muerto y
`_restore()` le pregunta al GPS: **si seguís en la cancha** (y el hueco no pasa
de `resumeAtCourtMax`, 45 min) la sesión se retoma entera; si no, se cierra con
el tiempo del último latido. Con el proceso muerto, el latido lo deja el radar
en cada tick que te encuentra adentro. Una sesión que se descarta por corta
**siempre avisa**, la cierre quien la cierre.

### Claves persistidas relevantes

| Clave (base) | Namespaced | Quién la escribe | Qué guarda |
| --- | --- | --- | --- |
| `play_active_session` | sí | servicio + alarmas | Partido en curso: `courtId`, `courtName`, `startMillis`, `endsAtMillis` (si hay gracia), `lastSeenMillis` (latido). |
| `play_pending_result` | sí | servicio + alarmas | Partido cerrado esperando "¿Cómo te fue?". |
| `play_alarm_start/end/warn` | no | session_alarms | Objetivo de cada alarma (cancha, coordenadas, hora). |
| `play_alarm_dwellexit` | no | session_alarms | Objetivo de la confirmación de salida del dwell (§8.1.4). Guarda su **propio** `courtId` para detectar una confirmación que llegó tarde contra una permanencia más nueva. |
| `play_background_enabled` | sí | setBackground | Preferencia "Detección automática" (default **true**). |
| `play_dwell_snooze` | sí | "No juego"/DETENER | `{courtId, untilMillis}`. |
| `play_bg_userkey` | no | SyncCoordinator | userKey activo, para que los isolates armen las claves namespaced. |
| `courts_geo_cache` | no | SyncCoordinator | Catálogo (id/nombre/lat/lng) para el radar. |
| `last_bg_fix_millis` | no | radar + stream | Diagnóstico: último fix obtenido en background (§9). |
| `play_mock_pos` | no | setMock (DEV) | Ubicación simulada; los isolates la respetan para testear sin ir a la cancha. |

## 7. Activación: permisos y gating

La cadena completa para que el background funcione la evalúa
`SyncCoordinator._syncGeofences()`, que registra (o quita) geofences + radar
**solo si se cumplen las cuatro**:

```
sesión iniciada  AND  backgroundEnabled  AND  canchas cargadas  AND  permiso == ALWAYS
```

Si falta cualquiera, se limpia todo — registrar geofences sin permiso
"Siempre" solo daría una falsa sensación de que funciona (Android no entrega
eventos de geofence ni GPS en background sin `always`).

- **"Detección automática"** (fila `AppPerm.background` del modal de
  permisos): encadena la **divulgación destacada** obligatoria de Google Play
  ("recolectamos tu ubicación… incluso con la app cerrada… solo guardamos en
  qué cancha jugaste") → ajustes del sistema → "Permitir todo el tiempo". Al
  volver con el permiso concedido, el modal llama `setBackground(true)` para
  que el coordinador registre geofences + radar **ya mismo**, sin reiniciar.
- La preferencia es **local por dispositivo** (default true) y también se
  puede apagar desde la tuerquita del perfil (corta el FGS y quita
  geofences + radar vía `onBackgroundChanged`).
- Permisos de soporte del modal: **Avisos de partido** (notifs), **Arranque
  puntual** (alarmas exactas, Android 14+ puede revocarlas — hay fallback a
  inexactas), **Detección estable** (exención de optimización de batería —
  crítico en Samsung, ver §8.2).
- Regla de producto: **no agregar auto-requests** de permisos fuera del modal
  y los puntos en-contexto documentados en `CLAUDE.md` §3.

### 7.1 Invariante: SIN SESIÓN no se detecta ni se notifica nada

Sin sesión iniciada el sistema queda **completamente inerte**: no siembra
permanencia, no arranca partidos, no programa alarmas y no muestra ninguna
notificación. El motivo es de producto: el usuario tocaría la notificación, la
app lo mandaría al login y quedaría sin saber dónde se registró su partido.

Como las tres capas **no comparten memoria**, cada una tiene su propio gate con
su propia señal de sesión. Al agregar un camino de detección nuevo, gatealo en
la capa que corresponda:

| Capa | Señal | Dónde está el gate |
| --- | --- | --- |
| App viva | `_userKey.isNotEmpty` (getter `_hasSession`) | `play_session_service.dart`: `_evaluate()`, `_startStream()`, `reconcileFromPrefs()`, `_renderSessionNotif()` |
| Cableado | `_session.profile != null` | `sync_coordinator.dart`: `_onSessionChanged()` y el gate compuesto de `_syncGeofences()` |
| Isolate background | `session_email` + `session_profile` + `session_jwt` en prefs | `hasBgSession()` en `session_alarms.dart`, llamado al inicio de los 8 callbacks de alarma y en `geofenceTriggered()` |

Detalles que importan:

- **El gate NO mira la red, a propósito.** Con sesión guardada pero sin internet
  la detección sigue funcionando: el registro es offline-resiliente (se encola en
  `pending_matches::$userKey` y se sube al volver la conexión). Así un bache de
  señal nunca corta un partido en curso.
- **Token laxo para cerrar.** Los callbacks que solo *cierran* o avisan sobre un
  partido ya en curso usan `hasBgSession(requireFreshToken: false)`: si el JWT
  vence a mitad de partido, igual hay que poder cerrarlo (con el gate estricto
  quedaría abierto para siempre, con su notificación pegada). Quien expulsa al
  usuario es el 401 del próximo `GET /me`, no el gate.
- **Al cerrar sesión** `SyncCoordinator` llama `cancelAllPlayAlarms()`: cancela
  todas las alarmas y borra `kBgUserKey`. Sin eso, una permanencia sembrada antes
  del logout hacía que `alarmStartCallback` arrancara un partido y notificara con
  la sesión ya cerrada. La limpieza corre **también cuando la app arranca ya
  deslogueada** (no solo si hubo tracking en esta corrida), pero **nunca**
  mientras `Session.restoring/verifying` sigue en curso — ahí todavía no se sabe
  si hay sesión y cancelaríamos el cierre de un partido legítimo.
- **La sesión activa persistida no se borra en el logout**: es namespaced por
  usuario y se readopta al volver a loguearse (si tiene menos de 6 h).

### 7.2 Arranque sin red (modo offline)

Al arrancar, `Session._verifyStartupSession()` valida la sesión cacheada con
`GET /me` (timeout 4 s). Si falla por falta de red, timeout o 5xx (cold start de
Render) se entra **igual** con el perfil cacheado en **modo offline**
(`Session.offline`): la detección y el registro de sesiones siguen funcionando
con el catálogo de canchas cacheado (`courts_cache`), y lo registrado se sube al
reconectar. Antes solo se entraba así si había un partido sin terminar; si no,
mandaba al login y la detección quedaba apagada. Detalle del modo en
`CLAUDE.md` → "Modo offline".

Un **401 siempre expulsa**: ahí la sesión está realmente vencida.

## 8. Gotchas conocidos

### 8.1 Constantes gemelas (¡mantener en sync!)

Los isolates de background no pueden leer las constantes del servicio, así
que `session_alarms.dart` tiene **copias deliberadas**: `_kRadiusMeters`,
`_kDwellThreshold`, `_kExitGrace`, `_kMinMatchSeconds`, `_kEndNotifLead`,
`_kBatteryEndPercent`, `_kConfirmAfter` (= `pointsTimeCap`),
`_kConfirmTimeout` (= `confirmTimeout`) y `_kDwellSnooze` (= `dwellSnooze`).
Y `geofence_service.dart` tiene `kCourtGeofenceRadius` (= `radiusMeters`).
**Si cambiás una, cambiá su gemela.**

> **`_kDwellExitGrace` es la excepción: NO tiene gemela, y es a propósito.**
> Con la app viva, `_evaluate` (Caso 2) ya confirma la salida del dwell con
> `gpsJitterGrace` de muestras **continuas** afuera, que es evidencia más
> fuerte que el único evento de geofence del que dispone el background. No
> "arregles" la asimetría agregando una constante gemela. Ver §8.1.4.

### 8.1.1 Los plugins de background NO aportan sus componentes (ago-2026)

**Ni `android_alarm_manager_plus` ni `native_geofence` traen receivers/services
por manifest-merge: sus manifests están VACÍOS.** Hay que declararlos a mano en
`android/app/src/main/AndroidManifest.xml` o el SO no tiene a quién entregarle el
evento, y el callback Dart **nunca corre con la app cerrada**.

Los de las alarmas se declararon en `887eeee`. **Los de las geofences se
olvidaron**, y por eso la detección instantánea al llegar a la cancha no
funcionó nunca con la app muerta — lo único que la cubría era el radar, con su
demora de hasta 15 min. Se agregaron en ago-2026:

- `NativeGeofenceBroadcastReceiver` — recibe el evento del SO. **Sin esto no
  pasa nada de nada.**
- `NativeGeofenceRebootBroadcastReceiver` (+ `BOOT_COMPLETED`) — Android no
  retiene las geofences al reiniciar; este las vuelve a registrar.
- `NativeGeofenceForegroundService`.

**Por qué el fallo es 100% mudo, y por eso tan difícil de encontrar:** el plugin
arma un `PendingIntent` explícito hacia el receiver, y crear un PendingIntent
hacia un componente que no existe **no falla** — no se resuelve en ese momento.
`createGeofence()` devuelve éxito, el plugin loguea "Successfully added
Geofence", `getGeofences()` las lista. Google Play Services dispara el broadcast
al cruzar el radio y nadie lo recibe. Sin excepción, sin log, sin crash. Ningún
try/catch podía atraparlo porque no había nada que atrapar.

> Si algún día agregás otro plugin que dependa de que el SO despierte a la app,
> **abrí su README y verificá qué hay que declarar**. Es el tercer caso.

### 8.1.2 La geofence SIEMBRA la detección, no solo avisa

Antes, con la app cerrada, el callback solo mostraba "Estás en una cancha, abrí
1of1": la detección seguía dependiendo del radar. Ahora llama a
`seedDwellForCourt()` (`session_alarms.dart`), que programa la alarma de arranque
a +6 min y muestra la cuenta regresiva — el espejo de lo que hace el radar, pero
al instante.

Respeta los mismos gates que el radar (no pisa un partido en curso, ni una
permanencia ya sembrada, ni una cancha con "No juego" vigente) y es idempotente:
si el isolate principal está vivo, adopta la permanencia sembrada vía
`readPendingStartTarget()` en vez de reiniciar la cuenta.

**El callback ya no hace `return` temprano cuando encuentra el puerto del
isolate principal.** `IsolateNameServer` es un registro a nivel de PROCESO: si
Android destruye el engine pero mantiene el proceso (habitual en Samsung), el
mapping queda apuntando a un `ReceivePort` muerto, y `send` no falla ni avisa —
el evento se perdía entero. Ahora se avisa al principal *y* se hace el trabajo
de background igual.

### 8.1.3 Detectar no es avisar: el canal silencioso (ago-2026)

**Síntoma reportado:** "pasé por una cancha y solo me la detectó cuando abrí la
app". **La detección había funcionado perfecto.** Lo que no funcionó fue el
aviso.

Reconstrucción con `adb logcat` de un caso real (Galaxy S24 FE, Android 16):

| Hora | Evento |
| --- | --- |
| 08:41:46 | Alarma del radar. `Start proc` — **el proceso estaba muerto** y Android lo levantó |
| 08:41:47 | La app publica la cuenta regresiva |
| 08:42:21 | `NativeGeofenceBroadcastReceiver` recibe el evento **desde uid 10267 (Play Services)** |
| 08:56:25 | El usuario abre la app con `act=SELECT_NOTIFICATION` |

O sea: el radar despertó un proceso muerto y sembró la permanencia, y la
geofence confirmó 35 s después (y correctamente no hizo nada, porque
`seedDwellForCourt` rechaza sembrar sobre una permanencia ya en curso).

**El problema era el canal.** `showDwellCountdown` publicaba en el canal
`session`, que es `Importance.low` **a propósito**: es una notificación
persistente que se refresca sola, y con importancia alta sonaría en cada
actualización. Pero `IMPORTANCE_LOW` significa **sin sonido, sin vibración y sin
banner** — solo aparece en la bandeja desplegable. Encima con
`visibility: private`, que tapa el contenido en la pantalla bloqueada. El
momento que más necesita la atención del usuario viajaba por el canal más
silencioso de la app.

**Arreglo:** se separaron los dos roles que compartían canal.

- **`arrival`** (`Importance.high`) — aviso PUNTUAL de llegada, con sonido y
  banner. Se dispara una sola vez por permanencia, desde los tres caminos que
  la siembran: el radar (`_radarTick`), la geofence (`seedDwellForCourt`) y el
  foreground (`_beginDwell` → `onArrivalNotif`).
- **`session`** (`Importance.low`) — el cronómetro persistente, sin cambios.

> **Actualización (dic-2026): una sola notificación al llegar.** Se publicaban
> las dos juntas ("Llegaste a…" y "Estás en…") con los mismos botones, y en la
> bandeja se leían como un duplicado. Ahora queda solo `arrival`, con la hora de
> arranque en vez de "en 6 min" (que envejecía). `showDwellCountdown` publica la
> silenciosa **únicamente si la de llegada ya no está**: abriste la app (eso la
> limpia) y la minimizaste antes de que arranque. Los isolates de background ya
> no la llaman.

> **Trampa al tocar importancias:** Android **IGNORA** los cambios de
> importancia sobre un canal que ya existe en el equipo. Subirle la importancia
> a `session` no habría hecho absolutamente nada en los teléfonos que ya lo
> tenían creado — de ahí que el arreglo estrene un id nuevo. Si mañana hay que
> cambiarle la prioridad a `arrival`, tampoco alcanza con editar la constante:
> hay que estrenar `arrival_v2`, o desinstalar y reinstalar.

**Moraleja para el próximo reporte de "no detectó":** antes de tocar la
detección, verificar si detectó y no avisó. `adb logcat` y
`adb shell dumpsys notification --noredact | grep -A3 'AppSettings: <pkg>'`
(mirar `mImportance` de cada canal) responden eso en dos minutos. En este caso
el entorno estaba impecable —permiso Siempre, whitelist de Doze, standby bucket
5 (EXEMPTED), ahorro apagado, alarmas periódicas vivas— y la búsqueda arrancó
apuntando al lugar equivocado.

### 8.1.4 La permanencia también tiene que morir sola (ago-2026)

**Síntoma reportado:** "entro a la cancha, salen las dos notificaciones, sigo de
largo y quedan ahí". Y la del cronómetro es `ongoing: true`, así que el usuario
**ni siquiera puede descartarla deslizando**.

**Causa raíz.** `alarmStartCallback` consume `_kAlarmStart` y después aborta con
`return` pelado en tres lugares —sin sesión, JSON inválido y **saliste del
radio**— sin tocar las notificaciones. Solo el camino feliz limpiaba, de rebote,
porque `showPlaying()` llama a `cancelArrival()` y reemplaza el id 100000. Y el
evento de geofence EXIT llegaba pero se descartaba (`if (params.event != enter)
return;`), mientras el radar se va temprano cuando hay permanencia sembrada
(`if (prefs.getString(_kAlarmStart) != null) return true;`). Nadie reconciliaba
una salida durante el dwell.

**El bug grande que apareció tirando del hilo: el PARTIDO FANTASMA.** Con la app
viva pero en segundo plano, el geofence EXIT llamaba a `leaveCourtArea()`, que
con el dwell en curso hacía `_stopStream()` — matando el stream de GPS que
`_evaluate` necesitaba para confirmar la salida. Pero el ticker de 1 s sigue
corriendo, y `_tick()` arranca el partido desde el estado **en memoria, sin
ningún chequeo de GPS**:

```dart
} else if (isDwelling) {
  final ready = dwellRemainingSeconds <= 0 ? _dwellCourt : null;
  if (ready != null) { _startSession(ready); }
```

Resultado: **arrancaba un partido real en una cancha que ya habías dejado.** Eso
era bastante peor que el síntoma reportado.

**Arreglo: dos capas, igual que el resto del sistema.**

- **Vía rápida (~1 min).** El geofence EXIT programa `alarmDwellExitCallback`
  (id 100020) a `_kDwellExitGrace`. Al minuto, si el GPS confirma que seguís
  afuera, cancela el arranque pendiente y las dos notificaciones. El minuto no
  es cosmético: es la confirmación de que no fue un salto aislado de GPS. Si
  volvés antes, el ENTER cancela la confirmación.
- **Red de seguridad (6 min).** `alarmStartCallback` limpia en **todos** sus
  caminos de aborto. Esto es lo que garantiza que las notificaciones nunca
  queden colgadas aunque el EXIT no llegue nunca: geofences sin registrar,
  permiso degradado a "solo mientras se usa", el OEM matando Play Services, o
  una salida por un camino que no cruzó ninguna zona registrada.

**La red de seguridad no es opcional: es lo que habilita que la vía rápida sea
conservadora.** Por eso `alarmDwellExitCallback` usa
`_leftArea(defaultWhenNoFix: false)` — sin fix asume que seguís adentro y **no**
cancela. El no-fix es el caso *común*, no el borde: son 12 s de
`getCurrentPosition` dentro de un callback de alarma que ya soltó el wakelock, y
en canchas techadas falla seguido. Cancelar ante la duda mataría detecciones
legítimas. Además `alarmStartCallback` usa el mismo default para **arrancar** el
partido: sería incoherente cancelar al minuto por la misma incertidumbre con la
que a los 6 se hubiera arrancado.

**Tres decisiones que parecen detalles y no lo son:**

1. **La confirmación persiste su PROPIO objetivo** (`play_alarm_dwellexit`) en
   vez de releer `_kAlarmStart` al disparar. `_oneShotAt` degrada a alarma
   inexacta **en silencio** cuando falta el permiso de alarmas exactas, así que
   un "1 min" puede aterrizar a los 8 — cuando `alarmStartCallback` ya consumió
   el dwell y quizá se sembró otro en otra cancha. Con su propio `courtId`, el
   callback detecta el desfasaje y no cancela la permanencia equivocada.
2. **EXIT y ENTER se comparan contra el `courtId` de la permanencia en curso**,
   no contra cualquier cancha. Con radios de 110 m dos canchas vecinas se
   solapan: un `cancelDwellExitCheck()` a ciegas en cualquier ENTER rompía el
   caso de caminar de una cancha a la otra.
3. **`clearDwellNotifs()` llama a `init()` antes de `cancelSession()`.**
   `cancelSession()` arranca con `if (!_ready) return;` y no inicializa por su
   cuenta (a diferencia de `showArrivalAlert`/`showDwellCountdown`): en un
   isolate recién nacido sería un **no-op mudo**, sin excepción y sin log. Es
   exactamente la misma clase de fallo silencioso que §8.1.1 y §8.1.3.

**Y el paso 5 de la reconciliación** (§6) es el que cierra el círculo del lado
del isolate principal: si el background mató la permanencia, hay que limpiarla
también en memoria. El paso 4 solo **adopta**, nunca limpia — sin el paso 5, el
ping llegaba, no hacía nada, y el ticker arrancaba el partido fantasma igual
mientras `_renderSessionNotif` volvía a publicar la notificación que el
background acababa de sacar.

### 8.1.5 Un objetivo de arranque huérfano MATA la detección en background

`_kAlarmStart` normalmente lo consume `alarmStartCallback` al dispararse. Pero
la alarma puede no dispararse **nunca**: el equipo apagado justo cuando le
tocaba, un reset del alarm manager, el OEM matando el proceso, o el permiso de
alarmas exactas revocado — que el plugin descarta en silencio (§8.4).

El objetivo queda entonces en prefs para siempre. Y como **tanto el radar como
la siembra por geofence se van temprano cuando `_kAlarmStart != null`**
(`_radarTick` y `seedDwellForCourt` lo usan como "ya hay algo andando"), un solo
objetivo huérfano deja la detección en background **muerta hasta reinstalar la
app**. Sin excepción, sin log, sin síntoma: la app simplemente deja de detectar
canchas y nadie sabe por qué.

Mismo caso con un objetivo de **otra cuenta**: tras cambiar de usuario, un
`userKey` distinto no lo va a adoptar nadie, pero sigue bloqueando igual.

**Arreglo:** `pendingDwellIsLive(prefs, uk)` reemplaza al chequeo pelado de
`!= null` en los dos caminos de background, y `reconcileFromPrefs` (paso 4) hace
lo propio en el isolate principal. Si el objetivo está huérfano, lo limpia
—alarma, prefs y notificaciones colgadas— y devuelve false, así el llamador
sigue de largo y puede sembrar de nuevo.

**El margen para declararlo vencido es generoso a propósito** (`_kDwellThreshold`
pasado el `atMillis`): una alarma inexacta puede llegar tarde, y limpiarla justo
antes de que dispare costaría una detección legítima. El objetivo de otra
cuenta, en cambio, se limpia sin esperar: ese no lo va a adoptar nadie nunca.

### 8.2 Fabricantes agresivos (Samsung y cía.)

Samsung mata el proceso Y el foreground service con la app en background
("optimización" propia, más allá de Doze). Por eso existen las capas 5.4 y
5.5: las alarmas exactas y el radar son lo único que Samsung respeta
razonablemente — y aún así, sin la exención de batería ("Detección estable")
pueden demorarse. Si un usuario reporta que "no detectó el partido", el
checklist es: ¿permiso Siempre? ¿Detección automática activa? ¿exención de
batería? ¿alarmas exactas permitidas? **¿ahorro de energía apagado?** (ver §8.5)
y, en Samsung, **¿la app fuera de "suspensión profunda"?**

### 8.3 Modo prueba (mock)

Con la ubicación simulada activa (`setMock`, controles DEV del mapa), **el
GPS real queda bloqueado en todos los caminos**: el stream lo ignora, los
geofences no interfieren (`enterCourtArea`/`leaveCourtArea` retornan) y los
isolates leen `play_mock_pos` antes de pedir un fix. Sin esto, una cancha
real cerca de tu casa arruinaría cualquier prueba simulada.

### 8.4 El radar es PERIÓDICO (y volvió a serlo por una razón)

Entre ago-2026 y sep-2026 el radar fue una **cadena de one-shots exactas**: cada
`alarmRadarCallback` programaba el siguiente eslabón con `_oneShotAt`. La idea era
atravesar Doze con `exact + allowWhileIdle`, porque `periodic` usa alarmas
inexactas que en Doze se estiran.

**Fue un error y se revirtió**: la detección en background dejó de funcionar y
tardó semanas en detectarse, porque falla en silencio. Hay dos mecanismos
independientes por los que la cadena se corta de forma PERMANENTE, y conviene
tenerlos presentes antes de volver a intentar algo parecido:

1. **El plugin invoca el callback SIN `await`** (`closure()` a secas, en
   `android_alarm_manager_plus/lib/android_alarm_manager_plus.dart`). Del lado
   Java, `onHandleWork` espera un `CountDownLatch` que se libera apenas el handler
   Dart retorna — y retorna al instante, porque el `Future` queda pendiente. El
   `JobIntentService` suelta su wakelock y **todo lo caro del tick corre con el
   CPU pudiendo dormirse**: dos `prefs.reload()`, `hasBgSession()` y el fix de
   GPS. Si el proceso se congela o el OEM lo mata antes del `finally`, el eslabón
   siguiente nunca se programa. Un `finally` NO protege contra esto: el problema
   no es un `return` temprano, es que la ejecución nunca llega ahí.
2. **`exact: true` se descarta en silencio.** Cuando `canScheduleExactAlarms()`
   da false, el plugin **solo loguea** del lado Java y el method channel devuelve
   éxito. No hay excepción que atrapar: la alarma simplemente no queda
   registrada. (Ver el arreglo de `_oneShotAt` más abajo.)

Con `periodic` el schedule lo mantiene **Android**, no nuestro código Dart: un
tick truncado cuesta UN tick, no el radar entero. Y al ser inexacta cae en
`setInexactRepeating`, que no pasa por el gate de alarmas exactas, así que el
punto 2 tampoco aplica.

**La precisión no hacía falta acá**: el radar es una red de seguridad cada 15 min,
no un evento con deadline. Las one-shots exactas se conservan donde sí importan y
donde un fallo no es permanente: arranque del partido a los 6 min, cierre de la
gracia, aviso previo y pregunta de partido largo.

Lo que queda del diseño de la cadena:

- El trabajo vive en `_radarTick()`, que devuelve si el radar debe seguir
  programado. La ÚNICA salida que lo apaga es el logout real. Un **JWT vencido no
  lo apaga**: se usa `requireFreshToken: false` para eso, y el gate estricto solo
  para decidir si se siembra detección nueva. Apagarlo por un token vencido lo
  dejaría muerto hasta reiniciar el proceso, porque el flag `_radarOn` que lo
  re-arma vive en el isolate principal y no se entera.
- Si agregás un `return` en `_radarTick`, devolvé **`true`** salvo que quieras
  apagar el radar de verdad.
- El timeout del fix de GPS es corto (8 s) a propósito: cuanto menos tiempo pase
  el tick corriendo sin wakelock, mejor.

#### `_oneShotAt` decide ANTES de programar

Por el mecanismo 2, no alcanza con un try/catch. `_oneShotAt` lee
`can_schedule_exact_v2` de prefs (lo escribe el isolate principal en
`checkPermissions`, que sí tiene el canal `oneofone/alarm_perm` con la Activity)
y programa inexacta explícitamente si no puede exacta. Los isolates de background
no pueden consultar ese permiso por su cuenta: el canal se registra en la
Activity y allá no existe.

### 8.4.1 Watchdog del radar (ago-2026)

Segunda alarma, `kAlarmWatchdogId`, programada por `SyncCoordinator` junto con
el radar (mismas condiciones: sesión + background + permiso "Siempre"). No
detecta nada: solo pregunta si el radar sigue vivo.

Cada 30 min (`_kWatchdogEvery`), `alarmWatchdogCallback` compara
`last_radar_tick_millis` (que `_radarTick` sella al arrancar cada tick, ANTES de
cualquier return — a diferencia de `last_bg_fix_millis`, que solo se actualiza
con fix exitoso y por eso queda viejo con solo estar en interiores) contra
`_kRadarStaleAfter` (35 min, con margen sobre los 15 de cadencia). Si está más
viejo, vuelve a llamar a `scheduleRadarWatch()`.

Con el radar de vuelta en `periodic` esto es **redundancia**, no el sostén
principal. Lo que sigue cubriendo es que la alarma del radar **nunca haya quedado
registrada** — programarla no informa si funcionó, así que ese fallo es mudo.

### 8.5 Ahorro de energía

Con el ahorro activo el SO estrangula ubicación, geofences y foreground service.
La app lo detecta con `battery_plus` (`isInBatterySaveMode` →
`PowerManager.isPowerSaveMode`) y avisa: cartel en el panel de permisos, aviso en
el indicador del mapa durante un partido, y **notificación** desde background
(`maybeNotifyPowerSave`, con anti-spam de 6 h por episodio; la marca se borra
cuando el ahorro se apaga).

Se usa `battery_plus` y **no** el canal propio `oneofone/alarm_perm` porque ese se
registra en la Activity y **no existe en los isolates de background**.

Límite duro: si el SO manda la app a **suspensión profunda** (lista aparte de la
optimización de batería, en Samsung), no corre nada — ni siquiera el código que
dispara el aviso. Por eso el panel de permisos explica ese paso a mano: no hay
intent que abra esa pantalla.

### 8.6 Registro: se sacó `USE_EXACT_ALARM` (26-dic-2026)

**Qué cambió.** El manifest ya no pide `USE_EXACT_ALARM`; queda solo
`SCHEDULE_EXACT_ALARM`.

**Por qué.** Google Play reserva `USE_EXACT_ALARM` para apps cuya función
principal es una alarma o un calendario. 1of1 no lo es: era un motivo probable
de rechazo.

**Qué puede empeorar.** `USE_EXACT_ALARM` se concedía solo. `SCHEDULE_EXACT_ALARM`
en Android 14+ viene **apagado** en instalaciones nuevas: hasta que el usuario lo
active ("Arranque puntual" en el modal), las alarmas de §5.4 son inexactas y
arranque, aviso y cierre pueden llegar unos minutos tarde. El radar y las
geofences no usan este permiso.

**Qué se ajustó para que no se rompa:**

- La clave del permiso guardado pasó a `can_schedule_exact_v2` y, si falta, se
  programa inexacta. El valor viejo decía "sí" y habría hecho programar exactas
  que el SO descarta sin avisar, hasta que el usuario abriera la app.
- Las inexactas van con `allowWhileIdle`: disparan también con el celu en reposo.
- Cada one-shot queda anotada en `services/alarm_log.dart` (programada, exacta o
  no, y si disparó, se canceló o se perdió). Últimas 60, solo en el teléfono.

**Cómo ver si se rompió.** Mapa → botón de debug (admin) → "Diagnóstico de
background". `NO DISPARÓ` = el SO la descartó o mató la app (§8.2).
`TARDE … · inexacta` = falta "Arranque puntual": es lo esperable de este cambio.
`TARDE` sin "inexacta" = otra causa.

**Cómo volver atrás.** Reemplazar en el manifest la línea con
`tools:node="remove"` por
`<uses-permission android:name="android.permission.USE_EXACT_ALARM"/>`. Sirve
para comparar en un build propio; **no subirlo a Play**.

### 8.7 El caso Elcano Park (30-dic-2026): tres fallas en un día

Reconstruido con `dumpsys usagestats`, `batterystats --history` y `alarm`.

**1. Se vigilaba una cancha archivada y no la nueva.** `_syncGeofences` decidía
si re-registrar comparando la CANTIDAD de canchas. Se archivó "tests" y se aprobó
"Elcano Park" con segundos de diferencia: 13 antes, 13 después. Geofences y
`courts_geo_cache` quedaron con el catálogo viejo. Ahora se compara el contenido
(`courtsGeoJson`), y el catálogo se refresca también al volver a la app.

**2. El foreground service (§5.2) no arrancaba nunca.** geolocator guarda un solo
stream por isolate: `getPositionStream` con uno ya abierto devuelve ESE e ignora
los settings. El mapa abría el suyo primero, sin servicio. Al minimizar se
cortaba el GPS en el mismo segundo y el sistema mataba el proceso. Ahora los dos
pasan por `services/position_hub.dart`, que cierra el del mapa y abre el de la
sesión. **Nadie más debe llamar a `Geolocator.getPositionStream`.**
Cómo verificarlo con una sesión en curso y la app minimizada:
`adb shell dumpsys activity services com.buschfranco.oneofone` tiene que mostrar
`GeolocatorLocationService` con `isForeground=true`.

**3. La sesión se descartaba en silencio** al reabrir con el proceso muerto
(`_restore`) y al cerrarla el background (`_closeActiveToPending`). Ver §6.

De paso: una permanencia de OTRA cancha ya no bloquea la llegada a una nueva
(`dwellIsElsewhere`). No fue la causa ese día (la de "tests" se resolvió a los
6 min justos), pero podía tapar un ENTER hasta 12 min.

**No tuvo que ver `USE_EXACT_ALARM` (§8.6):** todas las one-shot de ese día
dispararon con menos de 2 s de demora. Con la app exenta de batería, Android
deja programar exactas aunque falte el permiso.

## 9. Cómo verificar que el background funciona (en la calle)

1. **Diagnóstico rápido** — controles DEV del mapa (`home_screen.dart`,
   `_lastBgFix`): muestra "último fix hace X" leyendo `last_bg_fix_millis`,
   que escriben el radar y el stream **solo con la app minimizada**. Test:
   minimizar la app (lejos de una cancha), esperar ~20 min, reabrir y mirar
   el indicador. ≤15-20 min = el radar está vivo. "Nunca" o un valor viejo =
   revisar el checklist de §8.2.
2. **Test real de llegada**: ir a una cancha con la app cerrada. Debería
   llegar la notificación de cuenta regresiva (geofence al instante, o radar
   en ≤15 min) y el partido arrancar solo a los 6 min.
3. **Test real de salida**: con partido en curso y app cerrada, alejarse.
   A los ~3 min de gracia llega "tu partido se cierra pronto"; a los 6, el
   cierre y el pendiente de "¿Cómo te fue?" al reabrir.
4. **Sin ir a la cancha**: modo prueba (pin simulado en el mapa) — las
   alarmas también respetan el mock, así que el ciclo completo
   dwell → arranque → gracia → cierre es testeable desde el sillón.

> **Nota**: que el puntito azul del mapa "salte" al reabrir la app **no es un
> síntoma de falla** — es la consecuencia esperada de que no hay rastreo
> continuo (§4). El indicador de §9 existe precisamente porque el mapa no
> sirve para verificar el background.
