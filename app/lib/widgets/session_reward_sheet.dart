import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/achievements.dart';
import '../theme/app_theme.dart';
import 'form_style.dart';
import 'pressable_widget.dart';

/// Premio al cerrar una sesión de juego: la EXP sube contando y la barra de
/// nivel se llena con ella. Si alcanza para subir de nivel, la barra se completa
/// y arranca de nuevo en el siguiente, como pasa en la cuenta real.
///
/// Es el único momento de la app con una animación larga (y se saltea tocando):
/// el resto son transiciones que no tienen que hacer esperar.
class SessionRewardSheet extends StatefulWidget {
  /// EXP que sumó la sesión.
  final int gained;

  /// EXP total del jugador DESPUÉS de sumarla.
  final int total;

  final String courtName;

  /// Texto del botón ("Listo" o "Ver resultado").
  final String action;

  const SessionRewardSheet({
    super.key,
    required this.gained,
    required this.total,
    required this.courtName,
    required this.action,
  });

  @override
  State<SessionRewardSheet> createState() => _SessionRewardSheetState();
}

class _SessionRewardSheetState extends State<SessionRewardSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _t;

  int get _before => widget.total - widget.gained;
  late int _shownLevel = levelForPoints(_before);
  bool _started = false;

  @override
  void initState() {
    super.initState();
    final levels = levelForPoints(widget.total) - _shownLevel;
    _ctrl = AnimationController(
      vsync: this,
      // Subir de nivel merece verse; con tope, para no alargarlo de más.
      duration: Duration(milliseconds: 1100 + 350 * levels.clamp(0, 2)),
    )..addListener(_onTick);
    // Espera a que el panel termine de subir y frena al llegar al número final.
    _t = CurvedAnimation(
        parent: _ctrl, curve: const Interval(.15, 1, curve: Curves.easeOutCubic));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // Con "quitar animaciones" se muestra directo el resultado.
    if (MediaQuery.of(context).disableAnimations) {
      _ctrl.value = 1;
    } else {
      _ctrl.forward();
    }
  }

  int get _points => _before + (widget.gained * _t.value).round();

  void _onTick() {
    final level = levelForPoints(_points);
    if (level == _shownLevel) return;
    _shownLevel = level;
    HapticFeedback.mediumImpact();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final leveledUp = levelForPoints(widget.total) > levelForPoints(_before);
    return Semantics(
      // El lector de pantalla recibe el resultado, no la cuenta.
      label: 'Sumaste ${widget.gained} EXP. '
          '${leveledUp ? 'Subiste al nivel' : 'Nivel'} '
          '${levelForPoints(widget.total)}.',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Tocar en cualquier lado saltea la cuenta.
        onTap: () => _ctrl.value = 1,
        child: Container(
          decoration: const BoxDecoration(
            color: AppColors.bgElev,
            borderRadius:
                BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
          ),
          padding: EdgeInsets.fromLTRB(
              24, 28, 24, 20 + MediaQuery.of(context).viewPadding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: AnimatedBuilder(
                  animation: _t,
                  builder: (_, _) => _content(leveledUp),
                ),
              ),
              const SizedBox(height: 28),
              PressableWidget(
                onTap: () => Navigator.pop(context),
                child: primaryButton(widget.action),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(bool leveledUp) {
    final pts = _points;
    final level = levelForPoints(pts);
    final floor = pointsForLevel(level);
    final next = pointsForLevel(level + 1);
    final done = _ctrl.isCompleted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.courtName.isEmpty
              ? 'Sesión de juego guardada'
              : 'Sesión de juego en ${widget.courtName}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppText.grotesk(size: 15, color: AppColors.white(0.75)),
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            text: '+${pts - _before}',
            children: [
              TextSpan(
                text: ' EXP',
                style: AppText.display(size: 30, color: AppColors.accent),
              ),
            ],
          ),
          style: AppText.display(size: 76, height: 1.1, color: AppColors.accent),
        ),
        const SizedBox(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                done && leveledUp ? '¡Subiste al nivel $level!' : 'Nivel $level',
                style: AppText.archivo(size: 20, weight: FontWeight.w800),
              ),
            ),
            Text(
              'Faltan ${next - pts} EXP',
              style: AppText.grotesk(size: 14, color: AppColors.white(0.7)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: SizedBox(
            height: 10,
            width: double.infinity,
            child: ColoredBox(
              color: AppColors.white(0.12),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: ((pts - floor) / (next - floor)).clamp(0.0, 1.0),
                child: const ColoredBox(color: AppColors.accent),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
