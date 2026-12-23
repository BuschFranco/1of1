import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'pressable_widget.dart';

/// Una liga para [LeagueChips]: id, nombre y su marca (logo de red o ícono).
class LeagueOption {
  final String id;
  final String label;
  final String? logoUrl;
  final IconData? icon;
  const LeagueOption(this.id, this.label, {this.logoUrl, this.icon});

  static const _espn = 'https://a.espncdn.com/i/teamlogos/leagues/500';
  static const nba = LeagueOption('nba', 'NBA', logoUrl: '$_espn/nba.png');
  static const wnba = LeagueOption('wnba', 'WNBA', logoUrl: '$_espn/wnba.png');
  static const lnb = LeagueOption('lnb', 'Liga Nacional', icon: Icons.flag);
  static const threeXThree =
      LeagueOption('3x3', '3x3', icon: Icons.sports_basketball);
}

/// Selector de liga de Partidos y Noticias: pills grandes con el logo de cada
/// liga; la activa rellena en acento con halo. Reemplaza a los `AppChip`
/// chicos, que pasaban desapercibidos. Scrollea en horizontal si no entran.
class LeagueChips extends StatelessWidget {
  final List<LeagueOption> options;
  final String active;
  final ValueChanged<String> onChange;

  const LeagueChips({
    super.key,
    required this.options,
    required this.active,
    required this.onChange,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          for (final o in options)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: _chip(o, o.id == active),
            ),
        ],
      ),
    );
  }

  Widget _chip(LeagueOption o, bool on) {
    return PressableWidget(
      onTap: () => onChange(o.id),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(6, 6, 16, 6),
        decoration: BoxDecoration(
          gradient: on
              ? const LinearGradient(
                  colors: [Color(0xFFFF8A3D), AppColors.accent],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                )
              : null,
          color: on ? null : AppColors.bgElev,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: on ? Colors.white.withValues(alpha: 0.35) : AppColors.white(0.14),
            width: 1.2,
          ),
          boxShadow: on
              ? [
                  BoxShadow(
                    color: AppColors.accent.withValues(alpha: 0.5),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Marca de la liga sobre un círculo blanco (los logos de ESPN son
            // para fondo claro).
            Container(
              width: 30,
              height: 30,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? Colors.white : AppColors.white(0.9),
              ),
              child: o.logoUrl != null
                  ? CachedNetworkImage(
                      imageUrl: o.logoUrl!,
                      fit: BoxFit.contain,
                      errorWidget: (_, _, _) => Icon(Icons.sports_basketball,
                          size: 16, color: AppColors.accent),
                    )
                  : Icon(o.icon ?? Icons.sports_basketball,
                      size: 17,
                      color: o.id == 'lnb'
                          ? const Color(0xFF6CACE4) // celeste
                          : AppColors.accent),
            ),
            const SizedBox(width: 8),
            Text(
              o.label,
              style: AppText.archivo(
                size: 13.5,
                weight: FontWeight.w900,
                color: on ? Colors.white : AppColors.white(0.75),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
