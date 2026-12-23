import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Una liga para [LeagueChips]: id, nombre y su marca (logo de red o ícono).
class LeagueOption {
  final String id;
  final String label;
  final String? logoUrl;
  final IconData? icon;
  const LeagueOption(this.id, this.label, {this.logoUrl, this.icon});

  // Versión "dark" de ESPN: los logos de ligas están pensados para fondo claro.
  static const _espn = 'https://a.espncdn.com/i/teamlogos/leagues/500-dark';
  static const nba = LeagueOption('nba', 'NBA', logoUrl: '$_espn/nba.png');
  static const wnba = LeagueOption('wnba', 'WNBA', logoUrl: '$_espn/wnba.png');
  static const lnb = LeagueOption('lnb', 'Liga Nacional', icon: Icons.flag_outlined);
  static const threeXThree =
      LeagueOption('3x3', '3x3', icon: Icons.sports_basketball_outlined);
}

/// Selector de liga de Partidos y Noticias: pestañas de texto con el logo de
/// la liga y una barra de acento debajo de la activa (como las pestañas de una
/// app de deportes). Sin fondos, degradés ni halos: el texto y la barra marcan
/// la selección. Scrollea en horizontal si no entran.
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
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.white(0.1))),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final o in options) _tab(o, o.id == active),
          ],
        ),
      ),
    );
  }

  Widget _tab(LeagueOption o, bool on) {
    final color = on ? AppColors.ink : AppColors.white(0.5);
    return InkWell(
      onTap: () => onChange(o.id),
      child: Container(
        // 48 dp de alto: área táctil cómoda.
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: on ? AppColors.accent : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: o.logoUrl != null
                  ? Opacity(
                      opacity: on ? 1 : 0.55,
                      child: CachedNetworkImage(
                        imageUrl: o.logoUrl!,
                        fit: BoxFit.contain,
                        errorWidget: (_, _, _) =>
                            Icon(Icons.sports_basketball_outlined,
                                size: 18, color: color),
                      ),
                    )
                  : Icon(o.icon ?? Icons.sports_basketball_outlined,
                      size: 19, color: color),
            ),
            const SizedBox(width: 8),
            Text(
              o.label,
              style: AppText.archivo(
                size: 15,
                weight: on ? FontWeight.w800 : FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
