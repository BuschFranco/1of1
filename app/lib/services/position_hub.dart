import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// Reparte UN solo stream de GPS entre el mapa y la sesión de juego.
///
/// Existe porque geolocator guarda un único stream por isolate: si ya hay uno
/// abierto, `getPositionStream` devuelve ESE e ignora los settings nuevos. El
/// mapa abría el suyo primero (sin servicio en primer plano) y el de la sesión
/// caía sobre ese mismo, así que el foreground service no arrancaba nunca: al
/// minimizar se cortaba el GPS y el sistema mataba el proceso en plena sesión.
/// Ver docs/deteccion-partidos.md §8.7.
///
/// Por eso nadie más en la app debe llamar a `Geolocator.getPositionStream`.
class PositionHub {
  PositionHub({Stream<Position> Function(LocationSettings)? open})
      : _open = open ?? _plugin;

  static final PositionHub instance = PositionHub();

  static Stream<Position> _plugin(LocationSettings s) =>
      Geolocator.getPositionStream(locationSettings: s);

  final Stream<Position> Function(LocationSettings) _open;
  final List<_Client> _clients = [];
  StreamSubscription<Position>? _sub;
  _Client? _owner; // el cliente cuyos settings están en uso

  // Los cambios van en fila: el plugin solo acepta settings nuevos si el stream
  // anterior ya se cerró.
  Future<void> _queue = Future.value();

  /// Stream de posiciones con estos [settings]. Con [background] manda sobre
  /// los demás: mientras alguien lo escuche, el GPS corre con SU configuración
  /// (la del foreground service) y todos reciben esos mismos fixes.
  Stream<Position> stream(LocationSettings settings,
      {bool background = false}) {
    late final _Client client;
    final ctrl = StreamController<Position>(
      onListen: () {
        _clients.add(client);
        _sync();
      },
      onCancel: () {
        _clients.remove(client);
        _sync();
      },
    );
    client = _Client(settings, background, ctrl);
    return ctrl.stream;
  }

  void _sync() {
    _queue = _queue.then((_) => _apply()).catchError((Object e) {
      debugPrint('PositionHub: $e');
    });
  }

  Future<void> _apply() async {
    final want = _clients.where((c) => c.background).firstOrNull ??
        _clients.firstOrNull;
    if (identical(want, _owner)) return;
    final old = _sub;
    _sub = null;
    _owner = null;
    await old?.cancel();
    if (want == null) return;
    _owner = want;
    _sub = _open(want.settings).listen(
      (p) {
        for (final c in [..._clients]) {
          c.ctrl.add(p);
        }
      },
      onError: (Object e, StackTrace s) {
        for (final c in [..._clients]) {
          c.ctrl.addError(e, s);
        }
      },
    );
  }
}

class _Client {
  _Client(this.settings, this.background, this.ctrl);
  final LocationSettings settings;
  final bool background;
  final StreamController<Position> ctrl;
}
