import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:triplesapp/data/courts.dart';
import 'package:triplesapp/services/geofence_service.dart';
import 'package:triplesapp/services/position_hub.dart';
import 'package:triplesapp/services/session_alarms.dart';

Court _court(String id, double lat, double lng) => Court.fromApi(
    {'id': id, 'name': id, 'lat': lat, 'lng': lng, 'type': 'Aire libre'});

Position _pos(double lat) => Position(
    latitude: lat,
    longitude: 0,
    timestamp: DateTime(2026),
    accuracy: 5,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0);

/// Imita a geolocator: con un stream abierto, ignora los settings nuevos.
class _FakePlugin {
  LocationSettings? active;
  StreamController<Position>? _c;

  Stream<Position> open(LocationSettings s) {
    if (_c == null) {
      active = s;
      _c = StreamController<Position>.broadcast(onCancel: () {
        _c = null;
        active = null;
      });
    }
    return _c!.stream;
  }

  void emit(double lat) => _c!.add(_pos(lat));
}

void main() {
  const mapa = LocationSettings(distanceFilter: 5);
  const sesion = LocationSettings(distanceFilter: 0);

  test('sacar una cancha y sumar otra cambia la firma', () {
    final a = _court('a', -34.5, -58.4);
    final antes = courtsGeoJson([a, _court('tests', -34.591, -58.449)]);
    final despues = courtsGeoJson([a, _court('elcano', -34.587, -58.462)]);
    expect(antes, isNot(despues));
    expect(courtsGeoJson([a]), courtsGeoJson([_court('a', -34.5, -58.4)]));
  });

  test('la sesión toma el GPS aunque el mapa ya lo tenga abierto', () async {
    final plugin = _FakePlugin();
    final hub = PositionHub(open: plugin.open);
    final enMapa = <double>[], enSesion = <double>[];
    final m = hub.stream(mapa).listen((p) => enMapa.add(p.latitude));
    await pumpEventQueue();
    expect(plugin.active, same(mapa));

    final s = hub
        .stream(sesion, background: true)
        .listen((p) => enSesion.add(p.latitude));
    await pumpEventQueue();
    expect(plugin.active, same(sesion));
    plugin.emit(1);
    await pumpEventQueue();
    expect(enMapa, [1]); // el mapa sigue recibiendo
    expect(enSesion, [1]);

    await s.cancel();
    await pumpEventQueue();
    expect(plugin.active, same(mapa));
    plugin.emit(2);
    await pumpEventQueue();
    expect(enMapa, [1, 2]);
    expect(enSesion, [1]);

    await m.cancel();
    await pumpEventQueue();
    expect(plugin.active, isNull);
  });

  test('con la sesión corriendo, abrir el mapa no le saca el GPS', () async {
    final plugin = _FakePlugin();
    final hub = PositionHub(open: plugin.open);
    hub.stream(sesion, background: true).listen((_) {});
    hub.stream(mapa).listen((_) {});
    await pumpEventQueue();
    expect(plugin.active, same(sesion));
  });

  group('permanencia de otra cancha', () {
    // tests y Elcano Park, a 1,3 km.
    const tests = {'courtId': 'tests', 'lat': -34.59103884, 'lng': -58.44933897};
    test('entrar a una lejana la reemplaza', () {
      expect(
          dwellIsElsewhere(tests, 'elcano', -34.58718982, -58.46236981,
              reach: 110),
          isTrue);
    });
    test('la misma cancha no se toca', () {
      expect(dwellIsElsewhere(tests, 'tests', -34.5, -58.4), isFalse);
    });
    test('una vecina solapada no la reemplaza', () {
      // ~150 m: los radios de 110 m se pisan.
      expect(
          dwellIsElsewhere(tests, 'vecina', -34.58969, -58.44933897,
              reach: 110),
          isFalse);
    });
  });
}
