// Detección de cuándo se jugó y cuándo se paró dentro de una sesión, a partir
// del pulso del reloj. Funciones puras (sin Health Connect): las usa
// `HealthService.metricsFor` y se prueban con muestras armadas a mano.
//
// La sesión que detecta el GPS va de que llegás a la cancha a que te vas; acá
// se separa el JUEGO de las pausas (agua, esperar turno, charlar) para que el
// tiempo jugado, el pulso y las calorías reflejen lo que corriste.
//
// Dos modos según cuánto midió el reloj:
// - DENSO (una medición por minuto o más: entrenamiento iniciado o medición
//   continua): se ubica el arranque y el corte casi al minuto. Una pausa corta
//   (< [kPauseMax]) no corta el juego.
// - ESPACIADO (el reloj mide cada varios minutos): no se puede saber el minuto
//   exacto del corte, así que se estima qué tramos fueron juego y el resultado
//   se marca como APROXIMADO.

import 'dart:math' as math;

/// Una pausa más corta que esto (tomar agua, un tiempo muerto) no corta el
/// juego. Pasado este tiempo por debajo del umbral, se considera que paraste.
const Duration kPauseMax = Duration(minutes: 6);

/// Para arrancar a contar juego, el pulso tiene que sostenerse arriba del
/// umbral al menos este tiempo (un pique caminando a la cancha no alcanza).
const Duration kPlayMinStart = Duration(minutes: 2);

/// Bloques de juego más cortos que esto se descartan.
const Duration kPlayMinBlock = Duration(minutes: 3);

/// Hueco típico entre mediciones hasta el que los datos se tratan como densos.
const Duration kDenseMaxGap = Duration(minutes: 2);

/// En modo espaciado, un hueco más largo que esto es reloj sin medir: no se
/// infiere nada adentro.
const Duration kSparseMaxGap = Duration(minutes: 20);

/// Cuánto se le asigna a una medición suelta de pausa entre dos de juego (una
/// pausa corta más probable que un parate largo).
const Duration kSparsePause = Duration(minutes: 5);

/// Resultado de la detección. Los tramos son segundos desde el inicio de la
/// sesión: `[desde, hasta]` de cada bloque de juego.
class PlayDetection {
  final int playSeconds;
  final int totalSeconds;

  /// True si el reloj midió espaciado: el tiempo jugado es una estimación.
  final bool approximate;

  /// Pulso promedio mientras se jugaba.
  final int? avgHrPlay;

  /// Bloques de juego: pares [desde, hasta] en segundos desde el inicio.
  final List<List<int>> blocks;

  /// Hueco típico entre mediciones, en segundos (para explicar la precisión).
  final int sampleGapSeconds;

  const PlayDetection({
    required this.playSeconds,
    required this.totalSeconds,
    required this.approximate,
    required this.avgHrPlay,
    required this.blocks,
    required this.sampleGapSeconds,
  });

  Map<String, dynamic> toJson() => {
        'p': playSeconds,
        't': totalSeconds,
        if (approximate) 'a': true,
        if (avgHrPlay != null) 'hr': avgHrPlay,
        'b': [for (final b in blocks) ...b],
        'g': sampleGapSeconds,
      };

