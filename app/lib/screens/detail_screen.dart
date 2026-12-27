import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/courts.dart';
import '../data/legal_content.dart';
import '../data/models.dart';
import '../services/analytics_service.dart';
import '../services/api/api_client.dart';
import '../services/api/api_config.dart';
import '../services/blocked_provider.dart';
import '../services/cache/api_cache.dart';
import '../services/court_owner_cache.dart';
import '../services/court_rating_service.dart';
import '../services/courts_provider.dart';
import '../services/favorites_provider.dart';
import '../services/location_service.dart';
import '../services/notifications_service.dart';
import '../services/pickups_provider.dart';
import '../services/play_session_service.dart';
import '../services/profiles_provider.dart';
import '../services/report_service.dart';
import '../services/session.dart';
import '../theme/app_theme.dart';
import '../widgets/app_chip.dart';
import '../widgets/court_credit.dart';
import '../widgets/court_lines.dart';
import '../widgets/court_photo_flight.dart';
import '../widgets/form_style.dart';
import '../widgets/player_avatar.dart';
import '../widgets/pop_button.dart';
import '../widgets/busy_overlay.dart';
import '../widgets/offline_pill.dart';
import '../widgets/pressable_widget.dart';
import '../widgets/section_title.dart';
import '../widgets/status_dot.dart';
import 'main_shell.dart';
import 'pickup_chat_screen.dart';
import 'pickup_create_screen.dart';

// Rojo destructivo (eliminar cancha/reseña). Local: AppColors no tiene token
// de peligro y este es el único lugar que lo usa.
const Color _danger = Color(0xFFEF4444);

/// Foto del detalle. El `MainShell` las usa para saber a dónde tiene que llegar
/// la foto que vuela desde la tarjeta (el detalle todavía no se armó).
const double kDetailPhotoHeight = 330;
/// Sin corte en diagonal: acá la foto se funde con el fondo.
const SlantClipper kDetailPhotoSlant = SlantClipper();

class DetailScreen extends StatelessWidget {
  final String courtId;
  final List<Court> courts;
  final VoidCallback? onBack;
  final ValueChanged<String>? onShowOnMap;

  const DetailScreen({
    super.key,
    required this.courtId,
    required this.courts,
    this.onBack,
    this.onShowOnMap,
  });

