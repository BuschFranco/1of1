import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Registro de las alarmas one-shot de la detección: cuándo se programó cada
/// una, si era exacta y qué le pasó (disparó y con cuánta demora, se canceló, o
/// nunca disparó).
///
/// Existe desde que se sacó `USE_EXACT_ALARM` (dic-2026): sin ese permiso las
/// alarmas pueden salir inexactas, y una que no dispara no deja ningún rastro.
/// Se ve en el mapa → debug → "Diagnóstico de background" (solo admins).
///
/// Guarda solo tipo de alarma y horas: ni ubicación, ni cancha, ni usuario. Lo
/// escriben los dos isolates sin lock, así que en una carrera se puede perder
/// una entrada; para diagnóstico alcanza.
const String kAlarmLogKey = 'alarm_log';
const int _kMax = 60;

/// Demora a partir de la cual un disparo cuenta como tarde.
const Duration kAlarmLateAfter = Duration(minutes: 2);

/// Pasado este tiempo sin disparar ni cancelarse, se da por perdida.
const Duration kAlarmLostAfter = Duration(minutes: 30);

enum AlarmOutcome { pending, onTime, late, cancelled, lost }

class AlarmLogEntry {
  final int id;

  /// Hora para la que se programó y si se pidió exacta (epoch ms).
  final int at;
  final bool exact;
  final int? firedAt;
  final int? cancelledAt;

  const AlarmLogEntry({
    required this.id,
    required this.at,
    required this.exact,
    this.firedAt,
    this.cancelledAt,
  });

  bool get isOpen => firedAt == null && cancelledAt == null;

  /// Demora del disparo (null si no disparó).
  Duration? get delay =>
      firedAt == null ? null : Duration(milliseconds: firedAt! - at);

  AlarmOutcome outcome(int nowMs) {
    final d = delay;
    if (d != null) {
      return d > kAlarmLateAfter ? AlarmOutcome.late : AlarmOutcome.onTime;
    }
    if (cancelledAt != null) return AlarmOutcome.cancelled;
    return nowMs - at > kAlarmLostAfter.inMilliseconds
        ? AlarmOutcome.lost
        : AlarmOutcome.pending;
  }

  AlarmLogEntry _closed({int? fired, int? cancelled}) => AlarmLogEntry(
      id: id, at: at, exact: exact, firedAt: fired, cancelledAt: cancelled);

  Map<String, dynamic> toJson() => {
        'id': id,
        'at': at,
        'x': exact,
        if (firedAt != null) 'f': firedAt,
        if (cancelledAt != null) 'c': cancelledAt,
      };

  static AlarmLogEntry fromJson(Map<String, dynamic> j) => AlarmLogEntry(
        id: (j['id'] as num).toInt(),
        at: (j['at'] as num).toInt(),
        exact: j['x'] == true,
        firedAt: (j['f'] as num?)?.toInt(),
        cancelledAt: (j['c'] as num?)?.toInt(),
      );
}

/// Cierra la última entrada abierta de [id]. Devuelve la MISMA lista si no había
/// ninguna (nada que guardar).
List<AlarmLogEntry> closeAlarm(List<AlarmLogEntry> log, int id,
    {int? fired, int? cancelled}) {
  final i = log.lastIndexWhere((e) => e.id == id && e.isOpen);
  if (i < 0) return log;
  return [...log]..[i] = log[i]._closed(fired: fired, cancelled: cancelled);
}

List<AlarmLogEntry> decodeAlarmLog(String? raw) {
  if (raw == null) return const [];
  try {
    return [
      for (final e in jsonDecode(raw) as List)
        AlarmLogEntry.fromJson((e as Map).cast<String, dynamic>())
    ];
  } catch (_) {
    return const []; // registro corrupto: se empieza de nuevo
  }
}

Future<List<AlarmLogEntry>> readAlarmLog() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  return decodeAlarmLog(prefs.getString(kAlarmLogKey));
}

/// Aplica [change] y guarda. Nunca lanza: el registro no puede romper lo que
/// está registrando.
Future<void> _update(
    List<AlarmLogEntry> Function(List<AlarmLogEntry>) change) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final log = decodeAlarmLog(prefs.getString(kAlarmLogKey));
    final next = change(log);
    if (identical(next, log)) return;
    final trimmed =
        next.length > _kMax ? next.sublist(next.length - _kMax) : next;
    await prefs.setString(
        kAlarmLogKey, jsonEncode([for (final e in trimmed) e.toJson()]));
  } catch (_) {}
}

int _now() => DateTime.now().millisecondsSinceEpoch;

Future<void> logAlarmScheduled(int id, DateTime at, {required bool exact}) =>
    _update((l) => [
          ...closeAlarm(l, id, cancelled: _now()),
          AlarmLogEntry(id: id, at: at.millisecondsSinceEpoch, exact: exact),
        ]);

Future<void> logAlarmFired(int id) =>
    _update((l) => closeAlarm(l, id, fired: _now()));

Future<void> logAlarmCancelled(int id) =>
    _update((l) => closeAlarm(l, id, cancelled: _now()));
