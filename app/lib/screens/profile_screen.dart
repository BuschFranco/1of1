import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../data/health_summary.dart';
import '../data/achievements.dart';
import '../data/cosmetics.dart';
import '../data/courts.dart';
import '../data/game_insights.dart';
import '../data/legal_content.dart';
import '../data/models.dart';
import '../services/analytics_service.dart';
import '../services/api/api_client.dart';
import '../services/cache/api_cache.dart';
import '../services/api/api_config.dart';
import '../services/app_permissions.dart';
import '../services/blocked_provider.dart';
import '../services/courts_provider.dart';
import '../services/favorites_provider.dart';
import '../services/friends_service.dart';
import '../services/pickups_provider.dart';
import '../services/play_session_service.dart';
import '../services/profiles_provider.dart';
import '../services/report_service.dart';
import '../services/session.dart';
import '../services/sync_coordinator.dart';
import '../theme/app_fx.dart';
import '../theme/app_theme.dart';
import 'legal_screen.dart';
import 'notifications_screen.dart';
import 'match_detail_screen.dart';
import 'crew_screen.dart';
import 'game_stats_screen.dart';
import '../widgets/app_chip.dart';
import '../widgets/court_image.dart';
import '../widgets/app_tour.dart';
import '../widgets/permissions_modal.dart';
import '../widgets/pop_background.dart';
import '../widgets/body_fields.dart';
import '../widgets/busy_overlay.dart';
import '../widgets/offline_pill.dart';
import '../widgets/pressable_widget.dart';
import '../widgets/rating_badge.dart';
import '../widgets/season_banner.dart';
import '../widgets/reveal_on_scroll.dart';
import '../widgets/section_title.dart';

class ProfileScreen extends StatefulWidget {
  /// Abre el detalle de una cancha (al tocar un favorito).
  final ValueChanged<String>? onSelectCourt;

  /// Subpestaña activa (0 = Perfil, 1 = Amigos, 2 = Crew). Si viene dada, el estado lo
  /// controla el padre (para poder cambiarla con swipe desde el shell); si es
  /// null, la pantalla la maneja internamente.
  final int? activeTab;
  final ValueChanged<int>? onTabChange;

