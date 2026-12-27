import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/courts.dart';
import '../services/location_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_chip.dart';
import '../widgets/court_credit.dart';
import '../widgets/court_lines.dart';
import '../widgets/court_photo_flight.dart';
import '../widgets/form_style.dart';
import '../widgets/pressable_widget.dart';
import '../widgets/rating_badge.dart';
import '../widgets/reveal_on_scroll.dart';
import '../widgets/status_dot.dart';

class ListScreen extends StatefulWidget {
  final List<Court> courts;
  final ValueChanged<String>? onSelectCourt;

  /// Dirección por la que entra la pestaña (+1 desde la derecha, -1 desde la
  /// izquierda — el mismo `_slideDir` del shell): las cards entran deslizando
  /// desde el lado contrario a la pestaña de la que venís.
  final int enterDir;

  const ListScreen({
    super.key,
    required this.courts,
    this.onSelectCourt,
    this.enterDir = 1,
  });

  @override
  State<ListScreen> createState() => _ListScreenState();
}

class _ListScreenState extends State<ListScreen> {
  String _sort = 'near';

  // La animación de entrada corre UNA sola vez por visita a la pestaña: al
  // cambiar el filtro/orden se apaga (re-animar el reorden dejaba cards a
  // mitad de camino).
  bool _introPlayed = false;

  Offset get _revealBegin => Offset(widget.enterDir * 0.15, 0);

  /// Distancia real en metros al usuario si hay posición; si no, cae al texto
  /// de Notion parseado (legado) para no romper el orden "cerca".
  double _distMeters(Court c) {
    final m = metersTo(context.read<LocationService>().last, c.lat, c.lng);
    if (m != null) return m;
    final parsed = double.tryParse(c.dist.replaceAll(RegExp(r'[^0-9.]'), ''));
    return parsed != null ? parsed * 1000 : 1e12;
  }

  List<Court> get _sortedCourts {
    final list = [...widget.courts];
    switch (_sort) {
      case 'rate':
        list.sort((a, b) => b.rating.compareTo(a.rating));
      case 'busy':
        list.sort((a, b) => b.players.compareTo(a.players));
      case 'near':
        list.sort((a, b) => _distMeters(a).compareTo(_distMeters(b)));
      case 'new':
        break; // orden original (más nuevas primero según Notion)
    }
    return list;
  }

  /// Cuántas filas entran animadas: las que se ven al abrir. Las de más abajo
  /// aparecen directo, sin perseguir al scroll.
  static const int _introRows = 6;

  String _summary(int n) {
    final canchas = n == 1 ? '1 cancha' : '$n canchas';
    return switch (_sort) {
      'rate' => '$canchas, las mejor puntuadas primero',
      'busy' => '$canchas, donde más se juega primero',
      'new' => '$canchas, las últimas que se sumaron primero',
      _ => '$canchas, de la más cercana a la más lejana',
    };
  }

