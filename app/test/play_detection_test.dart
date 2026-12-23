import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/play_detection.dart';

void main() {
  final start = DateTime(2026, 12, 22, 19, 55);

  group('datos espaciados (el reloj mide cada 10 min)', () {
    // La sesión real del usuario: 19:55 a 21:44, 11 mediciones de Samsung
    // Health, una cada 10 min desde las 20:00.
    final end = DateTime(2026, 12, 22, 21, 44);
    const vals = <double>[125, 105, 108, 100, 171, 88, 120, 141, 85, 97, 89];
    final ts = [
      for (var i = 0; i < vals.length; i++)
        DateTime(2026, 12, 22, 20).add(Duration(minutes: 10 * i)),
    ];

    test('estima el tiempo jugado y lo marca como aproximado', () {
      final d = detectPlay(
          hrs: vals, ts: ts, start: start, end: end, maxHr: 190)!;
      expect(d.approximate, isTrue);
      expect(d.sampleGapSeconds, 600);
      // Mediciones de juego: 125, 171, 120, 141. Del orden de 40-50 min de
      // juego de 1 h 49 en la cancha.
      expect(d.playSeconds, inInclusiveRange(35 * 60, 55 * 60));
      expect(d.avgHrPlay, inInclusiveRange(130, 150));
      expect(d.totalSeconds, 109 * 60);
    });

    test('una pausa suelta entre dos de juego cuenta como pausa corta', () {
      // 171 (juego), 88 (pausa), 120 (juego): la pausa no se come 10 min.
      final d = detectPlay(
          hrs: vals, ts: ts, start: start, end: end, maxHr: 190)!;
      // Hay un bloque que cubre 20:40 → 21:15 con un hueco de ~5 min en 20:50.
      final around = d.blocks
          .where((b) => b[1] > 45 * 60 && b[0] < 80 * 60)
          .fold<int>(0, (a, b) => a + b[1] - b[0]);
      expect(around, greaterThanOrEqualTo(25 * 60));
    });

    test('con muy pocas mediciones no inventa nada', () {
      expect(
          detectPlay(
              hrs: const [150, 160],
              ts: [ts[0], ts[1]],
              start: start,
              end: end,
              maxHr: 190),
          isNull);
    });
  });

  group('datos densos (entrenamiento iniciado: una medición cada 30 s)', () {
    // 10' entrando en calor suave (80), 20' juego (150), 3' agua (95),
    // 20' juego (155), 15' descanso (85), 10' juego (150), 2' parado (80).
    final plan = <(int, double)>[
      (10, 80), (20, 150), (3, 95), (20, 155), (15, 85), (10, 150), (2, 80),
    ];
    final hrs = <double>[];
    final ts = <DateTime>[];
    var t = start;
    for (final (mins, hr) in plan) {
      for (var k = 0; k < mins * 2; k++) {
        hrs.add(hr);
        ts.add(t);
        t = t.add(const Duration(seconds: 30));
      }
    }
    final end = t;

    test('ubica los bloques al minuto y no corta por tomar agua', () {
      final d =
          detectPlay(hrs: hrs, ts: ts, start: start, end: end, maxHr: 190)!;
      expect(d.approximate, isFalse);
      expect(d.blocks.length, 2);
      // Primer bloque: 10' → 53' (los 3' de agua quedan adentro).
      expect(d.blocks[0][0], 10 * 60);
      expect(d.blocks[0][1], 53 * 60);
      // Segundo bloque: después del descanso de 15', 68' → 78'.
      expect(d.blocks[1][0], 68 * 60);
      expect(d.blocks[1][1], 78 * 60);
      expect(d.playSeconds, 53 * 60);
      expect(d.avgHrPlay, inInclusiveRange(145, 155));
    });

    test('un pique de 1 minuto no cuenta como juego', () {
      final h = [for (var i = 0; i < 40; i++) i >= 10 && i < 12 ? 160.0 : 80.0];
      final tt = [for (var i = 0; i < 40; i++) start.add(Duration(seconds: 30 * i))];
      final d = detectPlay(
          hrs: h, ts: tt, start: start, end: tt.last, maxHr: 190)!;
      expect(d.playSeconds, 0);
    });
  });

  test('serializa y vuelve igual', () {
    const d = PlayDetection(
      playSeconds: 3000,
      totalSeconds: 6000,
      approximate: true,
      avgHrPlay: 140,
      blocks: [
        [60, 1200],
        [1500, 3360]
      ],
      sampleGapSeconds: 600,
    );
    final back = PlayDetection.fromJson(d.toJson())!;
    expect(back.playSeconds, 3000);
    expect(back.approximate, isTrue);
    expect(back.avgHrPlay, 140);
    expect(back.blocks, d.blocks);
    expect(back.sampleGapSeconds, 600);
  });
}