  const ProfileScreen({
    super.key,
    this.onSelectCourt,
    this.activeTab,
    this.onTabChange,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  int _localTab = 0; // 0 = Perfil, 1 = Amigos, 2 = Crew (fallback si no lo controla el padre)

  int get _tab => widget.activeTab ?? _localTab;

  void _setTab(int idx) {
    if (widget.onTabChange != null) {
      widget.onTabChange!(idx);
    } else {
      setState(() => _localTab = idx);
    }
  }

  // Ancla de la sección "Últimos partidos" para hacer scroll hacia ella al
  // tocar el mazo de puntos que va debajo del nivel.
  final GlobalKey _historyKey = GlobalKey();
  final ScrollController _scrollCtrl = ScrollController();

  // Historial paginado: el log llega a 100 partidos y mostrarlos todos de una
  // hace una lista interminable de scrollear. De a tandas también evita
  // construir 100 filas de golpe cuando el usuario llega al final.
  static const int _historyPreview = 5;
  static const int _historyPage = 10;
  int _historyShown = _historyPreview;

  // Amigos cargados una vez al entrar al perfil: alimentan la POSICIÓN del
  // botón Ranking y la hoja se abre sin recargar. `_rankBusy` evita abrir
  // varios modales si el usuario toca el botón repetidamente.
  List<_RankFriend> _rankFriends = const [];
  bool _rankFriendsLoaded = false;
  bool _rankBusy = false;

  // Para recargar amigos/ranking cuando vuelve la conexión (modo offline).
  late bool _wasOffline = context.read<Session>().offline;

  @override
  void initState() {
    super.initState();
    TourKeys.profileScroll = _scrollCtrl; // el tour del Perfil scrollea
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadRankFriends());
  }

  void _watchReconnect() {
    final offline = context.select<Session, bool>((s) => s.offline);
    if (_wasOffline && !offline) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<ProfilesProvider>().load(force: true);
        _loadRankFriends();
      });
    }
    _wasOffline = offline;
  }

  @override
  void dispose() {
    if (identical(TourKeys.profileScroll, _scrollCtrl)) {
      TourKeys.profileScroll = null;
    }
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// Carga los amigos (con sus puntos de perfil) para calcular mi posición en
  /// el ranking entre amigos y para abrir la hoja al instante.
  Future<void> _loadRankFriends() async {
    final session = context.read<Session>();
    final friendsService = FriendsService();
    if (session.email == null || !friendsService.isConfigured) {
      if (mounted) setState(() => _rankFriendsLoaded = true);
      return;
    }
    try {
      final friends = await friendsService.listFriends(session.email!);
      if (!mounted) return;
      final profiles = context.read<ProfilesProvider>();
      final data = <_RankFriend>[
        for (final f in friends)
          _RankFriend(
            name: f.friendName.isNotEmpty ? f.friendName : f.friendHandle,
            handle: f.friendHandle,
            email: f.friendEmail.trim().toLowerCase(),
            totalPoints: profiles.byEmail(f.friendEmail)?.points ?? 0,
          ),
      ];
      setState(() {
        _rankFriends = data;
        _rankFriendsLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _rankFriendsLoaded = true);
    }
  }

  /// Mi puesto (1-based) entre amigos por puntos totales.
  int _friendRank(int myPoints) {
    var rank = 1;
    for (final f in _rankFriends) {
      if (f.totalPoints > myPoints) rank++;
    }
    return rank;
  }

  /// Abre la hoja de ranking con guard: ignora taps mientras ya está abriendo.
  Future<void> _openRanking(BuildContext context) async {
    if (_rankBusy) return;
    setState(() => _rankBusy = true);
    try {
      await _showRanking(context);
    } finally {
      if (mounted) setState(() => _rankBusy = false);
    }
  }

  /// Lleva la vista a "Últimos partidos" (se toca el mazo de EXP del nivel).
  ///
  /// Va en dos pasos porque `ListView(children:)` **no monta todos sus hijos**:
  /// su delegate solo infla los elementos que entran en el viewport, así que
  /// mientras el historial está fuera de pantalla su Element no existe y el
  /// GlobalKey no tiene context (ensureVisible no tendría a dónde ir).
  ///
  /// 1) Se scrollea al final, que es donde vive el historial (última sección del
  ///    perfil). Eso lo monta.
  /// 2) Con el Element ya creado, se ajusta con ensureVisible para dejar el
  ///    título arriba en vez del final de la lista.
  Future<void> _scrollToHistory() async {
    if (!_scrollCtrl.hasClients) return;
    const curve = Curves.easeOutCubic;

    if (_historyKey.currentContext == null) {
      await _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent,
        duration: const Duration(milliseconds: 400),
        curve: curve,
      );
      if (!mounted) return;
      // El montaje del hijo ocurre durante el frame del scroll: esperamos uno
      // para que el GlobalKey ya tenga context.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }

    final ctx = _historyKey.currentContext;
    // El guard va sobre el context del key, no sobre el del State: es ese el
    // que se usa después del gap async.
    if (ctx == null || !ctx.mounted) return;
    await Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 300),
      curve: curve,
      alignment: 0.05,
    );
  }

  @override
  Widget build(BuildContext context) {
    _watchReconnect();
    final session = context.watch<Session>();
    final profile = session.profile ?? const Profile(name: 'Invitado');

    // Fondo elegido por el usuario (tuerquita → Fondo del perfil); default oliva.
    final bg = AppColors.profileBg(session.profileBg);
    return Container(
      color: bg,
      child: Stack(
        children: [
          Positioned.fill(child: PopBackground(color: bg)),
          _tab == 0
              ? _profileView(profile)
              : Column(
                  children: [
                    const SizedBox(height: 56),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Perfil',
                            style: AppText.display(
                              size: 30,
                              weight: FontWeight.w900,
                              letterSpacing: -0.01,
                            ),
                          ),
                          Row(
                            children: [
                              _notifButton(context),
                              const SizedBox(width: 8),
                                if (context.read<Session>().isLoggedIn)
                                PressableWidget(
                                  onTap: () => _openSettings(context, profile),
                                  child: Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: AppColors.bgElev,
                                      borderRadius:
                                          BorderRadius.circular(AppShape.rBtn),
                                      border: Border.all(
                                          color: AppColors.white(0.25), width: 1.5),
                                    ),
                                    child: const Icon(Icons.settings_outlined,
                                        color: AppColors.ink, size: 18),
                                  ),
                                ),
                              const SizedBox(width: 8),
                              PressableWidget(
                                onTap: () => _confirmLogout(context),
                                child: Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: AppColors.bgElev,
                                    borderRadius:
                                        BorderRadius.circular(AppShape.rBtn),
                                    border: Border.all(
                                        color: AppColors.white(0.25), width: 1.5),
                                  ),
                                  child: const Icon(Icons.logout,
                                      color: AppColors.ink, size: 18),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: _tabs(),
                    ),
                    const SizedBox(height: 16),
                    Expanded(
                      child: _tab == 2
                          ? const CrewScreen(topPadding: 0, embedded: true)
                          : _FriendsTab(profile: profile),
                    ),
                  ],
                ),
        ],
      ),
    );
  }

  /// Botón de campana con badge de notificaciones sin leer + invitaciones
  /// pendientes a pickup. Abre el listado.
  Widget _notifButton(BuildContext context) {
    final myEmail = (context.read<Session>().email ?? '').trim().toLowerCase();
    final invites =
        context.watch<PickupsProvider>().pendingInvitesFor(myEmail).length;
    final unread = context.watch<PlaySessionService>().unreadCount + invites;
    return PressableWidget(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const NotificationsScreen()),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.bgElev,
              borderRadius: BorderRadius.circular(AppShape.rBtn),
              border: Border.all(color: AppColors.white(0.25), width: 1.5),
            ),
            child: const Icon(Icons.notifications_outlined,
                color: AppColors.ink, size: 18),
          ),
          if (unread > 0)
            Positioned(
              top: -4,
              right: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: BorderRadius.circular(AppShape.rChip),
                  border: Border.all(color: AppColors.bg, width: 1),
                ),
                alignment: Alignment.center,
                child: Text(
                  unread > 9 ? '9+' : '$unread',
                  style: AppText.grotesk(
                    size: 9,
                    weight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tabs() {
    // Selector pill retro-pop: papel + borde negro + sombra dura.
    return Container(
      key: TourKeys.profileTabs,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.paper,
        borderRadius: BorderRadius.circular(AppShape.rBtn),
        border: Border.all(color: AppColors.line, width: 1),
      ),
      child: Row(
        children: [
          _tabBtn('Perfil', 0),
          _tabBtn('Amigos', 1),
          _tabBtn('Crew', 2),
        ],
      ),
    );
  }

  Widget _tabBtn(String label, int idx) {
    final active = _tab == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => _setTab(idx),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: active ? AppColors.accent : Colors.transparent,
            // Radio chip por estar anidado dentro del selector rBtn.
            borderRadius: BorderRadius.circular(AppShape.rChip),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: AppText.grotesk(
              size: 13,
              weight: FontWeight.w700,
              color: active ? Colors.white : AppColors.ink,
            ),
          ),
        ),
      ),
    );
  }

  Widget _profileView(Profile profile) {
    final ps = context.watch<PlaySessionService>();
    return ListView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.only(top: 4, bottom: 180),
      clipBehavior: Clip.none,
      children: [
        const SizedBox(height: 56),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Perfil',
                style: AppText.display(
                  size: 30,
                  weight: FontWeight.w900,
                  letterSpacing: -0.01,
                ),
              ),
              Row(
                children: [
                  KeyedSubtree(
                      key: TourKeys.profileNotif,
                      child: _notifButton(context)),
                  const SizedBox(width: 8),
                    if (context.read<Session>().isLoggedIn)
                    PressableWidget(
                      key: TourKeys.profileSettings,
                      onTap: () => _openSettings(context, profile),
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.bgElev,
                          borderRadius:
                              BorderRadius.circular(AppShape.rBtn),
                          border: Border.all(
                              color: AppColors.white(0.25), width: 1.5),
                        ),
                        child: const Icon(Icons.settings_outlined,
                            color: AppColors.ink, size: 18),
                      ),
                    ),
                  const SizedBox(width: 8),
                  PressableWidget(
                    onTap: () => _confirmLogout(context),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppColors.bgElev,
                        borderRadius:
                            BorderRadius.circular(AppShape.rBtn),
                        border: Border.all(
                            color: AppColors.white(0.25), width: 1.5),
                      ),
                      child: const Icon(Icons.logout,
                          color: AppColors.ink, size: 18),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: _tabs(),
        ),
        const SizedBox(height: 16),
        RevealOnScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                _avatar(profile),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        // Sin halo: es un nombre de largo variable, no un
                        // titular de marca; el glow acá competiría con el
                        // avatar y los chips de identidad de al lado.
                        profile.name.isEmpty ? 'Jugador' : profile.name,
                        style: AppText.archivo(
                          size: 24,
                          weight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              [
                                if (profile.handle.isNotEmpty) profile.handle,
                                if (profile.city.isNotEmpty) profile.city,
                              ].join(' · '),
                              style: AppText.grotesk(size: 12, color: AppColors.white(0.5)),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (context.read<Session>().isLoggedIn) ...[
                            const SizedBox(width: 6),
                            PressableWidget(
                              onTap: () => _editHandle(context, profile.handle),
                              child: Icon(Icons.edit, size: 13, color: AppColors.accent),
                            ),
                          ],
                        ],
                      ),
                      // Peso y sexo (locales, para estimar calorías). Se editan
                      // con el mismo lápiz del handle.
                      const SizedBox(height: 3),
                      Text(
                        BodyFields.summary(context.watch<Session>().bodyWeight,
                                context.watch<Session>().bodySex) ??
                            'Sin especificar',
                        style: AppText.grotesk(
                            size: 12, color: AppColors.white(0.5)),
                      ),
                      _identityBadges(profile),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (context.read<Session>().isLoggedIn)
          RevealOnScroll(
            child: Column(
              children: [
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: PressableWidget(
                    key: TourKeys.profileClan,
                    onTap: () => _editClanBadge(context, profile),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                      // Fila plana estilo settings: solo fill sutil, sin borde
                      // ni sombra dura (menos "caja").
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: BorderRadius.circular(AppShape.rCard),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.shield_outlined,
                              size: 18, color: AppColors.white(0.5)),
                          const SizedBox(width: 12),
                          Text('Insignia de Clan',
                              style: AppText.grotesk(size: 14, weight: FontWeight.w600)),
                          const Spacer(),
                          Text(
                            profile.clan.isEmpty ? 'Definir' : profile.clan,
                            style: AppText.grotesk(size: 13, color: AppColors.white(0.5)),
                          ),
                          const SizedBox(width: 6),
                          Icon(Icons.chevron_right, size: 18, color: AppColors.white(0.4)),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        const SizedBox(height: 24),
        RevealOnScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: KeyedSubtree(
                key: TourKeys.profileLevel, child: _levelWithHistory()),
          ),
        ),
        const SizedBox(height: 10),
        RevealOnScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: KeyedSubtree(
                key: TourKeys.profileStats, child: _statsGrid()),
          ),
        ),
        if (ps.log.isNotEmpty || ps.hasUserStats) ...[
          const SizedBox(height: 16),
          RevealOnScroll(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _gameStatsCard(ps),
            ),
          ),
        ],
        if (ps.hasHealthStats) ...[
          const SizedBox(height: 16),
          RevealOnScroll(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _healthStatsCard(ps),
            ),
          ),
        ],
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RevealOnScroll(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionTitle(title: 'Canchas más jugadas'),
                    _topCourtsSection(),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              RevealOnScroll(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionTitle(title: 'Favoritos'),
                    _favoritesSection(),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              // Key AFUERA del RevealOnScroll (ver el comentario del ancla del
              // historial más abajo): adentro, la posición pintada miente.
              KeyedSubtree(
                key: TourKeys.profileTitles,
                child: RevealOnScroll(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(title: 'Títulos'),
                      _titlesSection(profile),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              KeyedSubtree(
                key: TourKeys.profileAchievements,
                child: RevealOnScroll(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(title: 'Logros'),
                      _achievementsSection(),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              // El ancla del scroll va AFUERA del RevealOnScroll: ese widget
              // desplaza a su hijo con un SlideTransition cuyo offset es una
              // FRACCIÓN del alto del hijo (12x), así que mientras la sección no
              // se reveló su contenido está renderizado miles de píxeles más
              // abajo. Scrollable.ensureVisible lee la posición renderizada, no
              // la del layout, y con el key adentro apuntaba a la nada.
              KeyedSubtree(
                key: _historyKey,
                child: RevealOnScroll(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SectionTitle(title: 'Últimas sesiones'),
                      _historySection(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _avatar(Profile profile) {
    final color = clanColor(profile.avatarColor);
    final textColor = clanTextColor(profile.clanTextColor);
    final hasClan = profile.clan.trim().isNotEmpty;
    // La insignia de clan tiene prioridad como "imagen de perfil"; si no hay
    // clan caemos a la foto subida y, en último caso, a la inicial del nombre.
    final useImage = !hasClan && profile.avatar.isNotEmpty;
    final label = hasClan
        ? profile.clan.trim().toUpperCase()
        : (profile.name.isNotEmpty ? profile.name[0] : '?').toUpperCase();
    final inner = Container(
      width: 84,
      height: 84,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // Avatar neobrutalista: relleno plano del color del clan, borde negro
        // puro y sombra dura chica (sin degradado ni glow).
        borderRadius: BorderRadius.circular(AppShape.rCard),
        border: Border.all(color: AppColors.line, width: 1),
        // El color queda de fondo también con foto: sin red (modo offline) la
        // foto no carga y antes quedaba un cuadro vacío.
        color: color,
        image: useImage
            ? DecorationImage(
                image: NetworkImage(profile.avatar),
                fit: BoxFit.cover,
                onError: (_, _) {})
            : null,
      ),
      child: useImage
          ? null
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: hasClan
                      ? clanFontStyle(profile.clanFont,
                          size: 30, color: textColor)
                      : AppText.display(
                          size: 36, weight: FontWeight.w900, color: textColor),
                ),
              ),
            ),
    );
    return framedAvatar(frameById(profile.avatarFrame), AppShape.rCard, inner);
  }

  /// Tarjeta de nivel (encabeza el mazo de sesiones): plana, sin borde
  /// blanco, sombra dura ni escudo. Fondo SÓLIDO: el mazo va detrás y no debe
  /// transparentarse.
  Widget _levelCard() {
    final pts = context.watch<PlaySessionService>().points;
    final lvl = levelForPoints(pts);
    final start = pointsForLevel(lvl);
    final next = pointsForLevel(lvl + 1);
    final progress = ((pts - start) / (next - start)).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: AppColors.paper,
        borderRadius: BorderRadius.circular(AppShape.rCard),
        border: Border.all(color: AppColors.white(0.08), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('Nivel $lvl',
                  style: AppText.archivo(size: 18, weight: FontWeight.w800)),
              const Spacer(),
              Text('$pts EXP',
                  style: AppText.grotesk(
                      size: 13,
                      weight: FontWeight.w600,
                      color: AppColors.white(0.6))),
            ],
          ),
          const SizedBox(height: 12),
          // Barra fina con su fondo visible (antes el fondo no se veía y la
          // barra parecía una píldora suelta).
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 6,
              child: Stack(
                children: [
                  Positioned.fill(
                      child: ColoredBox(color: AppColors.white(0.1))),
                  FractionallySizedBox(
                    widthFactor: progress == 0 ? 0.001 : progress,
                    heightFactor: 1,
                    child: const ColoredBox(color: AppColors.accent),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text.rich(
            TextSpan(
              text: 'Faltan ',
              style: AppText.grotesk(size: 12, color: AppColors.white(0.5)),
              children: [
                TextSpan(
                  text: '${next - pts} EXP',
                  style: AppText.grotesk(
                      size: 12, weight: FontWeight.w700, color: AppColors.ink),
                ),
                TextSpan(text: ' para el nivel ${lvl + 1}'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Nivel + mini historial de los últimos 3 partidos. El historial se
  /// renderiza como un mazo de cartas que sale de DETRÁS del nivel: pegado y
  /// solapado, cada partido detrás del anterior, más angosto y más transparente
  /// a medida que se aleja (el 3ro casi no se ve). El nivel queda siempre por
  /// encima.
  Widget _levelWithHistory() {
    final log = context.watch<PlaySessionService>().log;
    final recent = log.where((e) => e.result != null).take(3).toList();
    final levelCard = _levelCard();
    if (recent.isEmpty) return levelCard;

    const cardH = 48.0; // alto de cada carta
    const peek = 34.0; // cuánto asoma cada carta por debajo de la anterior
    const overlap = 14.0; // cuánto se mete la 1ra carta debajo del nivel
    // Más angostas y más transparentes hacia el final (pero el último todavía
    // legible: asoma lo suficiente para ver su info).
    const widths = [0.94, 0.85, 0.76];
    const opacities = [1.0, 0.62, 0.34];

    final n = recent.length;
    final stackH = cardH + peek * (n - 1);

    // El gesto envuelve el Stack COMPLETO, no solo el mazo: en un Stack el
    // último hijo gana el hit-test, y el Column del nivel se pinta después, así
    // que envolviendo solo el mazo la única zona tocable era la franja que
    // asoma por debajo del nivel.
    return PressableWidget(
      onTap: _scrollToHistory,
      scale: 0.98, // el bloque es grande: el 0.95 por defecto se nota demasiado
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Mazo, anclado al fondo del Stack para que su parte superior quede
          // tapada por el nivel (que se pinta después, encima).
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SizedBox(
              height: stackH,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // De atrás (último, transparente) hacia adelante (más reciente).
                  for (var i = n - 1; i >= 0; i--)
                    Positioned(
                      top: peek * i,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: FractionallySizedBox(
                          widthFactor: widths[i],
                          child: Opacity(
                            opacity: opacities[i],
                            child: _recentPointsRow(recent[i], cardH),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // Nivel encima + espacio reservado para la parte visible del mazo.
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              levelCard,
              SizedBox(height: stackH - overlap),
            ],
          ),
        ],
      ),
    );
  }

  /// Fondo de una carta del mazo según el resultado: rojo si perdió, verde si
  /// ganó, naranja si fue entrenamiento, gris si empató; sin info queda neutro.
  Color _resultBg(PlayResult? r) {
    // Fondo SÓLIDO con un tinte suave del color de resultado sobre papel.
    const base = AppColors.paper;
    switch (r) {
      case PlayResult.win:
        return Color.alphaBlend(AppColors.resultWin.withAlpha(30), base);
      case PlayResult.loss:
        return Color.alphaBlend(AppColors.resultLoss.withAlpha(30), base);
      case PlayResult.tie:
        return Color.alphaBlend(AppColors.black(0.06), base);
      case PlayResult.training:
        return Color.alphaBlend(AppColors.resultTraining.withAlpha(30), base);
      default:
        return base;
    }
  }

  Widget _recentPointsRow(PlaySession s, double height) {
    final (color, label) = _resultStyle(s.displayResult);
    // Carta plana del mazo: tinte de resultado + hairline sutil para definir el
    // solape; el resultado es un dot+etiqueta, sin chip con borde.
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _resultBg(s.displayResult),
        border: Border.all(color: AppColors.white(0.08), width: 1),
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      child: Row(
        children: [
          _flatChip(color, label),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              s.courtName.isEmpty ? 'Cancha' : s.courtName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.grotesk(size: 13, weight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          Text('+${s.points} EXP',
              style: AppText.grotesk(
                  size: 12.5,
                  weight: FontWeight.w600,
                  color: AppColors.white(0.65))),
        ],
      ),
    );
  }

  /// Ranking de las 3 canchas más jugadas (por tiempo) + el tiempo total como
  /// dato aislado y pequeño debajo.
  Widget _topCourtsSection() {
    final ps = context.watch<PlaySessionService>();
    // breakdown viene ordenado de mayor a menor tiempo: tomamos el top 3.
    final top = ps.breakdown.where((e) => e.seconds > 0).take(3).toList();
    if (top.isEmpty) {
      return _emptyCard('Todavía no jugaste en ninguna cancha.');
    }
    return Column(
      children: [
        _sectionCard([
          for (var i = 0; i < top.length; i++) _topCourtRow(i + 1, top[i]),
        ]),
        const SizedBox(height: 12),
        _totalTimeInline(ps.totalSeconds),
      ],
    );
  }

  /// Colores de podio para el puesto (1º oro, 2º plata, 3º bronce).
  Color _rankColor(int rank) {
    switch (rank) {
      case 1:
        return const Color(0xFFFFD24A); // oro
      case 2:
        return const Color(0xFFC9D1D9); // plata
      default:
        return const Color(0xFFCD8B5B); // bronce
    }
  }

  Widget _topCourtRow(int rank, ({String courtId, String name, int seconds}) e) {
    final color = _rankColor(rank);
    // Fila plana: el puesto es tipografía en color de podio, sin medalla-box.
    return GestureDetector(
      onTap: () => widget.onSelectCourt?.call(e.courtId),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              child: Text('$rank',
                  style: AppText.archivo(
                      size: 14, weight: FontWeight.w900, color: color)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                e.name.isEmpty ? 'Cancha' : e.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.grotesk(size: 13, weight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              PlaySessionService.fmt(e.seconds),
              style: AppText.grotesk(
                  size: 13, weight: FontWeight.w700, color: AppColors.accent),
            ),
          ],
        ),
      ),
    );
  }

  /// Tiempo total jugado como dato chico y aislado (debajo del ranking).
  Widget _totalTimeInline(int total) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, left: 2),
      child: Row(
        children: [
          Icon(Icons.timer_outlined, size: 13, color: AppColors.white(0.4)),
          const SizedBox(width: 6),
          Text(
            'Tiempo total jugado · ${PlaySessionService.fmt(total)}',
            style: AppText.grotesk(size: 11, color: AppColors.white(0.45)),
          ),
        ],
      ),
    );
  }

  /// Stats 2×2 en UNA sola card con hairlines internas (antes eran 4 boxes
  /// bordeados con tile de ícono cada uno). Lo destacado es el VALOR, no el box.
  Widget _statsGrid() {
    final ps = context.watch<PlaySessionService>();

    Widget cell(String label, String value, IconData icon,
        {bool accent = false, VoidCallback? onTap, bool loading = false}) {
      final content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(label,
                    style: AppText.grotesk(
                        size: 12,
                        weight: FontWeight.w600,
                        color: AppColors.white(0.55))),
                if (onTap != null) ...[
                  const Spacer(),
                  Icon(Icons.chevron_right,
                      size: 14, color: AppColors.white(0.3)),
                ],
              ],
            ),
            const SizedBox(height: 6),
            // Mientras carga (abriendo la hoja) muestra un spinner en vez del
            // valor: evita que el usuario toque de nuevo y abra varios modales.
            loading
                ? SizedBox(
                    height: 22,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: AppColors.accent),
                      ),
                    ),
                  )
                : Text(value,
                    style: AppText.archivo(
                        size: 22,
                        weight: FontWeight.w900,
                        height: 1.0,
                        color: accent ? AppColors.accent : AppColors.ink)),
          ],
        ),
      );
      if (onTap == null) return content;
      return GestureDetector(
          onTap: onTap, behavior: HitTestBehavior.opaque, child: content);
    }

    Widget vDiv() => Container(width: 1, color: AppColors.white(0.06));

    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          IntrinsicHeight(
            child: Row(
              children: [
                Expanded(
                    child: cell('Partidos', '${ps.totalPlays}',
                        Icons.sports_basketball, accent: true)),
                vDiv(),
                Expanded(
                    child: cell('Canchas', '${ps.uniqueCourtsCount}',
                        Icons.place_outlined, accent: true)),
              ],
            ),
          ),
          _hairline(),
          IntrinsicHeight(
            child: Row(
              children: [
                Expanded(
                    child: cell(
                        'Racha', '${ps.streak}', Icons.local_fire_department,
                        accent: true, onTap: () => _showStreaks(context))),
                vDiv(),
                Expanded(
                    child: cell(
                        'Ranking',
                        _rankFriendsLoaded
                            ? '#${_friendRank(ps.points)}'
                            : '—',
                        Icons.leaderboard_rounded,
                        loading: _rankBusy,
                        onTap: () => _openRanking(context))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  PlayStats _statsOf(PlaySessionService ps) => PlayStats(
        partidos: ps.totalPlays,
        canchas: ps.uniqueCourtsCount,
        victorias: ps.wins,
        maxRacha: ps.bestStreak,
        segundos: ps.totalSeconds,
        entrenamientos: ps.trainings,
        victoriasAnio: ps.winsLastYear,
        nivel: ps.level,
      );

  PlayStats _stats() => _statsOf(context.watch<PlaySessionService>());

  /// Header de card con ícono + título + subtítulo chico (origen de los datos).
  /// [trailing] opcional se ancla arriba a la derecha (p. ej. la fuente del dato).
  Widget _cardHeader(IconData icon, String title, String subtitle,
      {Widget? afterTitle, Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(title,
                  style: AppText.archivo(size: 16, weight: FontWeight.w800)),
              if (afterTitle != null) ...[const SizedBox(width: 6), afterTitle],
              if (trailing != null) ...[const Spacer(), trailing],
            ],
          ),
          const SizedBox(height: 3),
          Text(subtitle,
              style: AppText.grotesk(size: 11, color: AppColors.white(0.5))),
        ],
      ),
    );
  }

  /// Diálogo que explica de dónde salen los datos de "Estado", para qué sirven,
  /// qué permisos hacen falta y el tip de poner el reloj en modo básquet.
  void _showHealthInfo(BuildContext context) {
    Widget item(String head, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(head,
                  style: AppText.grotesk(
                      size: 12,
                      weight: FontWeight.w800,
                      color: AppColors.accent)),
              const SizedBox(height: 4),
              Text(body,
                  style: AppText.grotesk(
                      size: 12.5,
                      color: AppColors.white(0.75),
                      height: 1.4)),
            ],
          ),
        );

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        scrollable: true,
        title: Row(
          children: [
            Icon(Icons.monitor_heart_outlined,
                size: 18, color: AppColors.accent),
            const SizedBox(width: 8),
            Text('Sobre tus datos',
                style: AppText.archivo(size: 17, weight: FontWeight.w800)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            item('Qué es',
                'Todo lo que dejás en la cancha: pulso, calorías, pasos y distancia de cada sesión. Así ves cuánto laburaste de verdad.'),
            item('Qué período suma',
                'Tus últimos $kHealthSummaryDays días, solo las sesiones que jugaste con el reloj. Estos datos no salen de tu celu: si reinstalás la app, los volvemos a leer de Health Connect.'),
            item('Minutos muy intensos',
                'Una sesión incluye esperas y descansos entre partidos. Por eso, en vez de un pulso promedio (que los descansos bajan), contamos los minutos que estuviste por encima del 70% de tu pulso máximo: es lo que realmente jugaste fuerte. Tu máximo de referencia sale de tu edad.'),
            item('Jugá con tu reloj o banda',
                'Para medir tu estado necesitás jugar con el reloj o la banda puesta y darle permiso de lectura en Health Connect. Sin wearable no hay datos. Tip: ponelo en modo Básquet y salen mucho más fieles.'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Entendido',
                style: AppText.grotesk(
                    size: 14,
                    weight: FontWeight.w700,
                    color: AppColors.accent)),
          ),
        ],
      ),
    );
  }

  /// Diálogo que explica de dónde salen las estadísticas de juego (la encuesta
  /// post-partido) y por qué conviene cargarlas.
  void _showGameStatsInfo(BuildContext context) {
    Widget item(String head, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(head,
                  style: AppText.grotesk(
                      size: 12,
                      weight: FontWeight.w800,
                      color: AppColors.accent)),
              const SizedBox(height: 4),
              Text(body,
                  style: AppText.grotesk(
                      size: 12.5,
                      color: AppColors.white(0.75),
                      height: 1.4)),
            ],
          ),
        );

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        scrollable: true,
        title: Row(
          children: [
            Icon(Icons.sports_basketball, size: 18, color: AppColors.accent),
            const SizedBox(width: 8),
            Text('Sobre tus estadísticas',
                style: AppText.archivo(size: 17, weight: FontWeight.w800)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            item('Qué es',
                'Los puntos y tiros que cargás al terminar cada sesión. Con eso armamos tus métricas y seguís tu progreso sesión a sesión.'),
            item('No te compliques',
                'No importa si no es exacto: con el tiempo se crea un promedio 🙂. Mientras más sesiones cargues, mejor ves en qué estás mejorando.'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Entendido',
                style: AppText.grotesk(
                    size: 14,
                    weight: FontWeight.w700,
                    color: AppColors.accent)),
          ),
        ],
      ),
    );
  }

  /// Card de stats de salud: muestra métricas agregadas del reloj/anillo.
  /// Solo visible si hay health habilitado y al menos un partido con datos.
  /// Celda de las tarjetas de stats: rótulo con ícono, número y [qualifier]
  /// que aclara qué es ('total', 'prom', 'máx'…).
  Widget _qStat(
      String label, String value, String qualifier, IconData icon, Color color) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: AppText.grotesk(
                    size: 12,
                    weight: FontWeight.w600,
                    color: AppColors.white(0.55))),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value,
                    style: AppText.archivo(
                        size: 20,
                        weight: FontWeight.w900,
                        height: 1.0,
                        color: AppColors.ink)),
                const SizedBox(width: 5),
                Text(qualifier,
                    style: AppText.grotesk(
                        size: 11, color: AppColors.white(0.4))),
              ],
            ),
          ],
        ),
      );
  }

  /// Celdas de a 2 por fila con divisores (la última puede quedar sola).
  List<Widget> _gridRows(List<Widget> cells) {
    Widget hDiv() => Container(height: 1, color: AppColors.white(0.06));
    final rows = <Widget>[];
    for (var i = 0; i < cells.length; i += 2) {
      if (rows.isNotEmpty) rows.add(hDiv());
      if (i + 1 < cells.length) {
        rows.add(IntrinsicHeight(
          child: Row(children: [
            Expanded(child: cells[i]),
            Container(width: 1, color: AppColors.white(0.06)),
            Expanded(child: cells[i + 1]),
          ]),
        ));
      } else {
        rows.add(Row(children: [
          Expanded(child: cells[i]),
          const Expanded(child: SizedBox()),
        ]));
      }
    }
    return rows;
  }

  /// Tarjeta "Estado": últimos 30 días (ver [HealthSummary]).
  Widget _healthStatsCard(PlaySessionService ps) {
    final h = HealthSummary.from(ps.log);
    final stat = _qStat;

    // Formateo de distancia: metros a km con 1 decimal.
    String fmtDistance(double meters) {
      if (meters >= 1000) {
        return '${(meters / 1000).toStringAsFixed(1)} km';
      }
      return '${meters.round()} m';
    }

    // Formateo de pasos: abreviar si es > 1000.
    String fmtSteps(int steps) {
      if (steps >= 1000) {
        return '${(steps / 1000).toStringAsFixed(1)}k';
      }
      return '$steps';
    }

    // Solo métricas con dato (lo que esté en 0/null no se muestra).
    final cells = <Widget>[
      if (h.calories > 0)
        stat('Calorías', '${h.calories.round()}', 'kcal',
            Icons.local_fire_department, const Color(0xFFFF6B1A)),
      if (h.intenseMinutes > 0)
        stat('Intensidad', '${h.intenseMinutes}', 'min', Icons.whatshot,
            const Color(0xFFF97316)),
      if (h.maxHr > 0)
        stat('Cardíaco', '${h.maxHr}', 'máx', Icons.monitor_heart,
            const Color(0xFFF43F5E)),
      if (h.steps > 0)
        stat('Pasos', fmtSteps(h.steps), '', Icons.directions_walk,
            const Color(0xFF22C55E)),
      if (h.distance > 0)
        stat('Distancia', fmtDistance(h.distance), '',
            Icons.straighten, const Color(0xFF3B82F6)),
    ];
    // Hay datos pero ninguno del período: se dice, en vez de hacer desaparecer
    // la tarjeta.
    final rows = cells.isEmpty
        ? [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Jugá con el reloj puesto para ver tu estado.',
                    style: AppText.grotesk(
                        size: 13, color: AppColors.white(0.6))),
              ),
            ),
          ]
        : _gridRows(cells);

    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _cardHeader(
            Icons.favorite,
            'Estado',
            'Últimos $kHealthSummaryDays días · ${h.sessions} '
                '${h.sessions == 1 ? 'sesión' : 'sesiones'} con reloj',
            afterTitle: GestureDetector(
              onTap: () => _showHealthInfo(context),
              behavior: HitTestBehavior.opaque,
              child: Icon(Icons.help_outline,
                  size: 14, color: AppColors.white(0.4)),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.watch, size: 11, color: AppColors.white(0.35)),
                const SizedBox(width: 4),
                Text('de tu reloj o banda',
                    style:
                        AppText.grotesk(size: 8.5, color: AppColors.white(0.35))),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ...rows,
        ],
      ),
    );
  }

  /// Card única "Estadísticas de juego". Junta lo que sale del HISTORIAL de
  /// sesiones (récord, formatos, tiempo, constancia, cuándo jugás,
  /// entrenamientos, mes vs anterior: `GameInsights`, siempre que haya
  /// sesiones) con lo que sale de los PUNTOS que el usuario carga al cerrar
  /// (totales, promedio, mejor partido, puntos por tiro y de 1/2/3: solo si
  /// los cargó). Antes eran dos cards seguidas que repetían la efectividad.
  /// Toda la card abre la pantalla con gráficos (GameStatsScreen).
  Widget _gameStatsCard(PlaySessionService ps) {
    final g = GameInsights.from(ps.log, bestStreak: ps.bestStreak);
    final hasPoints = ps.hasUserStats;
    if (!g.hasData && !hasPoints) return const SizedBox.shrink();
    const days = [
      'lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábados',
      'domingos',
    ];
    String hours(int sec) {
      final h = sec ~/ 3600;
      final m = (sec % 3600) ~/ 60;
      if (h == 0) return '$m min';
      return m == 0 ? '$h h' : '$h h $m';
    }

    String one(double v) =>
        v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);

    Widget hDiv() => Container(height: 1, color: AppColors.white(0.06));
    Widget subTitle(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
          child: Text(t,
              style: AppText.archivo(
                  size: 13.5,
                  weight: FontWeight.w800,
                  color: AppColors.ink,
                  letterSpacing: 0.12)),
        );

    // 1) Resumen.
    final record = '${g.wins}-${g.losses}${g.ties > 0 ? '-${g.ties}' : ''}';
    final resumen = <Widget>[
      if (g.games > 0)
        _qStat('Récord', record, g.ties > 0 ? 'V-D-E' : 'V-D',
            Icons.scoreboard_outlined, AppColors.accent),
      // Del historial local (hasta 100 sesiones), no de toda la vida: ver
      // `PlaySessionService.winRate`. Oculta con menos de 3 partidos.
      if (ps.winRate != null)
        _qStat('Efectividad', '${(ps.winRate! * 100).round()}%', '',
            Icons.emoji_events_outlined, const Color(0xFF22C55E)),
      if (g.bestStreak > 0)
        _qStat('Mejor racha', '${g.bestStreak}', 'victorias',
            Icons.local_fire_department, const Color(0xFFF97316)),
      if (hasPoints) ...[
        _qStat('Puntos totales', '${ps.totalUserPoints}', '', Icons.score,
            const Color(0xFFFF6B1A)),
        // Por PARTIDO, no por sesión: una tarde de 5 partidos no puede pesar
        // lo mismo que una de 1 (mismos getters que game_stats_screen).
        _qStat('Prom. por partido', ps.avgPointsPerGame.toStringAsFixed(1),
            'pts', Icons.trending_up, const Color(0xFF22C55E)),
        if (ps.bestGamePoints > 0)
          _qStat('Mejor partido', '${ps.bestGamePoints}', 'pts',
              Icons.emoji_events, const Color(0xFFEAB308)),
      ],
    ];

    // 2) Puntos por tipo de tiro (solo si los cargó).
    final puntos = <Widget>[
      if (ps.avgPointsPerShot > 0)
        _qStat('Puntos por tiro', ps.avgPointsPerShot.toStringAsFixed(1), '',
            Icons.my_location, const Color(0xFF14B8A6)),
      if (ps.totalUserPts3 > 0)
        _qStat('Puntos de 3', '${ps.totalUserPts3}', '',
            Icons.add_circle_outline, const Color(0xFF3B82F6)),
      if (ps.totalUserPts2 > 0)
        _qStat('Puntos de 2', '${ps.totalUserPts2}', '', Icons.add_circle,
            const Color(0xFFA855F7)),
      if (ps.totalUserPts1 > 0)
        _qStat('Puntos de 1', '${ps.totalUserPts1}', '',
            Icons.free_cancellation, const Color(0xFFEAB308)),
    ];
    final pts3 = ps.totalUserPts3 * 3;
    final pts2 = ps.totalUserPts2 * 2;
    final ptsTl = ps.totalUserPts1;
    final fromBreakdown = pts3 + pts2 + ptsTl;

    // 3) Por formato.
    final formats = g.byFormat.entries.toList()
      ..sort((a, b) => b.value.games.compareTo(a.value.games));

    // 4) Tiempo y constancia.
    final tiempo = <Widget>[
      if (g.totalSeconds > 0)
        _qStat('En la cancha', hours(g.totalSeconds), 'total',
            Icons.timer_outlined, const Color(0xFF3B82F6)),
      if (g.monthSeconds > 0)
        _qStat('Este mes', hours(g.monthSeconds), 'en cancha',
            Icons.calendar_month, const Color(0xFF3B82F6)),
      if (g.avgSessionSeconds > 0)
        _qStat('Sesión', hours(g.avgSessionSeconds), 'prom', Icons.av_timer,
            const Color(0xFF06B6D4)),
      if (g.totalSeconds > 0)
        _qStat('Constancia', one(g.sessionsPerWeek), 'sesiones/sem',
            Icons.event_repeat, const Color(0xFF22C55E)),
      if (g.gamesPerSession > 0)
        _qStat('Partidos', one(g.gamesPerSession), 'por sesión',
            Icons.sports_basketball, AppColors.accent),
      if (g.trainings > 0)
        _qStat('Entrenamientos', '${g.trainings}', '${g.trainingShare}%',
            Icons.fitness_center, const Color(0xFFA855F7)),
      if (g.favoriteWeekday != null)
        _qStat(
            'Cuándo jugás',
            _cap(days[g.favoriteWeekday! - 1]),
            g.favoriteBand == null ? '' : 'a la ${g.favoriteBand}',
            Icons.schedule,
            const Color(0xFFEAB308)),
    ];

    // 5) Este mes contra el anterior.
    Widget trend(String label, String now, String? before, int dir) {
      final color = dir > 0
          ? AppColors.open
          : (dir < 0 ? AppColors.accentDark : AppColors.white(0.4));
      final icon = dir > 0
          ? Icons.arrow_upward
          : (dir < 0 ? Icons.arrow_downward : Icons.remove);
      return Expanded(
        child: Column(
          children: [
            Text(label,
                style: AppText.grotesk(
                    size: 11.5,
                    weight: FontWeight.w600,
                    color: AppColors.white(0.55),
                    letterSpacing: 0.1)),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(now,
                    style: AppText.archivo(size: 17, weight: FontWeight.w900)),
                const SizedBox(width: 4),
                Icon(icon, size: 13, color: color),
              ],
            ),
            Text(before == null ? 'sin datos antes' : 'antes $before',
                style: AppText.grotesk(size: 9.5, color: AppColors.white(0.4))),
          ],
        ),
      );
    }

    int cmp(num? a, num? b) =>
        (a == null || b == null) ? 0 : (a > b ? 1 : (a < b ? -1 : 0));
    final tm = g.thisMonth, lm = g.lastMonth;

    return PressableWidget(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const GameStatsScreen()),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(AppShape.rCard),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _cardHeader(
              Icons.sports_basketball,
              'Estadísticas de juego',
              'Tocá para ver tu evolución',
              afterTitle: GestureDetector(
                onTap: () => _showGameStatsInfo(context),
                behavior: HitTestBehavior.opaque,
                child: Icon(Icons.help_outline,
                    size: 14, color: AppColors.white(0.4)),
              ),
              trailing: Icon(Icons.chevron_right,
                  size: 20, color: AppColors.white(0.3)),
            ),
            const SizedBox(height: 8),
            if (resumen.isNotEmpty) ..._gridRows(resumen),
            if (puntos.isNotEmpty) ...[
              hDiv(),
              subTitle('Puntos'),
              ..._gridRows(puntos),
            ],
            if (fromBreakdown > 0) ...[
              hDiv(),
              _pointsDistribution(pts3, pts2, ptsTl, fromBreakdown),
            ],
            if (formats.isNotEmpty) ...[
              hDiv(),
              subTitle('Por formato'),
              const SizedBox(height: 4),
              for (final e in formats)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text('${e.key}v${e.key}',
                            style: AppText.archivo(
                                size: 14,
                                weight: FontWeight.w900,
                                color: e.key == g.favoriteFormat
                                    ? AppColors.accent
                                    : AppColors.ink)),
                      ),
                      Expanded(
                        child: Text(
                          [
                            if (e.value.games > 0)
                              '${e.value.games} ${e.value.games == 1 ? 'partido' : 'partidos'}',
                            if (e.value.winRate != null)
                              '${e.value.winRate}% efectividad',
                            if (e.value.avgPoints != null)
                              '${one(e.value.avgPoints!)} pts/partido',
                          ].join(' · '),
                          style: AppText.grotesk(
                              size: 12, color: AppColors.white(0.7)),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
            ],
            if (tiempo.isNotEmpty) ...[
              hDiv(),
              subTitle('Tiempo y constancia'),
              ..._gridRows(tiempo),
            ],
            if (tm.games > 0 || lm.games > 0) ...[
              hDiv(),
              subTitle('Este mes contra el anterior'),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                child: Row(
                  children: [
                    trend('Partidos', '${tm.games}',
                        lm.games > 0 ? '${lm.games}' : null,
                        cmp(tm.games, lm.games)),
                    trend(
                        'Efectividad',
                        tm.winRate == null ? '—' : '${tm.winRate}%',
                        lm.winRate == null ? null : '${lm.winRate}%',
                        cmp(tm.winRate, lm.winRate)),
                    trend(
                        'Pts/partido',
                        tm.avgPoints == null ? '—' : one(tm.avgPoints!),
                        lm.avgPoints == null ? null : one(lm.avgPoints!),
                        cmp(tm.avgPoints, lm.avgPoints)),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  /// De dónde vienen tus puntos: barra apilada + leyenda por valor de tiro.
  Widget _pointsDistribution(int pts3, int pts2, int ptsTl, int total) {
    const c3 = Color(0xFF3B82F6); // puntos de 3, azul
    const c2 = Color(0xFFA855F7); // puntos de 2, violeta
    const cTl = Color(0xFFEAB308); // TL dorado
    int pct(int v) => (v / total * 100).round();

    Widget seg(int v, Color c) =>
        v > 0 ? Expanded(flex: v, child: Container(color: c)) : const SizedBox();
    Widget legend(Color c, String label, int v) {
      if (v <= 0) return const SizedBox.shrink();
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text('$label ${pct(v)}%',
              style: AppText.grotesk(
                  size: 10,
                  weight: FontWeight.w600,
                  color: AppColors.white(0.6))),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('De dónde vienen tus puntos',
              style: AppText.grotesk(
                  size: 12,
                  weight: FontWeight.w600,
                  color: AppColors.white(0.55),
                  letterSpacing: 0.1)),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 10,
              child: Row(children: [seg(pts3, c3), seg(pts2, c2), seg(ptsTl, cTl)]),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              legend(c3, '3 pts', pts3),
              legend(c2, '2 pts', pts2),
              legend(cTl, '1 pt', ptsTl),
            ],
          ),
        ],
      ),
    );
  }

  /// "Ver más" plano: texto de acción sin box (abre el modal con la lista).
  Widget _seeMore(String label, VoidCallback onTap) {
    return PressableWidget(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 10),
        alignment: Alignment.center,
        color: Colors.transparent,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: AppText.grotesk(
                    size: 12.5,
                    weight: FontWeight.w700,
                    color: AppColors.accent)),
            const SizedBox(width: 4),
            Icon(Icons.expand_more, size: 16, color: AppColors.accent),
          ],
        ),
      ),
    );
  }

  /// Modal de pantalla casi completa con una lista de items.
  void _showSheet(String title, List<Widget> Function(BuildContext) children) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.bgElev,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
      ),
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.85),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(title,
                        style: AppText.archivo(size: 18, weight: FontWeight.w800)),
                    const Spacer(),
                    PressableWidget(
                      onTap: () => Navigator.pop(ctx),
                      child: Icon(Icons.close, color: AppColors.white(0.6)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(children: children(ctx)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Posiciones de básquet seleccionables (local, cosmético).
  /// Chips de identidad bajo el nombre: título equipado (color de rareza).
  Widget _identityBadges(Profile profile) {
    final hasTitle = profile.title.isNotEmpty;
    if (!hasTitle) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          if (hasTitle)
            _titleTag(profile.title,
                titleByName(profile.title)?.color ?? AppColors.accent),
        ],
      ),
    );
  }

  /// Título equipado: etiqueta plana con un tinte de su color de rareza.
  /// Tocarla abre los títulos desbloqueados.
  Widget _titleTag(String title, Color color) {
    final light = HSLColor.fromColor(color);
    final fg = light.lightness < 0.6 ? light.withLightness(0.72).toColor() : color;
    return GestureDetector(
      onTap: _showUnlockedTitles,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(title,
            style: AppText.grotesk(
                size: 12.5, weight: FontWeight.w700, color: fg)),
      ),
    );
  }

  /// Bottom sheet con los títulos ya desbloqueados, para equipar uno rápido
  /// desde el chip bajo el nombre (sin scrollear hasta la sección Títulos).
  void _showUnlockedTitles() {
    _showSheet('Elegí tu título', (ctx) {
      final profile = ctx.watch<Session>().profile ?? const Profile(name: '');
      final ps = ctx.watch<PlaySessionService>();
      final s = _statsOf(ps);
      final badges = ps.unlockedBadges;
      final unlockedTitles = kTitles
          .where((t) => t.requires.every((id) =>
              badges.contains(id) ||
              (achievementById(id)?.unlocked(s) ?? false)))
          .toList();
      if (unlockedTitles.isEmpty) {
        return [
          _emptyCard('Todavía no desbloqueaste títulos. '
              'Completá logros para conseguirlos.'),
        ];
      }
      return [
        _sectionCard([for (final t in unlockedTitles) _titleRow(t, profile)]),
      ];
    });
  }



  Widget _achievementsSection() {
    final s = _stats();
    const preview = 5;
    final extra = kAchievements.length - preview;
    return Column(
      children: [
        _sectionCard([
          for (var i = 0; i < kAchievements.length && i < preview; i++)
            _achievementRow(kAchievements[i], s),
        ]),
        if (extra > 0) ...[
          const SizedBox(height: 6),
          _seeMore('Ver los $extra logros restantes', _showAllAchievements),
        ],
      ],
    );
  }

  void _showAllAchievements() {
    _showSheet('Logros', (ctx) {
      final s = _statsOf(ctx.read<PlaySessionService>());
      return [
        _sectionCard([for (final a in kAchievements) _achievementRow(a, s)]),
      ];
    });
  }

  Widget _achievementRow(Achievement a, PlayStats s) {
    // Desbloqueado si las stats actuales lo cumplen O si ya quedó registrado en
    // el set permanente (sobrevive al reinstalar, sembrado desde Notion).
    final badges = context.watch<PlaySessionService>().unlockedBadges;
    final unlocked = badges.contains(a.id) || a.unlocked(s);
    final color = unlocked ? kGold : AppColors.white(0.35);
    // Fila plana: el dorado vive en el ícono y el check, sin tile ni borde.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(a.icon, size: 18, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(a.name,
                    style: AppText.grotesk(
                        size: 13,
                        weight: FontWeight.w700,
                        color:
                            unlocked ? AppColors.ink : AppColors.white(0.4))),
                const SizedBox(height: 1),
                Text(
                  a.desc,
                  style: AppText.grotesk(size: 11, color: AppColors.white(0.45)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          unlocked
              ? Icon(Icons.verified, size: 18, color: kGold)
              : Text('${a.progress(s)}/${a.goal}',
                  style: AppText.grotesk(
                      size: 12,
                      weight: FontWeight.w700,
                      color: AppColors.white(0.45))),
        ],
      ),
    );
  }

  Widget _titlesSection(Profile profile) {
    const preview = 5;
    final titles =
        visibleTitles(context.watch<PlaySessionService>().unlockedBadges);
    final extra = titles.length - preview;
    return Column(
      children: [
        _sectionCard([
          for (var i = 0; i < titles.length && i < preview; i++)
            _titleRow(titles[i], profile),
        ]),
        if (extra > 0) ...[
          const SizedBox(height: 6),
          _seeMore('Ver los $extra títulos restantes', _showAllTitles),
        ],
      ],
    );
  }

  void _showAllTitles() {
    _showSheet('Títulos', (ctx) {
      final profile =
          ctx.watch<Session>().profile ?? const Profile(name: '');
      final badges = ctx.watch<PlaySessionService>().unlockedBadges;
      return [
        _sectionCard(
            [for (final t in visibleTitles(badges)) _titleRow(t, profile)]),
      ];
    });
  }

  Widget _titleRow(GameTitle t, Profile profile) {
    final ps = context.watch<PlaySessionService>();
    final s = _statsOf(ps);
    final badges = ps.unlockedBadges;
    // El título se desbloquea si TODOS sus logros requeridos están conseguidos
    // (por stats actuales o por el set permanente).
    final unlocked = t.requires
        .every((id) => badges.contains(id) || (achievementById(id)?.unlocked(s) ?? false));
    final equipped = profile.title == t.name;
    final loggedIn = context.read<Session>().isLoggedIn;
    // Card retro-pop: papel + borde negro; la rareza vive en el tile del ícono
    // y en su etiqueta, no en el borde. Equipado se destaca con tinte + sombra.
    final rarity = t.color;
    final iconColor = unlocked ? rarity : AppColors.white(0.35);
    // Fila plana: la rareza vive en el ícono y la etiqueta; equipado se marca
    // con una barrita de acento a la izquierda (nada de card tintada + sombra).
    return GestureDetector(
      onTap: (unlocked && loggedIn) ? () => _toggleTitle(t.name, equipped) : null,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 12, 14, 12),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 32,
              color: equipped ? rarity : Colors.transparent,
            ),
            const SizedBox(width: 13),
            Icon(unlocked ? Icons.workspace_premium : Icons.lock_outline,
                size: 18, color: iconColor),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(t.name,
                      style: AppText.grotesk(
                          size: 13,
                          weight: FontWeight.w700,
                          color: unlocked
                              ? AppColors.ink
                              : AppColors.white(0.4))),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Text(
                        t.rarity.label.toUpperCase(),
                        style: AppText.grotesk(
                            size: 10,
                            weight: FontWeight.w800,
                            color: iconColor,
                            letterSpacing: 0.06),
                      ),
                      Flexible(
                        child: Text(
                          ' · ${t.unlockDesc}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.grotesk(
                              size: 11, color: AppColors.white(0.45)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (equipped)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_circle, size: 16, color: rarity),
                const SizedBox(width: 4),
                Text('Equipado',
                    style: AppText.grotesk(
                        size: 11, weight: FontWeight.w700, color: rarity)),
              ])
            else if (unlocked && loggedIn)
              Text(
                'Equipar',
                style: AppText.grotesk(
                  size: 12,
                  weight: FontWeight.w700,
                  color: AppColors.accent,
                ).copyWith(
                  decoration: TextDecoration.underline,
                  decorationColor: AppColors.accent,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleTitle(String title, bool equipped) async {
    final session = context.read<Session>();
    final err = await session.setTitle(equipped ? '' : title);
    if (!mounted || err == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(err, style: AppText.grotesk(size: 13))),
    );
  }

  Widget _historySection() {
    final log = context.watch<PlaySessionService>().log;
    if (log.isEmpty) {
      return _emptyCard('Todavía no jugaste.');
    }
    // clamp: si el log se acorta entre builds (logout y login con otra cuenta),
    // _historyShown puede quedar más alto que la lista.
    final shown = _historyShown.clamp(0, log.length);
    final rest = log.length - shown;
    return Column(
      children: [
        _sectionCard([
          for (var i = 0; i < shown; i++) _historyRow(log[i]),
        ]),
        if (rest > 0) ...[
          const SizedBox(height: 6),
          _seeMore(
            rest <= _historyPage
                ? 'Ver las $rest sesiones restantes'
                : 'Ver $_historyPage sesiones más',
            () => setState(() => _historyShown += _historyPage),
          ),
        ],
      ],
    );
  }

  /// "2-1  ·  " cuando la sesión tuvo más de un partido; vacío si no. Los
  /// perdidos se infieren (el desglose no registra empates por partido), igual
  /// que en `PlaySession.displayResult`.
  String _marcador(PlaySession s) {
    if (!s.isMultiGame || s.gamesPlayed < 2) return '';
    return '${s.winsCount}-${s.gamesPlayed - s.winsCount}  ·  ';
  }

  Widget _historyRow(PlaySession s) {
    final (color, label) = _resultStyle(s.displayResult);
    final healthOn = context.read<PlaySessionService>().healthEnabled;
    final hasUserStats = s.userPts3 != null || s.userPts2 != null || s.userPts1 != null;
    // Fila plana: el resultado es un dot+etiqueta de color, sin card tintada
    // ni chip con borde.
    return GestureDetector(
      onTap: () => _showMatchDetail(s),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    s.courtName.isEmpty ? 'Cancha' : s.courtName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(size: 13, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      _flatChip(color, label),
                      Text(
                        // Con varios partidos el marcador va a la vista: un
                        // "VICTORIA" solo no dice de dónde salió.
                        '  ·  ${_marcador(s)}${PlaySessionService.fmt(s.seconds)}  ·  ${_fmtDate(s.endedAtMillis)}',
                        style: AppText.grotesk(
                            size: 11, color: AppColors.white(0.45)),
                      ),
                      // Esperando que el reloj sincronice. SOLO mientras la
                      // ventana sigue abierta: con `healthIncomplete` a secas se
                      // encenderían todas las filas viejas (y las anteriores a
                      // conectar Salud) y el indicador no significaría nada.
                      if (healthOn && s.healthPending) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.hourglass_empty,
                            size: 11, color: AppColors.accent),
                      ],
                    ],
                  ),
                  if (hasUserStats) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        if (s.userPts3 != null && s.userPts3! > 0)
                          _userStatChip('de 3', s.userPts3!),
                        if (s.userPts3 != null && s.userPts3! > 0 &&
                            s.userPts2 != null && s.userPts2! > 0)
                          const SizedBox(width: 6),
                        if (s.userPts2 != null && s.userPts2! > 0)
                          _userStatChip('de 2', s.userPts2!),
                        if ((s.userPts3 != null && s.userPts3! > 0 ||
                            s.userPts2 != null && s.userPts2! > 0) &&
                            s.userPts1 != null && s.userPts1! > 0)
                          const SizedBox(width: 6),
                        if (s.userPts1 != null && s.userPts1! > 0)
                          _userStatChip('de 1', s.userPts1!),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (s.points > 0) ...[
              Text('+${s.points}',
                  style: AppText.archivo(
                      size: 14,
                      weight: FontWeight.w900,
                      color: AppColors.accent)),
              const SizedBox(width: 1),
              Text('EXP',
                  style:
                      AppText.grotesk(size: 10, color: AppColors.white(0.45))),
              const SizedBox(width: 6),
            ],
            // Borrar: su propia zona de toque, así no abre el detalle.
            GestureDetector(
              onTap: () => _confirmDeleteSession(s),
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(Icons.delete_outline,
                    size: 18, color: AppColors.white(0.4)),
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: AppColors.white(0.35)),
          ],
        ),
      ),
    );
  }

  /// Borra una sesión del historial, previo aviso de lo que implica. Es local
  /// e instantáneo (el servidor se entera por la cola de borrados), así que no
  /// lleva loader.
  Future<void> _confirmDeleteSession(PlaySession s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text('Eliminar sesión de juego',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text(
          'Vas a borrar la sesión en ${s.courtName.isEmpty ? 'la cancha' : s.courtName} '
          'del ${_fmtDate(s.endedAtMillis)}.\n\n'
          'Deja de contar en tus estadísticas de juego (récord, puntos, formatos, '
          'tiempo) y en tus estadísticas de salud. No se puede deshacer.\n\n'
          'Tu EXP, nivel, logros y ranking no cambian.',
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
                style: AppText.grotesk(
                    size: 13,
                    color: const Color(0xFFEF4444),
                    weight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await context.read<PlaySessionService>().deleteSession(s);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Sesión eliminada', style: AppText.grotesk(size: 13)),
        backgroundColor: AppColors.accent,
      ),
    );
  }

  Widget _userStatChip(String label, int value) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.white(0.08),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          '$value $label',
          style: AppText.grotesk(
              size: 10,
              weight: FontWeight.w600,
              color: AppColors.white(0.55)),
        ),
      );

  /// Modal con el detalle de un partido: cancha (imagen + rating), resultado,
  /// fecha, hora, duración y puntos. Usa solo datos ya disponibles (el
  /// [PlaySession] guardado + el catálogo de canchas en memoria), sin queries.
  Future<void> _showMatchDetail(PlaySession s) async {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MatchDetailScreen(
          session: s,
          onSelectCourt: widget.onSelectCourt,
        ),
      ),
    );
  }

  (Color, String) _resultStyle(PlayResult? r) {
    switch (r) {
      case PlayResult.win:
        return (AppColors.resultWin, 'VICTORIA');
      case PlayResult.loss:
        return (AppColors.resultLoss, 'DERROTA');
      case PlayResult.tie:
        return (AppColors.white(0.7), 'EMPATE');
      case PlayResult.training:
        return (AppColors.resultTraining, 'ENTREN.');
      case PlayResult.notCounted:
      case null:
        return (AppColors.white(0.45), 'S/INFO');
    }
  }

  Widget _favoritesSection() {
    final favIds = context.watch<FavoritesProvider>().ids;
    final courts = context.watch<CourtsProvider>().courts;
    final favs = courts.where((c) => favIds.contains(c.id)).toList();
    if (favs.isEmpty) {
      return _emptyCard(
          'Todavía no agregaste canchas a favoritos. Tocá el corazón en una cancha.');
    }
    return _sectionCard([for (final c in favs) _favoriteCard(c)]);
  }

  Widget _favoriteCard(Court c) {
    // Fila plana dentro de la card de sección (la imagen conserva su clip).
    return PressableWidget(
      onTap: () => widget.onSelectCourt?.call(c.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            CourtImage(
              url: c.img,
              width: 52,
              height: 52,
              borderRadius: BorderRadius.circular(AppShape.rBtn),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.archivo(size: 14, weight: FontWeight.w800),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    dotJoin([c.area, c.type]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(size: 11, color: AppColors.white(0.5)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // El rating viene con el catálogo: sin llamada por favorito.
            RatingBadge(value: c.reviews > 0 ? c.rating : null, size: 11),
            const SizedBox(width: 10),
            PressableWidget(
              onTap: () => context.read<FavoritesProvider>().toggle(c.id),
              child: Icon(Icons.favorite, size: 18, color: AppColors.accent),
            ),
          ],
        ),
      ),
    );
  }

  /// Estado vacío plano: solo texto atenuado, sin box (regla anti-cajas).
  Widget _emptyCard(String text) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
      child: Text(
        text,
        style: AppText.grotesk(size: 12.5, color: AppColors.white(0.35)),
      ),
    );
  }

  /// Divider fino entre filas de una sección (reemplaza el borde por item).
  Widget _hairline() => Container(height: 1, color: AppColors.white(0.06));

  /// Contenedor único por sección: fill sutil, sin borde ni sombra dura. Las
  /// filas van adentro separadas por hairlines — un solo nivel de "caja" por
  /// sección en vez de N cards bordeadas.
  Widget _sectionCard(List<Widget> children) {
    final kids = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) kids.add(_hairline());
      kids.add(children[i]);
    }
    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: kids),
    );
  }

  /// Estado plano: puntito de color + etiqueta en color, sin fondo ni borde
  /// (mismo lenguaje que el detalle de partido).
  Widget _flatChip(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label,
            style: AppText.grotesk(
                size: 10,
                weight: FontWeight.w800,
                color: color,
                letterSpacing: 0.06)),
      ],
    );
  }

  Future<void> _editHandle(BuildContext context, String current) async {
    // Sexo y peso se pueden editar sin conexión; el handle no (el diálogo lo
    // avisa solo si se intenta cambiar).
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _EditHandleDialog(current: current),
    );
    if (changed == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Perfil actualizado', style: AppText.grotesk(size: 13)),
          backgroundColor: AppColors.accent,
        ),
      );
    }
  }

  Future<void> _editClanBadge(BuildContext context, Profile profile) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _ClanBadgeDialog(
        currentClan: profile.clan,
        currentColor: profile.avatarColor,
        currentTextColor: profile.clanTextColor,
        currentFont: profile.clanFont,
        currentFrame: profile.avatarFrame,
        level: context.read<PlaySessionService>().level,
      ),
    );
    if (changed == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Insignia actualizada', style: AppText.grotesk(size: 13)),
          backgroundColor: AppColors.accent,
        ),
      );
    }
  }

  Future<void> _showStreaks(BuildContext context) async {
    final ps = context.read<PlaySessionService>();
    final history = ps.streakHistory;
    await showDialog<void>(
      context: context,
      // El fondo/forma los pone el dialogTheme global (neobrutalista).
      builder: (_) => AlertDialog(
        scrollable: true,
        title: Text('Tus rachas',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.local_fire_department,
                    size: 18, color: AppColors.accent),
                const SizedBox(width: 8),
                Text(
                  'Racha actual: ${ps.streak} ${ps.streak == 1 ? 'victoria' : 'victorias'}',
                  style: AppText.grotesk(size: 13, weight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (history.isEmpty)
              Text('Todavía no cerraste ninguna racha.',
                  style: AppText.grotesk(size: 12, color: AppColors.white(0.5)))
            else
              for (final s in history)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Icon(Icons.local_fire_department,
                          size: 14, color: AppColors.open),
                      const SizedBox(width: 6),
                      Text(
                        'Racha de ${s.wins}',
                        style: AppText.grotesk(
                            size: 13,
                            weight: FontWeight.w700,
                            color: AppColors.open),
                      ),
                      const Spacer(),
                      Text(
                        'Hasta: ${_fmtDate(s.endedAtMillis)}',
                        style: AppText.grotesk(
                            size: 12, color: AppColors.white(0.6)),
                      ),
                    ],
                  ),
                ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cerrar',
                style: AppText.grotesk(size: 13, color: AppColors.accent)),
          ),
        ],
      ),
    );
  }

  String _fmtDate(int millis) {
    final d = DateTime.fromMillisecondsSinceEpoch(millis);
    return '${d.day}/${d.month}/${d.year}';
  }

  Future<void> _showRanking(BuildContext context) async {
    final session = context.read<Session>();
    final ps = context.read<PlaySessionService>();

    // Reusar los amigos ya cargados; si aún no están, cargarlos ahora (una
    // sola vez, protegido por el guard de _openRanking).
    if (!_rankFriendsLoaded) await _loadRankFriends();
    if (!context.mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => _RankingSheet(
        myName: session.profile?.name.isNotEmpty == true
            ? session.profile!.name
            : 'Invitado',
        myHandle: session.profile?.handle ?? '',
        myTotalPoints: ps.points,
        play: ps,
        friends: _rankFriends,
      ),
    );
  }

  Future<void> _editPrivacy(BuildContext context, Profile profile) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _PrivacyDialog(profile: profile),
    );
  }

  /// Menú de la tuerquita: privacidad + permisos y salud + fondo del perfil.
  void _openSettings(BuildContext context, Profile profile) {
    _showSheet('Ajustes', (ctx) {
      final health = ctx.watch<PlaySessionService>().healthEnabled;
      return [
        _sectionCard([
        _settingsRow(
          ctx,
          Icons.visibility_outlined,
          'Privacidad',
          'Qué ven los demás de vos',
          () {
            Navigator.pop(ctx);
            _editPrivacy(context, profile);
          },
        ),
        _settingsRow(
          ctx,
          Icons.tune,
          'Permisos y salud',
          health
              ? 'Salud conectada · midiendo tu desempeño'
              : 'Ubicación, notificaciones y salud',
          () {
            Navigator.pop(ctx);
            PermissionsModal.show(context);
          },
          trailingOn: health,
        ),
        _settingsRow(
          ctx,
          Icons.school_outlined,
          'Ver tutorial',
          'El recorrido rápido por la app',
          () {
            Navigator.pop(ctx);
            appTourRequest.value++;
          },
        ),
        _settingsRow(
          ctx,
          Icons.format_paint_outlined,
          'Personalización',
          'Fondo del perfil y pantalla de inicio',
          () {
            Navigator.pop(ctx);
            _openPersonalization(context);
          },
        ),
        ]),
        const SizedBox(height: 16),
        Text('LEGAL',
            style: AppText.grotesk(
                size: 11,
                weight: FontWeight.w700,
                color: AppColors.white(0.4),
                letterSpacing: 0.1)),
        const SizedBox(height: 8),
        _sectionCard([
          _settingsRow(
            ctx,
            Icons.privacy_tip_outlined,
            'Política de Privacidad',
            'Qué datos usamos y por qué',
            () {
              Navigator.pop(ctx);
              LegalScreen.open(context, LegalScreen.privacy());
            },
          ),
          _settingsRow(
            ctx,
            Icons.description_outlined,
            'Términos y Condiciones',
            'Reglas de uso de la app',
            () {
              Navigator.pop(ctx);
              LegalScreen.open(context, LegalScreen.terms());
            },
          ),
          _settingsRow(
            ctx,
            Icons.mail_outline,
            'Contacto y soporte',
            // Sin mostrar la casilla: el botón abre el mail directamente.
            'Escribinos ante cualquier problema',
            () => launchUrl(
              Uri(scheme: 'mailto', path: kSupportEmail),
              mode: LaunchMode.externalApplication,
            ),
          ),
        ]),
        const SizedBox(height: 16),
        // Eliminar cuenta: fila destructiva, aislada del resto.
        PressableWidget(
          onTap: () {
            Navigator.pop(ctx);
            _confirmDeleteAccount(context);
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(AppShape.rCard),
            ),
            child: Row(
              children: [
                Icon(Icons.delete_forever_outlined,
                    size: 18, color: AppColors.accentDark),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('Eliminar cuenta',
                      style: AppText.grotesk(
                          size: 14,
                          weight: FontWeight.w600,
                          color: AppColors.accentDark)),
                ),
                Icon(Icons.chevron_right, size: 18, color: AppColors.white(0.4)),
              ],
            ),
          ),
        ),
      ];
    });
  }

  /// Confirmación fuerte + borrado real de la cuenta y sus datos.
  Future<void> _confirmDeleteAccount(BuildContext context) async {
    if (!requireOnline(context)) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        title: Text('Eliminar cuenta',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text(
          'Esto borra de forma permanente tu perfil, tu historial y datos de '
          'salud, tus reseñas, publicaciones, mensajes, amigos y los pickups '
          'que creaste. No se puede deshacer.',
          style: AppText.grotesk(size: 13, color: AppColors.white(0.7)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar',
                style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Eliminar',
                style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w800,
                    color: AppColors.accentDark)),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;

    // Capturamos navigator y messenger ANTES del await: al borrar la cuenta la
    // sesión pasa a null y _Root reemplaza este árbol por la pantalla de auth,
    // dejando `context` desmontado. Estas referencias sí siguen vivas.
    final nav = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(context);
    final session = context.read<Session>();

    // Loader modal mientras el servidor borra.
    nav.push(
      DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
                strokeWidth: 2, color: AppColors.accent),
          ),
        ),
      ),
    );
    final err = await session.deleteAccount();
    nav.pop(); // cierra el loader (aunque el árbol de abajo haya cambiado)
    if (err != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'No se pudo eliminar la cuenta: $err Si sigue pasando, escribinos '
            'a $kSupportEmail.',
            style: AppText.grotesk(size: 13),
          ),
        ),
      );
    }
    // Al quedar sin sesión, _Root vuelve solo a la pantalla de auth.
  }

  /// Pantalla de personalización: fondo del perfil + pantalla de inicio.
  void _openPersonalization(BuildContext context) {
    _showSheet('Personalización', (ctx) {
      final currentBg = ctx.watch<Session>().profileBg;
      final currentTab = ctx.watch<Session>().defaultTab;

      final tabOptions = [
        ('home', 'Mapa', Icons.map_outlined),
        ('list', 'Canchas', Icons.stadium_outlined),
        ('profile', 'Perfil', Icons.person_outline),
        ('plus', 'Nuevo', Icons.add_circle_outline),
        ('chat', 'Social', Icons.groups_outlined),
      ];

      return [
        // Sección: Fondo del perfil.
        Text('Fondo del perfil',
            style: AppText.grotesk(
                size: 13, weight: FontWeight.w700, color: AppColors.white(0.6))),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final e in AppColors.profileBgs.entries)
                PressableWidget(
                  onTap: () {
                    ctx.read<Session>().setProfileBg(e.key);
                  },
                  child: Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: e.value,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: AppColors.ink,
                        width: (currentBg.isEmpty ? 'charcoal' : currentBg) == e.key
                            ? 3
                            : 1.5,
                      ),
                    ),
                    child: (currentBg.isEmpty ? 'charcoal' : currentBg) == e.key
                        ? Icon(Icons.check,
                            size: 18,
                            color: e.value.computeLuminance() > 0.6
                                ? AppColors.ink
                                : Colors.white)
                        : null,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        // Sección: Pantalla de inicio.
        Text('Pantalla de inicio',
            style: AppText.grotesk(
                size: 13, weight: FontWeight.w700, color: AppColors.white(0.6))),
        const SizedBox(height: 4),
        Text('Qué pestaña se abre al iniciar la app',
            style: AppText.grotesk(size: 11, color: AppColors.white(0.4))),
        const SizedBox(height: 10),
        // Opciones planas dentro de una sola card con hairlines; la elegida se
        // marca con tinte + acento (sin borde por opción).
        _sectionCard([
          for (final opt in tabOptions)
            GestureDetector(
              onTap: () => ctx.read<Session>().setDefaultTab(opt.$1),
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                color: currentTab == opt.$1
                    ? AppColors.accent.withAlpha(18)
                    : Colors.transparent,
                child: Row(
                  children: [
                    Icon(opt.$3,
                        size: 18,
                        color: currentTab == opt.$1
                            ? AppColors.accent
                            : AppColors.white(0.5)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(opt.$2,
                          style: AppText.grotesk(
                              size: 14,
                              weight: FontWeight.w600,
                              color: currentTab == opt.$1
                                  ? AppColors.accent
                                  : AppColors.ink)),
                    ),
                    if (currentTab == opt.$1)
                      Icon(Icons.check_circle, size: 18, color: AppColors.accent),
                  ],
                ),
              ),
            ),
        ]),
        const SizedBox(height: 8),
      ];
    });
  }

  Widget _settingsRow(BuildContext ctx, IconData icon, String title,
      String subtitle, VoidCallback onTap,
      {bool trailingOn = false}) {
    // Fila plana (va dentro de una _sectionCard con hairlines).
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 18, color: AppColors.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style:
                          AppText.grotesk(size: 14, weight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: AppText.grotesk(
                          size: 11,
                          color: trailingOn
                              ? AppColors.open
                              : AppColors.white(0.5))),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, size: 18, color: AppColors.white(0.4)),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    // Offline no: para volver a entrar hace falta internet, y lo editado sin
    // subir se perdería.
    if (!requireOnline(context)) return;
    final ok = await showDialog<bool>(
      context: context,
      // El fondo/forma los pone el dialogTheme global (neobrutalista).
      builder: (ctx) => AlertDialog(
        title: Text('Cerrar sesión', style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text('¿Querés salir de tu cuenta?',
            style: AppText.grotesk(size: 14, color: AppColors.white(0.7))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar', style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Salir',
                style: AppText.grotesk(size: 13, weight: FontWeight.w700, color: AppColors.accent)),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      // logout() hace flush() → PATCH /me con todo lo que quedó staged, así que
      // pega a la red y con el backend dormido puede tardar bastante.
      final session = context.read<Session>();
      await runBusy(context, () => session.logout());
    }
  }
}