  static PlayDetection? fromJson(Object? v) {
    if (v is! Map) return null;
    final flat = [for (final x in (v['b'] as List? ?? const [])) (x as num).toInt()];
    return PlayDetection(
      playSeconds: (v['p'] as num?)?.toInt() ?? 0,
      totalSeconds: (v['t'] as num?)?.toInt() ?? 0,
      approximate: v['a'] == true,
      avgHrPlay: (v['hr'] as num?)?.toInt(),
      blocks: [
        for (var i = 0; i + 1 < flat.length; i += 2) [flat[i], flat[i + 1]],
      ],
      sampleGapSeconds: (v['g'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Umbrales personales a partir del pulso en reposo y el máximo (reserva
/// cardíaca, método de Karvonen): jugar = arriba del 45% de la reserva; pausa
/// = debajo del 30%. En el medio se mantiene el estado anterior (histéresis),
/// así un bajón leve dentro de una jugada no cuenta como pausa.
(double hi, double lo) playThresholds({int? restHr, required int maxHr}) {
  final rest = (restHr ?? 65).toDouble();
  final reserve = math.max(40, maxHr - rest);
  return (rest + 0.45 * reserve, rest + 0.30 * reserve);
}

/// Detecta los bloques de juego. [hrs]/[ts] ordenados por fecha. Devuelve null
/// si no hay suficientes mediciones para decir algo (menos de 3 en la sesión).
PlayDetection? detectPlay({
  required List<double> hrs,
  required List<DateTime> ts,
  required DateTime start,
  required DateTime end,
  int? restHr,
  required int maxHr,
}) {
  final total = end.difference(start).inSeconds;
  if (total <= 0) return null;
  final pts = <(int, double)>[
    for (var i = 0; i < hrs.length; i++)
      if (!ts[i].isBefore(start) && !ts[i].isAfter(end))
        (ts[i].difference(start).inSeconds, hrs[i]),
  ];
  if (pts.length < 3) return null;
  final gaps = [
    for (var i = 1; i < pts.length; i++) pts[i].$1 - pts[i - 1].$1,
  ]..sort();
  final medGap = gaps[gaps.length ~/ 2];
  final (hi, lo) = playThresholds(restHr: restHr, maxHr: maxHr);
  return medGap <= kDenseMaxGap.inSeconds
      ? _dense(pts, total, hi, lo, medGap)
      : _sparse(pts, total, hi, lo, medGap);
}

// ── Modo denso: serie por minuto + máquina de estados con histéresis ───────

PlayDetection _dense(
    List<(int, double)> pts, int total, double hi, double lo, int medGap) {
  final minutes = (total / 60).ceil();
  // Mediana de cada minuto (el sensor de muñeca da saltos falsos al moverse).
  final buckets = List.generate(minutes, (_) => <double>[]);
  for (final (t, hr) in pts) {
    buckets[math.min(t ~/ 60, minutes - 1)].add(hr);
  }
  final series = List<double?>.filled(minutes, null);
  double? last;
  var lastAt = -999;
  for (var m = 0; m < minutes; m++) {
    final b = buckets[m]..sort();
    if (b.isNotEmpty) {
      series[m] = b[b.length ~/ 2];
      last = series[m];
      lastAt = m;
    } else if (last != null && m - lastAt <= 3) {
      series[m] = last; // hueco chico: sigue el último valor
    }
  }

  final startNeed = kPlayMinStart.inMinutes;
  final stopNeed = kPauseMax.inMinutes;
  final blocks = <List<int>>[];
  var playing = false;
  var blockStart = 0;
  var above = 0, aboveFrom = 0;
  var below = 0, belowFrom = 0;
  for (var m = 0; m < minutes; m++) {
    final v = series[m];
    if (!playing) {
      if (v != null && v >= hi) {
        if (above == 0) aboveFrom = m;
        above++;
        if (above >= startNeed) {
          playing = true;
          blockStart = aboveFrom;
          below = 0;
        }
      } else {
        above = 0;
      }
    } else {
      // Sin dato (reloj sin medir) cuenta como abajo: si dura, se corta.
      if (v == null || v < lo) {
        if (below == 0) belowFrom = m;
        below++;
        if (below >= stopNeed) {
          blocks.add([blockStart * 60, belowFrom * 60]);
          playing = false;
          above = 0;
        }
      } else {
        below = 0;
      }
    }
  }
  if (playing) {
    blocks.add([blockStart * 60, (below > 0 ? belowFrom : minutes) * 60]);
  }
  final kept = [
    for (final b in blocks)
      if (b[1] - b[0] >= kPlayMinBlock.inSeconds) [b[0], math.min(b[1], total)],
  ];
  // Pulso promedio jugando: minutos dentro de los bloques.
  final inPlay = <double>[
    for (final b in kept)
      for (var m = b[0] ~/ 60; m < b[1] ~/ 60 && m < minutes; m++)
        if (series[m] != null) series[m]!,
  ];
  return PlayDetection(
    playSeconds: kept.fold(0, (a, b) => a + b[1] - b[0]),
    totalSeconds: total,
    approximate: false,
    avgHrPlay: inPlay.isEmpty
        ? null
        : (inPlay.reduce((a, b) => a + b) / inPlay.length).round(),
    blocks: kept,
    sampleGapSeconds: medGap,
  );
}

// ── Modo espaciado: cada medición es juego o pausa, y se reparten los tramos ─

PlayDetection _sparse(
    List<(int, double)> pts, int total, double hi, double lo, int medGap) {
  // Juego / pausa por medición. Las del medio se deciden por el punto medio
  // entre umbrales: con mediciones tan separadas no hay "estado anterior"
  // confiable que sostener.
  final mid = (hi + lo) / 2;
  final play = [for (final (_, hr) in pts) hr >= hi || (hr >= lo && hr >= mid)];

  // Tramos [desde, hasta, juego?] cubriendo la sesión.
  final spans = <(int, int, bool)>[];
  void add(int a, int b, bool p) {
    a = a.clamp(0, total);
    b = b.clamp(0, total);
    if (b > a) spans.add((a, b, p));
  }

  final maxGap = kSparseMaxGap.inSeconds;
  final edge = math.min(medGap, maxGap) ~/ 2;
  final halfPause = kSparsePause.inSeconds ~/ 2;
  final n = pts.length;
  // Pausa suelta: una medición de pausa entre dos de juego cercanas. Lo más
  // probable es una pausa corta (agua), no 20 minutos parado: vale
  // [kSparsePause] centrada en la medición, y el resto sigue siendo juego.
  final lone = [
    for (var i = 0; i < n; i++)
      i > 0 &&
          i < n - 1 &&
          !play[i] &&
          play[i - 1] &&
          play[i + 1] &&
          pts[i].$1 - pts[i - 1].$1 <= maxGap &&
          pts[i + 1].$1 - pts[i].$1 <= maxGap,
  ];

  // Antes de la primera medición y después de la última: medio hueco típico.
  add(pts.first.$1 - edge, pts.first.$1, play.first);
  for (var i = 0; i + 1 < n; i++) {
    final a = pts[i].$1, b = pts[i + 1].$1;
    if (b - a > maxGap) {
      // Reloj sin medir: se asigna solo un rato a cada lado.
      add(a, a + edge, play[i]);
      add(b - edge, b, play[i + 1]);
      continue;
    }
    // Cada mitad del tramo toma el estado de su medición más cercana.
    final m = (a + b) ~/ 2;
    if (lone[i]) {
      final cut = math.min(a + halfPause, m);
      add(a, cut, false);
      add(cut, m, true);
    } else {
      add(a, m, play[i]);
    }
    if (lone[i + 1]) {
      final cut = math.max(b - halfPause, m);
      add(m, cut, true);
      add(cut, b, false);
    } else {
      add(m, b, play[i + 1]);
    }
  }
  add(pts.last.$1, pts.last.$1 + edge, play.last);

  // Bloques de juego: tramos de juego seguidos se unen.
  final blocks = <List<int>>[];
  for (final (a, b, p) in spans) {
    if (!p) continue;
    if (blocks.isNotEmpty && blocks.last[1] >= a) {
      blocks.last[1] = math.max(blocks.last[1], b);
    } else {
      blocks.add([a, b]);
    }
  }
  final hrsPlay = [
    for (var i = 0; i < pts.length; i++)
      if (play[i]) pts[i].$2,
  ];
  return PlayDetection(
    playSeconds: blocks.fold(0, (a, b) => a + b[1] - b[0]),
    totalSeconds: total,
    approximate: true,
    avgHrPlay: hrsPlay.isEmpty
        ? null
        : (hrsPlay.reduce((a, b) => a + b) / hrsPlay.length).round(),
    blocks: blocks,
    sampleGapSeconds: medGap,
  );
}
