import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui';
import 'package:native_geofence/native_geofence.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/courts.dart';
import 'notifications_service.dart';
import 'session_alarms.dart';

/// Radio (m) de cada geofence de cancha. Igual al de la detección por dwell.
const double kCourtGeofenceRadius = 110;

/// Tope de geofences a registrar. Android permite 100 por app; dejamos margen.
const int _kMaxGeofences = 95;

/// Las canchas como las leen los isolates de background ([kCourtsGeoCacheKey]).
///
/// Es también la FIRMA que decide si hay que volver a registrar las geofences.
/// Antes se comparaba solo la CANTIDAD: al sacar una cancha y sumar otra el
/// número no cambiaba, y el celu seguía vigilando la vieja y no la nueva.
String courtsGeoJson(List<Court> courts) => jsonEncode([
      for (final c in courts)
        if (!(c.lat == 0 && c.lng == 0))
          {
            'id': c.id,
            'name': c.name,
            'lat': c.lat,
            'lng': c.lng,
            // Horario en minutos (null = sin horario): el isolate no
            // arranca la detección en una cancha cerrada.
            'open': c.openMinutes,
            'close': c.closeMinutes,
          },
    ]);

/// Distancia al cuadrado entre [origin] y la cancha. Alcanza para ORDENAR por
/// cercanía: no hace falta la haversine ni la raíz, que costarían CPU sin
/// cambiar el orden. El delta de longitud sí se escala por `cos(lat)`, porque
/// sin eso un grado de longitud se contaría como uno de latitud y en Buenos
/// Aires (~-34°) mide un 17% menos.
double _dist2((double, double) origin, Court c) {
  final dLat = c.lat - origin.$1;
  final dLng = (c.lng - origin.$2) * cos(origin.$1 * pi / 180);
  return dLat * dLat + dLng * dLng;
}

/// Nombre del puerto con el que el isolate principal recibe los eventos de
/// geofence desde el isolate de background.
const String kGeofencePortName = 'oneofone_geofence_port';

/// Callback de geofence. Corre en un ISOLATE DE BACKGROUND, incluso con la app
/// cerrada. Si la app está viva, reenvía el evento al isolate principal (que
/// arranca/corta el tracking). Si está muerta, dispara una notificación local
/// para que el usuario abra la app y registre su partido.
@pragma('vm:entry-point')
Future<void> geofenceTriggered(GeofenceCallbackParams params) async {
  final ids = params.geofences.map((g) => g.id).toList();
  // Avisar al isolate principal si está vivo, para que reconcilie su estado.
  //
  // OJO: acá NO se puede hacer `return`. `IsolateNameServer` es un registro a
  // nivel de PROCESO: si Android destruyó el engine pero mantuvo el proceso
  // (habitual en Samsung), el mapping sigue apuntando a un ReceivePort muerto y
  // `send` no falla ni avisa — el evento se perdía entero. Por eso el trabajo
  // de background corre igual: es idempotente, y si el principal está vivo
  // adopta la permanencia sembrada en vez de reiniciarla.
  try {
    IsolateNameServer.lookupPortByName(kGeofencePortName)
        ?.send(<String, dynamic>{'event': params.event.name, 'ids': ids});
  } catch (_) {/* puerto muerto: seguimos por el camino de background */}

  final prefs = await SharedPreferences.getInstance();

  // SALIDA. Va ANTES del gate de sesión a propósito: esta rama solo programa
  // una limpieza, y exigir token fresco recrearía el bug de las notificaciones
  // colgadas justo cuando el JWT vence a mitad de la permanencia.
  if (params.event == GeofenceEvent.exit) {
    // No cancelamos la permanencia en el acto: un salto aislado de GPS mataría
    // una detección legítima. Programamos la confirmación a un minuto; si
    // volvés antes, el ENTER de abajo la da de baja.
    //
    // Solo si la salida es de LA CANCHA de la permanencia en curso: con radios
    // de 110 m dos canchas vecinas se solapan, y salir de una no dice nada de
    // la otra. `scheduleDwellExitCheck` revalida esto y también que no haya un
    // partido en curso (esa salida la maneja la gracia del partido, no esto).
    final t = await readPendingStartTarget();
    final pendingId = (t?['courtId'] ?? '') as String;
    if (pendingId.isNotEmpty && ids.contains(pendingId)) {
      await scheduleDwellExitCheck(pendingId);
    }
    return;
  }

  if (params.event != GeofenceEvent.enter) return;

  // Sin sesión no hacemos nada: el usuario tocaría la notificación, la app lo
  // mandaría al login y quedaría sin saber dónde se registró su partido.
  // Token laxo: un JWT vencido no debe impedir cancelar el cierre de un
  // partido que sigue en curso.
  if (!await hasBgSession(prefs, requireFreshToken: false)) return;

  // Si volviste a la cancha durante la gracia de salida, cancelamos el cierre
  // automático (el isolate principal puede no estar vivo para hacerlo). Así no
  // se cierra el partido en falso por haberte alejado un momento.
  await cancelEndAlarmOnReenter();

  // Volviste dentro del minuto de confirmación: la salida no se confirma y la
  // permanencia sigue contando donde iba. Igual que en el EXIT, solo si es LA
  // MISMA cancha — cancelar a ciegas en cualquier ENTER rompería el caso de
  // caminar de una cancha a otra vecina.
  final pending = await readPendingStartTarget();
  final pendingId = (pending?['courtId'] ?? '') as String;
  if (pendingId.isNotEmpty && ids.contains(pendingId)) {
    await cancelDwellExitCheck();
  }

  // ARRANCAR LA DETECCIÓN, no solo avisar. Esta es la vía rápida: el SO nos
  // despierta al cruzar el radio, así que la permanencia empieza a contar ya
  // mismo en vez de esperar hasta 15 min al próximo tick del radar.
  final sembrada = await seedDwellForCourt(ids.isEmpty ? '' : ids.first);
  if (!sembrada) {
    // No se pudo sembrar (partido ya en curso, permanencia ya contando, "No
    // juego" vigente o catálogo sin cachear). En los tres primeros casos ya hay
    // algo andando y otra notificación sería ruido; el último es el único que
    // deja al usuario sin nada, así que ahí avisamos.
    if (await _courtsCacheVacio(prefs)) {
      await NotificationsService.instance.show(
        'Estás en una cancha',
        'Abrí 1of1 para registrar tu sesión de juego.',
      );
    }
  }
  // Llegaste a una cancha: si el ahorro de energía está activo, la detección
  // puede no llegar a arrancar. Avisar ahora, que todavía se está a tiempo.
  await maybeNotifyPowerSave(prefs, playing: false);
}