/// Un amigo para el ranking: identidad + su total acumulado (para el modo Total).
class _RankFriend {
  final String name;
  final String handle;
  final String email; // normalizado (minúsculas), clave en la DB de partidos
  final int totalPoints;
  const _RankFriend({
    required this.name,
    required this.handle,
    required this.email,
    required this.totalPoints,
  });
}

/// Períodos del ranking. `total` usa el acumulado del perfil; el resto suma los
/// puntos de los partidos con fecha en el rango.
enum _RankPeriod { week, month, season, total, custom }

/// Fila ya resuelta del ranking (identidad + puntos del período elegido).
class _RankEntry {
  final String name;
  final String handle;
  final int points;
  final bool isMe;
  const _RankEntry(this.name, this.handle, this.points, this.isMe);
}

/// Hoja del ranking con selector de período (semana/mes/temporada/total).
///
/// - Mis puntos del período salen de los getters locales del [PlaySessionService]
///   (frescos, incluyen partidos aún no subidos → evita doble conteo con Notion).
/// - Los de amigos se consultan a la DB "Partidos" de Notion filtrando por fecha
///   y por la lista de emails.
/// - Si Notion no está configurado, solo se ofrece "Total".
class _RankingSheet extends StatefulWidget {
  final String myName;
  final String myHandle;
  final int myTotalPoints;
  final PlaySessionService play;
  final List<_RankFriend> friends;

