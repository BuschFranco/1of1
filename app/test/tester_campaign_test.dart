import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:triplesapp/data/achievements.dart';
import 'package:triplesapp/services/tester_campaign.dart';

void main() {
  const uk = 'a@b.com';
  final inicio = DateTime(2026, 12, 28, 23, 30);
  DateTime dia(int n) => DateTime(2026, 12, 27 + n, 19);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('apagada en el servidor: no cuenta ni avisa', () async {
    expect(await syncTester(uk, active: false, now: inicio), isFalse);
    final p = await SharedPreferences.getInstance();
    expect(await maybeShowTesterReminder(p, uk, dia(2)), isFalse);
  });

  test('cuenta 14 días, avisa en cada uno y recién después da el título',
      () async {
    expect(await syncTester(uk, active: true, now: inicio), isFalse);
    final p = await SharedPreferences.getInstance();
    expect(testerDay(inicio, dia(2)), 2);
    for (var d = 1; d <= kTesterDays; d++) {
      expect(await maybeShowTesterReminder(p, uk, dia(d)), isTrue);
      expect(p.getInt('tester_last::$uk'), d);
      expect(await syncTester(uk, active: true, now: dia(d)), isFalse);
    }
    expect(await maybeShowTesterReminder(p, uk, dia(15)), isFalse);
    expect(await syncTester(uk, active: true, now: dia(15)), isTrue);
    // Sin red (null) o ya apagada, el que cumplió no pierde el título.
    expect(await syncTester(uk, now: dia(20)), isTrue);
    expect(await syncTester(uk, active: false, now: dia(20)), isTrue);
  });

  test('"No recordarme más" y el apagado lo cortan; otra cuenta no hereda',
      () async {
    await syncTester(uk, active: true, now: inicio);
    final p = await SharedPreferences.getInstance();
    expect(await maybeShowTesterReminder(p, 'otro@b.com', dia(2)), isFalse);
    await syncTester(uk, active: false, now: dia(2));
    expect(await maybeShowTesterReminder(p, uk, dia(2)), isFalse);
    await syncTester(uk, active: true, now: dia(3));
    expect(await maybeShowTesterReminder(p, uk, dia(3)), isTrue);
    await muteTesterReminder(uk);
    expect(await maybeShowTesterReminder(p, uk, dia(4)), isFalse);
  });

  test('el título es exclusivo: solo lo ve quien lo ganó', () {
    final t = titleByName('Tester fundador')!;
    expect(visibleTitles(const {}), isNot(contains(t)));
    expect(visibleTitles(const {kTesterBadge}), contains(t));
    expect(visibleTitles(const {}).length, kTitles.length - 1);
  });
}