  @override
  Widget build(BuildContext context) {
    if (courts.isEmpty) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.sports_basketball_outlined,
                  size: 48, color: AppColors.ink.withAlpha(100)),
              const SizedBox(height: 16),
              Text('Cancha no disponible',
                  style: AppText.archivo(
                      size: 18, weight: FontWeight.w700, color: AppColors.ink)),
              const SizedBox(height: 8),
              Text('No se pudo cargar la información',
                  style: AppText.grotesk(size: 14, color: AppColors.ink.withAlpha(160))),
              const SizedBox(height: 24),
              PopButton(
                label: 'Volver',
                onPressed: () => onBack?.call(),
              ),
            ],
          ),
        ),
      );
    }
    final court = courts.firstWhere((c) => c.id == courtId,
        orElse: () => courts.first);
    // Modo offline: la info de la cancha sale del caché local; lo que vive en
    // el servidor (rey, clan, jugando ahora, partidas, reseñas, publicaciones)
    // se reemplaza por un aviso.
    final offline = context.select<Session, bool>((s) => s.offline);

    return GestureDetector(
      // Deslizar a la derecha cierra el detalle y vuelve a la pestaña previa
      // (mapa o canchas, según por dónde entró: al cerrar el overlay queda a la
      // vista el tab que estaba debajo). No choca con el scroll vertical.
      onHorizontalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 0) onBack?.call();
      },
      child: ValueListenableBuilder<Set<String>>(
      valueListenable: CourtPhoto.flying,
      // Mientras la foto vuela por debajo, el fondo lo pinta ella (ver
      // CourtPhotoFlightLayer).
      builder: (_, flying, child) => ColoredBox(
        color: flying.contains('detail:${court.id}')
            ? AppColors.bg.withValues(alpha: 0)
            : AppColors.bg,
        child: child,
      ),
      child: ScrollNotificationObserver(child: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.only(bottom: 56),
            children: [
              _hero(context, court),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FutureBuilder<CourtRating>(
                      future:
                          context.read<CourtRatingService>().ratingFor(court.id),
                      builder: (context, snap) =>
                          _facts(court, courtRating: snap.data),
                    ),
                    if (!offline) _CourtStandings(courtId: court.id),
                    _MyCourtStats(courtId: court.id),
                    if (!offline) _playingNow(court),
                    _MyCourtHistory(courtId: court.id),
                    if (offline)
                      _offlineNotice()
                    else
                      _publicPickupsSection(court),
                    const SizedBox(height: _gap),
                    const SectionTitle(title: 'La cancha'),
                    if (court.desc.trim().isNotEmpty) ...[
                      Text(
                        court.desc,
                        style: AppText.grotesk(
                          size: 16,
                          color: AppColors.white(0.85),
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final b in {
                          court.type,
                          court.surface,
                          ...court.badges,
                        })
                          AppChip(label: b),
                      ],
                    ),
                    const SizedBox(height: 14),
                    CourtCredit(court: court, size: 14),
                    if (!offline) ...[
                      const SizedBox(height: _gap),
                      _ReviewsSection(courtId: court.id),
                      const SizedBox(height: _gap),
                      _PostsSection(courtId: court.id),
                    ],
                    if (!offline && context.read<Session>().isAdmin) ...[
                      const SizedBox(height: 24),
                      _adminDeleteCourt(context, court),
                    ],
                  ],
                ),
              ),
            ],
          ),
          // Arriba y no flotando abajo, donde tapaban los datos al bajar.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _DetailTopBar(court: court, onBack: onBack),
          ),
        ],
      )),
      ),
    );
  }

  /// Jugadores jugando AHORA en esta cancha, con presencia REAL:
  ///  - YO primero, desde el estado LOCAL del partido (PlaySessionService):
  ///    instantáneo, sin depender del round-trip a Notion ni de shareCourt
  ///    (verte a vos mismo no es un problema de privacidad).
  ///  - Los demás, desde los perfiles de Notion, solo si comparten cancha
  ///    (shareCourt) — excluyendo mi email para no duplicarme cuando Notion
  ///    ya refleje mi presencia.
  List<({Profile profile, bool isMe})> _livePlayers(
      BuildContext context, Court court) {
    final session = context.watch<Session>();
    final play = context.watch<PlaySessionService>();
    final myEmail = (session.email ?? '').trim().toLowerCase();
    final out = <({Profile profile, bool isMe})>[];
    final me = session.profile;
    if (me != null && play.courtId == court.id) {
      out.add((profile: me, isMe: true));
    }
    for (final p in context.watch<ProfilesProvider>().all) {
      if (!p.playing || !p.shareCourt || p.playingCourtId != court.id) {
        continue;
      }
      if (p.userEmail.trim().toLowerCase() == myEmail) continue;
      out.add((profile: p, isMe: false));
    }
    return out;
  }

  Widget _hero(BuildContext context, Court court) {
    final m = metersTo(
        context.watch<LocationService>().last, court.lat, court.lng);
    // Conteo REAL de presencia (incluyéndome): oculto si nadie está jugando.
    final playing = _livePlayers(context, court).length;
    return Stack(
      children: [
        // La foto se funde con el fondo y el nombre se apoya en el degradé.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: kDetailPhotoHeight,
          child: CourtPhoto(
            tag: 'detail:${court.id}',
            url: court.img,
            slant: kDetailPhotoSlant,
            fade: true,
          ),
        ),
        Padding(
          padding:
              const EdgeInsets.fromLTRB(20, kDetailPhotoHeight - 44, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                court.name,
                style: AppText.display(size: 42, height: 1.1),
              ),
              const SizedBox(height: 8),
              // Distancia REAL al usuario (fallback: el texto cargado).
              Text(
                dotJoin([m != null ? formatDist(m) : court.dist, court.area]),
                style: AppText.grotesk(size: 17, weight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusDot(status: court.status, size: 15),
                  if (court.hoursLabel.isNotEmpty)
                    Text(
                      '  ·  ${court.is24h ? 'las 24 horas' : court.hoursLabel}',
                      style: AppText.grotesk(
                          size: 15, color: AppColors.white(0.7)),
                    ),
                  if (playing > 0)
                    Text(
                      '  ·  $playing jugando ahora',
                      style: AppText.grotesk(
                        size: 15,
                        weight: FontWeight.w700,
                        color: AppColors.accent,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  // Crear un pickup con esta cancha ya seleccionada.
                  Expanded(
                    child: PressableWidget(
                      onTap: () {
                        if (!requireOnline(context)) return;
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) =>
                                PickupCreateScreen(initialCourt: court),
                          ),
                        );
                      },
                      child: primaryButton('Crear pickup'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: PressableWidget(
                      onTap: () => onShowOnMap?.call(court.id),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: AppColors.card,
                          borderRadius: BorderRadius.circular(AppShape.rBtn),
                        ),
                        child: Text(
                          'Ver en el mapa',
                          maxLines: 1,
                          style: AppText.archivo(
                              size: 15, weight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Jugadores jugando ahora en esta cancha (presencia REAL, ver
  /// [_livePlayers]): mazo horizontal de insignias superpuestas (yo primero)
  /// + el total al lado, aclarando que la actividad es de usuarios de la app.
  Widget _playingNow(Court court) {
    return Builder(builder: (context) {
      final players = _livePlayers(context, court);
      if (players.isEmpty) return const SizedBox.shrink();
      const maxShown = 5;
      const double avatarSize = 36;
      const double overlap = 26; // corrimiento entre insignias (mazo)
      final shown = players.take(maxShown).toList();
      final extra = players.length - shown.length;
      final bubbles = shown.length + (extra > 0 ? 1 : 0);
      return Padding(
        padding: const EdgeInsets.only(top: _gap),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionTitle(title: 'Jugando ahora'),
            Row(
              children: [
                SizedBox(
                  width: avatarSize + (bubbles - 1) * overlap,
                  height: avatarSize,
                  child: Stack(
                    children: [
                      for (var i = 0; i < shown.length; i++)
                        Positioned(
                          left: i * overlap,
                          child: PlayerAvatar(
                            profile: shown[i].profile,
                            size: avatarSize,
                          ),
                        ),
                      if (extra > 0)
                        Positioned(
                          left: shown.length * overlap,
                          child: Container(
                            width: avatarSize,
                            height: avatarSize,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.bgElev,
                              border:
                                  Border.all(color: AppColors.line, width: 1),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '+$extra',
                              style: AppText.grotesk(
                                size: 11,
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        players.length == 1
                            ? '1 persona'
                            : '${players.length} personas',
                        style:
                            AppText.grotesk(size: 16, weight: FontWeight.w700),
                      ),
                      Text(
                        'Contando solo a quienes usan 1of1',
                        style: AppText.grotesk(
                            size: 14, color: AppColors.white(0.65)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    });
  }

  /// Partidas públicas de esta cancha, reales: se listan desde el backend y se
  /// pueden unir con un toque (sin código de invitación).
  Widget _publicPickupsSection(Court court) {
    return _PublicPickupsSection(courtId: court.id);
  }

  /// Lo que define la cancha de un vistazo. Sin caja: los números mandan.
  Widget _facts(Court court, {CourtRating? courtRating}) {
    final hasRating = courtRating?.hasRating == true;
    final count = courtRating?.count ?? court.reviews;
    return _FactRow([
      (
        hasRating ? courtRating!.average!.toStringAsFixed(1) : '—',
        !hasRating
            ? 'Sin reseñas'
            : count == 1
                ? '1 reseña'
                : '$count reseñas',
      ),
      ('${court.hoops}', court.hoops == 1 ? 'Aro' : 'Aros'),
      (court.vibe, 'Ambiente'),
    ]);
  }

  Widget _adminDeleteCourt(BuildContext context, Court court) {
    return PressableWidget(
      onTap: () async {
        // Capturado antes del await (lint use_build_context_synchronously).
        final courtsProvider = context.read<CourtsProvider>();
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: AppColors.card,
            title: Text('Eliminar cancha',
                style: AppText.archivo(size: 18, weight: FontWeight.w800)),
            content: Text(
              '¿Eliminar "${court.name}" y todas sus reseñas? Esta acción no se puede deshacer.',
              style: AppText.grotesk(size: 14, color: AppColors.white(0.7)),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text('Cancelar',
                    style: AppText.grotesk(
                        size: 13, color: AppColors.white(0.5))),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('Eliminar',
                    style: AppText.grotesk(
                        size: 13,
                        color: _danger,
                        weight: FontWeight.w700)),
              ),
            ],
          ),
        );
        if (confirm != true || !context.mounted) return;
        try {
          // El server archiva la cancha y sus reseñas (solo admin). Overlay:
          // borra en cascada y se dispara desde un diálogo, sin botón propio.
          await runBusy(context, () => courtsProvider.deleteCourt(court.id));
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Cancha eliminada',
                  style: AppText.grotesk(size: 13)),
              backgroundColor: AppColors.accent,
            ),
          );
          onBack?.call();
        } catch (_) {
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('No se pudo eliminar',
                  style: AppText.grotesk(size: 13)),
              backgroundColor: AppColors.bg,
            ),
          );
        }
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: _danger.withAlpha(20),
          borderRadius: BorderRadius.circular(AppShape.rBtn),
          border: Border.all(
              color: _danger.withAlpha(60), width: 1),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.delete_outline,
                size: 18, color: _danger),
            const SizedBox(width: 8),
            Text('ELIMINAR CANCHA',
                style: AppText.archivo(
                    size: 13,
                    weight: FontWeight.w800,
                    color: _danger)),
          ],
        ),
      ),
    );
  }

  Widget _offlineNotice() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 22),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppShape.rCard),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        children: [
          Icon(Icons.wifi_off_rounded, size: 18, color: AppColors.white(0.5)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Conectate para ver quién juega, partidas, reseñas y '
              'publicaciones de esta cancha.',
              style: AppText.grotesk(
                  size: 13, color: AppColors.white(0.7), height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

}

/// Volver y favorito. Sobre la foto son dos botones sueltos; al bajar, la barra
/// se vuelve sólida con el nombre de la cancha, para que el contenido no se pise
/// con la hora del celu ni con los botones.
class _DetailTopBar extends StatefulWidget {
  final Court court;
  final VoidCallback? onBack;
  const _DetailTopBar({required this.court, this.onBack});

  @override
  State<_DetailTopBar> createState() => _DetailTopBarState();
}

class _DetailTopBarState extends State<_DetailTopBar> {
  ScrollNotificationObserverState? _observer;
  bool _solid = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observer?.removeListener(_onScroll);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_onScroll);
  }

  void _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return;
    // Cuando la foto ya casi pasó por debajo de la barra.
    final solid = n.metrics.pixels > 200;
    if (solid != _solid) setState(() => _solid = solid);
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isFav =
        context.watch<FavoritesProvider>().isFavorite(widget.court.id);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      color: _solid ? AppColors.bg : AppColors.bg.withAlpha(0),
      padding: EdgeInsets.fromLTRB(
          16, MediaQuery.of(context).viewPadding.top + 8, 16, 8),
      child: Row(
        children: [
          _iconBtn(Icons.arrow_back, 'Volver', onTap: widget.onBack),
          const SizedBox(width: 8),
          Expanded(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: _solid ? 1 : 0,
              child: Text(
                widget.court.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.archivo(size: 16, weight: FontWeight.w800),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _iconBtn(
            isFav ? Icons.favorite : Icons.favorite_border,
            isFav ? 'Quitar de favoritos' : 'Guardar en favoritos',
            color: isFav ? AppColors.accent : AppColors.ink,
            onTap: () =>
                context.read<FavoritesProvider>().toggle(widget.court.id),
          ),
        ],
      ),
    );
  }
}

Widget _iconBtn(IconData icon, String label,
    {VoidCallback? onTap, Color color = AppColors.ink}) {
  return Semantics(
    button: true,
    label: label,
    child: PressableWidget(
      onTap: onTap,
      child: Container(
        width: 46,
        height: 46,
        decoration: const BoxDecoration(
          color: AppColors.bg,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: color, size: 22),
      ),
    ),
  );
}

/// Separación entre secciones del detalle: bastante más que la que hay entre un
/// título y lo suyo, para que se lea dónde empieza cada parte.
const double _gap = 36;

/// Dos o tres datos en columnas, con el valor grande y su nombre abajo. Lo usan
/// los datos de la cancha y los míos, así se leen igual.
class _FactRow extends StatelessWidget {
  final List<(String, String)> items;
  const _FactRow(this.items);

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Achica antes que cortar: "Competitivo" tiene que entrar.
                SizedBox(
                  height: 30,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      items[i].$1,
                      style:
                          AppText.archivo(size: 23, weight: FontWeight.w800),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  items[i].$2,
                  style: AppText.grotesk(
                      size: 14, color: AppColors.white(0.65), height: 1.25),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Texto de una sección que todavía no tiene nada.
Widget _emptyText(String text) => Text(
      text,
      style: AppText.grotesk(
          size: 15, color: AppColors.white(0.65), height: 1.4),
    );

/// Decoración compartida de los inputs de texto de los diálogos (reseña,
/// publicación, comentario). Rectángulo redondeado (no píldora), fondo hundido
/// más oscuro que el diálogo para dar profundidad, borde sutil que se acenta al
/// enfocar. Se centraliza acá para que los tres se vean igual.
InputDecoration _dialogFieldDecoration(String hint) {
  return InputDecoration(
    hintText: hint,
    hintStyle: AppText.grotesk(size: 13, color: AppColors.white(0.35)),
    filled: true,
    fillColor: AppColors.bg,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppShape.rField),
      borderSide: BorderSide(color: AppColors.white(0.08)),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppShape.rField),
      borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
    ),
  );
}

/// Sección de reseñas: lista las reseñas de la cancha desde Notion y permite
/// agregar una nueva (rating + comentario).
/// Sección de partidas públicas de una cancha: carga los pickups abiertos
/// (isPublic) y permite unirse directo, sin código de invitación. Quien ya
/// participa (o creó el pickup) abre el chat del pickup.
class _PublicPickupsSection extends StatefulWidget {
  final String courtId;
  const _PublicPickupsSection({required this.courtId});

  @override
  State<_PublicPickupsSection> createState() => _PublicPickupsSectionState();
}

class _PublicPickupsSectionState extends State<_PublicPickupsSection> {
  bool _loaded = false;
  String _joiningId = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    final provider = context.read<PickupsProvider>();
    await provider.loadPublicForCourt(widget.courtId, force: force);
    if (mounted) setState(() => _loaded = true);
  }

  List<Pickup> _list() {
    return context
        .watch<PickupsProvider>()
        .publicByCourt
        .where((p) => p.courtId == widget.courtId)
        .toList();
  }

  Future<void> _join(Pickup p) async {
    if (_joiningId.isNotEmpty) return;
    setState(() => _joiningId = p.pageId);
    final ctx = context;
    final email = ctx.read<Session>().email ?? '';
    final error = await ctx.read<PickupsProvider>().joinPublic(p, email);
    if (!ctx.mounted) return;
    if (error != null) {
      setState(() => _joiningId = '');
      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
        content: Text(error, style: AppText.grotesk(size: 13)),
        backgroundColor: AppColors.bg,
      ));
      return;
    }
    setState(() => _joiningId = '');
    // Aviso (con botón "Ir al chat") y caer directo en el chat del pickup.
    unawaited(NotificationsService.instance.showPickupChat(
        '¡Estás dentro! 🏀',
        'Tocá para ir al chat del pickup.',
        p.pageId));
    crewActivityNotifier.value = true;
    Navigator.of(ctx).push(MaterialPageRoute(
      builder: (_) => PickupChatScreen(pickupId: p.pageId),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final pickups = _list();
    final hasData = _loaded || pickups.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: _gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(child: SectionTitle(title: 'Pickups abiertos')),
              Semantics(
                button: true,
                label: 'Actualizar pickups',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _load(force: true),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 1, 0, 16),
                    child: Icon(Icons.refresh,
                        size: 22, color: AppColors.white(0.7)),
                  ),
                ),
              ),
            ],
          ),
          if (!hasData)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.white(0.4)),
              ),
            )
          else if (pickups.isEmpty)
            _emptyText('Todavía no hay ninguno en esta cancha. Podés armar el primero.')
          else
            ...pickups.map((p) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _PublicPickupRow(
                    pickup: p,
                    joining: _joiningId == p.pageId,
                    onJoin: () => _join(p),
                  ),
                )),
        ],
      ),
    );
  }
}