  @override
  Widget build(BuildContext context) {
    // Reconstruye (y re-ordena "cerca") cuando cambia la posición del usuario.
    context.watch<LocationService>();
    final courts = _sortedCourts;
    return Container(
      color: AppColors.lilac,
      child: Stack(
        children: [
          ListView.builder(
            padding: const EdgeInsets.only(bottom: 160),
            itemCount: courts.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return _header(courts.length);
              final i = index - 1;
              final court = courts[i];
              void open() => widget.onSelectCourt?.call(court.id);
              // La primera es la respuesta a "¿dónde juego?": va grande. El resto,
              // en filas, para poder compararlas de un vistazo.
              final item = i == 0
                  ? _FeaturedCourt(court: court, onTap: open)
                  : _CourtRow(court: court, onTap: open);
              if (_introPlayed || i >= _introRows) {
                return KeyedSubtree(key: ValueKey(court.id), child: item);
              }
              return RevealOnScroll(
                key: ValueKey(court.id),
                begin: _revealBegin,
                child: item,
              );
            },
          ),
          // Franja de la hora: al bajar, las canchas no se pisan con ella.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.of(context).viewPadding.top,
            child: const ColoredBox(color: AppColors.lilac),
          ),
        ],
      ),
    );
  }

  Widget _header(int count) {
    return Stack(
      children: [
        // Media cancha saliendo por la esquina, como en la web.
        Positioned(
          right: -210,
          top: -34,
          width: 460,
          height: 246,
          child: CustomPaint(
            painter: CourtLinesPainter(color: AppColors.white(0.07)),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 60, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  displayTitle('Canchas', size: 52),
                  const SizedBox(height: 4),
                  Text(
                    _summary(count),
                    style: AppText.grotesk(
                      size: 15,
                      color: AppColors.white(0.7),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: [
                  for (final c in const [
                    ('near', 'Más cerca'),
                    ('rate', 'Mejor rating'),
                    ('busy', 'Más activas'),
                    ('new', 'Nuevas'),
                  ]) ...[
                    AppChip(
                      label: c.$2,
                      active: _sort == c.$1,
                      onTap: () => setState(() {
                        _sort = c.$1;
                        // El reorden no se re-anima (dejaba cards trabadas).
                        _introPlayed = true;
                      }),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ],
    );
  }
}

/// Distancia REAL al usuario (fallback: el texto cargado) y barrio.
String _where(BuildContext context, Court court) {
  final m = metersTo(
    context.watch<LocationService>().last,
    court.lat,
    court.lng,
  );
  return dotJoin([m != null ? formatDist(m) : court.dist, court.area]);
}

/// La primera de la lista: foto a todo el ancho con el corte en diagonal.
class _FeaturedCourt extends StatelessWidget {
  final Court court;
  final VoidCallback onTap;

  const _FeaturedCourt({required this.court, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return PressableWidget(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 26),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                SizedBox(
                  height: 230,
                  width: double.infinity,
                  child: CourtPhoto(
                    tag: 'list:${court.id}',
                    url: court.img,
                    slant: const SlantClipper(bottom: 30),
                  ),
                ),
                Positioned(
                  top: 14,
                  left: 20,
                  child: StatusDot(status: court.status, onPhoto: true),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          court.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.display(size: 30, height: 1.15),
                        ),
                      ),
                      if (court.reviews > 0) ...[
                        const SizedBox(width: 12),
                        Padding(
                          padding: const EdgeInsets.only(top: 9),
                          child: RatingBadge(value: court.rating, size: 15),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _where(context, court),
                    style: AppText.grotesk(size: 15, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    dotJoin([court.type, court.surface, ...court.badges]),
                    maxLines: 2,
                    style: AppText.grotesk(
                      size: 14,
                      color: AppColors.white(0.65),
                      height: 1.35,
                    ),
                  ),
                  if (court.players > 0) ...[
                    const SizedBox(height: 4),
                    _PlayingNow(court.players),
                  ],
                  const SizedBox(height: 6),
                  CourtCredit(court: court),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fila de la lista: foto pegada al borde, cortada en diagonal, y los datos que
/// deciden (cuán lejos, si está abierta, cómo es el piso) al lado.
class _CourtRow extends StatelessWidget {
  final Court court;
  final VoidCallback onTap;

  const _CourtRow({required this.court, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return PressableWidget(
      onTap: onTap,
      child: Container(
        color: AppColors.lilac,
        padding: const EdgeInsets.only(bottom: 4),
        // El alto lo marca el texto (crece con la letra grande del sistema) y la
        // foto lo acompaña. Con un Stack y no con IntrinsicHeight: CourtImage
        // usa LayoutBuilder, que no sabe calcular su alto de antemano.
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 132,
              child: CourtPhoto(
                tag: 'list:${court.id}',
                url: court.img,
                slant: const SlantClipper(right: 22),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 138),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: 124,
                  minWidth: double.infinity,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 10, 20, 10),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        court.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.archivo(
                          size: 16,
                          weight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _where(context, court),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.grotesk(
                          size: 14,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          StatusDot(status: court.status),
                          Flexible(
                            child: Text(
                              '  ·  ${dotJoin([court.type, court.surface])}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.grotesk(
                                size: 13,
                                color: AppColors.white(0.65),
                              ),
                            ),
                          ),
                          if (court.reviews > 0) ...[
                            const SizedBox(width: 10),
                            RatingBadge(value: court.rating, size: 12),
                          ],
                        ],
                      ),
                      if (court.players > 0) ...[
                        const SizedBox(height: 4),
                        _PlayingNow(court.players),
                      ],
                      const SizedBox(height: 4),
                      CourtCredit(court: court),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Gente jugando ahora. Solo aparece si hay alguien: un "0" no ayuda a elegir.
class _PlayingNow extends StatelessWidget {
  final int count;
  const _PlayingNow(this.count);

  @override
  Widget build(BuildContext context) => Text(
    count == 1 ? '1 persona jugando ahora' : '$count personas jugando ahora',
    style: AppText.grotesk(
      size: 13,
      weight: FontWeight.w700,
      color: AppColors.accent,
    ),
  );
}
