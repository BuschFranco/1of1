import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/services/health_service.dart';

/// Pulso con el reloj fuera de modo ejercicio: una muestra cada varios
/// minutos. Antes cada muestra contaba como mucho 5 min, así que una sesión
/// de 2 h con muestras cada 8 min quedaba cubierta a medias (zonas y
/// calorías de la mitad del tiempo).
void main() {
  final start = DateTime(2026, 12, 20, 18);
  final end = start.add(const Duration(hours: 2));

  // Una muestra cada 8 min durante las 2 h (16 muestras), alternando juego
  // (150 bpm) y pausa (105 bpm).
  final ts = [for (var i = 0; i < 16; i++) start.add(Duration(minutes: 8 * i))];
  final hrs = [for (var i = 0; i < 16; i++) i.isEven ? 150.0 : 105.0];

  int total(List<HrSpan> s) => s.fold(0, (a, x) => a + x.seconds);

  test('muestras cada 8 min cubren toda la sesión', () {
    final spans = HealthService.hrSpans(hrs, ts, start, end);
    // 15 tramos de 8 min = las 2 h enteras (la última muestra cae justo al
    // final). Antes: 16 muestras × 5 min = 80 min.
    expect(total(spans), 2 * 60 * 60);
  });

  test('un hueco largo (reloj sin medir) no inventa tiempo', () {
    final t = [start, start.add(const Duration(minutes: 40))];
    final spans = HealthService.hrSpans([140, 140], t, start, end);
    // 5 min por la primera + 5 min por la última, no los 40 del hueco.
    expect(total(spans), 10 * 60);
  });

  test('recorta a la sesión', () {
    final t = [start.subtract(const Duration(minutes: 4)), start.add(const Duration(minutes: 4))];
    final spans = HealthService.hrSpans([130, 130], t, start, end);
    expect(total(spans), 4 * 60 + 5 * 60);
  });

  test('calorías: cubre la sesión entera y es razonable para 2 h', () {
    final spans = HealthService.hrSpans(hrs, ts, start, end);
    final kcal = HealthService.kcalFromSpans(
        spans, const BodyProfile(weightKg: 80, sex: 'male', age: 30));
    // Promedio ~127 bpm durante ~2 h: del orden de 1000 kcal (Keytel).
    expect(kcal, greaterThan(800));
    expect(kcal, lessThan(1500));
  });

  test('zonas suman el tiempo que no es reposo', () {
    final spans = HealthService.hrSpans(hrs, ts, start, end);
    final z = HealthService.zonesFromSpans(spans, 190);
    expect(z.reduce((a, b) => a + b), total(spans));
  });
}
