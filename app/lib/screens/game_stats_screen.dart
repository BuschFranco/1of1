import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:provider/provider.dart';
import '../data/stats_period.dart';
import '../services/play_session_service.dart';
import '../theme/app_theme.dart';
import '../widgets/form_style.dart';
import '../widgets/pill_bar.dart';
import '../widgets/pressable_widget.dart';

/// Pantalla desarrollada de estadísticas de juego (las que el usuario carga en
/// la encuesta post-partido). Se abre al tocar "Estadísticas de juego"
/// del perfil. Filtros de tiempo + gráficos de evolución para dar seguimiento y
/// persuadir a cargar la puntuación de cada partido.
enum _StatPeriod { week, month, season, total, custom }

// Colores del desglose (consistentes con el perfil).
const _c3 = Color(0xFF3B82F6); // puntos de 3, azul
const _c2 = Color(0xFFA855F7); // puntos de 2, violeta
const _cTl = Color(0xFFEAB308); // puntos de 1, dorado

class GameStatsScreen extends StatefulWidget {
  /// Período elegido en el perfil: la pantalla abre mostrando lo mismo.
  final StatsPeriod initial;
  const GameStatsScreen({super.key, required this.initial});

  @override
  State<GameStatsScreen> createState() => _GameStatsScreenState();
}

class _GameStatsScreenState extends State<GameStatsScreen> {
  // Orden de páginas swipeables (mismo criterio que el ranking del perfil).
  static const _order = <_StatPeriod>[
    _StatPeriod.week,
    _StatPeriod.month,
    _StatPeriod.season,
    _StatPeriod.total,
    _StatPeriod.custom,
  ];

  late final PageController _pageCtrl;
  late int _page;
  DateTime? _customFrom;
  DateTime? _customTo;

  _StatPeriod get _period => _order[_page];

