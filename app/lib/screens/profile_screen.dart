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
import '../data/stats_period.dart';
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
import '../theme/app_theme.dart';
import 'legal_screen.dart';
import 'notifications_screen.dart';
import 'match_detail_screen.dart';
import 'crew_screen.dart';
import 'game_stats_screen.dart';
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
import '../widgets/section_title.dart';
import '../widgets/pill_bar.dart';
import '../widgets/form_style.dart';
import '../widgets/friend_qr_sheet.dart';
import '../widgets/court_lines.dart';
import '../widgets/segmented_tabs.dart';

class ProfileScreen extends StatefulWidget {
  /// Abre el detalle de una cancha (al tocar un favorito).
  final ValueChanged<String>? onSelectCourt;

  /// Subpestaña activa (0 = Perfil, 1 = Amigos, 2 = Crew). Si viene dada, el estado lo
  /// controla el padre (para poder cambiarla con swipe desde el shell); si es
  /// null, la pantalla la maneja internamente.
  final int? activeTab;
  final ValueChanged<int>? onTabChange;

  /// Al cambiar, Amigos vuelve a pedir la lista (ver `MainShell`).
  final int friendsVersion;

  const ProfileScreen({
    super.key,
    this.friendsVersion = 0,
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

  // Ancla de la sección "Últimas sesiones" para hacer scroll hacia ella al
  // tocar el mazo de puntos que va debajo del nivel.
  final GlobalKey _historyKey = GlobalKey();
  final ScrollController _scrollCtrl = ScrollController();

  // Historial paginado: el log llega a cientos de sesiones y mostrarlos todos de una
  // hace una lista interminable de scrollear. De a tandas también evita
  // construir 100 filas de golpe cuando el usuario llega al final.
  static const int _historyPreview = 5;
  static const int _historyPage = 10;
  int _historyShown = _historyPreview;

  // Período de "Estadísticas de juego" y "Estado". null = el mes en curso: así,
  // si cambia el mes con la app abierta, sigue mostrando el actual.
  StatsPeriod? _statsPeriod;

  /// Período elegido. Si el mes ya no tiene sesiones (se borró la última),
  /// vuelve al actual en vez de quedar parado en uno que no está en la lista.
  StatsPeriod _periodFor(List<StatsPeriod> options) =>
      options.contains(_statsPeriod) ? _statsPeriod! : options.first;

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
                    _header(profile),
                    Expanded(
                      child: _tab == 2
                          ? const CrewScreen(topPadding: 0, embedded: true)
                          : _FriendsTab(
                              key: ValueKey(widget.friendsVersion),
                              profile: profile),
                    ),
                  ],
                ),
        ],
      ),
    );
  }

  /// Título, acciones y subpestañas: igual en las tres.
  Widget _header(Profile profile) {
    final loggedIn = context.read<Session>().isLoggedIn;
    // Las keys del tour van solo en la subpestaña Perfil, que es donde corre.
    final tour = _tab == 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 52, 20, 20),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: displayTitle('Perfil', size: 44)),
              KeyedSubtree(
                key: tour ? TourKeys.profileNotif : null,
                child: _notifButton(context),
              ),
              if (loggedIn) ...[
                const SizedBox(width: 8),
                KeyedSubtree(
                  key: tour ? TourKeys.profileSettings : null,
                  child: _roundButton(Icons.settings_outlined, 'Ajustes',
                      () => _openSettings(context, profile)),
                ),
              ],
              const SizedBox(width: 8),
              _roundButton(Icons.logout, 'Cerrar sesión',
                  () => _confirmLogout(context)),
            ],
          ),
          const SizedBox(height: 14),
          SegmentedTabs(
            key: TourKeys.profileTabs,
            labels: const ['Perfil', 'Amigos', 'Crew'],
            activeIndex: _tab,
            onChange: _setTab,
          ),
        ],
      ),
    );
  }

  Widget _roundButton(IconData icon, String label, VoidCallback onTap) {
    return Semantics(
      button: true,
      label: label,
      child: PressableWidget(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.white(0.08),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: AppColors.ink, size: 20),
        ),
      ),
    );
  }

  /// Campana con las notificaciones sin leer + invitaciones pendientes a
  /// pickup. Abre el listado.
  Widget _notifButton(BuildContext context) {
    final myEmail = (context.read<Session>().email ?? '').trim().toLowerCase();
    final invites =
        context.watch<PickupsProvider>().pendingInvitesFor(myEmail).length;
    final unread = context.watch<PlaySessionService>().unreadCount + invites;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        _roundButton(
          Icons.notifications_outlined,
          unread > 0 ? 'Notificaciones, $unread sin leer' : 'Notificaciones',
          () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const NotificationsScreen()),
          ),
        ),
        if (unread > 0)
          Positioned(
            top: -3,
            right: -3,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: BorderRadius.circular(AppShape.rChip),
                ),
                alignment: Alignment.center,
                child: Text(
                  unread > 9 ? '9+' : '$unread',
                  style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w800,
                    height: 1,
                    color: AppColors.onAccent,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _profileView(Profile profile) {
    final ps = context.watch<PlaySessionService>();
    final periods = StatsPeriod.optionsFor(ps.log);
    final period = _periodFor(periods);
    final loggedIn = context.read<Session>().isLoggedIn;
    Widget pad(Widget child) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20), child: child);
    Widget section(String title, Widget child, {Key? key}) => Padding(
          key: key,
          padding: const EdgeInsets.fromLTRB(20, 36, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [SectionTitle(title: title), child],
          ),
        );
    return ListView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.only(bottom: 180),
      children: [
        _header(profile),
        pad(_identity(profile, loggedIn)),
        const SizedBox(height: 24),
        pad(KeyedSubtree(
            key: TourKeys.profileLevel, child: _levelWithHistory())),
        const SizedBox(height: 24),
        pad(KeyedSubtree(key: TourKeys.profileStats, child: _statsRow())),
        if (ps.log.isNotEmpty) ...[
          const SizedBox(height: 32),
          PillBar(items: [
            for (final p in periods)
              (
                label: p.label(),
                active: p == period,
                // El actual se guarda como null (ver [_statsPeriod]).
                onTap: () => setState(
                    () => _statsPeriod = p == periods.first ? null : p),
              ),
          ]),
          const SizedBox(height: 20),
          pad(_gameStatsCard(ps, period)),
        ],
        if (ps.hasHealthStats) ...[
          const SizedBox(height: 36),
          pad(_healthStatsCard(ps, period)),
        ],
        section('Canchas más jugadas', _topCourtsSection()),
        section('Favoritos', _favoritesSection()),
        section('Títulos', _titlesSection(profile),
            key: TourKeys.profileTitles),
        section('Logros', _achievementsSection(),
            key: TourKeys.profileAchievements),
        section('Últimas sesiones', _historySection(), key: _historyKey),
      ],
    );
  }

  /// Quién sos: avatar, nombre, handle, título e insignia de clan.
  Widget _identity(Profile profile, bool loggedIn) {
    final session = context.watch<Session>();
    final sub = AppText.grotesk(size: 14, color: AppColors.white(0.7));
    final body = BodyFields.summary(session.bodyWeight, session.bodySex);
    final handle = [
      if (profile.handle.isNotEmpty) profile.handle,
      if (profile.city.isNotEmpty) profile.city,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _avatar(profile),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    profile.name.isEmpty ? 'Jugador' : profile.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.display(size: 28, height: 1.12),
                  ),
                  const SizedBox(height: 4),
                  if (handle.isNotEmpty)
                    Text(handle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: sub),
                  // Peso y sexo (locales, para estimar calorías). Se editan en
                  // "Editar perfil", junto con el handle.
                  if (body != null) Text(body, style: sub),
                ],
              ),
            ),
          ],
        ),
        _identityBadges(profile),
        if (loggedIn) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _identityButton(Icons.edit_outlined, 'Editar perfil',
                    () => _editHandle(context, profile.handle)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KeyedSubtree(
                  key: TourKeys.profileClan,
                  child: _identityButton(
                      Icons.shield_outlined,
                      profile.clan.isEmpty
                          ? 'Insignia de clan'
                          : 'Clan ${profile.clan}',
                      () => _editClanBadge(context, profile)),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _identityButton(IconData icon, String label, VoidCallback onTap) {
    return PressableWidget(
      onTap: onTap,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppColors.white(0.08),
          borderRadius: BorderRadius.circular(AppShape.rBtn),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: AppColors.white(0.8)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(size: 14.5, weight: FontWeight.w700)),
            ),
          ],
        ),
      ),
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
        borderRadius: BorderRadius.circular(AppShape.rCard),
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

  /// Nivel: la pieza fuerte del perfil. Bloque de acento con las líneas de
  /// cancha. Fondo SÓLIDO: el mazo de sesiones va detrás.
  Widget _levelCard() {
    final pts = context.watch<PlaySessionService>().points;
    final lvl = levelForPoints(pts);
    final start = pointsForLevel(lvl);
    final next = pointsForLevel(lvl + 1);
    final progress = ((pts - start) / (next - start)).clamp(0.0, 1.0);
    const ink = AppColors.onAccent;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.accent,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          // Media cancha asomando por la derecha, detrás de los números.
          Positioned(
            right: -262,
            top: -34,
            width: 400,
            height: 400 * CourtLinesPainter.courtH / CourtLinesPainter.courtW,
            child: CustomPaint(
              painter: CourtLinesPainter(
                color: ink.withValues(alpha: 0.16),
                strokeWidth: 2,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    displayTitle('Nivel $lvl', size: 44, color: ink),
                    const Spacer(),
                    Text('$pts EXP',
                        style: AppText.archivo(
                            size: 16, weight: FontWeight.w800, color: ink)),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: SizedBox(
                    height: 8,
                    child: Stack(
                      children: [
                        Positioned.fill(
                            child: ColoredBox(
                                color: ink.withValues(alpha: 0.22))),
                        FractionallySizedBox(
                          widthFactor: progress == 0 ? 0.001 : progress,
                          heightFactor: 1,
                          child: const ColoredBox(color: ink),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text('Faltan ${next - pts} EXP para el nivel ${lvl + 1}',
                    style: AppText.grotesk(
                        size: 14, weight: FontWeight.w600, color: ink)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Nivel + mini historial de los últimos 3 partidos. El historial se
  /// renderiza como un mazo de cartas que sale de DETRÁS del nivel: pegado y
  /// solapado, cada sesión detrás de la anterior y más angosta a medida que se
  /// aleja. El nivel queda siempre por
  /// encima.
  Widget _levelWithHistory() {
    final log = context.watch<PlaySessionService>().log;
    final recent = log.where((e) => e.result != null).take(3).toList();
    final levelCard = _levelCard();
    if (recent.isEmpty) return levelCard;

    const cardH = 54.0; // alto de cada carta
    const peek = 40.0; // cuánto asoma cada carta por debajo de la anterior
    const overlap = 14.0; // cuánto se mete la 1ra carta debajo del nivel
    // Más angostas hacia el final; todas opacas, para que se lean.
    const widths = [0.95, 0.9, 0.85];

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
                  // De atrás (la última) hacia adelante (más reciente).
                  for (var i = n - 1; i >= 0; i--)
                    Positioned(
                      top: peek * i,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: FractionallySizedBox(
                          widthFactor: widths[i],
                          child: _recentPointsRow(recent[i], cardH),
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
    const base = AppColors.card;
    switch (r) {
      case PlayResult.win:
        return Color.alphaBlend(AppColors.resultWin.withAlpha(30), base);
      case PlayResult.loss:
        return Color.alphaBlend(AppColors.resultLoss.withAlpha(30), base);
      case PlayResult.tie:
        return Color.alphaBlend(AppColors.white(0.05), base);
      case PlayResult.training:
        return Color.alphaBlend(AppColors.resultTraining.withAlpha(30), base);
      default:
        return base;
    }
  }

  Widget _recentPointsRow(PlaySession s, double height) {
    final (color, label) = _resultStyle(s.displayResult);
    // Carta plana del mazo. El texto va abajo de todo: lo de arriba queda
    // tapado por la carta anterior.
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      decoration: BoxDecoration(
        color: _resultBg(s.displayResult),
        border: Border.all(color: AppColors.white(0.08), width: 1),
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      child: Row(
        children: [
          _flatChip(color, label),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              s.courtName.isEmpty ? 'Cancha' : s.courtName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.grotesk(size: 14, color: AppColors.white(0.8)),
            ),
          ),
          const SizedBox(width: 8),
          Text('+${s.points} EXP',
              style: AppText.grotesk(size: 13, weight: FontWeight.w700)),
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
      crossAxisAlignment: CrossAxisAlignment.start,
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
    return PressableWidget(
      onTap: () => widget.onSelectCourt?.call(e.courtId),
      scale: 0.98,
      child: Container(
        color: Colors.transparent,
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          children: [
            SizedBox(
              width: 34,
              child: Text('$rank',
                  style: AppText.display(size: 24, color: _rankColor(rank))),
            ),
            Expanded(
              child: Text(
                e.name.isEmpty ? 'Cancha' : e.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.grotesk(size: 16, weight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              PlaySessionService.fmt(e.seconds),
              style: AppText.grotesk(size: 14, color: AppColors.white(0.75)),
            ),
          ],
        ),
      ),
    );
  }

  /// Tiempo total jugado como dato chico y aislado (debajo del ranking).
  Widget _totalTimeInline(int total) {
    return Text(
      'En total jugaste ${PlaySessionService.fmt(total)}.',
      style: AppText.grotesk(size: 14, color: AppColors.white(0.7)),
    );
  }

  /// Los números de por vida, en una sola fila y sin caja: lo destacado es el
  /// VALOR. Racha y Ranking se tocan (llevan flecha).
  Widget _statsRow() {
    final ps = context.watch<PlaySessionService>();

    Widget cell(String label, String value,
        {VoidCallback? onTap, bool loading = false}) {
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Mientras carga (abriendo la hoja) muestra un spinner en vez del
          // valor: evita que el usuario toque de nuevo y abra varios modales.
          SizedBox(
            height: 40,
            child: loading
                ? const Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.accent),
                    ),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(value,
                        style: AppText.display(size: 32, height: 1.2)),
                  ),
          ),
          Row(
            children: [
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(
                        size: 14, color: AppColors.white(0.7))),
              ),
              if (onTap != null)
                Icon(Icons.chevron_right,
                    size: 16, color: AppColors.white(0.6)),
            ],
          ),
        ],
      );
      return Expanded(
        child: onTap == null
            ? content
            : PressableWidget(
                onTap: onTap,
                child: ColoredBox(color: Colors.transparent, child: content)),
      );
    }

    return Row(
      children: [
        cell('Partidos', '${ps.totalPlays}'),
        const SizedBox(width: 10),
        cell('Canchas', '${ps.uniqueCourtsCount}'),
        const SizedBox(width: 10),
        cell('Racha', '${ps.streak}', onTap: () => _showStreaks(context)),
        const SizedBox(width: 10),
        cell('Ranking',
            _rankFriendsLoaded ? '#${_friendRank(ps.points)}' : '—',
            loading: _rankBusy, onTap: () => _openRanking(context)),
      ],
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

  /// Encabezado de una sección de estadísticas: título, "?" con la explicación y
  /// una línea que dice de qué son los números.
  Widget _statsHeader(String title, String subtitle, VoidCallback onHelp,
      {Widget? trailing}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(title,
                          style: AppText.archivo(
                              size: 18, weight: FontWeight.w800, height: 1.2)),
                    ),
                  ),
            Semantics(
              button: true,
              label: 'Qué es $title',
              child: GestureDetector(
                onTap: onHelp,
                behavior: HitTestBehavior.opaque,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(Icons.help_outline,
                      size: 18, color: AppColors.white(0.6)),
                ),
              ),
            ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
        Text(subtitle,
            style: AppText.grotesk(size: 14, color: AppColors.white(0.7))),
        const SizedBox(height: 8),
      ],
    );
  }

  /// Subtítulo dentro de las estadísticas ("Puntos", "Por formato"…).
  Widget _statsSubtitle(String t) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Text(t,
            style: AppText.archivo(size: 15, weight: FontWeight.w800)),
      );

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
                      size: 13,
                      weight: FontWeight.w800,
                      color: AppColors.accent)),
              const SizedBox(height: 4),
              Text(body,
                  style: AppText.grotesk(
                      size: 13,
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
                'El mes que elijas arriba, o el total: solo las sesiones que jugaste con el reloj. Estos datos no salen de tu celu: si reinstalás la app, solo podemos recuperar los últimos $kHealthSummaryDays días.'),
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
                      size: 13,
                      weight: FontWeight.w800,
                      color: AppColors.accent)),
              const SizedBox(height: 4),
              Text(body,
                  style: AppText.grotesk(
                      size: 13,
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

  /// Un dato: rótulo, número y [qualifier] que aclara la unidad ('pts', 'máx'…).
  Widget _qStat(String label, String value, String qualifier) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: AppText.grotesk(size: 14, color: AppColors.white(0.7))),
          const SizedBox(height: 4),
          // Se achica si no entra ("Domingos a la tarde" en un celu angosto).
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value,
                    style: AppText.archivo(
                        size: 22, weight: FontWeight.w900, height: 1.0)),
                if (qualifier.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(qualifier,
                      style: AppText.grotesk(
                          size: 13, color: AppColors.white(0.65))),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Datos de a 2 por fila, separados por líneas finas (el último puede quedar
  /// solo).
  List<Widget> _gridRows(List<Widget> cells) => [
        for (var i = 0; i < cells.length; i += 2) ...[
          if (i > 0) _hairline(),
          Row(children: [
            Expanded(child: cells[i]),
            const SizedBox(width: 16),
            Expanded(
                child:
                    i + 1 < cells.length ? cells[i + 1] : const SizedBox()),
          ]),
        ],
      ];

  /// "Estado" del período elegido (ver [HealthSummary]).
  Widget _healthStatsCard(PlaySessionService ps, StatsPeriod period) {
    final h = HealthSummary.from(period.filter(ps.log));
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

    // Contra el mes anterior, por sesión: solo lo que midieron los dos meses.
    // Se compara ya redondeado, para no marcar una suba entre dos números que
    // se ven iguales.
    final prev = period.previous;
    final before = HealthSummary.from(prev?.filter(ps.log) ?? const []);
    Widget? versus(String label, double? now, double? old,
        [String Function(double)? fmt]) {
      if (now == null || old == null) return null;
      final f = fmt ?? (v) => '${v.round()}';
      final a = f(now), b = f(old);
      return _trend(label, a, b, a == b ? 0 : _cmp(now, old));
    }

    final trends = [
      versus('Calorías', h.caloriesPerSession, before.caloriesPerSession),
      versus('Min. intensos', h.intensePerSession, before.intensePerSession),
      versus('Distancia', h.distancePerSession, before.distancePerSession,
          fmtDistance),
    ].nonNulls.toList();

    // Solo métricas con dato (lo que esté en 0/null no se muestra).
    final cells = <Widget>[
      if (h.calories > 0)
        stat('Calorías', '${h.calories.round()}', 'kcal'),
      if (h.intenseMinutes > 0)
        stat('Intensidad', '${h.intenseMinutes}', 'min'),
      if (h.maxHr > 0)
        stat('Cardíaco', '${h.maxHr}', 'máx'),
      if (h.steps > 0)
        stat('Pasos', fmtSteps(h.steps), ''),
      if (h.distance > 0)
        stat('Distancia', fmtDistance(h.distance), ''),
    ];
    // Hay datos pero ninguno del período: se dice, en vez de hacer desaparecer
    // la tarjeta.
    final rows = cells.isEmpty
        ? [
            Text(
                period.isCurrentMonth()
                    ? 'Jugá con el reloj puesto para ver tu estado de este mes.'
                    : 'No hay datos del reloj en este período.',
                style: AppText.grotesk(size: 15, color: AppColors.white(0.7))),
          ]
        : _gridRows(cells);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _statsHeader(
          'Estado',
          h.sessions == 0
              ? 'Lo que mide tu reloj o banda'
              : '${h.sessions} ${h.sessions == 1 ? 'sesión' : 'sesiones'} '
                  'con reloj o banda',
          () => _showHealthInfo(context),
        ),
        ...rows,
        if (prev != null && trends.isNotEmpty) ...[
          _hairline(),
          _statsSubtitle('Por sesión, contra ${prev.label().toLowerCase()}'),
          const SizedBox(height: 8),
          Row(
              crossAxisAlignment: CrossAxisAlignment.start, children: trends),
        ],
      ],
    );
  }

  /// "Estadísticas de juego". Junta lo que sale del HISTORIAL de
  /// sesiones (récord, formatos, tiempo, constancia, cuándo jugás,
  /// entrenamientos, mes vs anterior: `GameInsights`, siempre que haya
  /// sesiones) con lo que sale de los PUNTOS que el usuario carga al cerrar
  /// (totales, promedio, mejor partido, puntos por tiro y de 1/2/3: solo si
  /// los cargó). Antes eran dos cards seguidas que repetían la efectividad.
  /// Todo es del [period] elegido. Tocar cualquier parte abre la pantalla con
  /// gráficos (GameStatsScreen) en ese mismo período.
  Widget _gameStatsCard(PlaySessionService ps, StatsPeriod period) {
    final log = period.filter(ps.log);
    final g = GameInsights.from(log,
        bestStreak: period.isTotal ? ps.bestStreak : bestStreakIn(log),
        from: period.month,
        to: period.end);
    final pts = PointsSummary.from(log);
    final hasPoints = pts.hasData;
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

    // 1) Resumen.
    final record = '${g.wins}-${g.losses}${g.ties > 0 ? '-${g.ties}' : ''}';
    final resumen = <Widget>[
      if (g.games > 0)
        _qStat('Récord', record, g.ties > 0 ? 'V-D-E' : 'V-D'),
      // Oculta con muy pocos partidos: ver `winRateMinGames`.
      if (g.games >= PlaySessionService.winRateMinGames)
        _qStat('Efectividad', '${(g.wins * 100 / g.games).round()}%', ''),
      if (g.bestStreak > 0)
        _qStat('Mejor racha', '${g.bestStreak}', 'victorias'),
      if (hasPoints) ...[
        _qStat('Puntos totales', '${pts.total}', ''),
        // Por PARTIDO, no por sesión: una tarde de 5 partidos no puede pesar
        // lo mismo que una de 1.
        _qStat('Prom. por partido', pts.perGame.toStringAsFixed(1),
            'pts'),
        if (pts.best > 0)
          _qStat('Mejor partido', '${pts.best}', 'pts'),
      ],
    ];

    // 2) Puntos por tipo de tiro (solo si los cargó).
    final puntos = <Widget>[
      if (pts.perShot > 0)
        _qStat('Puntos por tiro', pts.perShot.toStringAsFixed(1), ''),
      if (pts.made3 > 0)
        _qStat('Puntos de 3', '${pts.made3}', ''),
      if (pts.made2 > 0)
        _qStat('Puntos de 2', '${pts.made2}', ''),
      if (pts.made1 > 0)
        _qStat('Puntos de 1', '${pts.made1}', ''),
    ];
    final pts3 = pts.made3 * 3;
    final pts2 = pts.made2 * 2;
    final ptsTl = pts.made1;
    final fromBreakdown = pts3 + pts2 + ptsTl;

    // 3) Por formato.
    final formats = g.byFormat.entries.toList()
      ..sort((a, b) => b.value.games.compareTo(a.value.games));

    // 4) Tiempo y constancia.
    final tiempo = <Widget>[
      if (g.totalSeconds > 0)
        _qStat('En la cancha', hours(g.totalSeconds), ''),
      if (g.avgSessionSeconds > 0)
        _qStat('Sesión', hours(g.avgSessionSeconds), 'prom'),
      if (g.totalSeconds > 0)
        _qStat('Constancia', one(g.sessionsPerWeek), 'sesiones/sem'),
      if (g.gamesPerSession > 0)
        _qStat('Partidos', one(g.gamesPerSession), 'por sesión'),
      if (g.trainings > 0)
        _qStat('Entrenamientos', '${g.trainings}', '${g.trainingShare}%'),
      if (g.favoriteWeekday != null)
        _qStat(
            'Cuándo jugás',
            _cap(days[g.favoriteWeekday! - 1]),
            g.favoriteBand == null ? '' : 'a la ${g.favoriteBand}'),
    ];

    // 5) El mes elegido contra el anterior (en el total no hay con qué).
    final prev = period.previous;
    final tm = MonthStats.from(log);
    final lm = MonthStats.from(prev?.filter(ps.log) ?? const []);

    final empty = !g.hasData && !hasPoints;
    return PressableWidget(
      scale: 0.99, // el bloque es grande: el 0.95 por defecto se nota demasiado
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => GameStatsScreen(initial: period)),
      ),
      child: Container(
        color: Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _statsHeader(
              'Estadísticas de juego',
              empty
                  ? (period.isCurrentMonth()
                      ? 'Todavía no jugaste este mes. Tu próxima sesión aparece acá.'
                      : 'No hay sesiones en este período.')
                  : 'Tocá para ver tu evolución',
              () => _showGameStatsInfo(context),
              trailing: Icon(Icons.chevron_right,
                  size: 24, color: AppColors.white(0.6)),
            ),
            ..._gridRows(resumen),
            if (puntos.isNotEmpty) ...[
              _hairline(),
              _statsSubtitle('Puntos'),
              ..._gridRows(puntos),
            ],
            if (fromBreakdown > 0) ...[
              _hairline(),
              _pointsDistribution(pts3, pts2, ptsTl, fromBreakdown),
            ],
            if (formats.isNotEmpty) ...[
              _hairline(),
              _statsSubtitle('Por formato'),
              for (final e in formats)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 54,
                        child: Text('${e.key}v${e.key}',
                            style: AppText.archivo(
                                size: 17,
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
                              size: 14, color: AppColors.white(0.8)),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 10),
            ],
            if (tiempo.isNotEmpty) ...[
              _hairline(),
              _statsSubtitle('Tiempo y constancia'),
              ..._gridRows(tiempo),
            ],
            if (prev != null && tm.games > 0 && lm.games > 0) ...[
              _hairline(),
              _statsSubtitle('Contra ${prev.label().toLowerCase()}'),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _trend('Partidos', '${tm.games}', '${lm.games}',
                      _cmp(tm.games, lm.games)),
                  _trend(
                      'Efectividad',
                      tm.winRate == null ? '—' : '${tm.winRate}%',
                      lm.winRate == null ? null : '${lm.winRate}%',
                      _cmp(tm.winRate, lm.winRate)),
                  if (tm.avgPoints != null || lm.avgPoints != null)
                    _trend(
                        'Pts/partido',
                        tm.avgPoints == null ? '—' : one(tm.avgPoints!),
                        lm.avgPoints == null ? null : one(lm.avgPoints!),
                        _cmp(tm.avgPoints, lm.avgPoints)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Columna de una comparación con el mes anterior: valor, flecha y el de antes.
  Widget _trend(String label, String now, String? before, int dir) {
    final color = dir > 0
        ? AppColors.resultWin
        : (dir < 0 ? AppColors.resultLoss : AppColors.white(0.6));
    final icon = dir > 0
        ? Icons.arrow_upward
        : (dir < 0 ? Icons.arrow_downward : Icons.remove);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: AppText.grotesk(size: 14, color: AppColors.white(0.7))),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(now,
                    style: AppText.archivo(size: 19, weight: FontWeight.w900)),
                const SizedBox(width: 4),
                Icon(icon,
                    size: 16,
                    color: color,
                    semanticLabel: dir > 0
                        ? 'subió'
                        : (dir < 0 ? 'bajó' : 'igual')),
              ],
            ),
          ),
          const SizedBox(height: 2),
          Text(before == null ? 'sin datos antes' : 'antes $before',
              style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
        ],
      ),
    );
  }

  static int _cmp(num? a, num? b) =>
      (a == null || b == null) ? 0 : (a > b ? 1 : (a < b ? -1 : 0));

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
                  size: 13,
                  weight: FontWeight.w600,
                  color: AppColors.white(0.65))),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('De dónde vienen tus puntos',
              style: AppText.grotesk(
                  size: 13,
                  weight: FontWeight.w600,
                  color: AppColors.white(0.65))),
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
              legend(c3, 'De 3', pts3),
              legend(c2, 'De 2', pts2),
              legend(cTl, 'De 1', ptsTl),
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
        constraints: const BoxConstraints(minHeight: 44),
        color: Colors.transparent,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: AppText.grotesk(
                    size: 15,
                    weight: FontWeight.w700,
                    color: AppColors.accent)),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, size: 20, color: AppColors.accent),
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
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(child: displayTitle(title, size: 32)),
                    _roundButton(
                        Icons.close, 'Cerrar', () => Navigator.pop(ctx)),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children(ctx),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Chips de identidad bajo el nombre: título equipado (color de rareza).
  Widget _identityBadges(Profile profile) {
    final hasTitle = profile.title.isNotEmpty;
    if (!hasTitle) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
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
    final fg = _legible(color);
    return GestureDetector(
      onTap: _showUnlockedTitles,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.workspace_premium, size: 18, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(
                      size: 14.5, weight: FontWeight.w700, color: fg)),
            ),
          ],
        ),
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
      crossAxisAlignment: CrossAxisAlignment.start,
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Icon(a.icon,
              size: 22, color: unlocked ? kGold : AppColors.white(0.5)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(a.name,
                    style: AppText.grotesk(
                        size: 16,
                        weight: FontWeight.w700,
                        color:
                            unlocked ? AppColors.ink : AppColors.white(0.75))),
                Text(a.desc,
                    style:
                        AppText.grotesk(size: 14, color: AppColors.white(0.65))),
              ],
            ),
          ),
          const SizedBox(width: 12),
          unlocked
              ? const Icon(Icons.check_circle,
                  size: 20, color: kGold, semanticLabel: 'Conseguido')
              : Text('${a.progress(s)}/${a.goal}',
                  style: AppText.grotesk(
                      size: 14,
                      weight: FontWeight.w700,
                      color: AppColors.white(0.7))),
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
      crossAxisAlignment: CrossAxisAlignment.start,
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
    // La rareza vive en el ícono y su etiqueta; el equipado lo dice.
    final rarity = _legible(t.color);
    return PressableWidget(
      onTap:
          (unlocked && loggedIn) ? () => _toggleTitle(t.name, equipped) : null,
      scale: 0.98,
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Icon(unlocked ? Icons.workspace_premium : Icons.lock_outline,
                size: 22, color: unlocked ? rarity : AppColors.white(0.5)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(t.name,
                      style: AppText.grotesk(
                          size: 16,
                          weight: FontWeight.w700,
                          color: unlocked
                              ? AppColors.ink
                              : AppColors.white(0.75))),
                  Text.rich(
                    TextSpan(
                      text: t.rarity.label,
                      style: AppText.grotesk(
                          size: 14,
                          weight: FontWeight.w700,
                          color: unlocked ? rarity : AppColors.white(0.65)),
                      children: [
                        TextSpan(
                          text: ' · ${t.unlockDesc}',
                          style: AppText.grotesk(
                              size: 14, color: AppColors.white(0.65)),
                        ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (equipped)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_circle, size: 18, color: rarity),
                const SizedBox(width: 4),
                Text('Equipado',
                    style: AppText.grotesk(
                        size: 14, weight: FontWeight.w700, color: rarity)),
              ])
            else if (unlocked && loggedIn)
              Text('Equipar',
                  style: AppText.grotesk(
                      size: 14,
                      weight: FontWeight.w700,
                      color: AppColors.accent)),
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
      crossAxisAlignment: CrossAxisAlignment.start,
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
    final muted = AppText.grotesk(size: 14, color: AppColors.white(0.7));
    // Puntos por valor de tiro, si los cargó.
    final shots = [
      if ((s.userPts3 ?? 0) > 0) '${s.userPts3} de 3',
      if ((s.userPts2 ?? 0) > 0) '${s.userPts2} de 2',
      if ((s.userPts1 ?? 0) > 0) '${s.userPts1} de 1',
    ];
    return PressableWidget(
      onTap: () => _showMatchDetail(s),
      scale: 0.98,
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: 12),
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
                    style: AppText.grotesk(size: 16, weight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  // Con varios partidos el marcador va a la vista: "Victoria"
                  // solo no dice de dónde salió.
                  Text.rich(
                    TextSpan(
                      text: label,
                      style: AppText.grotesk(
                          size: 14, weight: FontWeight.w700, color: color),
                      children: [
                        TextSpan(
                          text:
                              '  ·  ${_marcador(s)}${PlaySessionService.fmt(s.seconds)}',
                          style: muted,
                        ),
                        // Esperando que el reloj sincronice. SOLO mientras la
                        // ventana sigue abierta: con `healthIncomplete` a secas
                        // se encenderían todas las filas viejas (y las
                        // anteriores a conectar Salud) y no significaría nada.
                        if (healthOn && s.healthPending)
                          const WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                              padding: EdgeInsets.only(left: 6),
                              child: Icon(Icons.hourglass_empty,
                                  size: 14, color: AppColors.accent),
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    [_fmtDate(s.endedAtMillis), if (shots.isNotEmpty) shots.join(', ')]
                        .join('  ·  '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: muted,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (s.points > 0)
              Text('+${s.points} EXP',
                  style: AppText.archivo(size: 14, weight: FontWeight.w800)),
            // Borrar: su propia zona de toque, así no abre el detalle.
            Semantics(
              button: true,
              label: 'Eliminar sesión de juego',
              child: GestureDetector(
                onTap: () => _confirmDeleteSession(s),
                behavior: HitTestBehavior.opaque,
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.centerRight,
                  child: Icon(Icons.delete_outline,
                      size: 20, color: AppColors.white(0.6)),
                ),
              ),
            ),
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
                style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Eliminar',
                style: AppText.grotesk(
                    size: 13,
                    color: AppColors.resultLoss,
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
        content: Text('Sesión eliminada', style: AppText.grotesk(size: 14, color: AppColors.onAccent)),
        backgroundColor: AppColors.accent,
      ),
    );
  }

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
    return PressableWidget(
      onTap: () => widget.onSelectCourt?.call(c.id),
      scale: 0.98,
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            CourtImage(
              url: c.img,
              width: 72,
              height: 56,
              borderRadius: BorderRadius.circular(12),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(size: 16, weight: FontWeight.w700),
                  ),
                  Text(
                    dotJoin([c.area, c.type]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        AppText.grotesk(size: 14, color: AppColors.white(0.7)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // El rating viene con el catálogo: sin llamada por favorito.
            RatingBadge(
                value: c.reviews > 0 ? c.rating : null,
                size: 13,
                color: AppColors.ink),
            Semantics(
              button: true,
              label: 'Quitar de favoritos',
              child: GestureDetector(
                onTap: () => context.read<FavoritesProvider>().toggle(c.id),
                behavior: HitTestBehavior.opaque,
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.centerRight,
                  child: const Icon(Icons.favorite,
                      size: 20, color: AppColors.accent),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Estado vacío plano: solo texto atenuado, sin box (regla anti-cajas).
  Widget _emptyCard(String text) {
    return Text(text,
        style: AppText.grotesk(
            size: 15, color: AppColors.white(0.7), height: 1.35));
  }

  /// Divider fino entre filas de una sección (reemplaza el borde por item).
  Widget _hairline() => Container(height: 1, color: AppColors.white(0.1));

  /// Filas de una sección, separadas por líneas finas y sin caja: la sección ya
  /// la marcan el título y el aire.
  Widget _sectionCard(List<Widget> children) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, c) in children.indexed) ...[
            if (i > 0) _hairline(),
            c,
          ],
        ],
      );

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
                size: 13,
                weight: FontWeight.w800,
                color: color)),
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
          content: Text('Perfil actualizado', style: AppText.grotesk(size: 14, color: AppColors.onAccent)),
          backgroundColor: AppColors.accent,
        ),
      );
    }
  }

  Future<void> _editClanBadge(BuildContext context, Profile profile) async {
    // Hoja desde abajo (antes salía por `showDialog`, sin Material debajo).
    final changed = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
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
          content: Text('Insignia actualizada', style: AppText.grotesk(size: 14, color: AppColors.onAccent)),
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
      // El fondo/forma los pone el dialogTheme global.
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
                  style: AppText.grotesk(size: 13, color: AppColors.white(0.65)))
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
                            size: 13, color: AppColors.white(0.65)),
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
        Text('Legal',
            style: AppText.archivo(size: 15, weight: FontWeight.w800)),
        const SizedBox(height: 4),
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
          scale: 0.98,
          child: Container(
            height: 48,
            color: Colors.transparent,
            child: Row(
              children: [
                const Icon(Icons.delete_forever_outlined,
                    size: 20, color: AppColors.resultLoss),
                const SizedBox(width: 14),
                Text('Eliminar cuenta',
                    style: AppText.grotesk(
                        size: 16,
                        weight: FontWeight.w700,
                        color: AppColors.resultLoss)),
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
                style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Eliminar',
                style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w800,
                    color: AppColors.resultLoss)),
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
            style: AppText.archivo(size: 15, weight: FontWeight.w800)),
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
                        color: (currentBg.isEmpty ? 'charcoal' : currentBg) ==
                                e.key
                            ? AppColors.accent
                            : AppColors.white(0.25),
                        width: 2,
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
            style: AppText.archivo(size: 15, weight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text('Qué pestaña se abre al iniciar la app',
            style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
        const SizedBox(height: 10),
        _sectionCard([
          for (final opt in tabOptions)
            GestureDetector(
              onTap: () => ctx.read<Session>().setDefaultTab(opt.$1),
              behavior: HitTestBehavior.opaque,
              child: Container(
                height: 50,
                color: Colors.transparent,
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
                              size: 16,
                              weight: FontWeight.w700,
                              color: currentTab == opt.$1
                                  ? AppColors.accent
                                  : AppColors.ink)),
                    ),
                    if (currentTab == opt.$1)
                      const Icon(Icons.check_circle,
                          size: 20, color: AppColors.accent),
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
    // Fila plana (va dentro de una _sectionCard).
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.white(0.8)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style:
                          AppText.grotesk(size: 16, weight: FontWeight.w700)),
                  Text(subtitle,
                      style: AppText.grotesk(
                          size: 14,
                          color: trailingOn
                              ? AppColors.open
                              : AppColors.white(0.65))),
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
      // El fondo/forma los pone el dialogTheme global.
      builder: (ctx) => AlertDialog(
        title: Text('Cerrar sesión', style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text('¿Querés salir de tu cuenta?',
            style: AppText.grotesk(size: 14, color: AppColors.white(0.7))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar', style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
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

/// Aclara un color de rareza oscuro (azul, violeta) para que se lea como texto
/// sobre el fondo.
Color _legible(Color c) {
  final h = HSLColor.fromColor(c);
  return h.lightness < 0.6 ? h.withLightness(0.72).toColor() : c;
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
            onPrimary: AppColors.onAccent,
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
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  displayTitle('Ranking', size: 32),
                  const SizedBox(height: 2),
                  Text(
                      _staleAt[_cacheKey(_period)] == null
                          ? _subtitle(_period)
                          : '${_subtitle(_period)} · sin conexión, datos de las '
                              '${_staleAt[_cacheKey(_period)]!.hour.toString().padLeft(2, '0')}:'
                              '${_staleAt[_cacheKey(_period)]!.minute.toString().padLeft(2, '0')}',
                      style: AppText.grotesk(
                          size: 14, color: AppColors.white(0.7))),
                ],
              ),
            ),
            const SizedBox(height: 14),
            // Selector de período (solo si hay backend con historial).
            if (_periodsAvailable) ...[
              PillBar(items: [
                _periodPill('Semana', _RankPeriod.week),
                _periodPill('Mes', _RankPeriod.month),
                _periodPill('Total', _RankPeriod.total),
                _periodPill('Temporada', _RankPeriod.season),
                // El rango a medida necesita consultar al servidor.
                if (!context.select<Session, bool>((s) => s.offline))
                  _periodPill(_customRangeLabel, _RankPeriod.custom),
              ]),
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
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) Container(height: 1, color: AppColors.white(0.1)),
            _rankRow(i, entries[i]),
          ],
        ],
      ),
    );
  }

  String get _customRangeLabel {
    if (_customFrom == null || _customTo == null) return 'Elegir fechas';
    return '${_fmtShort(_customFrom!)} al ${_fmtShort(_customTo!)}';
  }

  PillItem _periodPill(String label, _RankPeriod p) => (
        label: label,
        active: _period == p,
        onTap: () =>
            p == _RankPeriod.custom ? _pickCustomRange() : _select(p),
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
    // "Vos" se marca con el acento en nombre y puntos.
    return Container(
      constraints: const BoxConstraints(minHeight: 60),
      child: Row(
        children: [
          SizedBox(
            width: 38,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text('${i + 1}',
                  style: AppText.display(
                      size: 24, color: medal ?? AppColors.white(0.65))),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  e.isMe ? '${e.name} (vos)' : e.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(
                    size: 16,
                    weight: FontWeight.w700,
                    color: e.isMe ? AppColors.accent : AppColors.ink,
                  ),
                ),
                if (e.handle.isNotEmpty)
                  Text(e.handle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.grotesk(
                          size: 14, color: AppColors.white(0.65))),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text('${e.points} EXP',
              style: AppText.archivo(
                  size: 15,
                  weight: FontWeight.w800,
                  color: e.isMe ? AppColors.accent : AppColors.ink)),
        ],
      ),
    );
  }
}

