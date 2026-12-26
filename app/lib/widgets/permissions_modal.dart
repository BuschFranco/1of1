import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/analytics_service.dart';
import '../services/app_permissions.dart';
import '../services/location_service.dart';
import '../services/notifications_service.dart';
import '../services/play_session_service.dart';
import '../services/session.dart';
import '../theme/app_theme.dart';
import 'pressable_widget.dart';

/// Modal que aparece sobre el mapa cuando faltan permisos clave (ubicación,
/// notificaciones, alarmas exactas). Explica para qué sirve cada uno y ofrece
/// un botón para activarlo. Incluye además el toggle opcional de Salud (Health
/// Connect). Se auto-refresca al volver de los ajustes y, cuando se abre por
/// falta de permisos, se cierra solo al concederse todos los obligatorios.
class PermissionsModal extends StatefulWidget {
  /// Si es true, el modal se cierra solo cuando están todos los permisos
  /// obligatorios (uso automático sobre el mapa). Si es false (abierto a mano
  /// desde el perfil), queda abierto hasta que el usuario lo cierre.
  final bool autoClose;
  const PermissionsModal({super.key, this.autoClose = true});

  /// Muestra el modal si falta algún permiso (incluida la batería recomendada).
  static Future<void> showIfNeeded(BuildContext context) async {
    final state = await checkPermissions();
    if (state.missing.isEmpty || !context.mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const PermissionsModal(),
    );
  }

  /// Muestra el modal UNA sola vez por usuario (tras login/registro): un flag
  /// persistido namespaced por usuario evita re-mostrarlo en cada apertura o
  /// resume de la app. Después, el usuario lo abre a mano desde el perfil
  /// (tuerquita → Permisos y salud). El flag se marca ANTES de mostrar: si el
  /// usuario lo descarta con "Listo", no volvemos a insistir.
  static Future<void> showOnceIfNeeded(BuildContext context) async {
    final email = context.read<Session>().email ?? '';
    final userKey = email.trim().toLowerCase();
    final flagKey =
        userKey.isEmpty ? 'perms_prompted' : 'perms_prompted::$userKey';
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(flagKey) ?? false) return;
    await prefs.setBool(flagKey, true);
    // Notificaciones: diálogo directo del sistema, sin pasar por el modal
    // (fricción mínima). Si acepta, la fila ni aparece en el modal; si
    // rechaza, queda ahí como recordatorio.
    final granted = await NotificationsService.instance.requestPermission();
    AnalyticsService.event('permission_result', {
      'perm': 'notifications',
      'granted': granted,
      'source': 'first_run',
    });
    if (!context.mounted) return;
    await showIfNeeded(context);
  }

  /// Abre el modal siempre (acceso manual desde el perfil), sin auto-cerrarse.
  static Future<void> show(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const PermissionsModal(autoClose: false),
    );
  }

  @override
  State<PermissionsModal> createState() => _PermissionsModalState();
}

