import '../services/play_session_service.dart' show PlaySession;

const _kMonthNames = [
  'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', //
  'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre',
];

/// Período que muestran las estadísticas del perfil: un mes de calendario o
/// todo el historial. Una sesión pertenece al mes en que TERMINÓ, el mismo
/// criterio que usan los puntos y el ranking.
class StatsPeriod {
  /// Primer día del mes, o null para el total.
  final DateTime? month;

  const StatsPeriod.total() : month = null;
  StatsPeriod.monthOf(DateTime d) : month = DateTime(d.year, d.month);

  bool get isTotal => month == null;

  /// Fin exclusivo del mes (null en el total).
  DateTime? get end =>
      month == null ? null : DateTime(month!.year, month!.month + 1);

  /// Mes anterior (null en el total).
  StatsPeriod? get previous => month == null
      ? null
      : StatsPeriod.monthOf(DateTime(month!.year, month!.month - 1));

  bool isCurrentMonth([DateTime? now]) =>
      !isTotal && this == StatsPeriod.monthOf(now ?? DateTime.now());

  /// "Diciembre", "Diciembre 2025" (si no es de este año) o "Total".
  String label([DateTime? now]) {
    final m = month;
    if (m == null) return 'Total';
    final name = _kMonthNames[m.month - 1];
    return m.year == (now ?? DateTime.now()).year ? name : '$name ${m.year}';
  }

  /// Sesiones del período, en el mismo orden en que vienen.
  List<PlaySession> filter(List<PlaySession> log) {
    final from = month;
    if (from == null) return log;
    final a = from.millisecondsSinceEpoch, b = end!.millisecondsSinceEpoch;
    return [
      for (final s in log)
        if (s.endedAtMillis >= a && s.endedAtMillis < b) s,
    ];
  }

  /// Opciones del selector: el mes actual (siempre, aunque esté vacío), el
  /// total y los meses anteriores CON sesiones, del más nuevo al más viejo.
  static List<StatsPeriod> optionsFor(List<PlaySession> log, {DateTime? now}) {
    final current = StatsPeriod.monthOf(now ?? DateTime.now());
    final past = <DateTime>{
      for (final s in log)
        if (s.endedAtMillis > 0)
          StatsPeriod.monthOf(
                  DateTime.fromMillisecondsSinceEpoch(s.endedAtMillis))
              .month!,
    }.where((m) => m.isBefore(current.month!)).toList()
      ..sort((a, b) => b.compareTo(a));
    return [
      current,
      const StatsPeriod.total(),
      for (final m in past) StatsPeriod.monthOf(m),
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is StatsPeriod && other.month == month;

  @override
  int get hashCode => month.hashCode;
}
