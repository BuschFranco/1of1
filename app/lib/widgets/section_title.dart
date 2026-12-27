import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'pressable_widget.dart';

class SectionTitle extends StatelessWidget {
  final String title;
  final String? right;
  final VoidCallback? onRight;
  final IconData? rightIcon;

  const SectionTitle({
    super.key,
    required this.title,
    this.right,
    this.onRight,
    this.rightIcon,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: AppText.archivo(
                size: 18,
                weight: FontWeight.w800,
                height: 1.2,
              ),
            ),
          ),
          // Acción de la sección (Escribir / Publicar). Con fondo, porque como
          // link chico no se veía; tenue, para no competir con el botón
          // principal de la pantalla.
          if (right != null)
            PressableWidget(
              onTap: onRight,
              child: Container(
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: AppColors.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(AppShape.rChip),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (rightIcon != null) ...[
                      Icon(rightIcon, size: 16, color: AppColors.accent),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      right!,
                      style: AppText.grotesk(
                        size: 14,
                        weight: FontWeight.w700,
                        color: AppColors.accent,
                        height: 1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
