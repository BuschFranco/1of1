import 'dart:async';
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

/// Código de amistad que llegó escaneando el QR de otro jugador y todavía no se
/// resolvió. La cámara del celu abre el link `…/amigo/<código>` y Android trae
/// la app al frente. Queda acá hasta que haya sesión y el mapa esté listo
/// (`MainShell` lo consume), así sirve igual con la app cerrada o sin login.
final ValueNotifier<String?> pendingFriendInvite = ValueNotifier(null);

StreamSubscription<Uri>? _sub;

/// Empieza a escuchar los links, incluido el que abrió la app.
void listenFriendInvites() {
  _sub ??= AppLinks().uriLinkStream.listen((uri) {
    final token = friendInviteToken(uri);
    if (token != null) pendingFriendInvite.value = token;
  }, onError: (_) {});
}

/// El código dentro del link, o null si no es un link de amistad.
String? friendInviteToken(Uri uri) {
  final s = uri.pathSegments;
  if (s.length != 2 || s[0] != 'amigo' || s[1].isEmpty) return null;
  return s[1];
}