/// Fila de un pickup público: nombre, cupo, fecha y acción (UNIRME / LLENO /
/// ABRIR si ya participás o lo creaste).
class _PublicPickupRow extends StatelessWidget {
  final Pickup pickup;
  final bool joining;
  final VoidCallback onJoin;

  const _PublicPickupRow({
    required this.pickup,
    required this.joining,
    required this.onJoin,
  });

  @override
  Widget build(BuildContext context) {
    final myEmail = (context.read<Session>().email ?? '').trim().toLowerCase();
    final isCreator = pickup.isCreator(myEmail);
    final isMember = pickup.teamOf(myEmail) != null;
    final capacity = pickup.teamSize * 2;
    final count = pickup.teamAMembers.length + pickup.teamBMembers.length;
    final full = count >= capacity;
    final inIt = isCreator || isMember;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    pickup.title.isEmpty ? 'Pickup en la cancha' : pickup.title,
                    style:
                        AppText.archivo(size: 16, weight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(
                  '${_pickupWhen(pickup)} · $count de $capacity jugadores',
                  style:
                      AppText.grotesk(size: 14, color: AppColors.white(0.75)),
                ),
                // Resumen compacto de recompensas ("$5000 · remera").
                if (pickup.rewards.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Premio: ${pickup.rewards.map((r) => r.label).join(' · ')}',
                    style: AppText.grotesk(
                        size: 14,
                        weight: FontWeight.w600,
                        color: AppColors.accent),
                  ),
                ],
                // Pickup con configuraciones personalizadas (recompensa o
                // requisitos): badge para diferenciarlo de uno común.
                if (pickup.hasCustomConfig) ...[
                  const SizedBox(height: 2),
                  Text('Con reglas propias',
                      style: AppText.grotesk(
                          size: 14, color: AppColors.white(0.65))),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (inIt)
            _actionButton(
              label: 'Abrir',
              onTap: () {
                if (!requireOnline(context)) return;
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => PickupChatScreen(pickupId: pickup.pageId),
                ));
              },
            )
          else if (full)
            _actionButton(label: 'Completo', onTap: null)
          else
            _actionButton(
              label: 'Unirme',
              loading: joining,
              onTap: joining ? null : onJoin,
            ),
        ],
      ),
    );
  }

  Widget _actionButton({
    required String label,
    required VoidCallback? onTap,
    bool loading = false,
  }) {
    return PressableWidget(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44, minWidth: 84),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: onTap == null ? AppColors.white(0.12) : AppColors.accent,
          borderRadius: BorderRadius.circular(AppShape.rBtn),
        ),
        child: loading
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : Text(label,
                style: AppText.archivo(
                    size: 14,
                    weight: FontWeight.w800,
                    color: onTap == null
                        ? AppColors.white(0.65)
                        : AppColors.onAccent)),
      ),
    );
  }
}

/// Fecha legible de un pickup: "hoy 19:00", "mañana 19:00" o "02/08 19:00".
String _pickupWhen(Pickup p) {
  final d = DateTime.tryParse(p.dateTime ?? '');
  if (d == null) return 'sin fecha';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final hhmm =
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  if (day == today) return 'hoy $hhmm';
  if (day == today.add(const Duration(days: 1))) return 'mañana $hhmm';
  return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} $hhmm';
}

class _ReviewsSection extends StatefulWidget {
  final String courtId;
  const _ReviewsSection({required this.courtId});

  @override
  State<_ReviewsSection> createState() => _ReviewsSectionState();
}

class _ReviewsSectionState extends State<_ReviewsSection> {
  late Future<List<Review>> _future;

