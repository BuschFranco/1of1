import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:triplesapp/data/badge_style.dart';
import 'package:triplesapp/data/cosmetics.dart';
import 'package:triplesapp/data/models.dart';
import 'package:triplesapp/services/session.dart';
import 'package:triplesapp/widgets/clan_badge.dart';
import 'package:triplesapp/widgets/clan_badge_editor.dart';

class _FakeSession extends Session {
  final saved = <String>[];

  @override
  Future<String?> setClanBadge({
    required String clan,
    required String color,
    required String textColor,
    required String font,
    String? frame,
    String? style,
  }) async {
    saved.add('$clan|$frame|$style');
    return null;
  }
}

Future<_FakeSession> _editor(WidgetTester t, {int level = 5}) async {
  t.view.physicalSize = const Size(720, 1520);
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  final session = _FakeSession();
  await t.pumpWidget(
    ChangeNotifierProvider<Session>.value(
      value: session,
      child: MaterialApp(
        home: ClanBadgeEditor(
          profile: const Profile(name: 'Mateo', clan: 'TRPL'),
          level: level,
        ),
      ),
    ),
  );
  return session;
}

void main() {
  setUp(() => debugSkipClanFonts = true);
  tearDown(() => debugSkipClanFonts = false);

  test('el diseño va y vuelve; lo raro cae al valor por defecto', () {
    const s = BadgeStyle(
      shape: 'escudo',
      pattern: 'rayas',
      color2: '1E3A8A',
      symbol: 'rayo',
      symbolBehind: true,
      symbolColor: 'EAB308',
      outline: '000000',
    );
    expect(BadgeStyle.parse(s.encode()).encode(), s.encode());
    // El backend solo acepta estos caracteres.
    expect(RegExp(r'^[A-Za-z0-9=;]{0,200}$').hasMatch(s.encode()), isTrue);
    expect(const BadgeStyle().encode(), '');
    expect(BadgeStyle.parse('forma=nueva;color2=zz;;x').encode(), '');
  });

  testWidgets('dibuja todas las formas, fondos y símbolos', (t) async {
    final looks = [
      for (final o in kBadgeShapes) BadgeStyle(shape: o.id),
      for (final o in kBadgePatterns) BadgeStyle(pattern: o.id),
      for (final o in kBadgeSymbols) ...[
        BadgeStyle(symbol: o.id, outline: '000000'),
        BadgeStyle(symbol: o.id, symbolBehind: true),
      ],
    ];
    await t.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          child: Wrap(
            children: [
              for (final s in looks)
                ClanBadge(
                  look: BadgeLook(text: 'WWWW', style: s, frame: 'oro'),
                  size: 38,
                ),
            ],
          ),
        ),
      ),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('lo bloqueado se prueba pero no se equipa', (t) async {
    final session = await _editor(t, level: 5);
    await t.tap(find.text('Forma'));
    await t.pump();
    await t.tap(find.text('Camiseta'));
    await t.pump();
    // Se ve en la vista previa…
    expect(
      t.widget<ClanBadge>(find.byType(ClanBadge).first).look.style.shape,
      'camiseta',
    );
    // …pero no se puede guardar.
    expect(find.text('Equipar insignia'), findsNothing);
    await t.tap(find.text('Se desbloquea en el nivel 10'));
    await t.pump();
    expect(session.saved, isEmpty);

    await t.tap(find.text('Quitar'));
    await t.pump();
    await t.tap(find.text('Escudo'));
    await t.pump();
    await t.tap(find.text('Equipar insignia'));
    await t.pump();
    expect(session.saved, ['TRPL|none|forma=escudo']);
  });

  testWidgets('deshacer vuelve un paso', (t) async {
    await _editor(t);
    String shape() =>
        t.widget<ClanBadge>(find.byType(ClanBadge).first).look.style.shape;
    await t.tap(find.text('Forma'));
    await t.pump();
    await t.tap(find.text('Escudo'));
    await t.pump();
    await t.tap(find.text('Círculo'));
    await t.pump();
    expect(shape(), 'circulo');
    await t.tap(find.byIcon(Icons.undo));
    await t.pump();
    expect(shape(), 'escudo');
  });

  testWidgets('avisa antes de salir sin guardar', (t) async {
    await _editor(t);
    await t.enterText(find.byType(TextField), 'nba');
    await t.pump();
    await t.tap(find.byIcon(Icons.arrow_back));
    await t.pumpAndSettle();
    expect(find.text('¿Salir sin guardar?'), findsOneWidget);
    await t.tap(find.text('Seguir editando'));
    await t.pumpAndSettle();
    expect(find.text('NBA'), findsWidgets);
  });
}
