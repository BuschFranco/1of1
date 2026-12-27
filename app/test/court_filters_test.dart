import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/court_filters.dart';
import 'package:triplesapp/data/courts.dart';

Court _court({
  String type = 'Exterior',
  String surface = 'Asfalto',
  bool lit = false,
  bool free = true,
  List<String> badges = const [],
  double lat = -34.60,
  double lng = -58.44,
}) =>
    Court.fromApi({
      'id': 'x',
      'name': 'Cancha',
      'type': type,
      'surface': surface,
      'lit': lit,
      'free': free,
      'badges': badges,
      'lat': lat,
      'lng': lng,
      'openTime': '00:00',
      'closeTime': '00:00',
    });

void main() {
  test('sin filtros pasan todas y "Cerca" no cuenta como filtro', () {
    const f = CourtFilters();
    expect(f.matches(_court()), isTrue);
    expect(f.count, 0);
  });

  test('iluminada vale por el campo o por el servicio', () {
    const f = CourtFilters(lit: true);
    expect(f.matches(_court()), isFalse);
    expect(f.matches(_court(lit: true)), isTrue);
    expect(f.matches(_court(badges: ['Iluminada'])), isTrue);
  });

  test('los servicios se piden todos juntos', () {
    const f = CourtFilters(badges: {'Bebedero', 'Techada'});
    expect(f.matches(_court(badges: ['Bebedero'])), isFalse);
    expect(f.matches(_court(badges: ['Bebedero', 'Techada'])), isTrue);
    expect(f.count, 2);
  });

  test('la distancia filtra solo si se sabe dónde está el usuario', () {
    const f = CourtFilters(maxKm: 2);
    final lejos = _court(lat: -34.70);
    expect(f.matches(lejos), isTrue);
    expect(f.matches(lejos, lat: -34.60, lng: -58.44), isFalse);
    expect(f.matches(_court(), lat: -34.60, lng: -58.44), isTrue);
  });

  test('copyWith puede volver un opcional a null', () {
    const f = CourtFilters(type: 'Interior', maxKm: 5);
    final g = f.copyWith(type: () => null, maxKm: () => null);
    expect(g.type, isNull);
    expect(g.maxKm, isNull);
    expect(f.copyWith(free: true).type, 'Interior');
  });
}
