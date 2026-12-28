import 'dart:math' as math;

import '../services/play_session_service.dart';

/// Métricas de juego del perfil, calculadas del historial local de sesiones.
///
/// Funciones puras (sin estado ni red): se recalculan al vuelo desde las
/// sesiones que se le pasen (un mes o todo: ver `StatsPeriod.filter`). Una sesión de juego puede tener varios partidos y
/// entrenamientos; los partidos se cuentan con `gamesPlayed`/`winsCount` y los
/// entrenamientos aparte (no suman partidos ni puntos).
class GameInsights {
  /// Récord: victorias, derrotas y empates (por partido).
  final int wins;
  final int losses;
  final int ties;
  final int bestStreak;

  /// Por formato (jugadores por equipo → stats). Solo formatos con datos.
  final Map<int, FormatStats> byFormat;

  /// Tiempo en la cancha (toda la sesión, esperas incluidas).
  final int totalSeconds;
  final int avgSessionSeconds;

  /// Constancia.
  final double sessionsPerWeek; // promedio dentro del período
  final double gamesPerSession; // entre las sesiones con partidos

  /// Cuándo jugás: día de la semana (1 = lunes … 7 = domingo) y franja.
  final int? favoriteWeekday;
  final String? favoriteBand; // mañana / tarde / noche / madrugada

  /// Entrenamientos.
  final int trainings;
  final int games;

  const GameInsights({
    required this.wins,
    required this.losses,
    required this.ties,
    required this.bestStreak,
    required this.byFormat,
    required this.totalSeconds,
    required this.avgSessionSeconds,
    required this.sessionsPerWeek,
    required this.gamesPerSession,
    required this.favoriteWeekday,
    required this.favoriteBand,
    required this.trainings,
    required this.games,
  });

  bool get hasData => games > 0 || trainings > 0 || totalSeconds > 0;

  /// Formato con más partidos, o null.
  int? get favoriteFormat {
    int? best;
    var max = 0;
    byFormat.forEach((f, s) {
      if (s.games > max) {
        max = s.games;
        best = f;
      }
    });
    return best;
  }

  /// Porcentaje de entrenamientos sobre el total de actividades (0–100).
  int get trainingShare {
    final total = games + trainings;
    return total == 0 ? 0 : (trainings * 100 / total).round();
  }

  /// [log] son las sesiones del período; [from] y [to] lo delimitan para
  /// calcular la constancia. Sin [from] (total) se cuenta desde la primera
  /// sesión, y nunca más allá de [now]: el mes en curso no se diluye en los
  /// días que faltan.
  static GameInsights from(List<PlaySession> log,
      {int bestStreak = 0, DateTime? from, DateTime? to, DateTime? now}) {
    final n = now ?? DateTime.now();
    var firstMs = n.millisecondsSinceEpoch;

    var wins = 0, losses = 0, ties = 0, trainings = 0, games = 0;
    var totalSec = 0, sessions = 0, sessionsWithGames = 0;
    final byFormat = <int, FormatStats>{};
    final weekdays = <int, int>{};
    final bands = <String, int>{};

    for (final s in log) {
      if (s.endedAtMillis <= 0) continue;
      final ended = DateTime.fromMillisecondsSinceEpoch(s.endedAtMillis);
      final started = ended.subtract(Duration(seconds: s.seconds));
      sessions++;
      totalSec += s.seconds;
      if (s.endedAtMillis < firstMs) firstMs = s.endedAtMillis;
      weekdays[started.weekday] = (weekdays[started.weekday] ?? 0) + 1;
      final band = _band(started.hour);
      bands[band] = (bands[band] ?? 0) + 1;

      trainings += s.trainingsDone;
      final g = s.ratedGames;
      if (g <= 0) continue;
      games += g;
      sessionsWithGames++;

      // Récord por partido. Sin desglose, el resultado suelto manda.
      final w = s.winsCount;
      var t = 0;
      if (!s.isMultiGame && s.result == PlayResult.tie) t = 1;
      wins += w;
      ties += t;
      losses += (g - w - t).clamp(0, g);

      // Por formato: partidos y victorias solo si la sesión fue de UN formato
      // (con varios no se sabe qué partido ganó); los puntos, partido a partido
      // cuando están cargados.
      final formats = s.formatList;
      if (formats.length == 1) {
        final fs = byFormat.putIfAbsent(formats.first, FormatStats.new);
        fs.games += g;
        fs.wins += w;
      }
      final gp = s.gamePoints;
      final gf = s.gameFormats;
      if (gp != null && gf != null) {
        for (var i = 0; i < gp.length && i < gf.length; i++) {
          final fs = byFormat.putIfAbsent(gf[i], FormatStats.new);
          fs.pointGames++;
          fs.points += gp[i];
        }
      }
    }

    int? topKey(Map<int, int> m) {
      int? best;
      var max = 0;
      m.forEach((k, v) {
        if (v > max) {
          max = v;
          best = k;
        }
      });
      return best;
    }

    String? topBand() {
      String? best;
      var max = 0;
      bands.forEach((k, v) {
        if (v > max) {
          max = v;
          best = k;
        }
      });
      return best;
    }

    final start = from ?? DateTime.fromMillisecondsSinceEpoch(firstMs);
    final until = to != null && to.isBefore(n) ? to : n;
    // Mínimo una semana: una sesión el día 2 del mes no son "3,5 por semana".
    final weeks = math.max(1.0, until.difference(start).inHours / (24 * 7));

    return GameInsights(
      wins: wins,
      losses: losses,
      ties: ties,
      bestStreak: bestStreak,
      byFormat: byFormat,
      totalSeconds: totalSec,
      avgSessionSeconds: sessions == 0 ? 0 : totalSec ~/ sessions,
      sessionsPerWeek: sessions / weeks,
      gamesPerSession: sessionsWithGames == 0 ? 0 : games / sessionsWithGames,
      favoriteWeekday: topKey(weekdays),
      favoriteBand: topBand(),
      trainings: trainings,
      games: games,
    );
  }

