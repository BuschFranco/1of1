import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/models.dart';

void main() {
  test('premio del organizador: se nombra y viaja solo con su detalle', () {
    const r = PickupReward(type: 'organizador', detail: 'Trofeo');
    expect(r.label, 'Premio del organizador: Trofeo');
    expect(r.toApiJson(), {'type': 'organizador', 'detail': 'Trofeo'});
  });

  test('los demás tipos muestran qué son', () {
    expect(const PickupReward(type: 'indumentaria', detail: 'Remera').label,
        'Remera');
  });
}
