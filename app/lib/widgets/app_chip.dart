import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'pressable_widget.dart';

class AppChip extends StatelessWidget {
  final String label;
  final bool active;
  final Color? color;
  final String? icon;
  final VoidCallback? onTap;

  const AppChip({
    super.key,
    required this.label,
    this.active = false,
    this.color,
    this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tint = color;
    final bg = tint ?? (active ? AppColors.accent : AppColors.paper);
    final col = tint != null
        ? Colors.white
        : active
            ? AppColors.onAccent
            : AppColors.ink;

    return PressableWidget(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppShape.rChip),
          // El borde queda del mismo ancho activo o no: si cambia, el chip se
          // mueve al tocarlo.
          border: Border.all(color: active ? bg : AppColors.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Text(icon!, style: const TextStyle(fontSize: 12)),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: AppText.grotesk(
                size: 13,
                weight: active ? FontWeight.w700 : FontWeight.w600,
                color: col,
                letterSpacing: -0.01,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