  const _RankingSheet({
    required this.myName,
    required this.myHandle,
    required this.myTotalPoints,
    required this.play,
    required this.friends,
  });

  @override
  State<_RankingSheet> createState() => _RankingSheetState();
}

class _RankingSheetState extends State<_RankingSheet> {
  // Orden de las páginas del swipe (mismo orden que los chips).
  static const _order = [
    _RankPeriod.week,
    _RankPeriod.month,
    _RankPeriod.total,
    _RankPeriod.season,
    _RankPeriod.custom,
  ];
  late final PageController _pageCtrl;
  int _page = 2; // arranca en Total (posición 2 del orden)
  // Entradas ya resueltas por período (evita recomputar/re-pegar al swipe).
  final Map<String, List<_RankEntry>> _cache = {};

  // Rango personalizado.
  DateTime? _customFrom;
  DateTime? _customTo;

  _RankPeriod get _period => _order[_page];

  // El ranking por período necesita el historial con fecha en el backend.
  bool get _periodsAvailable => ApiConfig.isConfigured;

  @override
  void initState() {
    super.initState();
    _pageCtrl = PageController(initialPage: _page);
    _rebuild(_period);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  String _cacheKey(_RankPeriod p) => p == _RankPeriod.custom
      ? 'custom_${_customFrom?.toIso8601String()}_${_customTo?.toIso8601String()}'
      : p.name;

  /// Inicio del rango para el período elegido (espejo de los getters locales del
  /// servicio: semana = lunes 00:00, mes = día 1 00:00, temporada = −180 días).
  DateTime _cutoff(_RankPeriod p) {
    final now = DateTime.now();
    switch (p) {
      case _RankPeriod.week:
        final monday = now.subtract(Duration(days: now.weekday - 1));
        return DateTime(monday.year, monday.month, monday.day);
      case _RankPeriod.month:
        return DateTime(now.year, now.month, 1);
      case _RankPeriod.season:
        // Temporada = semestre de calendario (1 ene–30 jun / 1 jul–31 dic).
        return PlaySessionService.seasonStart(now);
      case _RankPeriod.total:
        return DateTime.fromMillisecondsSinceEpoch(0);
      case _RankPeriod.custom:
        return _customFrom ?? DateTime(now.year, now.month, 1);
    }
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: now,
      initialDateRange: _customFrom != null && _customTo != null
          ? DateTimeRange(start: _customFrom!, end: _customTo!)
          : DateTimeRange(
              start: DateTime(now.year, now.month, 1),
              end: now,
            ),
      locale: const Locale('es', 'AR'),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: ColorScheme.dark(
            primary: AppColors.accent,
            onPrimary: Colors.white,
            surface: AppColors.bgElev,
            onSurface: AppColors.ink,
          ),
          dialogTheme: DialogThemeData(backgroundColor: AppColors.bgElev),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() {
        _customFrom = picked.start;
        _customTo = picked.end;
        _cache.removeWhere((k, _) => k.startsWith('custom_'));
      });
      final target = _order.indexOf(_RankPeriod.custom);
      _pageCtrl.animateToPage(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    }
  }

