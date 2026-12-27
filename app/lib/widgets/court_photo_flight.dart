import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'court_image.dart';
import 'court_lines.dart';

/// Foto de una cancha con su corte en diagonal, capaz de "volar" entre la
/// tarjeta y el detalle (ver [CourtPhotoFlight]).
///
/// No es un `Hero`: el detalle no es una ruta sino una capa del `MainShell`
/// (así el mapa queda siempre montado), y `Hero` solo funciona entre rutas.
class CourtPhoto extends StatefulWidget {
  /// Identifica esta foto en pantalla: `lugar:idCancha`. La misma cancha puede
  /// estar a la vez en el mapa y en la lista, por eso lleva el lugar.
  final String tag;
  final String url;
  final SlantClipper slant;

  /// Funde la parte de abajo con el fondo (la foto grande del detalle).
  final bool fade;

  const CourtPhoto({
    super.key,
    required this.tag,
    required this.url,
    required this.slant,
    this.fade = false,
  });

  static final Map<String, _CourtPhotoState> _mounted = {};

  /// Fotos que ahora mismo están volando: se ocultan en su lugar para que no se
  /// vean dos veces.
  static final ValueNotifier<Set<String>> flying = ValueNotifier(const {});

  /// Dónde está y cómo está cortada la foto [tag], o null si no está armada.
  static ({Rect rect, SlantClipper slant})? find(String tag) {
    final state = _mounted[tag];
    final box = state?.context.findRenderObject();
    if (state == null || box is! RenderBox || !box.hasSize) return null;
    return (
      rect: MatrixUtils.transformRect(
          box.getTransformTo(null), Offset.zero & box.size),
      slant: state.widget.slant,
    );
  }

  @override
  State<CourtPhoto> createState() => _CourtPhotoState();
}

class _CourtPhotoState extends State<CourtPhoto> {
  @override
  void initState() {
    super.initState();
    CourtPhoto._mounted[widget.tag] = this;
  }

  @override
  void didUpdateWidget(CourtPhoto old) {
    super.didUpdateWidget(old);
    if (old.tag == widget.tag) return;
    _forget(old.tag);
    CourtPhoto._mounted[widget.tag] = this;
  }

  void _forget(String tag) {
    if (identical(CourtPhoto._mounted[tag], this)) {
      CourtPhoto._mounted.remove(tag);
    }
  }

  @override
  void dispose() {
    _forget(widget.tag);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Set<String>>(
      valueListenable: CourtPhoto.flying,
      builder: (_, flying, child) =>
          Opacity(opacity: flying.contains(widget.tag) ? 0 : 1, child: child),
      child: ClipPath(
        clipper: widget.slant,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CourtImage(url: widget.url),
            if (widget.fade) const _PhotoFade(1),
          ],
        ),
      ),
    );
  }
}

/// Degradé que funde la foto con el fondo de la pantalla. [strength] de 0 (no se
/// ve) a 1.
class _PhotoFade extends StatelessWidget {
  final double strength;
  const _PhotoFade(this.strength);

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            // Mismo color sin opacidad y no `transparent` (que es negro): evita
            // una franja gris en el medio.
            colors: [
              AppColors.bg.withValues(alpha: 0),
              AppColors.bg.withValues(alpha: strength.clamp(0.0, 1.0)),
            ],
            stops: const [0.35, 1],
          ),
        ),
      );
}

/// Un viaje de la foto entre la tarjeta ([from]) y el detalle ([to]).
class CourtPhotoFlight {
  final String url;
  final ({Rect rect, SlantClipper slant}) from;
  final ({Rect rect, SlantClipper slant}) to;

  /// true = se abre el detalle; false = se cierra y la foto vuelve.
  final bool opening;

  const CourtPhotoFlight({
    required this.url,
    required this.from,
    required this.to,
    required this.opening,
  });

  CourtPhotoFlight reversed() =>
      CourtPhotoFlight(url: url, from: from, to: to, opening: !opening);
}

/// Dibuja la foto en viaje, con el fondo del detalle apareciendo atrás. Va
/// DEBAJO del detalle (que mientras tanto no pinta su fondo), así el título y los
/// botones se ven entrar por encima de la foto y no de golpe al final. Si [flight] se da vuelta a mitad
/// de camino (se abrió y se cerró enseguida), vuelve desde donde está.
class CourtPhotoFlightLayer extends StatefulWidget {
  final CourtPhotoFlight flight;
  final VoidCallback onDone;

  const CourtPhotoFlightLayer({
    super.key,
    required this.flight,
    required this.onDone,
  });

  static const Duration openTime = Duration(milliseconds: 420);
  static const Duration closeTime = Duration(milliseconds: 320);

  @override
  State<CourtPhotoFlightLayer> createState() => _CourtPhotoFlightLayerState();
}

class _CourtPhotoFlightLayerState extends State<CourtPhotoFlightLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final CurvedAnimation _t;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      value: widget.flight.opening ? 0 : 1,
      duration: CourtPhotoFlightLayer.openTime,
      reverseDuration: CourtPhotoFlightLayer.closeTime,
    )..addStatusListener((s) {
        if (s.isCompleted || s.isDismissed) widget.onDone();
      });
    // Arranca y frena de a poco, en los dos sentidos: saliendo de golpe, las
    // esquinas pasaban de redondas a rectas en un cuadro.
    _t = CurvedAnimation(
      parent: _ctrl,
      curve: const Cubic(0.35, 0, 0.1, 1),
      reverseCurve: const Cubic(0.9, 0, 0.65, 1),
    );
    _run();
  }

  @override
  void didUpdateWidget(CourtPhotoFlightLayer old) {
    super.didUpdateWidget(old);
    if (old.flight.opening != widget.flight.opening) _run();
  }

  void _run() => widget.flight.opening ? _ctrl.forward() : _ctrl.reverse();

  @override
  void dispose() {
    _t.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.flight;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _t,
        builder: (_, child) {
          final rect = Rect.lerp(f.from.rect, f.to.rect, _t.value)!;
          return Stack(
            children: [
              Positioned.fill(
                child: ColoredBox(
                  color: AppColors.bg.withValues(
                      alpha: (_ctrl.value / .75).clamp(0.0, 1.0)),
                ),
              ),
              Positioned.fromRect(
                rect: rect,
                child: ClipPath(
                  // Las esquinas también acompañan: redondas en la tarjeta,
                  // rectas en el detalle.
                  clipper:
                      SlantClipper.lerp(f.from.slant, f.to.slant, _t.value),
                  child: Stack(
                    fit: StackFit.expand,
                    // El degradé del detalle aparece de a poco en el viaje.
                    children: [child!, _PhotoFade(_t.value)],
                  ),
                ),
              ),
            ],
          );
        },
        child: CourtImage(url: f.url),
      ),
    );
  }
}
