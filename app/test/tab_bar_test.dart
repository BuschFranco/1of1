import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/widgets/app_tab_bar.dart';

void main() {
  Widget bar(AppTab active, AppTab previous) => MaterialApp(
        home: Scaffold(
          body: AppTabBar(active: active, previous: previous, onChange: (_) {}),
        ),
      );

  testWidgets('al aparecer no repite la animación de la pestaña anterior',
      (t) async {
    await t.pumpWidget(bar(AppTab.home, AppTab.list));
    await t.pump();
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('al cambiar de pestaña sí anima', (t) async {
    await t.pumpWidget(bar(AppTab.home, AppTab.home));
    await t.pumpWidget(bar(AppTab.list, AppTab.home));
    await t.pump();
    expect(t.hasRunningAnimations, isTrue);
    await t.pumpAndSettle();
  });
}
