import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/game_insights.dart';
import 'package:triplesapp/data/stats_period.dart';
import 'package:triplesapp/services/play_session_service.dart';

PlaySession _s(
  DateTime ended, {
  int minutes = 90,
  PlayResult? result,
  int? games,
  int? wins,
  int? trainings,
  List<int>? formats,
  List<int>? gamePoints,
  int? userPoints,
}) =>
    PlaySession(
      courtId: 'c',
      courtName: 'Cancha',
      seconds: minutes * 60,
      endedAtMillis: ended.millisecondsSinceEpoch,
      result: result,
      matchCount: games,
      winCount: wins,
      trainingCount: trainings,
      gameFormats: formats,
      gamePoints: gamePoints,
      userPoints: userPoints,
    );

void main() {
  final now = DateTime(2026, 10, 19, 20);

  test('récord por partido, sin contar entrenamientos', () {
    final i = GameInsights.from([
      _s(DateTime(2026, 10, 18, 20),
          games: 5, wins: 4, trainings: 1, formats: [3]),
      _s(DateTime(2026, 10, 10, 20), result: PlayResult.loss),
      _s(DateTime(2026, 10, 9, 20), result: PlayResult.tie),
      _s(DateTime(2026, 10, 8, 20), result: PlayResult.training),
    ], now: now);
    expect(i.wins, 4);
    expect(i.losses, 2); // 1 de la sesión de 5 + la derrota suelta
    expect(i.ties, 1);
    expect(i.games, 7);
    expect(i.trainings, 2);
    expect(i.trainingShare, 22); // 2 de 9 actividades
  });

  test('por formato: partidos solo de sesiones de un formato; puntos por partido', () {
    final i = GameInsights.from([
      _s(DateTime(2026, 10, 18, 20), games: 3, wins: 2, formats: [3, 3, 3]),
      _s(DateTime(2026, 10, 17, 20),
          games: 2, wins: 1, formats: [1, 5], gamePoints: [4, 10]),
    ], now: now);
    expect(i.byFormat[3]!.games, 3);
    expect(i.byFormat[3]!.winRate, 67);
    expect(i.byFormat.containsKey(1), isTrue); // solo puntos
    expect(i.byFormat[1]!.games, 0);
    expect(i.byFormat[5]!.avgPoints, 10);
    expect(i.favoriteFormat, 3);
  });

  final log = [
    _s(DateTime(2026, 10, 18, 20), games: 4, wins: 3, userPoints: 20),
    _s(DateTime(2026, 9, 30, 23), games: 2, wins: 0, userPoints: 4),
    _s(DateTime(2025, 12, 31, 23), games: 9, wins: 9, userPoints: 90),
  ];

  test('un mes contra el anterior', () {
    final oct = StatsPeriod.monthOf(now);
    final a = MonthStats.from(oct.filter(log));
    final b = MonthStats.from(oct.previous!.filter(log));
    expect(a.games, 4);
    expect(a.winRate, 75);
    expect(a.avgPoints, 5);
    expect(b.games, 2);
    expect(b.winRate, 0);
  });

  test('períodos: actual primero, total, y solo meses con sesiones', () {
    expect(StatsPeriod.optionsFor(log, now: now).map((p) => p.label(now)),
        ['Octubre', 'Total', 'Septiembre', 'Diciembre 2025']);
    // Mes en curso vacío: igual está primero.
    final nov = DateTime(2026, 11, 1);
    expect(StatsPeriod.optionsFor(log, now: nov).first.label(nov), 'Noviembre');
    expect(const StatsPeriod.total().filter(log).length, 3);
    // Diciembre cierra en enero del año siguiente.
    expect(StatsPeriod.monthOf(DateTime(2025, 12, 5)).filter(log).length, 1);
    expect(StatsPeriod.monthOf(DateTime(2026, 1)).previous!.month,
        DateTime(2025, 12));
  });

  test('puntos y racha del período', () {
    final p = PointsSummary.from(StatsPeriod.monthOf(now).filter(log));
    expect(p.total, 20);
    expect(p.perGame, 5);
    expect(PointsSummary.from(const []).hasData, isFalse);
    expect(
        bestStreakIn([
          _s(DateTime(2026, 10, 9), result: PlayResult.win),
          _s(DateTime(2026, 10, 8), result: PlayResult.loss),
          _s(DateTime(2026, 10, 7), games: 3, wins: 2),
          _s(DateTime(2026, 10, 6), result: PlayResult.win),
        ]),
        3);
  });

  test('tiempo, constancia y cuándo jugás', () {
    final i = GameInsights.from([
      // Sábados a la tarde (la franja sale de la hora de INICIO).
      _s(DateTime(2026, 10, 17, 18), minutes: 120, games: 2, wins: 1),
      _s(DateTime(2026, 10, 10, 18), minutes: 60, games: 4, wins: 2),
      _s(DateTime(2026, 9, 1, 10), minutes: 60, games: 1, wins: 1),
    ], now: now);
    expect(i.totalSeconds, 240 * 60);
    expect(i.avgSessionSeconds, 80 * 60);
    // Desde la primera sesión hasta hoy: 48 días y pico.
    expect(i.sessionsPerWeek, closeTo(3 / (48.42 / 7), 0.01));
    expect(i.gamesPerSession, closeTo(7 / 3, 0.001));
    expect(i.favoriteWeekday, DateTime.saturday);
    expect(i.favoriteBand, 'tarde');
  });

  test('constancia del mes: hasta hoy, y nunca menos de una semana', () {
    double per(DateTime n) => GameInsights.from(
          [_s(DateTime(2026, 10, 1, 20))],
          from: DateTime(2026, 10), to: DateTime(2026, 11), now: n,
        ).sessionsPerWeek;
    expect(per(DateTime(2026, 10, 2)), 1);
    expect(per(DateTime(2026, 10, 15)), 0.5);
    expect(per(DateTime(2027, 3)), closeTo(7 / 31, 0.001));
  });

  test('historial vacío', () {
    final i = GameInsights.from(const [], now: now);
    expect(i.hasData, isFalse);
    expect(i.favoriteFormat, isNull);
  });
}