  @override
  void initState() {
    super.initState();
    _future = _fetch();
  }

  Future<List<Review>> _fetch() async {
    final courts = context.read<CourtsProvider>();
    try {
      final list =
          await context.read<CourtRatingService>().listReviews(widget.courtId);
      // Las estrellas de las tarjetas salen del catálogo: con la lista fresca
      // a mano (p. ej. tras dejar una reseña) se corrige esa cancha sin volver
      // a bajar el catálogo entero.
      final avg = list.isEmpty
          ? 0.0
          : list.fold<double>(0, (s, r) => s + r.rating) / list.length;
      courts.applyRating(widget.courtId, avg, list.length);
      return list;
    } catch (_) {
      return [];
    }
  }

  void _refresh() => setState(() => _future = _fetch());

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          title: 'Reseñas',
          right: 'Escribir',
          rightIcon: Icons.edit_outlined,
          onRight: () => _openReviewDialog(context),
        ),
        FutureBuilder<List<Review>>(
          future: _future,
          // Semilla del cache: si ya se cargaron antes, se ven al instante
          // (sin spinner) mientras se revalida en segundo plano.
          initialData: ApiCache.peek<List<Review>>(
              CourtRatingService.reviewsKey(widget.courtId)),
          builder: (context, snap) {
            if (!snap.hasData &&
                snap.connectionState == ConnectionState.waiting) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.white(0.4)),
                  ),
                ),
              );
            }
            // Ocultamos reseñas de usuarios bloqueados en este dispositivo.
            final blocked = context.watch<BlockedProvider>();
            final reviews = (snap.data ?? [])
                .where((r) => !blocked.isBlocked(r.userEmail))
                .toList();
            if (reviews.isEmpty) {
              return _emptyText('Todavía nadie la reseñó.');
            }
            return Column(
              children: [for (final r in reviews) _reviewCard(r)],
            );
          },
        ),
      ],
    );
  }

  Widget _reviewCard(Review r) {
    final session = context.read<Session>();
    final isAdmin = session.isAdmin;
    final myEmail = (session.email ?? '').trim().toLowerCase();
    final isMine = r.userEmail.trim().toLowerCase() == myEmail;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      // Card plana: fill sin borde (lenguaje editorial).
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (var i = 0; i < 5; i++)
                Icon(
                  i < r.rating.round() ? Icons.star_rounded : Icons.star_outline_rounded,
                  size: 16,
                  color: AppColors.accent,
                ),
              const Spacer(),
              // Reportar/bloquear la reseña de otro usuario (UGC). Con `child`
              // (no `icon`) el botón mide lo que mide el ícono: el IconButton
              // interno de `icon:` impone 48px y deformaba la card.
              if (!isMine && r.userEmail.isNotEmpty) ...[
                PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  color: AppColors.bgElev,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.more_horiz,
                        size: 16, color: AppColors.white(0.4)),
                  ),
                  onSelected: (v) {
                    if (v == 'report') _reportReview(r);
                    if (v == 'block') _blockReviewer(r);
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'report',
                      child: Row(children: [
                        Icon(Icons.flag_outlined, size: 16, color: AppColors.white(0.7)),
                        const SizedBox(width: 10),
                        Text('Reportar', style: AppText.grotesk(size: 13)),
                      ]),
                    ),
                    PopupMenuItem(
                      value: 'block',
                      child: Row(children: [
                        Icon(Icons.block, size: 16, color: AppColors.white(0.7)),
                        const SizedBox(width: 10),
                        Text('Bloquear usuario', style: AppText.grotesk(size: 13)),
                      ]),
                    ),
                  ],
                ),
                const SizedBox(width: 4),
              ],
              if (isAdmin)
                GestureDetector(
                  onTap: () => _deleteReview(r),
                  child: Icon(Icons.close, size: 16, color: AppColors.white(0.4)),
                ),
              if (isAdmin) const SizedBox(width: 8),
              Text(
                r.userHandle.isNotEmpty ? r.userHandle : r.userEmail.split('@').first,
                style: AppText.grotesk(size: 14, color: AppColors.white(0.65)),
              ),
            ],
          ),
          if (r.comment.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(r.comment, style: AppText.grotesk(size: 15, color: AppColors.white(0.9), height: 1.45)),
          ],
        ],
      ),
    );
  }

  Future<void> _reportReview(Review r) async {
    final me = (context.read<Session>().email ?? '').trim().toLowerCase();
    final ok = await ReportService.report(
      tipo: 'reseña',
      referencia: 'Autor: ${r.userHandle.isNotEmpty ? r.userHandle : r.userEmail} · "${r.comment}"',
      reportadoPor: me,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Gracias, revisaremos el reporte.'
              : 'No se pudo abrir el mail. Escribinos a $kSupportEmail.',
          style: AppText.grotesk(size: 13),
        ),
        backgroundColor: AppColors.bgElev,
      ),
    );
  }

  Future<void> _blockReviewer(Review r) async {
    await context.read<BlockedProvider>().block(r.userEmail);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Bloqueaste a ${r.userHandle.isNotEmpty ? r.userHandle : r.userEmail}. No verás más su contenido.',
            style: AppText.grotesk(size: 13)),
        backgroundColor: AppColors.bgElev,
      ),
    );
  }

  Future<void> _deleteReview(Review r) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text('Eliminar reseña',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text(
          '¿Eliminar la reseña de ${r.userHandle.isNotEmpty ? r.userHandle : r.userEmail.split('@').first}?',
          style: AppText.grotesk(size: 14, color: AppColors.white(0.7)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar',
                style: AppText.grotesk(size: 13, color: AppColors.white(0.5))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Eliminar',
                style: AppText.grotesk(size: 13, color: _danger, weight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      // El server valida: dueño de la reseña o admin.
      final ratings = context.read<CourtRatingService>();
      await runBusy(context,
          () => ratings.deleteReview(r.pageId, courtId: widget.courtId));
      if (mounted) {
        _refresh();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Reseña eliminada', style: AppText.grotesk(size: 13)),
            backgroundColor: AppColors.accent,
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _openReviewDialog(BuildContext context) async {
    final session = context.read<Session>();
    if (session.email == null) return;
    // Solo puede reseñar quien jugó al menos una vez en la cancha (evita
    // reseñas de gente que nunca pisó el lugar).
    final played =
        context.read<PlaySessionService>().secondsForCourt(widget.courtId) > 0;
    if (!played) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Jugá al menos una vez en esta cancha para dejar una reseña.',
            style: AppText.grotesk(size: 13),
          ),
          backgroundColor: AppColors.bgElev,
        ),
      );
      return;
    }
    int rating = 5;
    final commentCtrl = TextEditingController();
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        // El fondo/forma los pone el dialogTheme global (neobrutalista).
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Tu reseña', style: AppText.archivo(size: 18, weight: FontWeight.w800)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  for (var i = 1; i <= 5; i++)
                    PressableWidget(
                      onTap: () => setLocal(() => rating = i),
                      child: Icon(
                        i <= rating ? Icons.star_rounded : Icons.star_outline_rounded,
                        color: AppColors.accent,
                        size: 30,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: commentCtrl,
                maxLines: 3,
                style: AppText.grotesk(size: 14),
                cursorColor: AppColors.accent,
                decoration: _dialogFieldDecoration('Contá tu experiencia...'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: Text('Cancelar', style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
            ),
            TextButton(
              onPressed: saving
                  ? null
                  : () async {
                      setLocal(() => saving = true);
                      try {
                        // Email y handle salen del token en el server.
                        await context.read<CourtRatingService>().createReview(
                              widget.courtId,
                              rating: rating,
                              comment: commentCtrl.text.trim(),
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        _refresh();
                      } catch (_) {
                        setLocal(() => saving = false);
                      }
                    },
              // Spinner mientras publica: antes el botón solo se apagaba y el
              // label seguía diciendo "Publicar" (parecía que no había pasado
              // nada). Mismo patrón que el botón de publicación de al lado.
              child: saving
                  ? const BusySpinner(size: 16)
                  : Text('Publicar',
                      style: AppText.grotesk(
                          size: 13,
                          weight: FontWeight.w700,
                          color: AppColors.accent)),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Quién manda en la cancha esta temporada ─────────────────────────────────

/// Rey de la cancha (el jugador con más EXP) y clan que la tiene conquistada,
/// ambos de la TEMPORADA actual y agregados en el servidor. Van juntos porque
/// son la misma pregunta; el que no exista no se muestra.
class _CourtStandings extends StatefulWidget {
  final String courtId;
  const _CourtStandings({required this.courtId});

  @override
  State<_CourtStandings> createState() => _CourtStandingsState();
}

class _CourtStandingsState extends State<_CourtStandings> {
  Map<String, dynamic>? _king;
  Map<String, dynamic>? _clan;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!ApiConfig.isConfigured || !context.read<Session>().isLoggedIn) return;
    // Pintar al instante lo cacheado (aunque esté viejo), sin spinner.
    _king = CourtOwnerCache.peekKing(widget.courtId);
    _clan = CourtOwnerCache.peekOwner(widget.courtId);
    // Fresco → no toca la red; viejo/ausente → refresca en segundo plano.
    final king = await CourtOwnerCache.kingDataFor(widget.courtId);
    final clan = await CourtOwnerCache.ownerDataFor(widget.courtId);
    if (!mounted) return;
    setState(() {
      _king = king;
      _clan = clan;
    });
  }

  static String _str(Map<String, dynamic>? m, String k) =>
      (m?[k] ?? '').toString().trim();

  static int _points(Map<String, dynamic>? m) =>
      (m?['points'] as num?)?.round() ?? 0;

  @override
  Widget build(BuildContext context) {
    final handle = _str(_king, 'handle');
    final name = _str(_king, 'name');
    final king = name.isNotEmpty ? name : handle;
    final clan = _str(_clan, 'clan');
    if (king.isEmpty && clan.isEmpty) return const SizedBox.shrink();
    final myClan =
        (context.watch<Session>().profile?.clan ?? '').trim().toUpperCase();
    final mine = clan.isNotEmpty && clan == myClan;
    return Padding(
      padding: const EdgeInsets.only(top: _gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(title: 'Quién manda esta temporada'),
          if (king.isNotEmpty)
            _row(
              name: king,
              detail: handle.isNotEmpty && handle != king
                  ? 'Rey de la cancha · $handle'
                  : 'Rey de la cancha',
              points: _points(_king),
            ),
          if (king.isNotEmpty && clan.isNotEmpty) hairline(),
          if (clan.isNotEmpty)
            _row(
              name: '[$clan]',
              detail: mine ? 'La conquistó tu clan' : 'Clan que la conquistó',
              points: _points(_clan),
              highlight: mine,
            ),
        ],
      ),
    );
  }

  Widget _row({
    required String name,
    required String detail,
    required int points,
    bool highlight = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.display(
                    size: 26,
                    height: 1.15,
                    color: highlight ? AppColors.accent : AppColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(
                      size: 14, color: AppColors.white(0.65)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          _Exp(points),
        ],
      ),
    );
  }
}

/// EXP con separador de miles: "1.240 EXP".
String _thousands(int n) => n.toString().replaceAllMapped(
    RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]}.');

class _Exp extends StatelessWidget {
  final int points;
  final bool plus;
  const _Exp(this.points, {this.plus = false});

  @override
  Widget build(BuildContext context) => Text.rich(
        TextSpan(
          text: '${plus ? '+' : ''}${_thousands(points)}',
          children: [
            TextSpan(
              text: ' EXP',
              style: AppText.grotesk(
                size: 13,
                weight: FontWeight.w700,
                color: AppColors.white(0.65),
              ),
            ),
          ],
        ),
        style: AppText.archivo(size: 18, weight: FontWeight.w800),
      );
}

// ── Mis stats en esta cancha ────────────────────────────────────────────────

/// Card con el tiempo jugado y los puntos acumulados en ESTA cancha. El tiempo
/// es local (en vivo, incluye la sesión en curso); los puntos vienen de la DB
/// Partidos del backend (sobreviven reinstalaciones y no están capados a los
/// últimos 100 partidos del log). Se muestran DOS totales: el de la temporada
/// actual (lo que compite) y el histórico de por vida. Mientras la DB no
/// respondió —o si lo local supera lo subido (partidos pendientes de sync)— se
/// usa la suma local.
class _MyCourtStats extends StatefulWidget {
  final String courtId;
  const _MyCourtStats({required this.courtId});

  @override
  State<_MyCourtStats> createState() => _MyCourtStatsState();
}

class _MyCourtStatsState extends State<_MyCourtStats> {
  int? _dbPoints;
  int? _dbSeasonPoints;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _apply(Map<String, dynamic> r) {
    _dbPoints = (r['points'] as num?)?.toInt() ?? 0;
    _dbSeasonPoints = (r['seasonPoints'] as num?)?.toInt() ?? 0;
  }

  Future<void> _load() async {
    if (!ApiConfig.isConfigured || !context.read<Session>().isLoggedIn) return;
    final key = 'mypoints::${widget.courtId}';
    final cached = ApiCache.peek<Map<String, dynamic>>(key);
    // Aplicar lo cacheado ANTES del primer build (sin setState: estamos en el
    // flujo de initState). Si está fresco, no se toca la red.
    if (cached != null) _apply(cached);
    if (cached != null && ApiCache.isFresh(key, ApiCache.ttlMyPoints)) {
      return;
    }
    try {
      final r = await ApiClient().courtPoints(widget.courtId);
      final data = <String, dynamic>{
        'points': (r['points'] as num?)?.toInt() ?? 0,
        'seasonPoints': (r['seasonPoints'] as num?)?.toInt() ?? 0,
      };
      ApiCache.put(key, data);
      if (!mounted) return;
      setState(() => _apply(data));
    } catch (_) {/* sin red: queda el estimado local o lo cacheado */}
  }

  @override
  Widget build(BuildContext context) {
    final play = context.watch<PlaySessionService>();
    final secs = play.secondsForCourt(widget.courtId);
    final mine = play.log.where((e) => e.courtId == widget.courtId);
    final localPts = mine.fold(0, (a, e) => a + e.points);
    // Suma local de la temporada actual (fallback si la DB no respondió).
    final seasonStartMs =
        PlaySessionService.seasonStart().millisecondsSinceEpoch;
    final localSeasonPts = mine
        .where((e) => e.endedAtMillis >= seasonStartMs)
        .fold(0, (a, e) => a + e.points);
    final pts =
        _dbPoints == null || localPts > _dbPoints! ? localPts : _dbPoints!;
    final seasonPts = _dbSeasonPoints == null || localSeasonPts > _dbSeasonPoints!
        ? localSeasonPts
        : _dbSeasonPoints!;

    return Padding(
      padding: const EdgeInsets.only(top: _gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(title: 'Vos en esta cancha'),
          // Tres ceros no dicen nada: se dice qué falta para empezar a sumar.
          if (secs == 0 && pts == 0 && seasonPts == 0)
            _emptyText('Todavía no jugaste acá. Cuando vengas, la app registra '
                'tu sesión de juego sola.')
          else
            _FactRow([
              (_playedLabel(secs), 'Tiempo jugado'),
              (_thousands(seasonPts), 'EXP esta temporada'),
              (_thousands(pts), 'EXP en total'),
            ]),
        ],
      ),
    );
  }

  /// Tiempo total redondeado: "45 min", "3 h 20". Con segundos parecía un
  /// cronómetro corriendo.
  static String _playedLabel(int secs) {
    final h = secs ~/ 3600;
    final m = (secs % 3600) ~/ 60;
    if (h == 0) return '$m min';
    return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
  }
}

// ── Historial de partidos en esta cancha ────────────────────────────────────

/// Últimos partidos jugados en ESTA cancha, desde el log local del dispositivo
/// (mismo lenguaje que el historial del perfil). Sin partidos acá no se
/// muestra nada.
class _MyCourtHistory extends StatelessWidget {
  final String courtId;
  const _MyCourtHistory({required this.courtId});

  static const int _maxRows = 10;

  (Color, String) _resultStyle(PlayResult? r) {
    switch (r) {
      case PlayResult.win:
        return (AppColors.resultWin, 'Victoria');
      case PlayResult.loss:
        return (AppColors.resultLoss, 'Derrota');
      case PlayResult.tie:
        return (AppColors.white(0.7), 'Empate');
      case PlayResult.training:
        return (AppColors.resultTraining, 'Entrenamiento');
      case PlayResult.notCounted:
      case null:
        return (AppColors.white(0.65), 'Sin resultado');
    }
  }

  String _fmtDate(int millis) {
    final d = DateTime.fromMillisecondsSinceEpoch(millis);
    return '${d.day}/${d.month}/${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final matches = context
        .watch<PlaySessionService>()
        .log
        .where((e) => e.courtId == courtId)
        .toList();
    if (matches.isEmpty) return const SizedBox.shrink();

    final rows = <Widget>[];
    for (var i = 0; i < matches.length && i < _maxRows; i++) {
      if (i > 0) rows.add(Container(height: 1, color: AppColors.white(0.06)));
      rows.add(_row(matches[i]));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: _gap),
        const SectionTitle(title: 'Tus sesiones acá'),
        ...rows,
      ],
    );
  }

  Widget _row(PlaySession s) {
    final (color, label) = _resultStyle(s.displayResult);
    // Resultado, fecha y duración, y la EXP a la derecha (sin nombre de cancha:
    // ya estamos en su detalle).
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AppText.grotesk(
                      size: 16, weight: FontWeight.w700, color: color),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_fmtDate(s.endedAtMillis)} · ${PlaySessionService.fmt(s.seconds)}',
                  style: AppText.grotesk(
                      size: 14, color: AppColors.white(0.65)),
                ),
              ],
            ),
          ),
          if (s.points > 0) _Exp(s.points, plus: true),
        ],
      ),
    );
  }
}