  int _myPeriodPoints(_RankPeriod p) {
    if (p == _RankPeriod.custom) {
      // Para rango custom, filtramos los partidos del período.
      if (_customFrom == null || _customTo == null) return 0;
      return widget.play.pointsInRange(_customFrom!, _customTo!);
    }
    return switch (p) {
      _RankPeriod.week => widget.play.pointsThisWeek,
      _RankPeriod.month => widget.play.pointsThisMonth,
      _RankPeriod.season => widget.play.pointsSeason,
      _RankPeriod.total => widget.myTotalPoints,
      _ => 0,
    };
  }

  Future<void> _rebuild(_RankPeriod p) async {
    final key = _cacheKey(p);
    if (_cache.containsKey(key)) return;

    // Modo Total: todo sale de los acumulados, sin red.
    if (p == _RankPeriod.total) {
      final list = <_RankEntry>[
        _RankEntry(widget.myName, widget.myHandle, widget.myTotalPoints, true),
        for (final f in widget.friends)
          _RankEntry(f.name, f.handle, f.totalPoints, false),
      ];
      list.sort((a, b) => b.points.compareTo(a.points));
      if (!mounted) return;
      setState(() => _cache[key] = list);
      return;
    }

    // Modo período: mis puntos de local, los de amigos del backend (que ya
    // agrupa y suma por email server-side).
    final byEmail = <String, int>{};
    final emails = widget.friends
        .map((f) => f.email)
        .where((e) => e.isNotEmpty)
        .toList();
    if (emails.isNotEmpty) {
      // Cache por período (solo períodos fijos, no el rango custom): reabrir el
      // ranking dentro del TTL no vuelve a pegar a la red. Se invalida al
      // agregar/quitar amigos y al resolver un partido.
      final rankKey =
          p == _RankPeriod.custom ? null : 'ranking::${p.name}';
      final cachedRank = rankKey == null
          ? null
          : ApiCache.peek<Map<String, int>>(rankKey);
      if (rankKey != null &&
          cachedRank != null &&
          ApiCache.isFresh(rankKey, ApiCache.ttlRanking)) {
        byEmail.addAll(cachedRank);
      } else {
        final cutoffIso = _cutoff(p).toIso8601String();
        try {
          final rows = await ApiClient().ranking(
            since: cutoffIso,
            emails: emails,
          );
          for (final row in rows) {
            final email = (row['email'] ?? '').toString().toLowerCase();
            final pts = (row['points'] as num?)?.round() ?? 0;
            if (email.isNotEmpty) byEmail[email] = pts;
          }
          if (rankKey != null) {
            ApiCache.put(rankKey, Map<String, int>.from(byEmail));
            unawaited(_persistRank(p, cutoffIso, byEmail));
          }
        } catch (_) {
          // Sin conexión: lo último que se bajó para ESTE mismo período (no el
          // de la semana pasada), marcado con la hora en que se bajó.
          final stale = rankKey == null ? null : await _readRank(p, cutoffIso);
          if (stale != null) {
            byEmail.addAll(stale.data);
            _staleAt[key] = stale.at;
          }
        }
      }
    }

    if (!mounted) return;
    final list = <_RankEntry>[
      _RankEntry(widget.myName, widget.myHandle, _myPeriodPoints(p), true),
      for (final f in widget.friends)
        _RankEntry(f.name, f.handle, byEmail[f.email] ?? 0, false),
    ];
    list.sort((a, b) => b.points.compareTo(a.points));
    setState(() => _cache[key] = list);
  }

