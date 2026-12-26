import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:triplesapp/services/alarm_log.dart';

const _min = 60000;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a tiempo, tarde, pendiente, perdida y cancelada', () {
    AlarmOutcome o(int now, {int? f, int? c}) => AlarmLogEntry(
            id: 1, at: 0, exact: true, firedAt: f, cancelledAt: c)
        .outcome(now);
    expect(o(0, f: _min), AlarmOutcome.onTime);
    expect(o(0, f: 10 * _min), AlarmOutcome.late);
    expect(o(5 * _min), AlarmOutcome.pending);
    expect(o(31 * _min), AlarmOutcome.lost);
    expect(o(90 * _min, c: _min), AlarmOutcome.cancelled);
  });

  test('programar y disparar deja una sola entrada, cerrada', () async {
    await logAlarmScheduled(7, DateTime.now(), exact: false);
    await logAlarmFired(7);
    final log = await readAlarmLog();
    expect(log, hasLength(1));
    expect(log.single.exact, isFalse);
    expect(log.single.firedAt, isNotNull);
  });

  test('cancelar después de disparar no pisa el disparo', () async {
    await logAlarmScheduled(7, DateTime.now(), exact: true);
    await logAlarmFired(7);
    await logAlarmCancelled(7);
    expect((await readAlarmLog()).single.cancelledAt, isNull);
  });

  test('reprogramar cierra la anterior y no toca otras alarmas', () async {
    await logAlarmScheduled(1, DateTime.now(), exact: true);
    await logAlarmScheduled(2, DateTime.now(), exact: true);
    await logAlarmScheduled(1, DateTime.now(), exact: true);
    final log = await readAlarmLog();
    expect(log.map((e) => e.isOpen), [false, true, true]);
  });

  test('se recorta y un registro corrupto no rompe', () async {
    SharedPreferences.setMockInitialValues({kAlarmLogKey: '{roto'});
    for (var i = 0; i < 65; i++) {
      await logAlarmScheduled(i, DateTime.now(), exact: true);
    }
    final log = await readAlarmLog();
    expect(log, hasLength(60));
    expect(log.last.id, 64);
    expect(jsonEncode(log.last.toJson()), isNot(contains('lat')));
  });
}
