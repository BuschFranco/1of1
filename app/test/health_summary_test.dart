import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/health_summary.dart';
import 'package:triplesapp/services/play_session_service.dart';

void main() {
  final now = DateTime(2026, 12, 26, 19);
  PlaySession s(int daysAgo, {double kcal = 0, int? hr, List<int>? zones}) =>
      PlaySession(
        courtId: 'c',
        courtName: 'Chacarita',
        seconds: 3600,
        endedAtMillis:
            now.subtract(Duration(days: daysAgo)).millisecondsSinceEpoch,
        calories: kcal,
        maxHr: hr,
        avgHr: hr,
        hrZones: zones,
      );

  test('suma lo que le pasan', () {
    final h = HealthSummary.from([
      s(1, kcal: 507, hr: 141, zones: [0, 0, 600, 600, 300]),
      s(29, kcal: 300, hr: 150),
    ]);
    expect(h.sessions, 2);
    expect(h.calories, 807);
    expect(h.maxHr, 150);
    expect(h.intenseMinutes, 25);
  });

  test('las sesiones sin reloj no cuentan', () {
    final h = HealthSummary.from([s(1, kcal: 507), s(2), s(3)]);
    expect(h.sessions, 1);
  });

  test('por sesión: divide solo por las que trajeron ese dato', () {
    final h = HealthSummary.from([
      s(1, kcal: 500, hr: 140, zones: [0, 0, 600, 600, 0]),
      s(2, kcal: 300),
      s(3),
    ]);
    expect(h.caloriesPerSession, 400);
    expect(h.intensePerSession, 20);
    expect(h.distancePerSession, isNull);
  });

  test('sin datos queda en cero', () {
    expect(HealthSummary.from([s(40)]).sessions, 0);
  });
}