// ── Publicaciones de la cancha ──────────────────────────────────────────────

class _PostsSection extends StatefulWidget {
  final String courtId;
  const _PostsSection({required this.courtId});

  @override
  State<_PostsSection> createState() => _PostsSectionState();
}

class _PostsSectionState extends State<_PostsSection> {
  late Future<List<CourtPost>> _future;
  List<CourtPost> posts = [];

  String get _cacheKey => 'posts::${widget.courtId}';

  @override
  void initState() {
    super.initState();
    // Semilla del cache para que los likes/comentarios tengan datos al toque.
    final cached = ApiCache.peek<List<CourtPost>>(_cacheKey);
    if (cached != null) posts = cached;
    _future = _fetch();
  }

  Future<List<CourtPost>> _fetch({bool force = false}) async {
    final cached = ApiCache.peek<List<CourtPost>>(_cacheKey);
    if (!force && cached != null && ApiCache.isFresh(_cacheKey, ApiCache.ttlPosts)) {
      posts = cached;
      return cached;
    }
    try {
      final data = await ApiClient().courtPosts(widget.courtId);
      final List rows = (data['items'] as List?) ?? [];
      final list = rows.map<CourtPost>((r) => CourtPost.fromApi(r)).toList();
      ApiCache.put(_cacheKey, list);
      if (mounted) setState(() => posts = list);
      return list;
    } catch (e) {
      debugPrint('courtPosts fetch error: $e');
      // Si hay algo cacheado (aunque viejo), mostrarlo en vez del error.
      if (cached != null) {
        posts = cached;
        return cached;
      }
      // Nada que mostrar: relanzar para la tarjeta de error con "Reintentar".
      rethrow;
    }
  }