  /// Cuándo se bajaron los datos de un período que se está mostrando del caché
  /// local (modo offline). Ausente = datos frescos.
  final Map<String, DateTime> _staleAt = {};

  String get _rankUser =>
      (context.read<Session>().email ?? '').trim().toLowerCase();

  String _rankPrefsKey(_RankPeriod p) => 'ranking_cache::$_rankUser::${p.name}';

  Future<void> _persistRank(
      _RankPeriod p, String since, Map<String, int> data) async {
    if (_rankUser.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _rankPrefsKey(p),
          jsonEncode({
            'since': since,
            'at': DateTime.now().millisecondsSinceEpoch,
            'data': data,
          }));
    } catch (_) {}
  }

  Future<({Map<String, int> data, DateTime at})?> _readRank(
      _RankPeriod p, String since) async {
    if (_rankUser.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_rankPrefsKey(p));
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      if (m['since'] != since) return null; // otro período (p. ej. otra semana)
      return (
        data: (m['data'] as Map)
            .map((k, v) => MapEntry(k.toString(), (v as num).toInt())),
        at: DateTime.fromMillisecondsSinceEpoch((m['at'] as num).toInt()),
      );
    } catch (_) {
      return null;
    }
  }

  void _select(_RankPeriod p) {
    final target = _order.indexOf(p);
    if (target == _page) return;
    _pageCtrl.animateToPage(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOut,
    );
  }

  String _subtitle(_RankPeriod p) => switch (p) {
        _RankPeriod.week => 'EXP de esta semana',
        _RankPeriod.month => 'EXP de este mes',
        _RankPeriod.season => 'EXP de la temporada (semestre)',
        _RankPeriod.total => 'EXP total',
        _RankPeriod.custom => _customFrom != null && _customTo != null
            ? '${_fmtShort(_customFrom!)} — ${_fmtShort(_customTo!)}'
            : 'Elegí un rango de fechas',
      };

  String _fmtShort(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.7,
      decoration: const BoxDecoration(
        color: AppColors.bgElev,
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // Handle.
            Container(
              margin: const EdgeInsets.only(top: 10),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.white(0.2),
                borderRadius: BorderRadius.circular(100),
              ),
            ),
            const SizedBox(height: 16),
            Text('Ranking',
                style: AppText.archivo(size: 20, weight: FontWeight.w900)),
            const SizedBox(height: 6),
            Text(
                _staleAt[_cacheKey(_period)] == null
                    ? _subtitle(_period)
                    : '${_subtitle(_period)} · sin conexión, datos de las '
                        '${_staleAt[_cacheKey(_period)]!.hour.toString().padLeft(2, '0')}:'
                        '${_staleAt[_cacheKey(_period)]!.minute.toString().padLeft(2, '0')}',
                textAlign: TextAlign.center,
                style: AppText.grotesk(size: 12, color: AppColors.white(0.4))),
            const SizedBox(height: 14),
            // Selector de período (solo si hay historial en Notion).
            if (_periodsAvailable) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _periodChip('Semana', _RankPeriod.week),
                    const SizedBox(width: 8),
                    _periodChip('Mes', _RankPeriod.month),
                    const SizedBox(width: 8),
                    _periodChip('Total', _RankPeriod.total),
                    const SizedBox(width: 8),
                    _periodChip('Temporada', _RankPeriod.season),
                  ],
                ),
              ),
              // El rango a medida necesita consultar al servidor.
              if (!context.select<Session, bool>((s) => s.offline)) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _periodChip(_customRangeLabel, _RankPeriod.custom),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
            ],
            // Lista de ranking: una página por período, deslizable.
            Expanded(
              child: PageView.builder(
                controller: _pageCtrl,
                itemCount: _order.length,
                onPageChanged: (i) {
                  setState(() => _page = i);
                  _rebuild(_order[i]);
                },
                itemBuilder: (_, i) => _periodPage(_order[i]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Página de un período: banner (solo temporada) + card con las filas.
  Widget _periodPage(_RankPeriod p) {
    final entries = _cache[_cacheKey(p)];
    if (entries == null) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
              strokeWidth: 2, color: AppColors.accent),
        ),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        children: [
          if (p == _RankPeriod.season) const SeasonBanner(compact: true),
          // Una sola card con filas planas separadas por hairlines.
          Container(
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(AppShape.rCard),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < entries.length; i++) ...[
                  if (i > 0)
                    Container(height: 1, color: AppColors.white(0.06)),
                  _rankRow(i, entries[i]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String get _customRangeLabel {
    if (_customFrom == null || _customTo == null) return '\u{1F4C5} Rango';
    return '\u{1F4C5} ${_fmtShort(_customFrom!)} — ${_fmtShort(_customTo!)}';
  }

  Widget _periodChip(String label, _RankPeriod p) => AppChip(
        label: label,
        active: _period == p,
        // La temporada lleva trofeo: es el eje competitivo que se reinicia.
        icon: p == _RankPeriod.season ? '\u{1F3C6}' : null,
        onTap: () async {
          if (p == _RankPeriod.custom) {
            await _pickCustomRange();
          } else {
            _select(p);
          }
        },
      );

  Widget _rankRow(int i, _RankEntry e) {
    // Puesto con color oro/plata/bronce para el top 3 (sin emojis).
    const gold = Color(0xFFFFD54A);
    const silver = Color(0xFFCFD8DC);
    const bronze = Color(0xFFCD7F32);
    final Color? medal = i == 0
        ? gold
        : i == 1
            ? silver
            : i == 2
                ? bronze
                : null;
    // Fila plana: "vos" se marca solo con tinte de acento, sin borde.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      color: e.isMe ? AppColors.accent.withAlpha(18) : Colors.transparent,
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: medal != null
                ? BoxDecoration(
                    color: medal.withAlpha(30), shape: BoxShape.circle)
                : null,
            child: Text(
              '${i + 1}',
              style: AppText.archivo(
                size: medal != null ? 14 : 13,
                weight: FontWeight.w900,
                color: medal ?? AppColors.white(0.4),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w700,
                    color: e.isMe ? AppColors.accent : AppColors.ink,
                  ),
                ),
                if (e.handle.isNotEmpty)
                  Text(
                    e.handle,
                    style: AppText.grotesk(
                      size: 10,
                      color: AppColors.white(0.4),
                    ),
                  ),
              ],
            ),
          ),
          Text('${e.points}',
              style: AppText.archivo(
                  size: 15,
                  weight: FontWeight.w800,
                  color: e.isMe ? AppColors.accent : AppColors.ink)),
          const SizedBox(width: 4),
          Text('EXP',
              style:
                  AppText.grotesk(size: 10, color: AppColors.white(0.35))),
        ],
      ),
    );
  }
}