  static String _band(int hour) => switch (hour) {
        >= 6 && < 12 => 'mañana',
        >= 12 && < 19 => 'tarde',
        >= 19 => 'noche',
        _ => 'madrugada',
      };
}

class FormatStats {
  int games = 0;
  int wins = 0;
  int points = 0;
  int pointGames = 0;

  int? get winRate => games == 0 ? null : (wins * 100 / games).round();
  double? get avgPoints => pointGames == 0 ? null : points / pointGames;
}

/// Puntos que el usuario cargó al cerrar las sesiones de un período. Los
/// promedios son por PARTIDO (una tarde de 5 no puede pesar lo mismo que una de
/// 1) y los entrenamientos quedan afuera: no anotan puntos.
class PointsSummary {
  int total = 0;

  /// Tiros anotados de cada valor.
  int made3 = 0, made2 = 0, made1 = 0;
  int games = 0;

  /// Mejor partido. Con la sesión cargada partido por partido sale del mejor
  /// individual; si solo se cargó el total, eso es todo lo que se sabe.
  int best = 0;
  bool hasData = false;

  PointsSummary.from(Iterable<PlaySession> log) {
    for (final s in log) {
      final p = s.userPoints;
      if (p == null) continue;
      hasData = true;
      total += p;
      made3 += s.userPts3 ?? 0;
      made2 += s.userPts2 ?? 0;
      made1 += s.userPts1 ?? 0;
      games += s.gamesPlayed;
      best = math.max(
          best, s.hasGamePoints ? s.gamePoints!.fold(0, math.max) : p);
    }
  }

  double get perGame => games == 0 ? 0 : total / games;
  double get perShot {
    final made = made3 + made2 + made1;
    return made == 0 ? 0 : total / made;
  }
}

/// Partidos, victorias y puntos de un mes, para compararlo con el anterior.
class MonthStats {
  int games = 0;
  int wins = 0;
  int points = 0;
  int pointGames = 0;

  MonthStats.from(Iterable<PlaySession> log) {
    for (final s in log) {
      final g = s.ratedGames;
      if (g <= 0) continue;
      games += g;
      wins += s.winsCount;
      if (s.userPoints != null) {
        points += s.userPoints!;
        pointGames += g;
      }
    }
  }

  int? get winRate => games == 0 ? null : (wins * 100 / games).round();
  double? get avgPoints => pointGames == 0 ? null : points / pointGames;
}

/// Mejor racha de victorias DENTRO de [log] (más reciente primero, como el
/// historial). Misma regla que la racha del perfil: suman las victorias de cada
/// sesión y la corta una derrota.
int bestStreakIn(List<PlaySession> log) {
  var run = 0, best = 0;
  for (final s in log.reversed) {
    if (s.winsCount > 0) {
      run += s.winsCount;
      best = math.max(best, run);
    } else if (s.result == PlayResult.loss) {
      run = 0;
    }
  }
  return best;
}