  // Tras crear/borrar/comentar: invalidar el cache y traer fresco.
  void _refresh() {
    ApiCache.invalidate(_cacheKey);
    setState(() => _future = _fetch(force: true));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          title: 'Publicaciones',
          right: 'Publicar',
          rightIcon: Icons.add,
          onRight: () => _openPostDialog(context),
        ),
        FutureBuilder<List<CourtPost>>(
          future: _future,
          // Semilla del cache: reentrar a la cancha muestra los posts al toque.
          initialData: ApiCache.peek<List<CourtPost>>(_cacheKey),
          builder: (context, snap) {
            if (!snap.hasData &&
                snap.connectionState == ConnectionState.waiting) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: AppColors.white(0.4)),
                  ),
                ),
              );
            }
            if (snap.hasError) {
              return Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(AppShape.rCard),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'No se pudieron cargar las publicaciones.',
                      style: AppText.grotesk(
                          size: 13, color: AppColors.white(0.7)),
                    ),
                    const SizedBox(height: 10),
                    GestureDetector(
                      onTap: _refresh,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.refresh,
                              size: 16, color: AppColors.accent),
                          const SizedBox(width: 6),
                          Text(
                            'Reintentar',
                            style: AppText.grotesk(
                                size: 13,
                                weight: FontWeight.w700,
                                color: AppColors.accent),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }
            final blocked = context.watch<BlockedProvider>();
            final posts = (snap.data ?? [])
                .where((p) => !blocked.isBlocked(p.userEmail))
                .toList();
            if (posts.isEmpty) {
              return _emptyText('Todavía nadie publicó nada acá.');
            }
            return Column(
              children: [for (final p in posts) _postCard(p)],
            );
          },
        ),
      ],
    );
  }

  Widget _postCard(CourtPost p) {
    final session = context.read<Session>();
    final isAdmin = session.isAdmin;
    final myEmail = (session.email ?? '').trim().toLowerCase();
    final isMine = p.userEmail.trim().toLowerCase() == myEmail;
    final date = p.createdAt != null ? _fmtDate(p.createdAt!) : '';
    // Estado local del like: se captura por el StatefulBuilder y persiste entre
    // rebuilds. Antes se actualizaba `posts[idx]` pero se renderizaba desde `p`
    // (variable vieja), así que el ícono nunca cambiaba al dar like.
    bool liked = p.likedByMe;
    int likeCount = p.likeCount;
    bool liking = false;
    return StatefulBuilder(
      builder: (context, setLocal) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openPostDetail(p),
        child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(AppShape.rCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: autor + fecha + menú.
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.userHandle.isNotEmpty ? p.userHandle : 'Anon',
                        style: AppText.grotesk(
                            size: 13, weight: FontWeight.w700),
                      ),
                      if (date.isNotEmpty)
                        Text(date,
                            style: AppText.grotesk(
                                size: 10, color: AppColors.white(0.4))),
                    ],
                  ),
                ),
                if (!isMine && p.userEmail.isNotEmpty)
                  PopupMenuButton<String>(
                    padding: EdgeInsets.zero,
                    color: AppColors.bgElev,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.more_horiz,
                          size: 16, color: AppColors.white(0.4)),
                    ),
                    onSelected: (v) async {
                      if (v == 'report') {
                        // El messenger se resuelve ANTES del await: el context
                        // de acá es del StatefulBuilder de la card, que puede
                        // morir durante el reporte (la lista se recarga) y el
                        // `mounted` de esta sección no lo cubre.
                        final messenger = ScaffoldMessenger.of(context);
                        await ReportService.report(
                          tipo: 'publicación',
                          referencia: '${p.userHandle} — ${p.pageId}',
                          detalle: 'Publicación reportada desde detalle de cancha',
                        );
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text('Publicación reportada',
                                style: AppText.grotesk(size: 13)),
                            backgroundColor: AppColors.bgElev,
                          ),
                        );
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'report',
                        child: Text('Reportar',
                            style: AppText.grotesk(size: 13)),
                      ),
                    ],
                  )
                else if (isMine || isAdmin)
                  PressableWidget(
                    onTap: () async {
                      final confirm = await showDialog<bool>(
                        context: context,
                        builder: (_) => AlertDialog(
                          title: Text('Eliminar publicación',
                              style: AppText.archivo(
                                  size: 16, weight: FontWeight.w800)),
                          content: Text('¿Seguro que querés eliminar esta publicación?',
                              style: AppText.grotesk(size: 13)),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: Text('Cancelar',
                                  style: AppText.grotesk(
                                      size: 13, color: AppColors.white(0.6))),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: Text('Eliminar',
                                  style: AppText.grotesk(
                                      size: 13, color: _danger)),
                            ),
                          ],
                        ),
                      );
                      if (confirm == true && context.mounted) {
                        // El catch estaba vacío: si fallaba, el usuario no se
                        // enteraba de nada.
                        final done = await runBusy<bool>(
                          context,
                          () async {
                            await ApiClient().deletePost(p.pageId);
                            return true;
                          },
                          errorMessage: 'No se pudo eliminar la publicación.',
                        );
                        if (done == true) _refresh();
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.delete_outline,
                          size: 16, color: _danger),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            // Contenido (truncado; el detalle muestra todo).
            Text(
              p.content,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: AppText.grotesk(
                  size: 13, color: AppColors.white(0.85), height: 1.5),
            ),
            // Like + comentarios (abre el detalle).
            const SizedBox(height: 4),
            Row(
              children: [
                PressableWidget(
                  onTap: () async {
                    if (liking) return;
                    liking = true;
                    // Optimista: reflejar el toque al instante.
                    setLocal(() {
                      liked = !liked;
                      likeCount += liked ? 1 : -1;
                      if (likeCount < 0) likeCount = 0;
                    });
                    try {
                      final res = await ApiClient().togglePostLike(p.pageId);
                      final serverCount = (res['likeCount'] as num?)?.toInt();
                      final serverLiked = res['likedByMe'] as bool?;
                      AnalyticsService.event('post_like', {
                        'court_id': widget.courtId,
                        'liked': serverLiked ?? liked,
                      });
                      setLocal(() {
                        if (serverCount != null) likeCount = serverCount;
                        if (serverLiked != null) liked = serverLiked;
                      });
                      // Mirror al listado para que un rebuild externo no revierta.
                      final idx =
                          posts.indexWhere((x) => x.pageId == p.pageId);
                      if (idx >= 0) {
                        final old = posts[idx];
                        posts[idx] = CourtPost(
                          pageId: old.pageId,
                          courtId: old.courtId,
                          userEmail: old.userEmail,
                          userHandle: old.userHandle,
                          content: old.content,
                          createdAt: old.createdAt,
                          likeCount: likeCount,
                          likedByMe: liked,
                          comments: old.comments,
                        );
                      }
                    } catch (_) {
                      // Revertir el optimismo si falló.
                      setLocal(() {
                        liked = !liked;
                        likeCount += liked ? 1 : -1;
                        if (likeCount < 0) likeCount = 0;
                      });
                    } finally {
                      liking = false;
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          liked ? Icons.favorite : Icons.favorite_border,
                          size: 20,
                          color: liked
                              ? AppColors.accent
                              : AppColors.white(0.5),
                        ),
                        if (likeCount > 0) ...[
                          const SizedBox(width: 5),
                          Text(
                            '$likeCount',
                            style: AppText.grotesk(
                                size: 12,
                                weight: FontWeight.w600,
                                color: liked
                                    ? AppColors.accent
                                    : AppColors.white(0.5)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                PressableWidget(
                  onTap: () => _openPostDetail(p),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.mode_comment_outlined,
                            size: 18, color: AppColors.white(0.5)),
                        const SizedBox(width: 5),
                        Text(
                          p.comments.isEmpty
                              ? 'Comentar'
                              : '${p.comments.length} comentario${p.comments.length == 1 ? '' : 's'}',
                          style: AppText.grotesk(
                              size: 12,
                              weight: FontWeight.w600,
                              color: AppColors.white(0.5)),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        ),
      ),
    );
  }

  /// Abre el detalle de una publicación (fecha completa + lista de comentarios +
  /// input) en una hoja modal. Los cambios (like, nuevo comentario) vuelven por
  /// [onChanged] para mantener el listado en sync sin recargar todo.
  Future<void> _openPostDetail(CourtPost p) async {
    final session = context.read<Session>();
    final isAdmin = session.isAdmin;
    final myEmail = (session.email ?? '').trim().toLowerCase();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PostDetailSheet(
        post: p,
        isAdmin: isAdmin,
        myEmail: myEmail,
        onChanged: _applyPostUpdate,
        onDeleted: _refresh,
      ),
    );
  }

  /// Reemplaza una publicación en el listado (y en el cache) tras un cambio en
  /// el detalle, y repinta.
  void _applyPostUpdate(CourtPost updated) {
    final idx = posts.indexWhere((x) => x.pageId == updated.pageId);
    if (idx < 0) return;
    posts[idx] = updated;
    ApiCache.put(_cacheKey, posts);
    if (mounted) setState(() {});
  }

  String _fmtDate(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return '';
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
  }

  // ── Dialog: nueva publicación ────────────────────────────────────────────

  Future<void> _openPostDialog(BuildContext context) async {
    final session = context.read<Session>();
    if (session.email == null) return;
    // Solo puede publicar quien jugó al menos una vez en la cancha.
    final played =
        context.read<PlaySessionService>().secondsForCourt(widget.courtId) > 0;
    if (!played) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Jugá al menos una vez en esta cancha para publicar.',
            style: AppText.grotesk(size: 13),
          ),
          backgroundColor: AppColors.bgElev,
        ),
      );
      return;
    }
    final ctrl = TextEditingController();
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Nueva publicación',
              style: AppText.archivo(size: 18, weight: FontWeight.w800)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Una publicación por día en esta cancha.',
                style: AppText.grotesk(size: 12, color: AppColors.white(0.45)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                maxLines: 4,
                maxLength: 300,
                style: AppText.grotesk(size: 14),
                cursorColor: AppColors.accent,
                decoration: _dialogFieldDecoration('¿Qué pasó en la cancha?'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: Text('Cancelar',
                  style: AppText.grotesk(
                      size: 13, color: AppColors.white(0.6))),
            ),
            TextButton(
              onPressed: saving
                  ? null
                  : () async {
                      final text = ctrl.text.trim();
                      if (text.isEmpty) return;
                      setLocal(() => saving = true);
                      try {
                        await ApiClient().createPost(widget.courtId,
                            content: text);
                        AnalyticsService.event(
                            'post_create', {'court_id': widget.courtId});
                        if (ctx.mounted) Navigator.pop(ctx);
                        _refresh();
                      } catch (e) {
                        setLocal(() => saving = false);
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(
                              content: Text(
                                e.toString().contains('Ya publicaste hoy')
                                    ? 'Ya publicaste hoy en esta cancha.'
                                    : 'Error al publicar.',
                                style: AppText.grotesk(size: 13),
                              ),
                              backgroundColor: AppColors.bgElev,
                            ),
                          );
                        }
                      }
                    },
              child: saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.accent))
                  : Text('Publicar',
                      style: AppText.grotesk(
                          size: 13,
                          weight: FontWeight.w700,
                          color: AppColors.accent)),
            ),
          ],
        ),
      ),
    );
  }

}

