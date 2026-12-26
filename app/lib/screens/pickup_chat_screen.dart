import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/achievements.dart';
import '../data/cosmetics.dart';
import '../data/courts.dart';
import '../data/legal_content.dart' show kSupportEmail;
import '../data/models.dart';
import '../services/analytics_service.dart';
import '../services/api/api_client.dart';
import '../services/blocked_provider.dart';
import '../services/cache/api_cache.dart';
import '../services/courts_provider.dart';
import '../services/pickups_provider.dart';
import '../services/profiles_provider.dart';
import '../services/report_service.dart';
import '../services/session.dart';
import '../theme/app_theme.dart';
import '../widgets/form_style.dart';
import '../widgets/pickup_schedule_picker.dart';
import '../widgets/busy_overlay.dart';
import '../widgets/pickup_rules_dialog.dart';
import '../widgets/pressable_widget.dart';

/// Chat de un pickup: solo lectura (no se puede escribir todavía), con un panel
/// desplegable desde el título que muestra descripción, lugar/fecha/hora, los
/// equipos con sus miembros y el estado de cada uno (aceptó / pendiente /
/// rechazó). El invitado puede aceptar o rechazar; el creador puede mover
/// miembros entre equipos, quitarlos y eliminar el pickup.
class PickupChatScreen extends StatefulWidget {
  final String pickupId;
  const PickupChatScreen({super.key, required this.pickupId});

  @override
  State<PickupChatScreen> createState() => _PickupChatScreenState();
}

