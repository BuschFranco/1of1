import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/courts.dart';
import '../services/profiles_provider.dart';
import '../services/session.dart';
import '../theme/app_theme.dart';
import 'app_logo.dart';

/// Quién sumó la cancha: "Compartida por [CLAN] @usuario", o el logo de 1of1 si
/// es del sistema o la cargó un admin. Handle y clan salen en vivo de Perfiles.
class CourtCredit extends StatelessWidget {
  final Court court;
  final double size;

  const CourtCredit({super.key, required this.court, this.size = 12});

  @override
  Widget build(BuildContext context) {
    final muted = AppText.grotesk(size: size, color: AppColors.white(0.6));
    if (court.isOfficial) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Compartida por ', style: muted),
          AppLogo(height: size),
        ],
      );
    }
    final session = context.watch<Session>();
    final proposer = context.watch<ProfilesProvider>().resolveProposer(
          court,
          sessionProfile: session.profile,
          sessionEmail: session.email,
        );
    final who = [
      if (proposer.clan.isNotEmpty) '[${proposer.clan}]',
      proposer.handle.isNotEmpty ? proposer.handle : 'alguien',
    ].join(' ');
    return Text.rich(
      TextSpan(
        text: 'Compartida por ',
        children: [
          TextSpan(
            text: who,
            style: AppText.grotesk(
              size: size,
              weight: FontWeight.w700,
              color: AppColors.white(0.85),
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: muted,
    );
  }
}