/// Fecha corta dd/mm de una publicación/comentario.
String _fmtPostShortDate(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return '';
  return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
}

/// Fecha + hora completas (dd/mm/aaaa · hh:mm) para el detalle.
String _fmtPostDateTime(String iso) {
  final d = DateTime.tryParse(iso)?.toLocal();
  if (d == null) return '';
  final dd = d.day.toString().padLeft(2, '0');
  final mm = d.month.toString().padLeft(2, '0');
  final hh = d.hour.toString().padLeft(2, '0');
  final min = d.minute.toString().padLeft(2, '0');
  return '$dd/$mm/${d.year} · $hh:$min';
}

/// Hoja de detalle de una publicación: fecha completa, contenido, like y la
/// lista completa de comentarios con su input. Comentar es optimista (aparece
/// al instante). Los cambios vuelven al listado por [onChanged].
class _PostDetailSheet extends StatefulWidget {
  final CourtPost post;
  final bool isAdmin;
  final String myEmail;
  final void Function(CourtPost updated) onChanged;
  final VoidCallback onDeleted;
  const _PostDetailSheet({
    required this.post,
    required this.isAdmin,
    required this.myEmail,
    required this.onChanged,
    required this.onDeleted,
  });

  @override
  State<_PostDetailSheet> createState() => _PostDetailSheetState();
}

