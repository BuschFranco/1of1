import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/services/notifications_service.dart';

/// Al llegar a una cancha tiene que haber UNA notificación, no dos.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final onScreen = <int, String>{}; // id → título, como la bandeja
  final n = NotificationsService.instance;

  setUpAll(() async {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final a = call.arguments;
      switch (call.method) {
        case 'show':
          onScreen[(a as Map)['id'] as int] = a['title'] as String;
          return null;
        case 'cancel':
          onScreen.remove((a as Map)['id']);
          return null;
        case 'getActiveNotifications':
          return [
            for (final e in onScreen.entries) {'id': e.key, 'title': e.value}
          ];
        case 'getNotificationAppLaunchDetails':
          return null;
        default:
          return true;
      }
    });
    await n.init();
  });
  setUp(() async {
    await n.cancelSession();
    onScreen.clear();
  });

  test('llegar deja solo el aviso de llegada, sin esperar entre llamadas',
      () async {
    // Igual que _beginDwell: una atrás de la otra, sin await.
    final a = n.showArrivalAlert('Chacarita', 6);
    final b = n.showDwellCountdown('Chacarita', 360);
    await Future.wait([a, b]);
    expect(onScreen.values, ['Llegaste a Chacarita']);
  });

  test('si el aviso ya no está, vuelve la silenciosa con los botones',
      () async {
    await n.showArrivalAlert('Chacarita', 6);
    await n.cancelSession(); // abrir la app limpia la bandeja
    await n.showDwellCountdown('Chacarita', 200);
    expect(onScreen.values, ['Estás en Chacarita']);
  });

  test('al arrancar la sesión queda solo la de juego', () async {
    await n.showArrivalAlert('Chacarita', 6);
    await n.showPlaying('Chacarita', DateTime.now());
    expect(onScreen, hasLength(1));
    expect(onScreen.values.single, isNot(contains('Llegaste')));
  });
}
