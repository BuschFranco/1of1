import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'court_lines.dart';

/// Pizarra del pickup: muestra el formato elegido sobre una cancha.
///
/// No es adorno: de 1v1 a 4v4 se juega en media cancha y en 5v5 en cancha
/// completa, y eso cambia qué horarios quedan libres. Acá se ve sin leerlo. Los
/// lugares con jugador van llenos y los que faltan completar, en contorno.
class PickupCourtBoard extends StatelessWidget {
  final int teamSize;
  final Color colorA;
  final Color colorB;
  final int filledA;
  final int filledB;

  const PickupCourtBoard({
    super.key,
    required this.teamSize,
    required this.colorA,
    required this.colorB,
    required this.filledA,
    required this.filledB,
  });

  // Posiciones en metros. En media cancha, A ataca por afuera y B defiende
  // entre A y el aro.
  static const _halfA = [
    Offset(10.2, 7.5), Offset(7.6, 2.9), Offset(7.6, 12.1), Offset(2.6, 2.4), //
  ];
  static const _halfB = [
    Offset(7.9, 7.5), Offset(5.6, 4.1), Offset(5.6, 10.9), Offset(3.0, 5.2), //
  ];
  static const _full = [
    Offset(10.6, 7.5), Offset(8.0, 3.0), Offset(8.0, 12.0), //
    Offset(3.6, 4.6), Offset(3.6, 10.4),
  ];

  @override
  Widget build(BuildContext context) {
    final full = teamSize >= 5;
    final reduce = MediaQuery.of(context).disableAnimations;
    return Semantics(
      label: full
          ? '$teamSize contra $teamSize en cancha completa'
          : '$teamSize contra $teamSize en media cancha',
      child: ExcludeSemantics(
        child: AspectRatio(
          aspectRatio: CourtLinesPainter.courtW / CourtLinesPainter.courtH,
          child: LayoutBuilder(
            builder: (context, c) {
              final s = c.maxWidth / CourtLinesPainter.courtW;
              return Stack(
                children: [
                  Positioned.fill(
                    // Al pasar a 5v5, la otra mitad se enciende desde el medio.
                    child: TweenAnimationBuilder<double>(
                      duration: reduce ? Duration.zero : _move,
                      curve: Curves.easeInOutCubic,
                      tween: Tween(end: full ? 1 : 0),
                      builder: (_, t, _) => CustomPaint(
                        painter: CourtLinesPainter(
                          color: AppColors.white(.34),
                          farColor: AppColors.white(.09),
                          farReveal: t,
                        ),
                      ),
                    ),
                  ),
                  for (var i = 0; i < 5; i++) ...[
                    _player(s, i, true, full, reduce),
                    _player(s, i, false, full, reduce),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static const _move = Duration(milliseconds: 420);

  Widget _player(double s, int i, bool isA, bool full, bool reduce) {
    const d = 22.0;
    final visible = i < teamSize;
    final half = isA ? _halfA : _halfB;
    final base = full ? _full[i] : half[i.clamp(0, half.length - 1)];
    // En cancha completa cada equipo arranca en su mitad.
    final spot =
        full && !isA ? Offset(CourtLinesPainter.courtW - base.dx, base.dy) : base;
    // El que no juega espera afuera, en el costado de su equipo: al sumarse
    // entra corriendo a la cancha en vez de aparecer en su lugar.
    final pos = visible
        ? spot
        : Offset(spot.dx, isA ? CourtLinesPainter.courtH + 1.6 : -1.6);
    final color = isA ? colorA : colorB;
    final filled = i < (isA ? filledA : filledB);
    // Uno atrás del otro; el último arranca a los 100 ms.
    final curve = Interval(i * .06, 1, curve: const Cubic(0.16, 1, 0.3, 1));
    return AnimatedPositioned(
      duration: reduce ? Duration.zero : _move,
      curve: curve,
      left: pos.dx * s - d / 2,
      top: pos.dy * s - d / 2,
      child: AnimatedContainer(
        duration: reduce ? Duration.zero : const Duration(milliseconds: 200),
        width: d,
        height: d,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: filled ? color : AppColors.bg,
          border: Border.all(color: color, width: 2.5),
        ),
      ),
    );
  }
}