/// Pestaña de amigos: buscar por handle, agregar (sin aceptación) y listar.
class _FriendsTab extends StatefulWidget {
  final Profile profile;
  const _FriendsTab({super.key, required this.profile});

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
          AnalyticsService.event('friend_add', {'method': 'handle'});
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

  Future<void> _showQr() async {
    if (!requireOnline(context)) return;
    final added = await showFriendQrSheet(context, widget.profile);
    if (added && mounted) _refresh();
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
                    color: AppColors.white(0.08),
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search, size: 20, color: AppColors.white(0.65)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          style: AppText.grotesk(size: 15),
                          cursorColor: AppColors.accent,
                          onSubmitted: (_) => _add(),
                          decoration: InputDecoration(
                            hintText: 'Buscar por handle',
                            hintStyle: AppText.grotesk(
                                size: 15, color: AppColors.white(0.65)),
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
              const SizedBox(width: 8),
              _roundAction(Icons.share_outlined, 'Invitar a la app',
                  _inviteFriend),
              const SizedBox(width: 8),
              _roundAction(Icons.person_add_alt_1, 'Agregar amigo',
                  _adding ? null : _add,
                  primary: true, busy: _adding),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Semantics(
            button: true,
            child: PressableWidget(
              onTap: _showQr,
              child: Container(
                height: 48,
                decoration: BoxDecoration(
                  color: AppColors.white(0.08),
                  borderRadius: BorderRadius.circular(AppShape.rBtn),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.qr_code_2, size: 22, color: AppColors.ink),
                    const SizedBox(width: 10),
                    Text('Mostrar mi QR',
                        style: AppText.grotesk(
                            size: 15, weight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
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
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Todavía no agregaste amigos',
                          style: AppText.archivo(
                              size: 18, weight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      Text(
                        'Mostrale tu QR a quien tengas al lado, o buscá su '
                        'handle acá arriba. Si está lejos y no tiene la app, '
                        'mandale la invitación.',
                        style: AppText.grotesk(
                            size: 15,
                            color: AppColors.white(0.7),
                            height: 1.4),
                      ),
                      const SizedBox(height: 18),
                      PressableWidget(
                        onTap: _inviteFriend,
                        child: primaryButton('Invitar a un amigo'),
                      ),
                    ],
                  ),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 180),
                itemCount: friends.length,
                separatorBuilder: (_, _) =>
                    Container(height: 1, color: AppColors.white(0.1)),
                itemBuilder: (_, i) => _friendCard(friends[i]),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _roundAction(IconData icon, String label, VoidCallback? onTap,
      {bool primary = false, bool busy = false}) {
    final fg = primary ? AppColors.onAccent : AppColors.ink;
    return Semantics(
      button: true,
      label: label,
      child: PressableWidget(
        onTap: onTap,
        child: Container(
          width: 48,
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: primary ? AppColors.accent : AppColors.white(0.08),
            shape: BoxShape.circle,
          ),
          child: busy
              ? SizedBox(
                  width: 20,
                  height: 20,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: fg),
                )
              : Icon(icon, color: fg, size: 20),
        ),
      ),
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
                        size: 13,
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
              style: AppText.grotesk(size: 13, color: AppColors.white(0.65)),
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
      width: 52,
      height: 52,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppShape.rBtn),
        color: color, // fondo si la foto no carga (sin red)
        image: useImage
            ? DecorationImage(
                image: NetworkImage(fp!.avatar),
                fit: BoxFit.cover,
                onError: (_, _) {})
            : null,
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          _friendAvatar(initial, fp),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  f.friendName.isEmpty ? f.friendHandle : f.friendName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(size: 17, weight: FontWeight.w700),
                ),
                Text(
                  [
                    'Nivel $friendLevel',
                    if (friendClan.isNotEmpty) friendClan,
                    f.friendHandle,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(size: 14, color: AppColors.white(0.7)),
                ),
                if (friendTitle.isNotEmpty)
                  Text(
                    friendTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.grotesk(
                        size: 14,
                        weight: FontWeight.w700,
                        color: _legible(
                            titleByName(friendTitle)?.color ?? kGold)),
                  ),
                ?presence,
                ?lastPlayed,
              ],
            ),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            color: AppColors.bgElev,
            tooltip: 'Opciones',
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(Icons.more_vert,
                  size: 22, color: AppColors.white(0.65)),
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
    // El fondo/forma los pone el dialogTheme global.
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
                  size: 13, weight: FontWeight.w700, color: AppColors.white(0.65))),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: AppColors.white(0.08),
              borderRadius: BorderRadius.circular(AppShape.rBtn),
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
                      hintStyle: AppText.grotesk(size: 14, color: AppColors.white(0.65)),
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
                size: 13, color: AppColors.white(0.65), height: 1.4),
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
                style: AppText.grotesk(size: 13, color: AppColors.resultLoss)),
          ],
        ],
      ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.pop(context, false),
          child: Text('Cancelar',
              style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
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
      child: Text(text,
          style: AppText.archivo(size: 15, weight: FontWeight.w800)),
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
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withAlpha(50)
              : AppColors.white(0.05),
          borderRadius: BorderRadius.circular(AppShape.rChip),
          border: Border.all(
            color: selected
                ? AppColors.accent
                : Colors.transparent,
            width: 1.5,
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
                      size: 13, color: AppColors.white(0.65))),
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
                    child: displayTitle('Insignia de clan', size: 32),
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
                    color: bg,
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
                              color: AppColors.white(0.65)),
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
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(fr.name,
                                    style: AppText.grotesk(
                                        size: 13, weight: FontWeight.w600)),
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
                              size: 13, color: AppColors.resultLoss)),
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
                              size: 14, color: AppColors.white(0.65))),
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
                                  strokeWidth: 2, color: AppColors.onAccent),
                            )
                          : Text('Aplicar',
                              style: AppText.grotesk(
                                  size: 14,
                                  weight: FontWeight.w700,
                                  color: AppColors.onAccent)),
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
        Text(widget.label,
          style: AppText.archivo(size: 15, weight: FontWeight.w800)),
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
                    width: 44,
                    height: 44,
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
                style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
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
                    style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: AppColors.onAccent,
            activeTrackColor: AppColors.accent,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // El fondo/forma los pone el dialogTheme global.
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
            style: AppText.grotesk(size: 13, color: AppColors.white(0.65)),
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
              style: AppText.grotesk(size: 13, color: AppColors.white(0.65))),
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
          size: 13, weight: FontWeight.w600, color: AppColors.open),
    );
  }
}
