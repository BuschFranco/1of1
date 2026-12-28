import '../services/play_session_service.dart' show PlaySession;

/// Días de salud que Health Connect deja recuperar hacia atrás. La salud no se
/// respalda en el servidor (decisión de privacidad): al reinstalar, vuelve solo
/// esto y los meses más viejos quedan sin datos.
const int kHealthSummaryDays = 30;

/// Resumen de salud ("Estado") de las sesiones que se le pasen: el perfil le da
/// las del período elegido (ver `StatsPeriod.filter`).
class HealthSummary {
  /// Sesiones con datos del reloj dentro del período.
  final int sessions;
  final double calories;
  final int intenseMinutes;
  final int maxHr;
  final int steps;
  final double distance;

  /// Promedios por sesión, para comparar meses: en total, un mes con menos
  /// sesiones siempre daría peor. Cada uno divide solo por las sesiones que
  /// trajeron ESE dato (el reloj puede no mandar todos); null si ninguna.
  final double? caloriesPerSession;
  final double? intensePerSession;
  final double? distancePerSession;

  const HealthSummary({
    this.sessions = 0,
    this.calories = 0,
    this.intenseMinutes = 0,
    this.maxHr = 0,
    this.steps = 0,
    this.distance = 0,
    this.caloriesPerSession,
    this.intensePerSession,
    this.distancePerSession,
  });

  factory HealthSummary.from(Iterable<PlaySession> log) {
    var n = 0, intense = 0, maxHr = 0, steps = 0;
    var kcal = 0.0, dist = 0.0;
    var nKcal = 0, nIntense = 0, nDist = 0;
    for (final s in log) {
      if (!s.hasHealth) continue;
      n++;
      if (s.calories > 0) nKcal++;
      if (s.distance > 0) nDist++;
      kcal += s.calories;
      steps += s.steps;
      dist += s.distance;
      if ((s.maxHr ?? 0) > maxHr) maxHr = s.maxHr!;
      // Minutos en zona alta (≥70 % del pulso máximo). En vez del pulso promedio
      // o las calorías por sesión, que los descansos y las esperas diluyen.
      final z = s.hrZones;
      if (z != null && z.length >= 5) {
        nIntense++;
        intense += (z[2] + z[3] + z[4]) ~/ 60;
      }
    }
    return HealthSummary(
        sessions: n,
        calories: kcal,
        intenseMinutes: intense,
        maxHr: maxHr,
        steps: steps,
        distance: dist,
        caloriesPerSession: nKcal == 0 ? null : kcal / nKcal,
        intensePerSession: nIntense == 0 ? null : intense / nIntense,
        distancePerSession: nDist == 0 ? null : dist / nDist);
  }
}