/// Pestaña de amigos: buscar por handle, agregar (sin aceptación) y listar.
class _FriendsTab extends StatefulWidget {
  final Profile profile;
  const _FriendsTab({required this.profile});

  @override
  State<_FriendsTab> createState() => _FriendsTabState();
}

class _FriendsTabState extends State<_FriendsTab> {
  final _service = FriendsService();
  final _searchCtrl = TextEditingController();
  late Future<List<Friend>> _future;
  bool _adding = false;

  String get _ownerEmail => widget.profile.userEmail;

  @override
  void initState() {
    super.initState();
    _future = _load();
    // Refresca la presencia de los perfiles (estado "Jugando" de los amigos).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ProfilesProvider>().load();
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<List<Friend>> _load() async {
    if (!_service.isConfigured || _ownerEmail.isEmpty) return [];
    try {
      return await _service.listFriends(_ownerEmail);
    } catch (_) {
      return [];
    }
  }

  void _refresh() => setState(() {
        _future = _load();
      });

  Future<void> _add() async {
    final input = _searchCtrl.text.trim();
    if (input.isEmpty) return;
    if (!requireOnline(context)) return;
    FocusScope.of(context).unfocus();
    setState(() => _adding = true);
    try {
      final found = await _service.searchByHandle(input);
      if (!mounted) return;
      if (found == null) {
        _snack('No existe ningún jugador con ese handle');
      } else if (FriendsService.normalizeHandle(input) == widget.profile.handle) {
        _snack('No te podés agregar a vos mismo');
      } else {
        final current = await _future;
        final already = current.any((f) => f.friendHandle == found.handle);
        if (already) {
          _snack('${found.handle} ya está en tus amigos');
        } else {
          await _service.addFriend(_ownerEmail, found);
          AnalyticsService.event('friend_add');
          _searchCtrl.clear();
          _snack('¡Agregaste a ${found.name}!');
          _refresh();
        }
      }
    } catch (_) {
      _snack('No se pudo agregar. Revisá la conexión.');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _remove(Friend f) async {
    if (!requireOnline(context)) return;
    // Se dispara desde un menú contextual, así que no hay botón donde poner un
    // spinner: va overlay.
    try {
      await runBusy(context, () => _service.removeFriend(f.pageId));
      AnalyticsService.event('friend_remove', {'reason': 'remove'});
      _refresh();
    } catch (_) {
      _snack('No se pudo eliminar.');
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: AppText.grotesk(size: 13)),
        backgroundColor: AppColors.bgElev,
      ),
    );
  }

  void _inviteFriend() {
    Share.share(
      'Quiero invitarte a formar parte de la comunidad de 1of1 🏀\n'
      'https://play.google.com/store/apps/details?id=com.buschfranco.oneofone',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    // Search bar protagonista: sólida y con borde claro franco.
                    color: AppColors.glass,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                    border: Border.all(color: AppColors.line, width: 1),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.alternate_email, size: 16, color: AppColors.white(0.4)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          style: AppText.grotesk(size: 14),
                          cursorColor: AppColors.accent,
                          onSubmitted: (_) => _add(),
                          decoration: InputDecoration(
                            hintText: 'Buscar por handle (ej. mateo.r)',
                            hintStyle: AppText.grotesk(size: 13.5, color: AppColors.white(0.35)),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              PressableWidget(
                onTap: _inviteFriend,
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: AppColors.glass,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                    border: Border.all(color: AppColors.line, width: 1),
                  ),
                  child: Icon(Icons.share_outlined, color: AppColors.white(0.6), size: 20),
                ),
              ),
              const SizedBox(width: 10),
              PressableWidget(
                onTap: _adding ? null : _add,
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    // Acento plano + borde negro (sin degradado).
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                    border: Border.all(color: AppColors.line, width: 1),
                  ),
                  child: _adding
                      ? const Padding(
                          padding: EdgeInsets.all(14),
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.person_add_alt_1, color: Colors.white, size: 20),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: FutureBuilder<List<Friend>>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.white(0.4)),
                  ),
                );
              }
              // Ocultamos a los usuarios bloqueados de este dispositivo.
              final blocked = context.watch<BlockedProvider>();
              final friends = (snap.data ?? [])
                  .where((f) => !blocked.isBlocked(f.friendEmail))
                  .toList();
              if (friends.isEmpty) {
                // Estado vacío plano: solo texto, sin box.
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Text(
                      'Todavía no agregaste amigos. Buscá su handle arriba y agregalos',
                      style: AppText.grotesk(
                          size: 12.5, color: AppColors.white(0.35)),
                    ),
                  ),
                );
              }
              // Una sola card con filas planas separadas por hairlines.
              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 180),
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.card,
                      borderRadius: BorderRadius.circular(AppShape.rCard),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (var i = 0; i < friends.length; i++) ...[
                          if (i > 0)
                            Container(
                                height: 1, color: AppColors.white(0.06)),
                          _friendCard(friends[i]),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  /// Línea "Jugando en X · 1h 20m" si el amigo lo permite. null si no aplica.
  Widget? _presenceLine(Friend f) {
    final prof = context.watch<ProfilesProvider>().byEmail(f.friendEmail);
    if (prof == null || !prof.playing || !prof.shareStatus) return null;

    var label = 'Jugando';
    if (prof.shareCourt && prof.playingCourtId.isNotEmpty) {
      final courts = context.watch<CourtsProvider>().courts;
      final match = courts.where((c) => c.id == prof.playingCourtId);
      if (match.isNotEmpty) label = 'Jugando en ${match.first.name}';
    }
    // El tiempo corre en vivo (contador local cada 1s) usando PlayingSince como
    // base estática: cero peticiones a la base por segundo.
    DateTime? since;
    if (prof.shareTime && prof.playingSince.isNotEmpty) {
      since = DateTime.tryParse(prof.playingSince);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: const BoxDecoration(
              color: AppColors.open,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: since == null
                ? Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(
                        size: 11,
                        weight: FontWeight.w600,
                        color: AppColors.open),
                  )
                : _LiveElapsed(since: since, prefix: '$label · '),
          ),
        ],
      ),
    );
  }

  /// "Jugó en X · 12/5 14:30" si el amigo lo comparte y no está jugando ahora.
  /// null si no aplica.
  Widget? _lastPlayedLine(Friend f) {
    final prof = context.watch<ProfilesProvider>().byEmail(f.friendEmail);
    if (prof == null ||
        prof.playing ||
        !prof.showLastPlayed ||
        prof.lastPlayedAt.isEmpty) {
      return null;
    }
    final at = DateTime.tryParse(prof.lastPlayedAt);
    if (at == null) return null;

    var label = 'Jugó';
    if (prof.lastPlayedCourtId.isNotEmpty) {
      final courts = context.watch<CourtsProvider>().courts;
      final match = courts.where((c) => c.id == prof.lastPlayedCourtId);
      if (match.isNotEmpty) label = 'Jugó en ${match.first.name}';
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Icon(Icons.history, size: 12, color: AppColors.white(0.4)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '$label · ${_fmtDateTime(at)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.grotesk(size: 11, color: AppColors.white(0.45)),
            ),
          ),
        ],
      ),
    );
  }

  /// Fecha + hora corta, ej. "12/5 · 14:30".
  String _fmtDateTime(DateTime d) {
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    return '${d.day}/${d.month} · $hh:$mm';
  }

  /// Avatar del amigo: muestra su insignia de clan (con su color/tipografía),
  /// o su foto, o la inicial como fallback.
  Widget _friendAvatar(String initial, Profile? fp) {
    final hasClan = (fp?.clan ?? '').trim().isNotEmpty;
    final color = clanColor(fp?.avatarColor ?? '');
    final textColor = clanTextColor(fp?.clanTextColor ?? '');
    final useImage = !hasClan && (fp?.avatar ?? '').isNotEmpty;
    final label = hasClan ? fp!.clan.trim().toUpperCase() : initial;
    final inner = Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // Avatar de amigo: plano, borde negro y sombra dura chica.
        borderRadius: BorderRadius.circular(AppShape.rBtn),
        border: Border.all(color: AppColors.line, width: 1),
        color: color, // fondo si la foto no carga (sin red)
        image: useImage
            ? DecorationImage(
                image: NetworkImage(fp!.avatar),
                fit: BoxFit.cover,
                onError: (_, _) {})
            : null,
        boxShadow: AppFx.hardShadow(offset: const Offset(2, 2)),
      ),
      child: useImage
          ? null
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: clanFontStyle(fp?.clanFont ?? '',
                      size: hasClan ? 16 : 20, color: textColor),
                ),
              ),
            ),
    );
    return framedAvatar(frameById(fp?.avatarFrame ?? ''), AppShape.rBtn, inner);
  }

  Widget _friendCard(Friend f) {
    final initial = (f.friendName.isNotEmpty ? f.friendName[0] : '?').toUpperCase();
    final presence = _presenceLine(f);
    // Si no está jugando, mostramos cuándo jugó por última vez (si lo comparte).
    final lastPlayed = presence == null ? _lastPlayedLine(f) : null;
    final fp = context.watch<ProfilesProvider>().byEmail(f.friendEmail);
    final friendTitle = fp?.title ?? '';
    final friendClan = fp?.clan ?? '';
    final friendLevel = (fp?.level ?? '').isEmpty ? '1' : fp!.level;
    // Fila plana (va dentro de la card única con hairlines).
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          _friendAvatar(initial, fp),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        f.friendName.isEmpty ? f.friendHandle : f.friendName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.archivo(size: 15, weight: FontWeight.w700),
                      ),
                    ),
                    if (friendClan.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text('[$friendClan]',
                          style: AppText.grotesk(
                              size: 11,
                              weight: FontWeight.w800,
                              color: AppColors.accent)),
                    ],
                    const SizedBox(width: 6),
                    // Nivel plano pegado al nombre (sin chip bordeado).
                    Text('NV $friendLevel',
                        style: AppText.grotesk(
                            size: 10,
                            weight: FontWeight.w800,
                            color: AppColors.accent,
                            letterSpacing: 0.06)),
                  ],
                ),
                Text(
                  f.friendHandle,
                  style: AppText.grotesk(size: 12, color: AppColors.white(0.5)),
                ),
                if (friendTitle.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      friendTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.grotesk(
                          size: 11,
                          weight: FontWeight.w700,
                          color: titleByName(friendTitle)?.color ?? kGold),
                    ),
                  ),
                ?presence,
                ?lastPlayed,
              ],
            ),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            color: AppColors.bgElev,
            // `child` en vez de `icon` para no heredar los 48px del IconButton.
            child: Padding(
              padding: const EdgeInsets.all(6),
              child:
                  Icon(Icons.more_vert, size: 20, color: AppColors.white(0.4)),
            ),
            onSelected: (v) {
              switch (v) {
                case 'remove':
                  _remove(f);
                  break;
                case 'block':
                  _blockFriend(f);
                  break;
                case 'report':
                  _reportFriend(f);
                  break;
              }
            },
            itemBuilder: (_) => [
              _menuItem('remove', Icons.person_remove_outlined, 'Quitar amigo'),
              _menuItem('block', Icons.block, 'Bloquear'),
              _menuItem('report', Icons.flag_outlined, 'Reportar'),
            ],
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _menuItem(String value, IconData icon, String label) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 17, color: AppColors.white(0.7)),
          const SizedBox(width: 10),
          Text(label, style: AppText.grotesk(size: 13)),
        ],
      ),
    );
  }

  /// Bloquea a un usuario (local): oculta su contenido y lo quita de amigos.
  Future<void> _blockFriend(Friend f) async {
    // Bloquear es local, pero además rompe la amistad en el server: eso pega a
    // la red y se dispara desde un menú contextual, sin botón donde poner un
    // spinner.
    final blocked = context.read<BlockedProvider>();
    final sync = context.read<SyncCoordinator>();
    await runBusy(context, () async {
      await blocked.block(f.friendEmail);
      try {
        await _service.removeFriend(f.pageId);
      } catch (_) {
        // Sin conexión: el bloqueo ya quedó en el celu; la baja de la amistad
        // en el servidor se reintenta en el próximo batch con red.
        await sync.queueUnfriend(f.pageId);
      }
    });
    if (!mounted) return;
    _refresh();
    AnalyticsService.event('friend_remove', {'reason': 'block'});
    _snack('Bloqueaste a ${f.friendName.isEmpty ? f.friendHandle : f.friendName}');
  }

  Future<void> _reportFriend(Friend f) async {
    final ok = await ReportService.report(
      tipo: 'usuario',
      referencia: '${f.friendHandle} (${f.friendEmail})',
      reportadoPor: _ownerEmail,
    );
    if (!mounted) return;
    if (!ok) _snack('No se pudo abrir el mail. Escribinos a $kSupportEmail.');
  }
}

/// Diálogo para editar el handle. Valida formato y unicidad vía Session.
class _EditHandleDialog extends StatefulWidget {
  final String current;
  const _EditHandleDialog({required this.current});

  @override
  State<_EditHandleDialog> createState() => _EditHandleDialogState();
}

class _EditHandleDialogState extends State<_EditHandleDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.current.replaceFirst('@', ''));
  late final TextEditingController _weightCtrl = TextEditingController(
      text: BodyFields.summary(context.read<Session>().bodyWeight, null)
              ?.replaceAll(' kg', '') ??
          '');
  late String? _sex = context.read<Session>().bodySex;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    _weightCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final session = context.read<Session>();
    final double? weight;
    try {
      weight = BodyFields.parseWeight(_weightCtrl.text);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    final handleChanged = FriendsService.normalizeHandle(_ctrl.text) !=
        FriendsService.normalizeHandle(widget.current);
    if (handleChanged && session.offline) {
      setState(() => _error = 'Necesitás conexión para cambiar el handle.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    // Local e instantáneo: anda también sin conexión.
    await session.setBody(weightKg: weight, sex: _sex);
    // Sin cambios de handle, setHandle no pega a la red.
    final err = await session.setHandle(_ctrl.text);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _loading = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // El fondo/forma los pone el dialogTheme global (neobrutalista).
    return AlertDialog(
      title: Text('Editar perfil',
          style: AppText.archivo(size: 18, weight: FontWeight.w800)),
      content: SingleChildScrollView(
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Handle',
              style: AppText.grotesk(
                  size: 12, weight: FontWeight.w700, color: AppColors.white(0.6))),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: AppColors.bgElev,
              borderRadius: BorderRadius.circular(AppShape.rBtn),
              border: Border.all(color: AppColors.white(0.25), width: 1.5),
            ),
            child: Row(
              children: [
                Text('@',
                    style: AppText.archivo(
                        size: 16, weight: FontWeight.w800, color: AppColors.accent)),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    autofocus: true,
                    style: AppText.grotesk(size: 14),
                    cursorColor: AppColors.accent,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _save(),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9._]')),
                      LengthLimitingTextInputFormatter(20),
                    ],
                    decoration: InputDecoration(
                      hintText: 'tu.handle',
                      hintStyle: AppText.grotesk(size: 14, color: AppColors.white(0.35)),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Opcional: con tu sexo y tu peso, las calorías estimadas desde el '
            'pulso de tu reloj salen más precisas. Se guardan solo en tu celular.',
            style: AppText.grotesk(
                size: 11.5, color: AppColors.white(0.5), height: 1.4),
          ),
          const SizedBox(height: 12),
          BodyFields(
            sex: _sex,
            onSex: (v) => setState(() => _sex = v),
            weight: _weightCtrl,
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!,
                style: AppText.grotesk(size: 12, color: AppColors.accentDark)),
          ],
        ],
      ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.pop(context, false),
          child: Text('Cancelar',
              style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
        ),
        TextButton(
          onPressed: _loading ? null : _save,
          child: _loading
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
                )
              : Text('Guardar',
                  style: AppText.grotesk(
                      size: 13, weight: FontWeight.w700, color: AppColors.accent)),
        ),
      ],
    );
  }
}