class _PickupChatScreenState extends State<PickupChatScreen>
    with WidgetsBindingObserver {
  // Polling con espaciado: 4 s mientras hay movimiento y se va alargando si no
  // llega nada (antes era cada 4 s fijo, incluso con la app en segundo plano).
  static const _pollSteps = [4, 8, 15, 30];
  int _idlePolls = 0;
  bool _inBackground = false;
  bool _infoOpen = false; // el chat es el protagonista; la info arranca colapsada
  bool _busy = false;
  bool _rulesShown = false; // guard del dialog de reglas (1 intento por build)

  // ── Chat ──────────────────────────────────────────────────────────────────
  final _api = ApiClient();
  final List<ChatMessage> _messages = [];
  final Set<String> _seenIds = {};
  final TextEditingController _msgCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  Timer? _poll;
  bool _loadingMsgs = true;
  bool _sending = false;
  String _lastIso = ''; // createdAt del último mensaje traído (polling incremental)

  String get _myEmail =>
      (context.read<Session>().email ?? '').trim().toLowerCase();

  String get _cacheKey => 'chat::${widget.pickupId}';

  /// Muestra el dialog de reglas personalizadas (recompensas + requisitos)
  /// solo si el pickup tiene configuraciones, no es del creador (él las armó)
  /// y el usuario no lo vio nunca en este pickup (flag por usuario+pickup).
  Future<void> _maybeShowRules(Pickup pickup) async {
    if (!pickup.hasCustomConfig) return;
    if (pickup.isCreator(_myEmail)) return;
    final userKey = _myEmail;
    final prefs = await SharedPreferences.getInstance();
    final flagKey = 'rules_seen::$userKey::${pickup.pageId}';
    if (prefs.getBool(flagKey) ?? false) return;
    if (!mounted) return;
    await showPickupRulesDialog(context, pickup);
    // Se marca al cerrar: si el usuario no llega a leerlas (sale de la app con
    // el dialog abierto), se le vuelven a mostrar en la próxima apertura.
    if (!mounted) return;
    await prefs.setBool(flagKey, true);
  }

  @override
  void initState() {
    super.initState();
    // Semilla del cache: reabrir un chat ya visto muestra los mensajes al
    // instante (sin flash vacío ni recarga total). El polling sigue desde el
    // último mensaje cacheado (sinceIso), así solo trae lo nuevo.
    final cached = ApiCache.peek<List<ChatMessage>>(_cacheKey);
    if (cached != null && cached.isNotEmpty) {
      _messages.addAll(cached);
      for (final m in cached) {
        _seenIds.add(m.id);
        if (m.createdAt.compareTo(_lastIso) > 0) _lastIso = m.createdAt;
      }
      _loadingMsgs = false;
    }
    _loadMessages(initial: true);
    // Polling incremental mientras la pantalla está montada y la app a la
    // vista. Sin websockets: consistente con la arquitectura REST.
    WidgetsBinding.instance.addObserver(this);
    _schedulePoll();
  }

  void _schedulePoll({bool reset = false}) {
    if (reset) _idlePolls = 0;
    _poll?.cancel();
    if (_inBackground || !mounted) return;
    final secs = _pollSteps[_idlePolls.clamp(0, _pollSteps.length - 1)];
    _poll = Timer(Duration(seconds: secs), () async {
      final added = await _loadMessages();
      _idlePolls = added ? 0 : _idlePolls + 1;
      _schedulePoll();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _inBackground = false;
      _loadMessages();
      _schedulePoll(reset: true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _inBackground = true;
      _poll?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _cacheMessages();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// Guarda los últimos ~50 mensajes en [ApiCache] para la próxima apertura.
  /// Los pendientes NO se guardan: son mensajes que el server todavía no
  /// confirmó, y cacheados reaparecerían al reabrir el chat sin forma de
  /// resolverse (el reintento vive en la sesión que los creó).
  void _cacheMessages() {
    final confirmados = _messages.where((m) => !m.pending).toList();
    if (confirmados.isEmpty) return;
    final tail = confirmados.length > 50
        ? confirmados.sublist(confirmados.length - 50)
        : confirmados;
    ApiCache.put(_cacheKey, tail);
  }

  /// Trae lo nuevo desde el último mensaje. Devuelve true si llegó algo.
  Future<bool> _loadMessages({bool initial = false}) async {
    try {
      final rows = await _api.pickupMessages(
        widget.pickupId,
        sinceIso: _lastIso.isEmpty ? null : _lastIso,
      );
      if (!mounted) return false;
      var added = false;
      for (final r in rows) {
        final m = ChatMessage.fromApi(r);
        if (m.id.isEmpty || _seenIds.contains(m.id)) continue;
        _seenIds.add(m.id);
        _messages.add(m);
        if (m.createdAt.compareTo(_lastIso) > 0) _lastIso = m.createdAt;
        added = true;
      }
      if (initial || added) {
        setState(() => _loadingMsgs = false);
        if (added) {
          _cacheMessages();
          _scrollToBottom();
        }
      } else if (_loadingMsgs) {
        setState(() => _loadingMsgs = false);
      }
      return added;
    } catch (_) {
      // Sin conexión / 403: dejamos lo que haya. El polling reintenta.
      if (mounted && _loadingMsgs) setState(() => _loadingMsgs = false);
      return false;
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty || _sending) return;

    // Mensaje optimista: aparece al instante en gris con un spinner, así el
    // chat responde al toque en vez de quedarse quieto hasta que contesta el
    // server. Tres cuidados, cada uno evita un bug distinto:
    //  - `id` vacío: el dedupe del polling es por id de server, así que el
    //    pendiente nunca choca con el real ni entra a _seenIds.
    //  - NO toca `_lastIso`: si le pusiéramos la hora local, el `sinceIso` del
    //    próximo poll podría adelantarse al createdAt real y el mensaje del
    //    server no volvería nunca.
    //  - No se cachea (ver _cacheMessages): si no, un pendiente que falló
    //    reaparecería al reabrir el chat, ya sin forma de resolverse.
    final pendiente = ChatMessage(
      id: '',
      email: _myEmail,
      text: text,
      createdAt: '',
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
      pending: true,
    );
    setState(() {
      _sending = true;
      _messages.add(pendiente);
      // Se limpia YA: el mensaje ya está a la vista, dejar el texto en el input
      // hacía que se borrara solo al llegar la respuesta (y se perdía lo que el
      // usuario hubiera seguido tipeando).
      _msgCtrl.clear();
    });
    _scrollToBottom();

    try {
      final res = await _api.sendPickupMessage(widget.pickupId, text);
      AnalyticsService.event('chat_message');
      final m = ChatMessage.fromApi(res);
      if (!mounted) return;
      setState(() {
        _sending = false;
        _messages.remove(pendiente);
        if (m.id.isNotEmpty && !_seenIds.contains(m.id)) {
          _seenIds.add(m.id);
          _messages.add(m);
          if (m.createdAt.compareTo(_lastIso) > 0) _lastIso = m.createdAt;
        }
      });
      _cacheMessages();
      _scrollToBottom();
      // Hubo actividad: la respuesta del otro probablemente llegue pronto.
      _schedulePoll(reset: true);
    } catch (_) {
      if (!mounted) return;
      // Falló: se saca la burbuja y el texto vuelve al input para reintentar.
      setState(() {
        _sending = false;
        _messages.remove(pendiente);
        if (_msgCtrl.text.trim().isEmpty) _msgCtrl.text = text;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo enviar. Reintentá.',
              style: AppText.grotesk(size: 13)),
          backgroundColor: AppColors.bgElev,
        ),
      );
    }
  }

  Color _hex(String hex) {
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xFF')));
    } catch (_) {
      return AppColors.accent;
    }
  }

  String _courtName(Pickup p) {
    for (final Court c in context.read<CourtsProvider>().courts) {
      if (c.id == p.courtId) return c.name;
    }
    return 'Cancha';
  }

  String _dateLabel(String? iso) {
    if (iso == null || iso.isEmpty) return 'Sin fecha';
    try {
      final dt = DateTime.parse(iso);
      final h = dt.hour.toString().padLeft(2, '0');
      final m = dt.minute.toString().padLeft(2, '0');
      return '${dt.day}/${dt.month}/${dt.year} · $h:$m';
    } catch (_) {
      return 'Sin fecha';
    }
  }

  /// Nombre visible de un email (handle / nombre / "Vos" / email crudo).
  String _memberName(String email) {
    if (email.trim().toLowerCase() == _myEmail) return 'Vos';
    final p = context.read<ProfilesProvider>().byEmail(email);
    if (p != null && p.handle.isNotEmpty) return p.handle;
    if (p != null && p.name.isNotEmpty) return p.name;
    return email;
  }

  /// Corre una escritura del pickup con overlay bloqueante. Devuelve true si
  /// salió bien, para que el caller decida si navegar (la navegación NO puede ir
  /// dentro de [action]: con el overlay arriba del stack, un pop cerraría el
  /// overlay en vez de la pantalla).
  Future<bool> _run(Future<void> Function() action) async {
    if (_busy) return false;
    setState(() => _busy = true);
    var ok = true;
    try {
      await runBusy(context, action);
    } catch (err) {
      ok = false;
      if (mounted) {
        // Ante un 403 el backend explica el motivo concreto (horario ocupado,
        // no sos el creador, ya no participás): mostrarlo tal cual, porque
        // "revisá la conexión" manda a buscar el problema donde no está.
        final msg = err is ApiException && err.statusCode == 403
            ? err.message
            : 'No se pudo actualizar. Revisá la conexión.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg, style: AppText.grotesk(size: 13)),
            backgroundColor: AppColors.bgElev,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
    if (mounted) setState(() => _busy = false);
    return ok;
  }

  @override
  Widget build(BuildContext context) {
    // Pickup en vivo desde el provider (refleja movimientos/aceptaciones).
    final pickup = context.watch<PickupsProvider>().byId(widget.pickupId);
    if (pickup == null) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          backgroundColor: AppColors.bg,
          elevation: 0,
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: Center(
          child: Text('Este pickup ya no está disponible.',
              style: AppText.grotesk(size: 14, color: AppColors.white(0.6))),
        ),
      );
    }

    // Dialog de reglas personalizadas UNA vez por usuario y por pickup (la
    // primera vez que entra al chat). Post-frame: build no dispara efectos.
    if (!_rulesShown) {
      _rulesShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowRules(pickup);
      });
    }

    final isCreator = pickup.isCreator(_myEmail);
    final iAmInvited = pickup.teamOf(_myEmail) != null;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        titleSpacing: 0,
        toolbarHeight: 64,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(pickup.title.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.display(
                    size: 22, letterSpacing: -0.01, height: 1.05)),
            Builder(builder: (_) {
              final c = _court(pickup);
              final cuando = pickup.dateTime == null
                  ? ''
                  : _dateLabel(pickup.dateTime!);
              final partes = [
                if (c != null && c.name.isNotEmpty) c.name,
                if (cuando.isNotEmpty) cuando,
              ];
              if (partes.isEmpty) return const SizedBox.shrink();
              return Text(partes.join('  ·  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(
                      size: 11, color: AppColors.white(0.45)));
            }),
          ],
        ),
        actions: [
          if (isCreator)
            IconButton(
              icon: const Icon(Icons.delete_outline, color: Colors.white),
              onPressed: _busy ? null : () => _confirmDelete(pickup),
            )
          else if (iAmInvited)
            IconButton(
              tooltip: 'Abandonar pickup',
              icon: const Icon(Icons.logout, color: Colors.white),
              onPressed: _busy ? null : () => _confirmLeave(pickup),
            ),
        ],
      ),
      body: Column(
        children: [
          // Panel de info colapsable, fijo arriba (no scrollea con el chat).
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              children: [
                _infoHeader(pickup),
                AnimatedSize(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeInOut,
                  clipBehavior: Clip.hardEdge,
                  child: _infoOpen
                      ? _infoPanel(pickup, isCreator)
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
          Expanded(child: _chatBody(pickup)),
          _inputBar(),
        ],
      ),
    );
  }

  // Título tocable que despliega/colapsa el panel de info. Header y panel son
  // UNA sola card continua (lenguaje editorial): al abrir, el header redondea
  // solo arriba y el panel continúa abajo separado por un hairline.
  Widget _infoHeader(Pickup pickup) {
    return PressableWidget(
      onTap: () => setState(() => _infoOpen = !_infoOpen),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: _infoOpen
              ? const BorderRadius.vertical(
                  top: Radius.circular(AppShape.rCard))
              : BorderRadius.circular(AppShape.rCard),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 18, color: AppColors.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text('Info del pickup',
                  style: AppText.grotesk(
                      size: 13, weight: FontWeight.w700, color: Colors.white)),
            ),
            Icon(_infoOpen ? Icons.expand_less : Icons.expand_more,
                color: AppColors.white(0.6)),
          ],
        ),
      ),
    );
  }

  Widget _infoPanel(Pickup pickup, bool isCreator) {
    // Continuación de la card del header (misma superficie, redondeo solo
    // abajo), separada por un hairline. Sin borde ni caja aparte.
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      decoration: const BoxDecoration(
        color: AppColors.card,
        borderRadius:
            BorderRadius.vertical(bottom: Radius.circular(AppShape.rCard)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _hairline(),
          const SizedBox(height: 14),
          // Lugar / fecha / formato.
          _infoRow(Icons.place_outlined, _courtName(pickup)),
          const SizedBox(height: 8),
          // La fecha es lo único del pickup que el creador puede cambiar acá:
          // los planes se mueven y no queremos que tenga que rehacer el pickup.
          if (isCreator)
            _editableDateRow(pickup)
          else
            _infoRow(
                Icons.calendar_today_outlined, _dateLabel(pickup.dateTime)),
          const SizedBox(height: 8),
          _infoRow(Icons.sports_basketball_outlined,
              '${pickup.teamSize}v${pickup.teamSize} · a ${pickup.targetScore} pts'),
          // Recompensa(s): el creador elige qué se lleva el ganador.
          if (pickup.rewards.isNotEmpty) ...[
            const SizedBox(height: 10),
            _hairline(),
            const SizedBox(height: 10),
            _label('Recompensa'),
            const SizedBox(height: 8),
            for (final r in pickup.rewards) ...[
              _infoRow(_rewardIcon(r.type), r.label),
              if (r != pickup.rewards.last) const SizedBox(height: 6),
            ],
          ],
          // Reglas personalizadas (requisitos informativos).
          if (pickup.settings.isNotEmpty) ...[
            const SizedBox(height: 10),
            _hairline(),
            const SizedBox(height: 10),
            _label('Reglas'),
            const SizedBox(height: 8),
            for (final s in pickup.settings) ...[
              _infoRow(settingIcon(s.type), s.label),
              if (s != pickup.settings.last) const SizedBox(height: 6),
            ],
          ],
          // Código de invitación: SOLO lo ve el creador. Tap = copiar.
          if (isCreator && pickup.inviteCode.isNotEmpty) ...[
            const SizedBox(height: 8),
            _inviteCodeRow(pickup.inviteCode),
          ],
          if (pickup.notes.isNotEmpty) ...[
            const SizedBox(height: 14),
            _label('Descripción'),
            const SizedBox(height: 4),
            Text(pickup.notes,
                style:
                    AppText.grotesk(size: 13, color: AppColors.white(0.8))),
          ],
          const SizedBox(height: 16),
          _label('Equipos'),
          const SizedBox(height: 10),
          _teamBlock(pickup, 'A', pickup.teamAName, pickup.teamAColor,
              pickup.teamAMembers, isCreator),
          const SizedBox(height: 14),
          _hairline(),
          const SizedBox(height: 14),
          _teamBlock(pickup, 'B', pickup.teamBName, pickup.teamBColor,
              pickup.teamBMembers, isCreator),
        ],
      ),
    );
  }

  Widget _hairline() => Container(height: 1, color: AppColors.white(0.06));

  /// Cancha del pickup (null si no está en el catálogo cargado). El picker la
  /// usa para ofrecer solo horarios dentro del horario de apertura.
  Court? _court(Pickup p) {
    for (final Court c in context.read<CourtsProvider>().courts) {
      if (c.id == p.courtId) return c;
    }
    return null;
  }

  /// Fila de fecha/hora tocable (solo creador): abre el picker y reprograma.
  Widget _editableDateRow(Pickup pickup) {
    return PressableWidget(
      onTap: _busy ? null : () => _reschedule(pickup),
      child: Row(
        children: [
          Icon(Icons.calendar_today_outlined, size: 16, color: AppColors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_dateLabel(pickup.dateTime),
                style:
                    AppText.grotesk(size: 13, color: AppColors.white(0.85))),
          ),
          Text('CAMBIAR',
              style: AppText.grotesk(
                  size: 10,
                  weight: FontWeight.w800,
                  color: AppColors.accent,
                  letterSpacing: 0.06)),
          const SizedBox(width: 2),
          Icon(Icons.edit_calendar_outlined, size: 14, color: AppColors.accent),
        ],
      ),
    );
  }

  /// Reprograma el pickup y avisa a los que ya están dentro.
  ///
  /// No hay canal push entre usuarios, así que el aviso va en dos capas:
  ///  1. un mensaje en el chat (los que lo tengan abierto lo ven en segundos,
  ///     por el polling; el resto al entrar),
  ///  2. una notificación del sistema que dispara en el device del otro cuando
  ///     abre la app y detecta el cambio (ver SyncCoordinator).
  Future<void> _reschedule(Pickup pickup) async {
    final previous = pickup.dateTime;
    DateTime? initial;
    if (previous != null && previous.isNotEmpty) {
      try {
        initial = DateTime.parse(previous);
      } catch (_) {/* fecha corrupta: el picker arranca en hoy */}
    }
    final picked = await pickPickupDateTime(
      context,
      _court(pickup),
      initial: initial,
      teamSize: pickup.teamSize,
      // Se excluye a sí mismo: si no, su propio horario actual figuraría
      // ocupado y no se podría ni reconfirmar la fecha que ya tenía.
      excludePickupId: pickup.pageId,
    );
    if (picked == null || !mounted) return;

    final iso = picked.toIso8601String();
    if (iso == previous) return; // no cambió nada

    final provider = context.read<PickupsProvider>();
    await _run(() async {
      await provider.reschedule(pickup, picked);
      // El mensaje al chat es best-effort: si falla, la fecha ya quedó
      // cambiada y no tiene sentido revertirla por no poder avisar.
      try {
        final text = 'Cambié el partido para el ${_dateLabel(iso)}.';
        await _api.sendPickupMessage(widget.pickupId, text);
        if (mounted) await _loadMessages();
      } catch (_) {/* el aviso al abrir la app sigue funcionando */}
    });
  }

  /// Fila del código de invitación (solo creador): tap para copiar.
  Widget _inviteCodeRow(String code) {
    return PressableWidget(
      onTap: () {
        Clipboard.setData(ClipboardData(text: code));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Código copiado',
                style: AppText.grotesk(size: 13)),
            backgroundColor: AppColors.bgElev,
            duration: const Duration(seconds: 2),
          ),
        );
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.key, size: 16, color: AppColors.accent),
              const SizedBox(width: 8),
              Text('Código de invitación',
                  style: AppText.grotesk(
                      size: 13, color: AppColors.white(0.85))),
              const SizedBox(width: 8),
              Text(code,
                  style: AppText.archivo(
                      size: 15,
                      weight: FontWeight.w800,
                      color: AppColors.accent,
                      letterSpacing: 0.18)),
              const SizedBox(width: 6),
              Icon(Icons.copy, size: 14, color: AppColors.white(0.4)),
            ],
          ),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 24),
            child: Text(
              'Pasáselo a quien quieras sumar: entra desde "+" → Unirse a pickup game.',
              style: AppText.grotesk(size: 11, color: AppColors.white(0.45)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(IconData icon, String text) {
    return Row(
      children: [
        Icon(icon, size: 16, color: AppColors.white(0.5)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: AppText.grotesk(size: 13, color: AppColors.white(0.85))),
        ),
      ],
    );
  }

  static IconData _rewardIcon(String type) {
    switch (type) {
      case 'organizador':
        return Icons.emoji_events_outlined;
      case 'indumentaria':
        return Icons.checkroom_outlined;
      case 'otro':
        return Icons.category_outlined;
      default:
        return Icons.sports_baseball_outlined;
    }
  }

  Widget _label(String t) => Text(t.toUpperCase(),
      style: AppText.grotesk(
          size: 11,
          weight: FontWeight.w700,
          color: AppColors.white(0.45),
          letterSpacing: 0.08));

  Widget _teamBlock(Pickup pickup, String team, String name, String colorHex,
      List<String> members, bool isCreator) {
    final color = _hex(colorHex);
    // Bloque plano (sin caja con borde): el color del equipo vive en el dot y
    // el nombre; los equipos se separan con hairlines en el panel.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
                width: 10,
                height: 10,
                decoration:
                    BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Text(name,
                style: AppText.grotesk(
                    size: 13, weight: FontWeight.w800, color: color)),
            const SizedBox(width: 6),
            Text('${members.length}',
                style:
                    AppText.grotesk(size: 12, color: AppColors.white(0.4))),
          ],
        ),
        if (members.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 2),
            child: Text('Sin jugadores',
                style:
                    AppText.grotesk(size: 12, color: AppColors.white(0.35))),
          )
        else
          for (final m in members) _memberRow(pickup, m, team, isCreator),
      ],
    );
  }

  /// Perfil del miembro: el propio si soy yo (más fresco), o el del cache.
  Profile? _profileFor(String email) {
    if (email.trim().toLowerCase() == _myEmail) {
      return context.read<Session>().profile;
    }
    return context.read<ProfilesProvider>().byEmail(email);
  }

  Widget _memberRow(Pickup pickup, String email, String team, bool isCreator) {
    final accepted = pickup.hasAccepted(email);
    final isMe = email.trim().toLowerCase() == _myEmail;

    final profile = _profileFor(email);
    final name = _memberName(email);
    final title = (profile?.title ?? '').trim();
    final level = (profile?.level ?? '').trim().isEmpty
        ? '1'
        : profile!.level.trim();

    // Colores: aceptados = normales, no aceptados = gris.
    final nameColor = !accepted
        ? AppColors.white(0.3)
        : isMe
            ? AppColors.accent
            : Colors.white;
    final titleColor = !accepted
        ? AppColors.white(0.2)
        : titleByName(title)?.color ?? AppColors.accent;
    final levelText = !accepted
        ? AppColors.white(0.25)
        : AppColors.accent;

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Izquierda: insignia de clan (o inicial).
          _clanInsignia(profile, name.isNotEmpty ? name[0].toUpperCase() : '?',
              grey: !accepted),
          const SizedBox(width: 10),
          // Centro: nombre + nivel inline + título (abajo).
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name + (email == pickup.createdBy ? ' · creador' : ''),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.grotesk(
                            size: 13,
                            weight: isMe ? FontWeight.w800 : FontWeight.w700,
                            color: nameColor),
                      ),
                    ),
                    // Nivel plano pegado al nombre (sin chip bordeado), como
                    // en la lista de amigos.
                    const SizedBox(width: 6),
                    Text('NV $level',
                        style: AppText.grotesk(
                            size: 10,
                            weight: FontWeight.w800,
                            color: levelText,
                            letterSpacing: 0.06)),
                  ],
                ),
                if (title.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.grotesk(
                          size: 11,
                          weight: FontWeight.w700,
                          color: titleColor),
                    ),
                  ),
              ],
            ),
          ),
          // Gestión (solo creador): mover / quitar / reenviar.
          if (isCreator) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: _busy ? null : () => _memberActions(pickup, email, team),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(Icons.more_vert,
                    size: 16,
                    color: accepted ? AppColors.white(0.5) : AppColors.white(0.2)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Insignia de clan del miembro (mismo look que en el perfil): fondo con su
  /// color, letras del clan y marco equipado. Fallback: la inicial.
  Widget _clanInsignia(Profile? p, String fallbackInitial, {bool grey = false}) {
    final hasClan = (p?.clan ?? '').trim().isNotEmpty;
    final color = grey ? AppColors.white(0.1) : clanColor(p?.avatarColor ?? '');
    final textColor = grey ? AppColors.white(0.2) : clanTextColor(p?.clanTextColor ?? '');
    final label = hasClan ? p!.clan.trim().toUpperCase() : fallbackInitial;
    final inner = Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      // Plana, sin sombra dura (la cosmética vive en el color y el marco).
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppShape.rBtn),
        border: Border.all(
            color: grey ? AppColors.white(0.1) : AppColors.line, width: 1),
        color: color,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label,
              style: clanFontStyle(p?.clanFont ?? '',
                  size: hasClan ? 14 : 17, color: textColor)),
        ),
      ),
    );
    return framedAvatar(frameById(p?.avatarFrame ?? ''), AppShape.rBtn, inner);
  }

  void _memberActions(Pickup pickup, String email, String team) {
    final toTeam = team == 'A' ? 'B' : 'A';
    final toName = toTeam == 'A' ? pickup.teamAName : pickup.teamBName;
    final declined = pickup.hasDeclined(email);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.bgElev,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_memberName(email),
                  style: AppText.archivo(
                      size: 15, weight: FontWeight.w800, color: Colors.white)),
            ),
            // Solo tiene sentido reenviar si el miembro rechazó la invitación.
            if (declined)
              ListTile(
                leading: Icon(Icons.send_outlined, color: AppColors.accent),
                title: Text('Reenviar invitación',
                    style: AppText.grotesk(size: 14, color: Colors.white)),
                onTap: () {
                  Navigator.pop(ctx);
                  _run(() => context
                      .read<PickupsProvider>()
                      .resendInvite(pickup, email));
                },
              ),
            ListTile(
              leading: Icon(Icons.swap_horiz, color: AppColors.accent),
              title: Text('Mover a $toName',
                  style: AppText.grotesk(size: 14, color: Colors.white)),
              onTap: () {
                Navigator.pop(ctx);
                _run(() => context
                    .read<PickupsProvider>()
                    .moveMember(pickup, email, toTeam));
              },
            ),
            ListTile(
              leading: const Icon(Icons.person_remove_outlined,
                  color: AppColors.closed),
              title: Text('Quitar del pickup',
                  style: AppText.grotesk(size: 14, color: Colors.white)),
              onTap: () {
                Navigator.pop(ctx);
                _run(() => context
                    .read<PickupsProvider>()
                    .removeMember(pickup, email));
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Cuerpo del chat: lista de burbujas (más nuevo abajo). Loader en la carga
  /// inicial; estado vacío cuando aún no hay mensajes.
  Widget _chatBody(Pickup pickup) {
    if (_loadingMsgs && _messages.isEmpty) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
              strokeWidth: 2, color: AppColors.accent),
        ),
      );
    }
    if (_messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.forum_outlined, size: 32, color: AppColors.white(0.2)),
              const SizedBox(height: 10),
              Text('Todavía no hay mensajes',
                  style: AppText.grotesk(
                      size: 13,
                      weight: FontWeight.w700,
                      color: AppColors.white(0.5))),
              const SizedBox(height: 4),
              Text('Arrancá la conversación con tu equipo.',
                  textAlign: TextAlign.center,
                  style:
                      AppText.grotesk(size: 12, color: AppColors.white(0.35))),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      itemCount: _messages.length,
      itemBuilder: (_, i) {
        final m = _messages[i];
        final prev = i > 0 ? _messages[i - 1] : null;
        // Encadenado: mensajes seguidos del mismo autor no repiten el nombre y
        // se juntan. Es lo que separa un chat moderno de una lista de tarjetas.
        final mismoAutor = prev != null &&
            prev.email.trim().toLowerCase() == m.email.trim().toLowerCase();
        final nuevoDia = prev == null || !_mismoDia(prev, m);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (nuevoDia) _daySeparator(m),
            _bubble(pickup, m, encadenado: mismoAutor && !nuevoDia),
          ],
        );
      },
    );
  }

  /// Burbuja de un mensaje. Las mías a la derecha en acento; las ajenas a la
  /// izquierda con el nombre del autor tintado con el color de SU equipo.
  /// Dos mensajes del mismo dia (por el reloj local del device).
  bool _mismoDia(ChatMessage a, ChatMessage b) {
    final da = DateTime.fromMillisecondsSinceEpoch(a.createdAtMillis);
    final db = DateTime.fromMillisecondsSinceEpoch(b.createdAtMillis);
    return da.year == db.year && da.month == db.month && da.day == db.day;
  }

  /// Separador de fecha: hairline a los costados y la fecha al medio, sin caja.
  Widget _daySeparator(ChatMessage m) {
    final d = DateTime.fromMillisecondsSinceEpoch(m.createdAtMillis);
    final hoy = DateTime.now();
    final ayer = hoy.subtract(const Duration(days: 1));
    String etiqueta;
    if (d.year == hoy.year && d.month == hoy.month && d.day == hoy.day) {
      etiqueta = 'HOY';
    } else if (d.year == ayer.year && d.month == ayer.month && d.day == ayer.day) {
      etiqueta = 'AYER';
    } else {
      etiqueta = '${d.day}/${d.month}/${d.year}';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [
          Expanded(child: hairline(opacity: 0.06)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: microLabel(etiqueta, color: AppColors.white(0.35)),
          ),
          Expanded(child: hairline(opacity: 0.06)),
        ],
      ),
    );
  }

  Widget _bubble(Pickup pickup, ChatMessage m, {bool encadenado = false}) {
    final isMe = m.email.trim().toLowerCase() == _myEmail;
    final team = pickup.teamOf(m.email);
    final teamColor = team == 'A'
        ? _hex(pickup.teamAColor)
        : team == 'B'
            ? _hex(pickup.teamBColor)
            : AppColors.white(0.6);
    final blocked =
        !isMe && context.watch<BlockedProvider>().isBlocked(m.email);
    // El nombre no se repite en los encadenados, así que el menú tiene que
    // abrirse también manteniendo apretado cualquier mensaje.
    final onMenu = isMe ? null : () => _messageMenu(pickup, m);
    return Padding(
      padding: EdgeInsets.only(bottom: encadenado ? 3 : 10),
      child: Row(
        mainAxisAlignment:
            isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          Flexible(
            child: GestureDetector(
              onLongPress: onMenu,
              child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.75,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                // Mientras no confirma el server va en gris (no en acento): se
                // distingue de un mensaje ya enviado sin sacarlo de su lugar.
                color: m.pending
                    ? AppColors.white(0.12)
                    : (isMe ? AppColors.accent : AppColors.card),
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(14),
                  topRight: const Radius.circular(14),
                  bottomLeft: Radius.circular(isMe || encadenado ? 14 : 4),
                  bottomRight: Radius.circular(!isMe || encadenado ? 14 : 4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!isMe && !encadenado)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              _memberName(m.email),
                              overflow: TextOverflow.ellipsis,
                              style: AppText.grotesk(
                                  size: 11,
                                  weight: FontWeight.w800,
                                  color: teamColor),
                            ),
                          ),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: onMenu,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(10, 2, 2, 4),
                              child: Icon(Icons.more_horiz,
                                  size: 16,
                                  color: AppColors.white(0.4),
                                  semanticLabel: 'Reportar o bloquear'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Text(
                    blocked ? 'Mensaje de un usuario bloqueado' : m.text,
                    style: AppText.grotesk(
                      size: 14,
                      color: m.pending || blocked
                          ? AppColors.white(0.6)
                          : (isMe ? Colors.black : Colors.white),
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 2),
                  if (m.pending)
                    // "Enviando" con el spinner al lado, en lugar de la hora:
                    // todavía no hay hora de server que mostrar.
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        BusySpinner(size: 8, color: AppColors.white(0.45)),
                        const SizedBox(width: 5),
                        Text(
                          'Enviando',
                          style: AppText.grotesk(
                              size: 9, color: AppColors.white(0.45)),
                        ),
                      ],
                    )
                  else
                    Text(
                      _timeLabel(m.createdAtMillis),
                      style: AppText.grotesk(
                        size: 9,
                        color: isMe
                            ? Colors.black.withAlpha(120)
                            : AppColors.white(0.35),
                      ),
                    ),
                ],
              ),
            ),
            ),
          ),
        ],
      ),
    );
  }

  /// Reportar el mensaje o bloquear a quien lo mandó. Google Play lo exige
  /// donde los usuarios se escriben entre sí.
  Future<void> _messageMenu(Pickup pickup, ChatMessage m) async {
    final blocked = context.read<BlockedProvider>();
    final isBlocked = blocked.isBlocked(m.email);
    final name = _memberName(m.email);
    Widget option(String value, IconData icon, String label) => ListTile(
          leading: Icon(icon, size: 20, color: AppColors.white(0.7)),
          title: Text(label, style: AppText.grotesk(size: 14)),
          onTap: () => Navigator.of(context).pop(value),
        );
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            option('report', Icons.flag_outlined, 'Reportar mensaje'),
            option('block', isBlocked ? Icons.lock_open : Icons.block,
                isBlocked ? 'Desbloquear a $name' : 'Bloquear a $name'),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    final String notice;
    if (action == 'report') {
      final ok = await ReportService.report(
        tipo: 'mensaje de chat',
        referencia: 'Autor: $name (${m.email}) · Pickup: ${pickup.pageId} · '
            'Mensaje: ${m.id} · "${m.text}"',
        reportadoPor: _myEmail,
      );
      notice = ok
          ? 'Gracias, revisaremos el reporte.'
          : 'No se pudo abrir el mail. Escribinos a $kSupportEmail.';
    } else if (isBlocked) {
      await blocked.unblock(m.email);
      notice = 'Desbloqueaste a $name.';
    } else {
      await blocked.block(m.email);
      notice = 'Bloqueaste a $name. No verás más sus mensajes.';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(notice, style: AppText.grotesk(size: 13)),
      backgroundColor: AppColors.bgElev,
    ));
  }

  String _timeLabel(int millis) {
    if (millis == 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Barra de input real: TextField pill + botón enviar.
  Widget _inputBar() {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: AppColors.bg,
          border: Border(top: BorderSide(color: AppColors.line, width: 1)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              // ValueListenableBuilder y no setState: el borde depende de lo
              // tipeado, y un setState por tecla redibujaria TODA la lista de
              // mensajes. Asi solo se repinta la pildora.
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _msgCtrl,
                builder: (_, value, child) => Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                    border: Border.all(
                      color: value.text.trim().isEmpty
                          ? AppColors.white(0.08)
                          : AppColors.accent.withAlpha(120),
                    ),
                  ),
                  child: child,
                ),
                child: TextField(
                  controller: _msgCtrl,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 500,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _sendMessage(),
                  cursorColor: AppColors.accent,
                  style: AppText.grotesk(size: 14, color: Colors.white),
                  decoration: InputDecoration(
                    counterText: '',
                    border: InputBorder.none,
                    isDense: true,
                    hintText: 'Escribí un mensaje…',
                    hintStyle:
                        AppText.grotesk(size: 14, color: AppColors.white(0.35)),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PressableWidget(
              onTap: _sending ? null : _sendMessage,
              child: Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: BorderRadius.circular(AppShape.rBtn),
                ),
                child: _sending
                    ? const SizedBox(
                        width: 18,
                        height: 18,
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
    );
  }

  Future<void> _confirmDelete(Pickup pickup) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Eliminar pickup',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text(
            '¿Seguro que querés eliminar "${pickup.title}"? Esta acción no se puede deshacer.',
            style: AppText.grotesk(size: 13, color: AppColors.white(0.8))),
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
                    color: AppColors.closed)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    // La navegación va afuera del _run: adentro el pop cerraría el overlay.
    final deleted =
        await _run(() => context.read<PickupsProvider>().deletePickup(pickup));
    if (deleted && mounted) Navigator.pop(context);
  }

  Future<void> _confirmLeave(Pickup pickup) async {
    // El email se lee ANTES del diálogo: después del await el context puede
    // estar desmontado.
    final email = context.read<Session>().email ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Abandonar pickup',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: Text(
            '¿Seguro que querés salir de "${pickup.title}"? Para volver, el creador '
            'tendrá que invitarte de nuevo.',
            style: AppText.grotesk(size: 13, color: AppColors.white(0.8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancelar',
                style: AppText.grotesk(size: 13, color: AppColors.white(0.6))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Abandonar',
                style: AppText.grotesk(
                    size: 13,
                    weight: FontWeight.w800,
                    color: AppColors.closed)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    // La navegación va afuera del _run: adentro el pop cerraría el overlay.
    final left = await _run(
        () => context.read<PickupsProvider>().leave(pickup, email));
    if (left && mounted) Navigator.pop(context);
  }
}
