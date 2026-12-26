import '../services/play_session_service.dart' show PlaySession;

/// Resumen de salud del perfil ("Estado"): SIEMPRE los últimos
/// [kHealthSummaryDays] días.
///
/// Antes sumaba todo lo guardado y decía "total", pero ese total dependía del
/// celu: la salud no se respalda (decisión de privacidad), así que al reinstalar
/// volvía a empezar de cero y mostraba una sola sesión como si fuera la vida
/// entera. 30 días es lo que Health Connect deja recuperar, o sea que el número
/// significa lo mismo antes y después de reinstalar.
const int kHealthSummaryDays = 30;

class HealthSummary {
  /// Sesiones con datos del reloj dentro del período.
  final int sessions;
  final double calories;
  final int intenseMinutes;
  final int maxHr;
  final int steps;
  final double distance;

  const HealthSummary({
    this.sessions = 0,
    this.calories = 0,
    this.intenseMinutes = 0,
    this.maxHr = 0,
    this.steps = 0,
    this.distance = 0,
  });

  factory HealthSummary.from(Iterable<PlaySession> log, {DateTime? now}) {
    final cutoff = (now ?? DateTime.now())
        .subtract(const Duration(days: kHealthSummaryDays))
        .millisecondsSinceEpoch;
    var n = 0, intense = 0, maxHr = 0, steps = 0;
    var kcal = 0.0, dist = 0.0;
    for (final s in log) {
      if (!s.hasHealth || s.endedAtMillis < cutoff) continue;
      n++;
      kcal += s.calories;
      steps += s.steps;
      dist += s.distance;
      if ((s.maxHr ?? 0) > maxHr) maxHr = s.maxHr!;
      // Minutos en zona alta (≥70 % del pulso máximo). En vez del pulso promedio
      // o las calorías por sesión, que los descansos y las esperas diluyen.
      final z = s.hrZones;
      if (z != null && z.length >= 5) intense += (z[2] + z[3] + z[4]) ~/ 60;
    }
    return HealthSummary(
        sessions: n,
        calories: kcal,
        intenseMinutes: intense,
        maxHr: maxHr,
        steps: steps,
        distance: dist);
  }
}