/// Construye el TextStyle del clan para una familia de Google Fonts. Si el
/// nombre no existe, cae a Archivo.
/// Fuerza el texto a mayúsculas mientras se escribe (insignia de clan).
class _UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    return newValue.copyWith(text: newValue.text.toUpperCase());
  }
}

/// Bottom sheet para definir la insignia de clan (hasta 4 caracteres), el color
/// de fondo, el color de las letras, el marco y la tipografía.
class _ClanBadgeDialog extends StatefulWidget {
  final String currentClan;
  final String currentColor;
  final String currentTextColor;
  final String currentFont;
  final String currentFrame;
  final int level;
  const _ClanBadgeDialog({
    required this.currentClan,
    required this.currentColor,
    required this.currentTextColor,
    required this.currentFont,
    required this.currentFrame,
    required this.level,
  });

  @override
  State<_ClanBadgeDialog> createState() => _ClanBadgeDialogState();
}

class _ClanBadgeDialogState extends State<_ClanBadgeDialog> {
  late final TextEditingController _ctrl;
  late String _color;
  late String _textColor;
  late String _font;
  late String _frame;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.currentClan);
    _color = widget.currentColor.trim().isEmpty
        ? kBgColors.first.hex
        : widget.currentColor.trim().toUpperCase();
    _textColor = widget.currentTextColor.trim().isEmpty
        ? kTextColors.first.hex
        : widget.currentTextColor.trim().toUpperCase();
    _font = widget.currentFont.trim().isEmpty
        ? kFonts.first.family
        : widget.currentFont.trim();
    _frame =
        widget.currentFrame.trim().isEmpty ? 'none' : widget.currentFrame.trim();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final err = await context.read<Session>().setClanBadge(
          clan: _ctrl.text,
          color: _color,
          textColor: _textColor,
          font: _font,
          frame: _frame,
        );
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _loading = false;
        _error = err;
      });
    }
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(text.toUpperCase(),
          style: AppText.grotesk(
              size: 11,
              weight: FontWeight.w600,
              color: AppColors.white(0.4),
              letterSpacing: 0.08)),
    );
  }

  Widget _lockableChip({
    required bool unlocked,
    required bool selected,
    required int unlockLevel,
    required VoidCallback onTap,
    required Widget child,
  }) {
    return PressableWidget(
      onTap: unlocked ? onTap : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withAlpha(50)
              : AppColors.white(0.05),
          borderRadius: BorderRadius.circular(AppShape.rChip),
          border: Border.all(
            color: selected
                ? AppColors.accent.withAlpha(100)
                : AppColors.white(0.08),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            child,
            if (!unlocked) ...[
              const SizedBox(width: 6),
              Icon(Icons.lock_rounded,
                  size: 12, color: AppColors.white(0.4)),
              const SizedBox(width: 2),
              Text('Nv $unlockLevel',
                  style: AppText.grotesk(
                      size: 10, color: AppColors.white(0.4))),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bg = clanColor(_color);
    final fg = clanTextColor(_textColor);
    final preview = _ctrl.text.trim().isEmpty ? 'CLAN' : _ctrl.text.trim();
    final bottom = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      decoration: const BoxDecoration(
        color: AppColors.bgElev,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 200),
        padding: EdgeInsets.only(bottom: bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.white(0.15),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Insignia de Clan',
                        style: AppText.archivo(
                            size: 20, weight: FontWeight.w800)),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context, false),
                    icon: Icon(Icons.close_rounded,
                        color: AppColors.white(0.5), size: 22),
                    splashRadius: 20,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            // ── Preview ──
            Center(
              child: framedAvatar(
                frameById(_frame),
                AppShape.rCard,
                Container(
                  width: 80,
                  height: 80,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppShape.rCard),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        bg,
                        bg.withAlpha(200),
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: bg.withAlpha(80),
                        blurRadius: 24,
                        spreadRadius: 0,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(preview,
                          style: clanFontStyle(_font, size: 28, color: fg)),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            // ── Opciones scrolleables ──
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionLabel('Texto'),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      decoration: BoxDecoration(
                        color: AppColors.white(0.05),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: AppColors.white(0.08), width: 1),
                      ),
                      child: TextField(
                        controller: _ctrl,
                        textAlign: TextAlign.center,
                        style:
                            AppText.archivo(size: 20, weight: FontWeight.w800),
                        cursorColor: AppColors.accent,
                        textInputAction: TextInputAction.done,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _save(),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'[a-zA-Z0-9]')),
                          LengthLimitingTextInputFormatter(4),
                          _UpperCaseFormatter(),
                        ],
                        decoration: InputDecoration(
                          hintText: 'TRPL',
                          hintStyle: AppText.archivo(
                              size: 20,
                              weight: FontWeight.w800,
                              color: AppColors.white(0.2)),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    _sectionLabel('Marco'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final fr in kFrames)
                          _lockableChip(
                            unlocked: fr.unlockedAt(widget.level),
                            selected: _frame == fr.id,
                            unlockLevel: fr.unlockLevel,
                            onTap: () => setState(() => _frame = fr.id),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: fr.isNone
                                        ? null
                                        : LinearGradient(colors: fr.ring),
                                    color:
                                        fr.isNone ? AppColors.white(0.1) : null,
                                    border: fr.isNone
                                        ? Border.all(
                                            color: AppColors.white(0.25))
                                        : null,
                                    boxShadow: fr.isNone
                                        ? null
                                        : [
                                            BoxShadow(
                                              color: fr.glow.withAlpha(60),
                                              blurRadius: 6,
                                            ),
                                          ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(fr.name,
                                    style: AppText.grotesk(
                                        size: 12, weight: FontWeight.w600)),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _sectionLabel('Tipografía'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final f in kFonts)
                          _lockableChip(
                            unlocked: f.unlockedAt(widget.level),
                            selected: _font == f.family,
                            unlockLevel: f.unlockLevel,
                            onTap: () => setState(() => _font = f.family),
                            child: Text(preview,
                                style: clanFontStyle(f.family,
                                    size: 18, color: AppColors.ink)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _ColorPicker(
                      label: 'Color de fondo',
                      colors: kBgColors,
                      level: widget.level,
                      value: _color,
                      onChanged: (hex) => setState(() => _color = hex),
                    ),
                    const SizedBox(height: 20),
                    _ColorPicker(
                      label: 'Color de texto',
                      colors: kTextColors,
                      level: widget.level,
                      value: _textColor,
                      onChanged: (hex) => setState(() => _textColor = hex),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!,
                          style: AppText.grotesk(
                              size: 12, color: AppColors.accentDark)),
                    ],
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
            // ── Botones de acción ──
            Container(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                      color: AppColors.white(0.06), width: 1),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed:
                          _loading ? null : () => Navigator.pop(context, false),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppShape.rChip),
                          side: BorderSide(
                              color: AppColors.white(0.12), width: 1),
                        ),
                      ),
                      child: Text('Cancelar',
                          style: AppText.grotesk(
                              size: 14, color: AppColors.white(0.6))),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: TextButton(
                      onPressed: _loading ? null : _save,
                      style: TextButton.styleFrom(
                        backgroundColor: AppColors.accent,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppShape.rChip),
                        ),
                      ),
                      child: _loading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : Text('Aplicar',
                              style: AppText.grotesk(
                                  size: 14,
                                  weight: FontWeight.w700,
                                  color: Colors.white)),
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

/// Selector de color con muestras circulares más grandes y mejor feedback visual.
class _ColorPicker extends StatefulWidget {
  final String label;
  final List<CosmeticColor> colors;
  final int level;
  final String value;
  final ValueChanged<String> onChanged;
  const _ColorPicker({
    required this.label,
    required this.colors,
    required this.level,
    required this.value,
    required this.onChanged,
  });

  @override
  State<_ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<_ColorPicker> {
  late String _value;

  @override
  void initState() {
    super.initState();
    _value = widget.value;
  }

  void _select(String hex) {
    setState(() => _value = hex);
    widget.onChanged(hex);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.label.toUpperCase(),
            style: AppText.grotesk(
                size: 11,
                weight: FontWeight.w600,
                color: AppColors.white(0.4),
                letterSpacing: 0.08)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final c in widget.colors)
              () {
                final unlocked = c.unlockedAt(widget.level);
                final selected = _value == c.hex;
                final contrast = clanColor(c.hex).computeLuminance() > 0.6
                    ? Colors.black
                    : Colors.white;
                return PressableWidget(
                  onTap: unlocked ? () => _select(c.hex) : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: selected ? 42 : 38,
                    height: selected ? 42 : 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: clanColor(c.hex),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected
                            ? Colors.white
                            : AppColors.white(0.1),
                        width: selected ? 2.5 : 1,
                      ),
                      boxShadow: selected
                          ? [
                              BoxShadow(
                                color: clanColor(c.hex).withAlpha(80),
                                blurRadius: 10,
                                spreadRadius: 1,
                              ),
                            ]
                          : null,
                    ),
                    child: !unlocked
                        ? Icon(Icons.lock_rounded,
                            size: 14, color: contrast.withAlpha(180))
                        : (selected
                            ? Icon(Icons.check_rounded,
                                size: 18, color: contrast)
                            : null),
                  ),
                );
              }(),
          ],
        ),
      ],
    );
  }
}

/// Ajustes de privacidad de presencia: qué comparte el usuario mientras juega.
class _PrivacyDialog extends StatefulWidget {
  final Profile profile;
  const _PrivacyDialog({required this.profile});

  @override
  State<_PrivacyDialog> createState() => _PrivacyDialogState();
}

class _PrivacyDialogState extends State<_PrivacyDialog> {
  late bool _status = widget.profile.shareStatus;
  late bool _court = widget.profile.shareCourt;
  late bool _time = widget.profile.shareTime;
  late bool _showLast = widget.profile.showLastPlayed;
  late bool _background = context.read<PlaySessionService>().backgroundEnabled;
  late bool _nudge = context.read<PlaySessionService>().nudgeEnabled;
  bool _saving = false;

  Future<void> _save() async {
    final play = context.read<PlaySessionService>();
    final session = context.read<Session>();
    setState(() => _saving = true);
    // Background y aviso de reenganche son locales (por dispositivo); se
    // aplican siempre, aunque después falle la escritura de las preferencias
    // de privacidad, que sí van al backend.
    await play.setBackground(_background);
    await play.setNudge(_nudge);
    final err = await session.setSharePrefs(
          shareStatus: _status,
          shareCourt: _court,
          shareTime: _time,
          showLastPlayed: _showLast,
        );
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context);
    } else {
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err, style: AppText.grotesk(size: 13))),
      );
    }
  }

  /// Al ACTIVAR la detección en segundo plano mostramos primero la divulgación
  /// destacada que exige Google Play (qué se recolecta, para qué y que ocurre
  /// con la app cerrada) ANTES de disparar el permiso del sistema. Al desactivar
  /// no hay disclosure. El permiso "Siempre" se pide solo tras aceptar.
  Future<void> _toggleBackground(bool v) async {
    if (!v) {
      setState(() => _background = false);
      return;
    }
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        title: Text('Ubicación en segundo plano',
            style: AppText.archivo(size: 17, weight: FontWeight.w800)),
        content: Text(
          '1of1 recolecta tu ubicación para detectar y registrar tus sesiones de juego, '
          'incluso cuando la app está cerrada o no la estás usando. '
          'Solo guardamos en qué cancha jugaste, no tus coordenadas. '
          'Podés desactivarlo cuando quieras desde acá o desde los ajustes del '
          'sistema.',
          style: AppText.grotesk(size: 13, color: AppColors.white(0.75)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Ahora no',
                style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Permitir',
                style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w800,
                    color: AppColors.accent)),
          ),
        ],
      ),
    );
    if (accept != true) return;
    await requestBackgroundLocation();
    if (mounted) setState(() => _background = true);
  }

  Widget _switchRow(String title, String subtitle, bool value,
      ValueChanged<bool> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: AppText.grotesk(size: 13, weight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: AppText.grotesk(size: 11, color: AppColors.white(0.45))),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: Colors.white,
            activeTrackColor: AppColors.accent,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // El fondo/forma los pone el dialogTheme global (neobrutalista).
    return AlertDialog(
      scrollable: true,
      title: Text('Privacidad',
          style: AppText.archivo(size: 18, weight: FontWeight.w800)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Cuando estés jugando en una cancha:',
            style: AppText.grotesk(size: 12, color: AppColors.white(0.55)),
          ),
          const SizedBox(height: 8),
          _switchRow(
            'Estado visible para amigos',
            'Tus amigos ven que estás "Jugando".',
            _status,
            (v) => setState(() => _status = v),
          ),
          _switchRow(
            'Mostrar la cancha',
            'Aparecés en la cancha donde estás jugando.',
            _court,
            (v) => setState(() => _court = v),
          ),
          _switchRow(
            'Mostrar el tiempo',
            'Se ve cuánto tiempo llevás jugando.',
            _time,
            (v) => setState(() => _time = v),
          ),
          _switchRow(
            'Mostrar última sesión',
            'Cuando no estés jugando, tus amigos ven cuándo y dónde jugaste por última vez.',
            _showLast,
            (v) => setState(() => _showLast = v),
          ),
          const SizedBox(height: 8),
          Divider(color: AppColors.white(0.08), height: 1),
          const SizedBox(height: 8),
          _switchRow(
            'Detectar en segundo plano',
            'Detecta y guarda tus sesiones de juego aunque no tengas la app abierta. Requiere permiso de ubicación "Siempre".',
            _background,
            _toggleBackground,
          ),
          _switchRow(
            'Recordarme volver a jugar',
            'Un aviso si pasan varios días sin que pises una cancha. Como mucho tres, y después te dejamos en paz.',
            _nudge,
            (v) => setState(() => _nudge = v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text('Cancelar',
              style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
        ),
        TextButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.accent),
                )
              : Text('Guardar',
                  style: AppText.grotesk(
                      size: 13, weight: FontWeight.w700, color: AppColors.accent)),
        ),
      ],
    );
  }
}

/// Tiempo transcurrido que corre en vivo (tick local cada 1s) desde [since].
/// Usa el timestamp estático del amigo como base, sin pegarle a la red.
class _LiveElapsed extends StatefulWidget {
  final DateTime since;
  final String prefix;
  const _LiveElapsed({required this.since, this.prefix = ''});

  @override
  State<_LiveElapsed> createState() => _LiveElapsedState();
}

class _LiveElapsedState extends State<_LiveElapsed> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final secs = DateTime.now().difference(widget.since).inSeconds;
    return Text(
      '${widget.prefix}${PlaySessionService.fmt(secs < 0 ? 0 : secs)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppText.grotesk(
          size: 11, weight: FontWeight.w600, color: AppColors.open),
    );
  }
}
