# Textos para las declaraciones de permisos (Play Console)

Borrador para aprobar. No cargar nada de acá sin el OK del dueño de la app.

## 1. Permisos de acceso a la ubicación

**Objetivo principal de la app** (máx. 500)

> 1of1 es una app de básquet callejero. Muestra en un mapa las canchas cercanas, detecta cuándo el usuario está jugando en una de ellas y registra la sesión de juego (cancha, duración y resultado) para armar su historial, sus estadísticas y su ranking con amigos. También permite organizar partidos con otros jugadores.

**Función que usa la ubicación en segundo plano** (máx. 500)

> Detección automática de sesiones de juego. Al llegar a una cancha registrada y quedarse unos minutos, la app inicia el cronómetro sola; al irse, lo cierra y pide el resultado. Necesita segundo plano porque durante el partido el teléfono está guardado, con la pantalla apagada o la app cerrada. Una notificación avisa que la sesión empezó. Solo se guarda en qué cancha se jugó, no las coordenadas. Es opcional y se puede desactivar en cualquier momento.

**Video**: enlace de YouTube (puede ser "No listado"), 30 s o menos.

## 2. Servicios en primer plano (FOREGROUND_SERVICE_LOCATION)

Marcar **Geoperimetraje** y, en "Actualizaciones de la ubicación en segundo plano", **Otro**:

> Mientras el usuario está en una cancha de básquet, el servicio mantiene la ubicación activa para medir la duración de la sesión de juego y cerrarla cuando se va. Muestra una notificación permanente durante ese tiempo y se detiene al salir de la cancha.

Si pide video, sirve el mismo.

## 3. Aplicaciones de salud

Función: **Actividad y forma física**. Una justificación por permiso. Todos son de solo lectura, opcionales, y los datos no salen del teléfono.

| Permiso | Texto |
|---|---|
| Calorías activas | Mostrar al usuario las calorías que gastó en cada sesión de básquet, leídas de su reloj. Se leen solo para el horario de la sesión, quedan en el dispositivo y no se envían a ningún servidor. |
| Calorías totales | Se usa como alternativa cuando el reloj no registra calorías activas, para poder mostrar el gasto de la sesión de básquet. Queda en el dispositivo y no se envía a ningún servidor. |
| Distancia | Mostrar la distancia recorrida durante cada sesión de básquet. Queda en el dispositivo y no se envía a ningún servidor. |
| Pasos | Mostrar los pasos dados durante cada sesión de básquet. Quedan en el dispositivo y no se envían a ningún servidor. |
| Ejercicio | Leer la sesión de ejercicio que el reloj registró durante el partido para tomar sus totales de calorías y distancia. Queda en el dispositivo y no se envía a ningún servidor. |
| Frecuencia cardíaca | Mostrar el pulso máximo y las zonas de esfuerzo de la sesión de básquet, distinguir tiempo de juego de pausas y estimar calorías si el reloj no las registra. Queda en el dispositivo y no se envía a ningún servidor. |
| Frecuencia cardíaca en reposo | Referencia personal para calcular qué parte de la sesión fue juego activo y qué parte fue pausa. Queda en el dispositivo y no se envía a ningún servidor. |

Oxígeno en sangre, variabilidad cardíaca, ritmo respiratorio y velocidad se sacaron en la 1.2.6 (14): la app los leía pero no los usaba.

## Guion del video (30 s, grabación de pantalla)

1. **0-5 s**: la app abierta en el mapa, con las canchas alrededor.
2. **5-15 s**: Perfil → Ajustes → Permisos → activar ubicación. Dejar que se lea el aviso "Ubicación en segundo plano", tocar **Permitir** y elegir **Permitir todo el tiempo**.
3. **15-20 s**: salir al inicio del teléfono y apagar la pantalla.
4. **20-30 s**: en la cancha, la notificación de sesión iniciada; tocarla y mostrar el cronómetro corriendo.

Los minutos de espera se cortan en la edición.
