import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'pressable_widget.dart';

/// Una opción de [PillBar].
typedef PillItem = ({String label, bool active, VoidCallback onTap});

/// Fila de píldoras que se desliza, para elegir UNA opción (períodos, rangos).
/// Va de borde a borde, así se nota que sigue hacia el costado. La elegida se
/// trae sola a la vista: con muchas opciones podía quedar cortada.
class PillBar extends StatefulWidget {
  final List<PillItem> items;

  /// Margen de la primera y la última: el de la pantalla que la contiene.
  final double margin;

  const PillBar({super.key, required this.items, this.margin = 20});

  @override
  State<PillBar> createState() => _PillBarState();
}

class _PillBarState extends State<PillBar> {
  final _activeKey = GlobalKey();

  int _activeIn(PillBar w) => w.items.indexWhere((e) => e.active);

  @override
  void initState() {
    super.initState();
    _reveal(Duration.zero);
  }

  @override
  void didUpdateWidget(PillBar old) {
    super.didUpdateWidget(old);
    if (_activeIn(old) == _activeIn(widget)) return;
    _reveal(const Duration(milliseconds: 220));
  }

  void _reveal(Duration duration) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _activeKey.currentContext;
      if (!mounted || ctx == null) return;
      final box = ctx.findRenderObject();
      if (box == null) return;
      // Solo esta fila: `Scrollable.ensureVisible` movería también la pantalla.
      Scrollable.of(ctx).position.ensureVisible(
        box,
        alignment: 0.5,
        duration: MediaQuery.of(ctx).disableAnimations
            ? Duration.zero
            : duration,
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: widget.margin),
      child: Row(
        children: [
          for (final (i, it) in widget.items.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            KeyedSubtree(
              key: it.active ? _activeKey : null,
              child: Pill(label: it.label, active: it.active, onTap: it.onTap),
            ),
          ],
        ],
      ),
    );
  }
}

/// Píldora de 44 px para elegir una opción (la elegida va en naranja).
class Pill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const Pill({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      child: PressableWidget(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: active ? AppColors.accent : AppColors.white(0.08),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: AppText.grotesk(
                size: 14.5,
                weight: FontWeight.w700,
                color: active ? AppColors.onAccent : AppColors.white(0.85),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
