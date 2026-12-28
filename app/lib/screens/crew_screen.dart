import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/models.dart';
import '../services/pickups_provider.dart';
import '../services/session.dart';
import '../widgets/form_style.dart';
import '../theme/app_theme.dart';
import '../widgets/offline_pill.dart';
import '../widgets/app_tour.dart';
import '../widgets/pressable_widget.dart';
import 'pickup_chat_screen.dart';

class CrewScreen extends StatefulWidget {
  /// Espacio arriba del título antes de que empiece el scroll. Default: el
  /// mismo que siempre tuvo (pantalla completa, sin nada arriba). Embebida en
  /// Perfil (segmento Perfil/Amigos/Crew) el selector ya ocupa ese lugar, así
  /// que ahí se pasa un valor chico.
  final double topPadding;

  /// Embebida en el Perfil: sin fondo propio (se ve el fondo del perfil) y sin
  /// el titular "Tu Crew." (el segmento seleccionado ya dice dónde estás).
  final bool embedded;

  const CrewScreen({super.key, this.topPadding = 56, this.embedded = false});

  @override
  State<CrewScreen> createState() => _CrewScreenState();
}

class _CrewScreenState extends State<CrewScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  // initState usa la guarda TTL (no refetch si se cargó hace poco); el
  // pull-to-refresh fuerza la recarga.
  Future<void> _load({bool force = false}) async {
    final email = context.read<Session>().email ?? '';
    await context.read<PickupsProvider>().loadForUser(email, force: force);
  }

  Color _hex(String hex) {
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xFF')));
    } catch (_) {
      return AppColors.accent;
    }
  }

  String _dateLabel(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    try {
      final dt = DateTime.parse(iso);
      final h = dt.hour.toString().padLeft(2, '0');
      final m = dt.minute.toString().padLeft(2, '0');
      return '${dt.day}/${dt.month}/${dt.year} · $h:$m';
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<PickupsProvider>();
    final myEmail = (context.read<Session>().email ?? '').trim().toLowerCase();
    // En Crew solo van los pickups donde participo de verdad: creados por mí o
    // que ya acepté. Las invitaciones pendientes viven en las notificaciones del
    // perfil; las rechazadas no se muestran hasta que el creador reenvíe.
    final pickups = provider.pickups
        .where((p) => p.isCreator(myEmail) || p.hasAccepted(myEmail))
        .toList();

    return Container(
      color: widget.embedded ? Colors.transparent : AppColors.lilac,
      child: RefreshIndicator(
        onRefresh: () => _load(force: true),
        color: AppColors.accent,
        backgroundColor: AppColors.bgElev,
        child: ListView(
          padding: EdgeInsets.fromLTRB(20, widget.topPadding, 20, 160),
          children: [
            if (!widget.embedded) ...[
            displayTitle('Tu crew', size: 44),
            const SizedBox(height: 6),
            ],
            Text(
              'Tus conversaciones activas',
              style: AppText.grotesk(size: 15, color: AppColors.white(0.7)),
            ),
            SizedBox(height: widget.embedded ? 4 : 16),
            KeyedSubtree(
              key: TourKeys.crewList,
              child: provider.loading
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(40),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.white(0.4),
                        ),
                      ),
                    )
                  : pickups.isEmpty
                  ? _emptyState()
                  : Column(
                      children: [
                        for (final (i, p) in pickups.indexed) ...[
                          if (i > 0) hairline(opacity: 0.1),
                          _pickupCard(p, myEmail),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() {
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('No tenés conversaciones activas',
              style: AppText.archivo(size: 18, weight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(
            'Se arman cuando creás un pickup en una cancha o cuando tu crew te suma a uno.',
            style: AppText.grotesk(
                size: 15, color: AppColors.white(0.7), height: 1.4),
          ),
        ],
      ),
    );
  }

  /// Etiqueta de estado del pickup respecto al usuario.
  (String, Color) _statusFor(Pickup p, String myEmail) {
    if (p.isCreator(myEmail)) return ('Creado por vos', AppColors.ink);
    if (p.hasDeclined(myEmail)) return ('Rechazado', AppColors.resultLoss);
    if (p.hasAccepted(myEmail)) return ('Confirmado', AppColors.open);
    return ('Invitación', AppColors.busy);
  }

  Widget _pickupCard(Pickup p, String myEmail) {
    final colorA = _hex(p.teamAColor);
    final colorB = _hex(p.teamBColor);
    final (statusText, statusColor) = _statusFor(p, myEmail);
    final date = _dateLabel(p.dateTime);
    final total = p.invitedMembers.length;
    final accepted = p.acceptedMembers.length;

    final muted = AppText.grotesk(size: 14, color: AppColors.white(0.7));
    return PressableWidget(
      scale: 0.98,
      onTap: () {
        if (!requireOnline(context)) return;
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PickupChatScreen(pickupId: p.pageId),
          ),
        );
      },
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            // Dos círculos con los colores de equipo.
            SizedBox(
              width: 52,
              height: 52,
              child: Stack(
                children: [
                  Positioned(
                      left: 0, top: 2, child: _teamDot(colorA, p.teamAName, 'A')),
                  Positioned(
                      right: 0,
                      bottom: 2,
                      child: _teamDot(colorB, p.teamBName, 'B')),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(size: 17, weight: FontWeight.w700),
                  ),
                  Text('${p.teamAName} vs ${p.teamBName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: muted),
                  if (date.isNotEmpty)
                    Text(date,
                        style: AppText.grotesk(
                            size: 14, weight: FontWeight.w700)),
                  Text.rich(
                    TextSpan(
                      text: statusText,
                      style: AppText.grotesk(
                          size: 14,
                          weight: FontWeight.w700,
                          color: statusColor),
                      children: [
                        TextSpan(
                          text: ' · $accepted/$total confirmados'
                              // Con recompensa o requisitos configurados.
                              '${p.hasCustomConfig ? ' · Personalizado' : ''}',
                          style: muted,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, color: AppColors.white(0.6)),
          ],
        ),
      ),
    );
  }

  Widget _teamDot(Color color, String name, String fallback) {
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.bg, width: 2),
      ),
      child: Center(
        child: Text(
          name.isNotEmpty ? name[0].toUpperCase() : fallback,
          style: AppText.grotesk(
            size: 14,
            weight: FontWeight.w800,
            // El equipo elige el color: el texto se adapta para leerse.
            color: color.computeLuminance() > 0.4
                ? AppColors.onAccent
                : AppColors.ink,
          ),
        ),
      ),
    );
  }
}
