import 'package:flutter_test/flutter_test.dart';
import 'package:triplesapp/data/courts.dart';

int m(int h, [int min = 0]) => h * 60 + min;

void main() {
  group('courtOpenAt', () {
    test('sin horario: null (no se le niega la detección)', () {
      expect(courtOpenAt(null, m(22), m(12)), isNull);
      expect(courtOpenAt(m(8), null, m(12)), isNull);
    });

    test('mismo día: abre incluido, cierra excluido', () {
      expect(courtOpenAt(m(8), m(22), m(7, 59)), isFalse);
      expect(courtOpenAt(m(8), m(22), m(8)), isTrue);
      expect(courtOpenAt(m(8), m(22), m(21, 59)), isTrue);
      expect(courtOpenAt(m(8), m(22), m(22)), isFalse);
    });

    test('cruza medianoche (18:00–02:00)', () {
      expect(courtOpenAt(m(18), m(2), m(17)), isFalse);
      expect(courtOpenAt(m(18), m(2), m(23)), isTrue);
      expect(courtOpenAt(m(18), m(2), m(1, 30)), isTrue);
      expect(courtOpenAt(m(18), m(2), m(2)), isFalse);
    });

    test('apertura == cierre es 24 h', () {
      expect(courtOpenAt(m(0), m(0), m(3)), isTrue);
      expect(courtOpenAt(m(7), m(7), m(6)), isTrue);
    });
  });
}