/// Si el catálogo de canchas para background no está cacheado todavía. Sin él
/// no se puede sembrar nada y conviene caer al aviso de "abrí la app".
Future<bool> _courtsCacheVacio(SharedPreferences prefs) async {
  final raw = prefs.getString(kCourtsGeoCacheKey);
  return raw == null || raw.isEmpty || raw == '[]';
}

/// Registra/quita geofences de las canchas en el SO (Google Play Services /
/// CoreLocation). El SO vigila las zonas sin mantener la app viva ni una
/// notificación persistente; solo despierta la app al cruzar un borde.
class GeofenceService {
  GeofenceService._();
  static final GeofenceService instance = GeofenceService._();

  bool _ready = false;
  ReceivePort? _port;

  /// Se dispara en el isolate principal con cada enter/exit (cuando la app está
  /// viva). [courtIds] son los ids de las canchas involucradas.
  void Function(GeofenceEvent event, List<String> courtIds)? onEvent;

  Future<void> init() async {
    if (_ready) return;
    // Puerto para recibir eventos del isolate de background.
    IsolateNameServer.removePortNameMapping(kGeofencePortName);
    _port = ReceivePort();
    IsolateNameServer.registerPortWithName(_port!.sendPort, kGeofencePortName);
    _port!.listen((msg) {
      if (msg is! Map) return;
      final ev = GeofenceEvent.values.firstWhere(
        (e) => e.name == msg['event'],
        orElse: () => GeofenceEvent.enter,
      );
      final ids = (msg['ids'] as List).map((e) => e.toString()).toList();
      onEvent?.call(ev, ids);
    });
    try {
      await NativeGeofenceManager.instance.initialize();
      _ready = true;
    } catch (_) {/* sin geofencing: la app sigue con detección en foreground */}
  }

  /// Registra geofences para las canchas con coordenadas (máx 95, margen del
  /// límite de 100 de Android). Reemplaza las anteriores.
  ///
  /// Devuelve `true` si el registro se completó. El llamador **tiene que**
  /// mirar el resultado antes de anotar que las geofences quedaron puestas: si
  /// esto falla y se da por hecho, no se reintenta nunca más en la vida del
  /// proceso y el equipo se queda sin detección instantánea, en silencio.
  ///
  /// [origin] es la posición del usuario, si se conoce: con más de 95 canchas
  /// con coordenadas hay que elegir cuáles vigilar, y las de al lado son las
  /// únicas que pueden dispararse. Sin ella se toman las primeras 95 del
  /// catálogo, que es un criterio arbitrario.
  Future<bool> syncCourts(List<Court> courts, {(double, double)? origin}) async {
    if (!_ready) await init();
    if (!_ready) return false;
    final withCoords =
        courts.where((c) => !(c.lat == 0 && c.lng == 0)).toList();
    // Recortar por CERCANÍA, no por orden de catálogo. Antes era un `take(95)`
    // a secas: pasadas las 95 canchas, cuáles quedaban vigiladas dependía del
    // orden en que las devolvía el backend, así que la cancha de al lado de tu
    // casa podía no tener geofence sin que nada lo indicara.
    if (withCoords.length > _kMaxGeofences && origin != null) {
      withCoords.sort((a, b) => _dist2(origin, a).compareTo(_dist2(origin, b)));
    }
    if (withCoords.length > _kMaxGeofences) {
      withCoords.removeRange(_kMaxGeofences, withCoords.length);
    }
    try {
      await NativeGeofenceManager.instance.removeAllGeofences();
    } catch (_) {
      return false; // no pudimos limpiar: mejor reintentar que quedar a medias
    }
    // El try va POR CANCHA: envolviendo el loop entero, una sola cancha con
    // datos malos abortaba el registro de todas las siguientes.
    var ok = true;
    for (final c in withCoords) {
      try {
        await NativeGeofenceManager.instance.createGeofence(
          Geofence(
            id: c.id,
            location: Location(latitude: c.lat, longitude: c.lng),
            radiusMeters: kCourtGeofenceRadius,
            triggers: const {GeofenceEvent.enter, GeofenceEvent.exit},
            iosSettings: const IosGeofenceSettings(initialTrigger: true),
            androidSettings: const AndroidGeofenceSettings(
              initialTriggers: {GeofenceEvent.enter},
              expiration: Duration(days: 365),
              notificationResponsiveness: Duration(minutes: 1),
            ),
          ),
          geofenceTriggered,
        );
      } catch (_) {
        ok = false; // seguimos con el resto: una cancha menos, no ninguna
      }
    }
    return ok;
  }

  /// Quita todas las geofences (al desactivar la detección en background).
  Future<void> clear() async {
    if (!_ready) return;
    try {
      await NativeGeofenceManager.instance.removeAllGeofences();
    } catch (_) {/* ignorar */}
  }
}
