import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:triplesapp/services/play_session_service.dart';
import 'package:triplesapp/widgets/app_tour.dart';
import 'package:triplesapp/widgets/permissions_modal.dart';

/// El primer ingreso (permisos → tour) no puede sacar al usuario de la app.
/// En MainShell, un "atrás" que nadie consume llama a SystemNavigator.pop, que
/// la minimiza: acá se cuenta cuántos llegan a la pantalla principal.

class _PlayWithHealth extends PlaySessionService {
  @override
  bool get healthEnabled => true;
  @override
  Future<void> setBackground(bool v) async {}
}

void _mock(String channel, Object? Function(MethodCall) reply) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            MethodChannel(channel), (c) async => reply(c));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late int backsAtHome;

  setUp(() {
    backsAtHome = 0;
    SharedPreferences.setMockInitialValues({});
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    // Todos los permisos concedidos.
    _mock('flutter.baseflow.com/geolocator',
        (c) => c.method == 'checkPermission' ? 3 : true);
    _mock('dexterous.com/flutter/local_notifications', (c) =>
        c.method == 'getNotificationAppLaunchDetails' ? null : true);
    _mock('oneofone/alarm_perm', (_) => true);
    _mock('dev.fluttercommunity.plus/battery', (_) => false);
  });

  Widget app(Widget body) => ChangeNotifierProvider<PlaySessionService>(
        create: (_) => _PlayWithHealth(),
        child: MaterialApp(
          home: PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              // Mismo orden que MainShell: primero el tour, después salir.
              if (!didPop && !closeAppTourOnBack()) backsAtHome++;
            },
            child: Scaffold(body: body),
          ),
        ),
      );

  testWidgets('el modal se cierra una sola vez aunque se refresque dos',
      (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(app(Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })));
    showDialog<void>(context: ctx, builder: (_) => const PermissionsModal());
    await tester.pump();
    // Volver de Health Connect dispara más de un refresco, separados por unos
    // ms: el segundo termina mientras el modal todavía se está yendo.
    for (var i = 0; i < 3; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(find.byType(PermissionsModal), findsNothing);
    expect(backsAtHome, 0, reason: 'el cierre de más minimiza la app');
  });

  testWidgets('atrás durante el tour cierra el tour, no la app',
      (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(app(
        Center(child: SizedBox(key: key, width: 80, height: 80))));
    var closed = false;
    runAppTour(key.currentContext!, [TourStep(key, 'Titulo', 'Texto')],
            id: 'test')
        .then((_) => closed = true);
    await tester.pumpAndSettle();
    expect(find.text('Titulo'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Titulo'), findsNothing);
    expect(closed, isTrue);
    expect(backsAtHome, 0);

    // Sin tour abierto, atrás vuelve a llegar a la pantalla principal.
    await tester.binding.handlePopRoute();
    expect(backsAtHome, 1);
  });
}
