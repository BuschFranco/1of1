import 'package:flutter/material.dart';
import '../data/courts.dart';
import '../theme/app_theme.dart';

/// Estado de la cancha: el punto lleva el color y el texto va en claro, porque
/// el verde (y más el gris de cerrada) no se leía en letra chica.
class StatusDot extends StatelessWidget {
  final CourtStatus status;

  /// Va encima de una foto: suma un fondo sólido para que se lea siempre.
  final bool onPhoto;

  /// Tamaño del texto.
  final double size;

  const StatusDot({
    super.key,
    required this.status,
    this.onPhoto = false,
    this.size = 13,
  });

  @override
  Widget build(BuildContext context) {
    final open = status == CourtStatus.open;
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: open ? AppColors.open : Colors.transparent,
            shape: BoxShape.circle,
            // Cerrada va en contorno: se distingue también sin ver el color.
            border: open
                ? null
                : Border.all(color: AppColors.white(0.6), width: 1.5),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          open ? 'Abierta' : 'Cerrada',
          style: AppText.grotesk(
            size: size,
            weight: FontWeight.w700,
            color: open ? AppColors.ink : AppColors.white(0.7),
          ),
        ),
      ],
    );
    if (!onPhoto) return row;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(AppShape.rChip),
      ),
      child: row,
    );
  }
}