class _PermissionsModalState extends State<PermissionsModal>
    with WidgetsBindingObserver {
  PermState? _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Al volver de los ajustes del sistema, re-chequeamos.
    if (s == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final st = await checkPermissions();
    if (!mounted) return;
    // "Permitir todo el tiempo" se concede en Ajustes del sistema: el resultado
    // recién se ve al volver a la app, como un cambio false → true.
    final before = _state;
    if (before != null && !before.background && st.background) {
      AnalyticsService.event('permission_result', {
        'perm': 'background',
        'granted': true,
        'source': 'settings',
      });
    }
    setState(() => _state = st);
    // "Permitir siempre" concedido: sincronizamos la preferencia de background
    // (idempotente) para que el coordinador registre geofences + radar ya mismo,
    // sin esperar a reiniciar la app.
    if (st.background) {
      unawaited(context.read<PlaySessionService>().setBackground(true));
    }
    // Se cierra solo cuando no falta NADA (batería incluida) Y Salud quedó
    // conectada: sin la condición de Salud se cerraba antes de llegar a esa
    // fila. Si el usuario no quiere Salud, cierra con "Listo" — y no volvemos
    // a insistir: la reaparición (showIfNeeded) solo mira los permisos
    // necesarios (`missing`), nunca Salud.
    if (st.missing.isEmpty &&
        widget.autoClose &&
        context.read<PlaySessionService>().healthEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _close();
      });
    }
  }

  bool _closed = false;

  /// Cierra ESTE modal, una sola vez.
  ///
  /// Al volver de los ajustes o de Health Connect `_refresh` corre más de una
  /// vez y cada una pedía cerrar. El segundo pedido llegaba durante la animación
  /// de salida (todavía `mounted`), lo recibía la pantalla de abajo como un
  /// "atrás" y MainShell minimizaba la app justo al empezar el tour.
  void _close() {
    if (_closed || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  Future<void> _activate(AppPerm p) async {
    if (_busy) return;
    // Background exige la divulgación destacada de Google Play ANTES de pedir
    // el permiso del sistema (misma que usa el switch del perfil).
    if (p == AppPerm.background && !await _backgroundDisclosure()) {
      AnalyticsService.event('permission_result', {
        'perm': 'background',
        'granted': false,
        'source': 'disclosure_declined',
      });
      return;
    }
    setState(() => _busy = true);
    await requestPerm(p);
    await _refresh();
    // "Siempre" se resuelve en Ajustes: lo registra _refresh al volver.
    final st = _state;
    if (p != AppPerm.background && st != null) {
      AnalyticsService.event('permission_result', {
        'perm': p.name,
        'granted': switch (p) {
          AppPerm.location => st.location,
          AppPerm.background => st.background,
          AppPerm.notifications => st.notifications,
          AppPerm.alarm => st.alarm,
          AppPerm.battery => st.battery,
        },
        'source': 'modal',
      });
    }
    if (mounted) setState(() => _busy = false);
    // Encadenado: al conceder la ubicación base seguimos de una con "Permitir
    // todo el tiempo" (Android lo obliga en dos pasos: el diálogo del sistema
    // no ofrece "Siempre"; hay que pasar por los ajustes). Así el usuario no
    // tiene que descubrir el segundo switch.
    if (p == AppPerm.location && mounted) {
      final st = _state;
      if (st != null && st.location) {
        // Primer fix al LocationService apenas hay permiso: el mapa (que lo
        // escucha) se centra solo, sin esperar el botón "mi ubicación".
        unawaited(_pushFirstFix());
        if (!st.background) await _activate(AppPerm.background);
      }
    }
  }

  /// Obtiene una posición y la publica en [LocationService] para que el mapa
  /// reaccione al permiso recién concedido. Best-effort: sin fix, no pasa nada
  /// (el stream del mapa lo cubrirá en cuanto arranque).
  Future<void> _pushFirstFix() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings:
            const LocationSettings(accuracy: LocationAccuracy.high),
      );
      if (mounted) context.read<LocationService>().update(pos);
    } catch (_) {/* sin fix: el mapa se centrará con el próximo */}
  }

  /// Divulgación destacada previa al permiso "Permitir siempre". Devuelve true
  /// si el usuario acepta continuar hacia los ajustes del sistema.
  Future<bool> _backgroundDisclosure() async {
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
          'En la pantalla que sigue, elegí "Permitir todo el tiempo". '
          'Podés desactivarlo cuando quieras desde el perfil o los ajustes del '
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
    return accept == true;
  }

  // Copy orientado al beneficio: qué ganás con cada permiso y qué perdés sin
  // él, sin jerga técnica ("alarmas exactas", "batería sin restricciones"
  // sonaban agresivos y espantaban en vez de invitar).
  static const _meta = {
    AppPerm.location: (
      Icons.location_on_outlined,
      'Ubicación',
      'Encuentra canchas cerca tuyo y detecta cuándo estás jugando.',
    ),
    AppPerm.background: (
      Icons.share_location,
      'Detección automática',
      'Tus sesiones arrancan y se guardan solas al llegar a la cancha, aunque '
          'la app esté cerrada. Sin esto, solo cuentan con la app abierta.',
    ),
    AppPerm.notifications: (
      Icons.notifications_active_outlined,
      'Avisos de juego',
      'Te avisa cuándo arranca y cuándo termina tu sesión. Sin esto todo '
          'funciona igual, pero sin avisos.',
    ),
    AppPerm.alarm: (
      Icons.alarm,
      'Arranque puntual',
      'La sesión arranca y se cierra justo a tiempo, incluso con el celu '
          'bloqueado. Sin esto puede demorar unos minutos.',
    ),
    AppPerm.battery: (
      Icons.battery_charging_full,
      'Detección estable',
      'Evita que el sistema pause la app en plena sesión. No gasta batería '
          'extra (odiaríamos eso): solo se usa cuando estás en una cancha. '
          'Sin esto, el cronómetro puede congelarse en algunos celus.',
    ),
  };

  /// Una de las dos salidas del aviso de ahorro: qué pasa si lo apagás y qué
  /// pasa si no. Se muestran las dos juntas para que la decisión sea obvia.
  Widget _powerSaveOption(String titulo, String detalle) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Container(
            width: 4,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.white(0.45),
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text.rich(
            TextSpan(
              text: '$titulo: ',
              style: AppText.grotesk(
                  size: 11.5, weight: FontWeight.w800, height: 1.35),
              children: [
                TextSpan(
                  text: detalle,
                  style: AppText.grotesk(
                      size: 11.5,
                      weight: FontWeight.w400,
                      color: AppColors.white(0.7),
                      height: 1.35),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Aviso de ahorro de energía. No es un permiso —no hay nada que conceder—,
  /// así que va como cartel aparte y no como fila de [_row].
  ///
  /// Incluye a mano el paso de "suspensión profunda" de Samsung porque es una
  /// lista distinta de la optimización de batería y **no existe un intent** para
  /// abrirla: explicárselo al usuario es lo único que podemos hacer.
  Widget _powerSaveWarning() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.busy.withAlpha(30),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.busy.withAlpha(90)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.battery_saver, size: 18, color: AppColors.busy),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Ahorro de energía activo',
                    style: AppText.grotesk(
                        size: 13, weight: FontWeight.w800)),
                const SizedBox(height: 3),
                Text(
                  'Mientras esté prendido, el sistema puede frenar la detección '
                  'automática y tu sesión podría no contarse.',
                  style: AppText.grotesk(
                      size: 11.5, color: AppColors.white(0.7), height: 1.35),
                ),
                const SizedBox(height: 8),
                // Lo importante no es el diagnóstico sino qué hacer: o lo
                // apagás y funciona solo, o lo dejás y registrás a mano.
                _powerSaveOption(
                  'Si lo apagás',
                  'Tus sesiones arrancan y se cierran solas, sin que toques nada.',
                ),
                const SizedBox(height: 6),
                _powerSaveOption(
                  'Si lo dejás prendido',
                  'Vas a tener que registrar la sesión a mano: abrí 1of1 en la '
                      'cancha y tocá EMPEZAR YA, y al terminar, DETENER.',
                ),
                const SizedBox(height: 8),
                Text(
                  'Se apaga desde Ajustes → Batería. En Samsung, revisá además '
                  'que 1of1 no esté en "Apps en suspensión profunda" (Ajustes → '
                  'Batería → Límites de uso en segundo plano).',
                  style: AppText.grotesk(
                      size: 11, color: AppColors.white(0.5), height: 1.35),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = _state;
    // SIEMPRE solo lo que falta (también abierto desde el perfil): lo ya
    // concedido desaparece en vez de quedar como fila en verde. La fila de
    // background recién aparece con la ubicación base concedida (sin ella,
    // "Permitir siempre" no existe; además el switch de Ubicación ya encadena
    // hacia "todo el tiempo").
    final pending = st == null
        ? const <AppPerm>[]
        : st.missing
            .where((p) => p != AppPerm.background || st.location)
            .toList();
    return AlertDialog(
      backgroundColor: AppColors.bgElev,
      scrollable: true,
      title: Text('Que todo funcione solo',
          style: AppText.archivo(size: 18, weight: FontWeight.w800)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (st == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.accent),
                ),
              ),
            )
          else ...[
            // Va PRIMERO y fuera de `pending`: aunque estén todos los permisos,
            // el ahorro de energía rompe la detección igual, así que es lo más
            // urgente que el usuario tiene para leer acá.
            if (st.powerSave) _powerSaveWarning(),
            // Con todo concedido, el modal queda como panel de Salud a secas
            // (sin intro de permisos ni cartel de "todo listo").
            if (pending.isNotEmpty) ...[
              Text(
                'Con esto 1of1 arranca, cuenta y guarda tus sesiones sin que '
                'toques nada. Activá todo para la mejor experiencia:',
                style: AppText.grotesk(size: 12, color: AppColors.white(0.6)),
              ),
              const SizedBox(height: 12),
              for (final p in pending) _row(p, false),
              Divider(color: AppColors.white(0.08), height: 24),
            ],
            _healthRow(),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _close,
          child: Text('Listo',
              style: AppText.grotesk(
                  size: 13,
                  weight: FontWeight.w700,
                  color: AppColors.accent)),
        ),
      ],
    );
  }

  /// Conectar / desconectar Salud (Health Connect). Opcional: no cuenta para
  /// [PermState.allGranted], así que no bloquea el cierre del modal. Solo pide
  /// el permiso al activar (nunca solo). Si ya se concedió antes (incluso a mano
  /// desde Health Connect), al activar no vuelve a preguntar: pasa a Conectado.
  Future<void> _toggleHealth() async {
    if (_busy) return;
    final ps = context.read<PlaySessionService>();
    if (ps.healthEnabled) {
      await ps.disableHealth();
      return;
    }
    setState(() => _busy = true);
    final ok = await ps.enableHealth();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No encontramos Health Connect. Instalalo desde Play Store y '
            'sincronizá tu reloj o anillo para medir tu desempeño.',
            style: AppText.grotesk(size: 13),
          ),
        ),
      );
      return;
    }
    // Salud conectada: si era lo último que faltaba, el modal se cierra solo
    // (el chequeo de _refresh ahora incluye healthEnabled).
    await _refresh();
  }

  /// Corre una lectura de prueba y muestra el resultado, para entender por qué
  /// un partido no trae datos (permiso, sin muestras, o error).
  Future<void> _testHealth() async {
    if (_busy) return;
    setState(() => _busy = true);
    final report = await context.read<PlaySessionService>().diagnoseHealth();
    if (!mounted) return;
    setState(() => _busy = false);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        title: Text('Lectura de salud',
            style: AppText.archivo(size: 18, weight: FontWeight.w800)),
        content: SingleChildScrollView(
          child: Text(report,
              style: AppText.grotesk(size: 13, color: AppColors.white(0.8))),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cerrar',
                style: AppText.grotesk(size: 13, color: AppColors.accent)),
          ),
        ],
      ),
    );
  }

  Widget _healthRow() {
    final enabled = context.watch<PlaySessionService>().healthEnabled;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.favorite_border,
              size: 22, color: enabled ? AppColors.open : AppColors.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('Salud',
                        style:
                            AppText.grotesk(size: 13, weight: FontWeight.w700)),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: AppColors.white(0.08),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text('OPCIONAL',
                          style: AppText.grotesk(
                              size: 8,
                              weight: FontWeight.w800,
                              color: AppColors.white(0.5),
                              letterSpacing: 0.2)),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'Registra calorías, pulso y pasos de tus sesiones desde tu '
                  'reloj o anillo.',
                  style:
                      AppText.grotesk(size: 11, color: AppColors.white(0.5)),
                ),
                if (enabled) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      PressableWidget(
                        onTap: _busy ? null : _testHealth,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.science_outlined,
                                size: 13, color: AppColors.accent),
                            const SizedBox(width: 4),
                            Text('Probar lectura',
                                style: AppText.grotesk(
                                    size: 12,
                                    weight: FontWeight.w700,
                                    color: AppColors.accent)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      // Fallback manual: gestionar los permisos directamente en
                      // Health Connect (por si el diálogo in-app no aparece).
                      PressableWidget(
                        onTap: _busy ? null : openHealthConnect,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.open_in_new,
                                size: 13, color: AppColors.accent),
                            const SizedBox(width: 4),
                            Text('Health Connect',
                                style: AppText.grotesk(
                                    size: 12,
                                    weight: FontWeight.w700,
                                    color: AppColors.accent)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch(
            value: enabled,
            onChanged: _busy ? null : (_) => _toggleHealth(),
            activeThumbColor: Colors.white,
            activeTrackColor: AppColors.accent,
          ),
        ],
      ),
    );
  }

  Widget _row(AppPerm p, bool granted) {
    final (icon, title, why) = _meta[p]!;
    // Batería y background son recomendados, no obligatorios: no bloquean el
    // cierre del modal (ver PermState.allGranted) y lo aclaramos con un badge.
    final recommended = p == AppPerm.battery || p == AppPerm.background;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon,
              size: 22,
              color: granted ? AppColors.open : AppColors.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(title,
                          style: AppText.grotesk(
                              size: 13, weight: FontWeight.w700)),
                    ),
                    if (recommended) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppColors.accent.withAlpha(30),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text('RECOMENDADO',
                            style: AppText.grotesk(
                                size: 8,
                                weight: FontWeight.w800,
                                color: AppColors.accent,
                                letterSpacing: 0.2)),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(why,
                    style: AppText.grotesk(
                        size: 11, color: AppColors.white(0.5))),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // ON solo si el permiso está concedido. Si está OFF, activarlo dispara
          // la solicitud del permiso; ya concedido, queda fijo en ON.
          Switch(
            value: granted,
            onChanged: (granted || _busy) ? null : (_) => _activate(p),
            activeThumbColor: Colors.white,
            activeTrackColor: AppColors.accent,
          ),
        ],
      ),
    );
  }
}
