import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/achievements.dart';
import 'package:triplesapp/widgets/session_reward_sheet.dart';

Widget _app({bool reduce = false, required int gained, required int total}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
            size: const Size(400, 800), disableAnimations: reduce),
        child: Scaffold(
          body: SessionRewardSheet(
            gained: gained,
            total: total,
            courtName: 'Parque Centenario',
            action: 'Listo',
          ),
        ),
      ),
    );

void main() {
  // Nivel 3 arranca en 240: pasar de 200 a 300 sube del 2 al 3.
  test('los números del caso cruzan un nivel', () {
    expect(levelForPoints(200), 2);
    expect(levelForPoints(300), 3);
  });

  testWidgets('cuenta desde cero y termina en lo ganado y el nivel nuevo',
      (t) async {
    await t.pumpWidget(_app(gained: 100, total: 300));
    expect(find.textContaining('+0'), findsOneWidget);
    expect(find.text('Nivel 2'), findsOneWidget);
    await t.pumpAndSettle();
    expect(find.textContaining('+100'), findsOneWidget);
    expect(find.text('¡Subiste al nivel 3!'), findsOneWidget);
    expect(find.text('Faltan 180 EXP'), findsOneWidget);
  });

  testWidgets('tocar saltea la cuenta', (t) async {
    await t.pumpWidget(_app(gained: 100, total: 300));
    await t.tap(find.text('Nivel 2'));
    await t.pump();
    expect(find.textContaining('+100'), findsOneWidget);
  });

  testWidgets('con "quitar animaciones" muestra directo el resultado',
      (t) async {
    await t.pumpWidget(_app(reduce: true, gained: 20, total: 300));
    expect(find.textContaining('+20'), findsOneWidget);
    expect(find.text('Nivel 3'), findsOneWidget);
  });
}