class _PostDetailSheetState extends State<_PostDetailSheet> {
  late List<PostComment> _comments;
  late bool _liked;
  late int _likeCount;
  bool _liking = false;
  bool _sending = false;
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _comments = List.of(widget.post.comments);
    _liked = widget.post.likedByMe;
    _likeCount = widget.post.likeCount;
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  CourtPost get _current => CourtPost(
        pageId: widget.post.pageId,
        courtId: widget.post.courtId,
        userEmail: widget.post.userEmail,
        userHandle: widget.post.userHandle,
        content: widget.post.content,
        createdAt: widget.post.createdAt,
        likeCount: _likeCount,
        likedByMe: _liked,
        comments: _comments,
      );

  Future<void> _toggleLike() async {
    if (_liking) return;
    _liking = true;
    setState(() {
      _liked = !_liked;
      _likeCount += _liked ? 1 : -1;
      if (_likeCount < 0) _likeCount = 0;
    });
    try {
      final res = await ApiClient().togglePostLike(widget.post.pageId);
      final c = (res['likeCount'] as num?)?.toInt();
      final l = res['likedByMe'] as bool?;
      AnalyticsService.event('post_like', {
        'court_id': widget.post.courtId,
        'liked': l ?? _liked,
      });
      setState(() {
        if (c != null) _likeCount = c;
        if (l != null) _liked = l;
      });
      widget.onChanged(_current);
    } catch (_) {
      setState(() {
        _liked = !_liked;
        _likeCount += _liked ? 1 : -1;
        if (_likeCount < 0) _likeCount = 0;
      });
    } finally {
      _liking = false;
    }
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final json =
          await ApiClient().addPostComment(widget.post.pageId, content: text);
      AnalyticsService.event(
          'post_comment', {'court_id': widget.post.courtId});
      final c = PostComment.fromApi(json);
      setState(() {
        _comments = [..._comments, c];
        _ctrl.clear();
        _sending = false;
      });
      widget.onChanged(_current);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(_scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
        }
      });
    } catch (_) {
      setState(() => _sending = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al comentar.',
                style: AppText.grotesk(size: 13)),
            backgroundColor: AppColors.bgElev,
          ),
        );
      }
    }
  }

  Future<void> _delete() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Eliminar publicación',
            style: AppText.archivo(size: 16, weight: FontWeight.w800)),
        content: Text('¿Seguro que querés eliminar esta publicación?',
            style: AppText.grotesk(size: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancelar',
                style:
                    AppText.grotesk(size: 13, color: AppColors.white(0.6))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Eliminar',
                style: AppText.grotesk(size: 13, color: _danger)),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      // El pop va afuera del overlay: adentro cerraría el overlay en vez del
      // sheet. El catch estaba vacío, así que un fallo era invisible.
      final done = await runBusy<bool>(
        context,
        () async {
          await ApiClient().deletePost(widget.post.pageId);
          return true;
        },
        errorMessage: 'No se pudo eliminar la publicación.',
      );
      if (done != true) return;
      if (mounted) Navigator.pop(context);
      widget.onDeleted();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isMine = widget.post.userEmail.trim().toLowerCase() == widget.myEmail;
    final dt =
        widget.post.createdAt != null ? _fmtPostDateTime(widget.post.createdAt!) : '';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        decoration: const BoxDecoration(
          color: AppColors.bgElev,
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Manija.
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.white(0.2),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            // Header: autor + fecha completa + eliminar.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.post.userHandle.isNotEmpty
                              ? widget.post.userHandle
                              : 'Anon',
                          style: AppText.grotesk(
                              size: 15, weight: FontWeight.w800),
                        ),
                        if (dt.isNotEmpty)
                          Text(dt,
                              style: AppText.grotesk(
                                  size: 11, color: AppColors.white(0.4))),
                      ],
                    ),
                  ),
                  if (isMine || widget.isAdmin)
                    PressableWidget(
                      onTap: _delete,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.delete_outline,
                            size: 18, color: _danger),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // Contenido completo.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.post.content,
                  style: AppText.grotesk(
                      size: 14, color: AppColors.white(0.9), height: 1.5),
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Like.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  PressableWidget(
                    onTap: _toggleLike,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _liked ? Icons.favorite : Icons.favorite_border,
                            size: 20,
                            color: _liked
                                ? AppColors.accent
                                : AppColors.white(0.5),
                          ),
                          if (_likeCount > 0) ...[
                            const SizedBox(width: 5),
                            Text('$_likeCount',
                                style: AppText.grotesk(
                                    size: 12,
                                    weight: FontWeight.w600,
                                    color: _liked
                                        ? AppColors.accent
                                        : AppColors.white(0.5))),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              height: 1,
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              color: AppColors.white(0.06),
            ),
            // Título comentarios.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Comentarios (${_comments.length})',
                    style: AppText.grotesk(
                        size: 12,
                        weight: FontWeight.w700,
                        color: AppColors.white(0.5))),
              ),
            ),
            // Lista.
            Flexible(
              child: _comments.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 24),
                      child: Text('Todavía no hay comentarios. ¡Sé el primero!',
                          style: AppText.grotesk(
                              size: 13, color: AppColors.white(0.4))),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 4),
                      itemCount: _comments.length,
                      itemBuilder: (_, i) => _CommentTile(_comments[i]),
                    ),
            ),
            // Input.
            Padding(
              padding: EdgeInsets.fromLTRB(
                  12, 8, 12, 8 + MediaQuery.of(context).padding.bottom),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      maxLength: 300,
                      minLines: 1,
                      maxLines: 4,
                      style: AppText.grotesk(size: 14),
                      cursorColor: AppColors.accent,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: _dialogFieldDecoration('Escribí un comentario...')
                          .copyWith(counterText: ''),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PressableWidget(
                    onTap: _sending ? null : _send,
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: BorderRadius.circular(AppShape.rField),
                      ),
                      child: _sending
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.black),
                            )
                          : const Icon(Icons.send_rounded,
                              size: 20, color: Colors.black),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Un comentario en el detalle de la publicación, con su propio estado de like.
class _CommentTile extends StatefulWidget {
  final PostComment comment;
  const _CommentTile(this.comment);

  @override
  State<_CommentTile> createState() => _CommentTileState();
}

class _CommentTileState extends State<_CommentTile> {
  late bool _liked;
  late int _likeCount;
  bool _liking = false;

  @override
  void initState() {
    super.initState();
    _liked = widget.comment.likedByMe;
    _likeCount = widget.comment.likeCount;
  }

  Future<void> _toggle() async {
    if (_liking) return;
    _liking = true;
    setState(() {
      _liked = !_liked;
      _likeCount += _liked ? 1 : -1;
      if (_likeCount < 0) _likeCount = 0;
    });
    try {
      final res = await ApiClient().toggleCommentLike(widget.comment.pageId);
      final c = (res['likeCount'] as num?)?.toInt();
      final l = res['likedByMe'] as bool?;
      setState(() {
        if (c != null) _likeCount = c;
        if (l != null) _liked = l;
      });
    } catch (_) {
      setState(() {
        _liked = !_liked;
        _likeCount += _liked ? 1 : -1;
        if (_likeCount < 0) _likeCount = 0;
      });
    } finally {
      _liking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.comment;
    final date = c.createdAt != null ? _fmtPostShortDate(c.createdAt!) : '';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.white(0.04),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.userHandle.isNotEmpty ? c.userHandle : 'Anon',
                  style: AppText.grotesk(size: 11, weight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  c.content,
                  style: AppText.grotesk(
                      size: 12, color: AppColors.white(0.7), height: 1.4),
                ),
                const SizedBox(height: 4),
                PressableWidget(
                  onTap: _toggle,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _liked ? Icons.favorite : Icons.favorite_border,
                          size: 14,
                          color:
                              _liked ? AppColors.accent : AppColors.white(0.4),
                        ),
                        if (_likeCount > 0) ...[
                          const SizedBox(width: 4),
                          Text('$_likeCount',
                              style: AppText.grotesk(
                                  size: 10,
                                  color: _liked
                                      ? AppColors.accent
                                      : AppColors.white(0.4))),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (date.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(date,
                  style:
                      AppText.grotesk(size: 9, color: AppColors.white(0.3))),
            ),
        ],
      ),
    );
  }
}