  @override
  void initState() {
    super.initState();
    final p = widget.initial;
    if (p.isTotal) {
      _page = _order.indexOf(_StatPeriod.total);
    } else if (p.isCurrentMonth()) {
      _page = _order.indexOf(_StatPeriod.month);
    } else {
      // Un mes anterior no tiene píldora propia: entra como rango.
      _customFrom = p.month;
      _customTo = p.end;
      _page = _order.indexOf(_StatPeriod.custom);
    }
    _pageCtrl = PageController(initialPage: _page);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  void _select(_StatPeriod p) {
    final target = _order.indexOf(p);
    if (target < 0) return;
    _pageCtrl.animateToPage(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOut,
    );
  }

  // ── Filtro por período ──────────────────────────────────────────────────

  DateTime _cutoff(_StatPeriod period) {
    final now = DateTime.now();
    switch (period) {
      case _StatPeriod.week:
        final monday = now.subtract(Duration(days: now.weekday - 1));
        return DateTime(monday.year, monday.month, monday.day);
      case _StatPeriod.month:
        return DateTime(now.year, now.month, 1);
      case _StatPeriod.season:
        // Temporada = semestre de calendario (fuente única en el service).
        return PlaySessionService.seasonStart(now);
      case _StatPeriod.total:
        return DateTime.fromMillisecondsSinceEpoch(0);
      case _StatPeriod.custom:
        return _customFrom ?? DateTime(now.year, now.month, 1);
    }
  }

  DateTime? _end(_StatPeriod period) =>
      period == _StatPeriod.custom ? _customTo : null;

  /// Partidos con puntuación cargada dentro del período, en orden cronológico
  /// (viejo → nuevo). `ps.log` viene más reciente primero, así que se invierte.
  List<PlaySession> _matches(PlaySessionService ps, _StatPeriod period) {
    final startMs = _cutoff(period).millisecondsSinceEpoch;
    final endMs = _end(period)?.millisecondsSinceEpoch;
    return ps.log
        .where((s) =>
            s.userPoints != null &&
            s.endedAtMillis >= startMs &&
            (endMs == null || s.endedAtMillis < endMs))
        .toList()
        .reversed
        .toList();
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: now,
      initialDateRange: _customFrom != null && _customTo != null
          ? DateTimeRange(start: _customFrom!, end: _customTo!)
          : DateTimeRange(start: DateTime(now.year, now.month, 1), end: now),
      locale: const Locale('es', 'AR'),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: ColorScheme.dark(
            primary: AppColors.accent,
            onPrimary: AppColors.onAccent,
            surface: AppColors.bgElev,
            onSurface: AppColors.ink,
          ),
          dialogTheme: DialogThemeData(backgroundColor: AppColors.bgElev),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() {
        _customFrom = picked.start;
        // Fin inclusivo: sumamos un día para que el rango sea [from, to+1día).
        _customTo = DateTime(
            picked.end.year, picked.end.month, picked.end.day + 1);
      });
      _select(_StatPeriod.custom);
    }
  }

  String get _customLabel {
    if (_customFrom == null || _customTo == null) return 'Elegir fechas';
    String d(DateTime x) => '${x.day}/${x.month}';
    // _customTo es exclusivo (+1 día); mostramos el último día real.
    final last = _customTo!.subtract(const Duration(days: 1));
    return '${d(_customFrom!)} - ${d(last)}';
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final ps = context.watch<PlaySessionService>();

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            // Header con back.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
              child: Row(
                children: [
                  _iconBtn(
                      Icons.arrow_back, 'Volver', () => Navigator.pop(context)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: displayTitle('Estadísticas de juego', size: 32),
                    ),
                  ),
                ],
              ),
            ),
            _filters(),
            const SizedBox(height: 8),
            // Páginas swipeables: una por período, sincronizadas con las píldoras.
            Expanded(
              child: PageView.builder(
                controller: _pageCtrl,
                itemCount: _order.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) => _periodPage(ps, _order[i]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _periodPage(PlaySessionService ps, _StatPeriod period) {
    if (period == _StatPeriod.custom && (_customFrom == null || _customTo == null)) {
      return _pickPrompt();
    }
    final matches = _matches(ps, period);
    if (matches.isEmpty) return _empty(period);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
      children: [
        _summaryCard(matches),
        _evolutionCard(matches),
        _breakdownCard(matches),
        _shotsCard(matches),
      ],
    );
  }

  Widget _iconBtn(IconData icon, String label, VoidCallback onTap) {
    return Semantics(
      button: true,
      label: label,
      child: PressableWidget(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.white(0.08),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: AppColors.ink, size: 20),
        ),
      ),
    );
  }

  Widget _filters() {
    PillItem pill(String label, _StatPeriod p) =>
        (label: label, active: _period == p, onTap: () => _select(p));
    return PillBar(items: [
      pill('Semana', _StatPeriod.week),
      pill('Mes', _StatPeriod.month),
      pill('Temporada', _StatPeriod.season),
      pill('Total', _StatPeriod.total),
      (
        label: _customLabel,
        active: _period == _StatPeriod.custom,
        onTap: _pickCustomRange,
      ),
    ]);
  }

  // ── Resumen ───────────────────────────────────────────────────

  Widget _summaryCard(List<PlaySession> matches) {
    final total = matches.fold(0, (s, m) => s + (m.userPoints ?? 0));
    // Una entrada puede valer por varios partidos: el conteo y el promedio van
    // sobre los partidos REALES, no sobre las entradas del historial. Los
    // entrenamientos quedan AFUERA del denominador: no anotan puntos, así que
    // contarlos hundía el promedio de cualquier sesión mixta.
    final count = matches.fold(0, (s, m) => s + m.gamesPlayed);
    final avg = count > 0 ? total / count : 0.0;
    // Sobre el período elegido, no sobre todo el historial. Con menos de 3
    // partidos no se muestra: 1 de 1 daría "100%", que es ruido y no un logro.
    final rated = matches.fold(0, (s, m) => s + m.ratedGames);
    final wins = matches.fold(0, (s, m) => s + m.winsCount);
    final winRate = rated >= PlaySessionService.winRateMinGames
        ? (wins / rated * 100).round()
        : null;
    // "Mejor partido": con los puntos cargados uno por uno sale del mejor
    // partido individual; si solo se cargó el total de la sesión, es lo único
    // que se sabe.
    final best = matches.fold(0, (m, s) {
      final v = s.hasGamePoints
          ? s.gamePoints!.fold(0, (a, b) => b > a ? b : a)
          : (s.userPoints ?? 0);
      return v > m ? v : m;
    });
    final madeShots = matches.fold(
        0,
        (s, m) =>
            s +
            (m.userPts3 ?? 0) +
            (m.userPts2 ?? 0) +
            (m.userPts1 ?? 0));
    final perShot = madeShots > 0 ? total / madeShots : 0.0;

    final cells = <Widget>[
      _statCell('Puntos totales', '$total'),
      _statCell('Prom. por partido', avg.toStringAsFixed(1)),
      _statCell('Mejor partido', '$best'),
      _statCell('Partidos', '$count'),
      if (winRate != null)
        _statCell('Efectividad', '$winRate%'),
      if (perShot > 0)
        _statCell('Puntos por tiro', perShot.toStringAsFixed(1)),
    ];

    return Column(
      children: [
        for (var i = 0; i < cells.length; i += 2) ...[
          if (i > 0) hairline(opacity: 0.1),
          Row(children: [
            Expanded(child: cells[i]),
            const SizedBox(width: 16),
            Expanded(
                child: i + 1 < cells.length ? cells[i + 1] : const SizedBox()),
          ]),
        ],
      ],
    );
  }

  Widget _statCell(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.grotesk(size: 14, color: AppColors.white(0.7))),
          const SizedBox(height: 4),
          Text(value, style: AppText.display(size: 30, height: 1.15)),
        ],
      ),
    );
  }

  // ── Evolución de puntos ──────────────────────────────────────────────────

  /// Puntos partido por partido para el gráfico. Una sesión con los puntos
  /// cargados uno por uno se expande en varios puntos; si solo se cargó el total
  /// aporta uno solo, que es lo único que se sabe de ella.
  static List<int> _pointSeries(List<PlaySession> matches) => [
        for (final m in matches)
          if (m.hasGamePoints) ...m.gamePoints! else (m.userPoints ?? 0),
      ];

  Widget _evolutionCard(List<PlaySession> matches) {
    final series = _pointSeries(matches);
    final spots = <FlSpot>[];
    for (var i = 0; i < series.length; i++) {
      spots.add(FlSpot(i.toDouble(), series[i].toDouble()));
    }
    final maxY = spots.fold<double>(
        0, (m, s) => s.y > m ? s.y : m);
    final topY = (maxY <= 0 ? 10 : maxY * 1.2).ceilToDouble();

    return _card(
      header: 'Evolución de tus puntos',
      subtitle: 'Puntos anotados en cada partido',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 18, 0, 0),
        child: SizedBox(
          height: 180,
          child: LineChart(
            LineChartData(
              minY: 0,
              maxY: topY,
              minX: 0,
              maxX: (series.length - 1).clamp(0, double.infinity).toDouble(),
              gridData: FlGridData(
                show: true,
                drawVerticalLine: false,
                horizontalInterval: (topY / 4).clamp(1, double.infinity),
                getDrawingHorizontalLine: (_) =>
                    FlLine(color: AppColors.white(0.06), strokeWidth: 1),
              ),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false)),
                rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false)),
                bottomTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false)),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 30,
                    interval: (topY / 4).clamp(1, double.infinity),
                    getTitlesWidget: (v, meta) => Text(
                      v.toInt().toString(),
                      style: AppText.grotesk(
                          size: 13, color: AppColors.white(0.65)),
                    ),
                  ),
                ),
              ),
              borderData: FlBorderData(show: false),
              lineTouchData: const LineTouchData(enabled: false),
              lineBarsData: [
                LineChartBarData(
                  spots: spots,
                  isCurved: true,
                  curveSmoothness: 0.25,
                  color: AppColors.accent,
                  barWidth: 3,
                  dotData: FlDotData(
                    show: series.length <= 20,
                    getDotPainter: (spot, percent, bar, index) =>
                        FlDotCirclePainter(
                            radius: 3,
                            color: AppColors.accent,
                            strokeWidth: 0),
                  ),
                  belowBarData: BarAreaData(
                    show: true,
                    color: AppColors.accent.withAlpha(28),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── De dónde vienen los puntos (barra apilada) ────────────────────────────

  Widget _breakdownCard(List<PlaySession> matches) {
    final t3 = matches.fold(0, (s, m) => s + (m.userPts3 ?? 0));
    final t2 = matches.fold(0, (s, m) => s + (m.userPts2 ?? 0));
    final tl = matches.fold(0, (s, m) => s + (m.userPts1 ?? 0));
    final pts3 = t3 * 3;
    final pts2 = t2 * 2;
    final ptsTl = tl;
    final total = pts3 + pts2 + ptsTl;
    if (total <= 0) return const SizedBox.shrink();
    int pct(int v) => (v / total * 100).round();

    Widget seg(int v, Color c) =>
        v > 0 ? Expanded(flex: v, child: Container(color: c)) : const SizedBox();
    Widget legend(Color c, String label, int v) {
      if (v <= 0) return const SizedBox.shrink();
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text('$label ${pct(v)}%',
              style: AppText.grotesk(
                  size: 13,
                  weight: FontWeight.w600,
                  color: AppColors.white(0.65))),
        ],
      );
    }

    return _card(
      header: 'De dónde vienen tus puntos',
      subtitle: 'Reparto de tu puntaje en el período',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 14, 0, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: SizedBox(
                height: 14,
                child: Row(
                    children: [seg(pts3, _c3), seg(pts2, _c2), seg(ptsTl, _cTl)]),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                legend(_c3, 'De 3', pts3),
                legend(_c2, 'De 2', pts2),
                legend(_cTl, 'De 1', ptsTl),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Puntos de 3 / de 2 / de 1 por partido ─────────────────────────────────────

  Widget _shotsCard(List<PlaySession> matches) {
    // Últimos partidos (hasta 10) para que las barras se lean bien.
    final shown = matches.length > 10
        ? matches.sublist(matches.length - 10)
        : matches;
    final anyBreakdown = shown.any((m) =>
        (m.userPts3 ?? 0) > 0 ||
        (m.userPts2 ?? 0) > 0 ||
        (m.userPts1 ?? 0) > 0);
    if (!anyBreakdown) return const SizedBox.shrink();

    double maxV = 0;
    for (final m in shown) {
      for (final v in [
        (m.userPts3 ?? 0),
        (m.userPts2 ?? 0),
        (m.userPts1 ?? 0)
      ]) {
        if (v > maxV) maxV = v.toDouble();
      }
    }
    final topY = (maxV <= 0 ? 4 : maxV + 1).ceilToDouble();

    BarChartRodData rod(int v, Color c) => BarChartRodData(
          toY: v.toDouble(),
          color: c,
          width: 5,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
        );

    final groups = <BarChartGroupData>[];
    for (var i = 0; i < shown.length; i++) {
      final m = shown[i];
      groups.add(BarChartGroupData(
        x: i,
        barsSpace: 2,
        barRods: [
          rod(m.userPts3 ?? 0, _c3),
          rod(m.userPts2 ?? 0, _c2),
          rod(m.userPts1 ?? 0, _cTl),
        ],
      ));
    }

    Widget legend(Color c, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
            const SizedBox(width: 5),
            Text(label,
                style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w600,
                    color: AppColors.white(0.65))),
          ],
        );

    // Cada barra es una SESIÓN, no un partido: el desglose por valor de tiro se carga
    // una vez por sesión, así que no hay forma de repartirlo entre los partidos
    // de una sesión múltiple.
    return _card(
      header: 'Puntos de 3, de 2 y de 1',
      subtitle: matches.length > 10
          ? 'Tus últimas 10 sesiones de juego'
          : 'Por sesión en el período',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 16, 0, 0),
        child: Column(
          children: [
            SizedBox(
              height: 160,
              child: BarChart(
                BarChartData(
                  maxY: topY,
                  barGroups: groups,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: (topY / 4).clamp(1, double.infinity),
                    getDrawingHorizontalLine: (_) =>
                        FlLine(color: AppColors.white(0.06), strokeWidth: 1),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    bottomTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        interval: (topY / 4).clamp(1, double.infinity),
                        getTitlesWidget: (v, meta) => Text(
                          v.toInt().toString(),
                          style: AppText.grotesk(
                              size: 13, color: AppColors.white(0.65)),
                        ),
                      ),
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  barTouchData: BarTouchData(enabled: false),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                legend(_c3, 'Puntos de 3'),
                legend(_c2, 'Puntos de 2'),
                legend(_cTl, 'Puntos de 1'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Helpers de layout ──────────────────────────────────────────────────

  /// Sección con título y bajada, separada de la anterior por aire.
  Widget _card({required Widget child, required String header, String? subtitle}) {
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(header,
              style: AppText.archivo(size: 17, weight: FontWeight.w800)),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(subtitle,
                style:
                    AppText.grotesk(size: 14, color: AppColors.white(0.7))),
          ],
          child,
        ],
      ),
    );
  }

  Widget _empty(_StatPeriod period) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.query_stats,
                size: 46, color: AppColors.white(0.5)),
            const SizedBox(height: 16),
            Text('Todavía no hay datos',
                textAlign: TextAlign.center,
                style: AppText.archivo(size: 17, weight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(
              period == _StatPeriod.total
                  ? 'Cargá tu puntuación al terminar una sesión y acá vas a ver tu evolución, de dónde vienen tus puntos y mucho más.'
                  : 'No cargaste puntuaciones en este período. Probá con otro filtro o cargá la puntuación en tu próxima sesión.',
              textAlign: TextAlign.center,
              style: AppText.grotesk(
                  size: 15, color: AppColors.white(0.7), height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  /// Página del filtro "Rango" cuando todavía no se eligió un rango.
  Widget _pickPrompt() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.date_range,
                size: 46, color: AppColors.white(0.5)),
            const SizedBox(height: 16),
            Text('Elegí un rango de fechas',
                textAlign: TextAlign.center,
                style: AppText.archivo(size: 17, weight: FontWeight.w800)),
            const SizedBox(height: 14),
            Pill(
                label: 'Elegir fechas', active: true, onTap: _pickCustomRange),
          ],
        ),
      ),
    );
  }
}
