import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Selector de dos o más segmentos en una sola píldora. Lo usan Social
/// (Partidos/Noticias) y Perfil (Perfil/Amigos/Crew).
class SegmentedTabs extends StatelessWidget {
  final List<String> labels;
  final int activeIndex;
  final ValueChanged<int> onChange;

  const SegmentedTabs({
    super.key,
    required this.labels,
    required this.activeIndex,
    required this.onChange,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.white(0.08),
        borderRadius: BorderRadius.circular(AppShape.rBtn),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) _tabBtn(labels[i], i),
        ],
      ),
    );
  }

  Widget _tabBtn(String label, int idx) {
    final active = activeIndex == idx;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        child: GestureDetector(
        onTap: () => onChange(idx),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          height: 44,
          decoration: BoxDecoration(
            color: active ? AppColors.accent : Colors.transparent,
            // Radio chip por estar anidado dentro del selector rBtn.
            borderRadius: BorderRadius.circular(AppShape.rChip),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: AppText.grotesk(
              size: 15,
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
