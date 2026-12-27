import 'package:shared_preferences/shared_preferences.dart';

import 'notifications_service.dart';

// ── TEMPORAL: prueba cerrada de Google Play ─────────────────────────────────
//
// Play exige 12 testers anotados 14 días seguidos antes de dejar publicar. Esto
// les recuerda una vez por día que no se salgan, y al completar los 14 días les
// da el título "Tester fundador".
//
// Se prende y se apaga desde el servidor (`GET /testing`, variable
// TEST_CAMPAIGN), así no depende de publicar una versión.
//
// ANTES DE PUBLICAR EN PRODUCCIÓN hay que quitar el recordatorio: ver
// docs/play-store/prueba-cerrada.md. El título y su logro en `achievements.dart`
// se quedan, para no sacárselo a quien ya lo ganó.

/// Días que tiene que durar cada tester.
const int kTesterDays = 14;

// Claves base, namespaced por usuario (`base::userKey`).
const String _kOn = 'tester_on';
const String _kSince = 'tester_since';
const String _kMuted = 'tester_muted';
const String _kLast = 'tester_last';

String _k(String base, String uk) => '$base::$uk';

/// En qué día de la prueba está (1 = el primero). Cuenta días de calendario y
/// en UTC para que un cambio de hora no corra la cuenta.
int testerDay(DateTime since, DateTime now) =>
    DateTime.utc(now.year, now.month, now.day)
        .difference(DateTime.utc(since.year, since.month, since.day))
        .inDays +
    1;

({String title, String body}) testerReminderText(int day) => day >= kTesterDays
    ? (
        title: 'Último día: 14 de 14',
        body: 'Mañana abrí 1of1 y te llevás el título "Tester fundador". '
            'Seguí en la prueba hasta que te avisemos.',
      )
    : (
        title: 'Día $day de $kTesterDays · Gracias por probar 1of1',
        body: 'No te salgas de la prueba ni desinstales la app: '
            'cada tester cuenta.',
      );

/// Guarda lo que dijo el servidor. La cuenta de cada uno empieza la primera vez
/// que abre la app con la prueba prendida, así el que entra tarde también hace
/// sus 14 días. Devuelve si ya los completó.
Future<bool> syncTester(String uk, {bool? active, DateTime? now}) async {
  final prefs = await SharedPreferences.getInstance();
  final t = now ?? DateTime.now();
  if (active != null) await prefs.setBool(_k(_kOn, uk), active);
  var since = prefs.getInt(_k(_kSince, uk)) ?? 0;
  if (active == true && since == 0) {
    since = t.millisecondsSinceEpoch;
    await prefs.setInt(_k(_kSince, uk), since);
  }
  return since > 0 &&
      testerDay(DateTime.fromMillisecondsSinceEpoch(since), t) > kTesterDays;
}

/// ¿Hay que tener programada la alarma diaria para este usuario?
Future<bool> testerReminderOn(String uk) async =>
    _pendingDay(await SharedPreferences.getInstance(), uk, DateTime.now()) !=
    null;

/// "No recordarme más".
Future<void> muteTesterReminder(String uk) async =>
    (await SharedPreferences.getInstance()).setBool(_k(_kMuted, uk), true);

int? _pendingDay(SharedPreferences prefs, String uk, DateTime now) {
  if (!(prefs.getBool(_k(_kOn, uk)) ?? false)) return null;
  if (prefs.getBool(_k(_kMuted, uk)) ?? false) return null;
  final since = prefs.getInt(_k(_kSince, uk)) ?? 0;
  if (since == 0) return null;
  final day = testerDay(DateTime.fromMillisecondsSinceEpoch(since), now);
  return day >= 1 && day <= kTesterDays ? day : null;
}

/// Muestra el recordatorio si corresponde. Lo llama la alarma de reenganche
/// desde el isolate de background, ya dentro de su franja horaria: solo prefs,
/// sin red. Devuelve si hoy le toca este aviso (salga ahora o haya salido
/// antes), para no sumarle el de reenganche el mismo día.
Future<bool> maybeShowTesterReminder(
    SharedPreferences prefs, String uk, DateTime now) async {
  final day = _pendingDay(prefs, uk, now);
  if (day == null) return false;
  // Se guarda ANTES de notificar: mejor perder uno que repetirlo.
  if (prefs.getInt(_k(_kLast, uk)) == day) return true;
  await prefs.setInt(_k(_kLast, uk), day);
  final txt = testerReminderText(day);
  await NotificationsService.instance.showTesterReminder(txt.title, txt.body);
  return true;
}
