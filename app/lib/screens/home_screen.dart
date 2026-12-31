import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/court_filters.dart';
import '../data/courts.dart';
import '../data/models.dart';
import '../services/analytics_service.dart';
import '../services/app_loading_state.dart';
import '../services/app_permissions.dart' as app_perms;
import '../services/court_rating_service.dart';
import '../services/location_service.dart';
import '../services/route_service.dart';
import '../services/notifications_service.dart';
import '../services/play_session_service.dart';
import '../services/position_hub.dart';
import '../services/court_owner_cache.dart';
import '../services/session.dart';
import 'ranking_screen.dart';
import '../services/alarm_log.dart';
import '../services/app_permissions.dart';
import '../services/dev_reset.dart';
import '../services/session_alarms.dart';
import '../theme/app_fx.dart';
import '../theme/app_theme.dart';
import '../widgets/app_chip.dart';
import '../widgets/court_lines.dart';
import '../widgets/court_photo_flight.dart';
import '../widgets/court_marker_icon.dart';
import '../widgets/offline_pill.dart';
import '../widgets/permissions_modal.dart';
import '../widgets/rating_badge.dart';
import '../widgets/app_tour.dart';
import '../widgets/pressable_widget.dart';
import '../widgets/status_dot.dart';
import 'pickup_create_screen.dart';

const _kApiKey = String.fromEnvironment('MAPS_API_KEY');

/// Cámara inicial del mapa (CABA). Es también el valor de arranque de
/// `_lastCam`, la cámara vigente con la que se proyecta el punto de ubicación.
const CameraPosition _kInitialCam = CameraPosition(
  target: LatLng(-34.6037, -58.3816),
  zoom: 12,
);

// Mapa DARK en los azules de la app (con grises neutros los paneles parecían
// de otra aplicación). POIs/transit ocultos.
const _kMapStyle = '''
[
  {"elementType":"geometry","stylers":[{"color":"#0F1621"}]},
  {"elementType":"labels.icon","stylers":[{"visibility":"off"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#8E99AB"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#0F1621"}]},
  {"featureType":"administrative","elementType":"geometry","stylers":[{"color":"#1C2533"}]},
  {"featureType":"administrative.land_parcel","stylers":[{"visibility":"off"}]},
  {"featureType":"administrative.locality","elementType":"labels.text.fill","stylers":[{"color":"#D5DBE5"}]},
  {"featureType":"administrative.neighborhood","elementType":"labels.text.fill","stylers":[{"color":"#8E99AB"}]},
  {"featureType":"poi","stylers":[{"visibility":"off"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#1C2533"}]},
  {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#0F1621"}]},
  {"featureType":"road","elementType":"labels.text.fill","stylers":[{"color":"#77839A"}]},
  {"featureType":"road.arterial","elementType":"geometry","stylers":[{"color":"#232E3F"}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#2B384C"}]},
  {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#1C2533"}]},
  {"featureType":"road.highway","elementType":"labels.text.fill","stylers":[{"color":"#8A96AC"}]},
  {"featureType":"transit","stylers":[{"visibility":"off"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#0A2340"}]},
  {"featureType":"water","elementType":"labels.text.fill","stylers":[{"color":"#4a6fa5"}]}
]
''';

class _Prediction {
  final String placeId;
  final String mainText;
  final String secondaryText;
  const _Prediction({
    required this.placeId,
    required this.mainText,
    required this.secondaryText,
  });
}

class HomeScreen extends StatefulWidget {
  final List<Court> courts;
  final String? focusCourtId;
  final VoidCallback? onFocusConsumed;
  final ValueChanged<String>? onSelectCourt;
  final VoidCallback? onOpenFilters;

  /// Filtros vigentes (los guarda el shell: los comparte la pantalla de
  /// filtros).
  final CourtFilters filters;
  final ValueChanged<CourtFilters>? onFiltersChanged;

  const HomeScreen({
    super.key,
    required this.courts,
    this.focusCourtId,
    this.onFocusConsumed,
    this.onSelectCourt,
    this.onOpenFilters,
    this.filters = const CourtFilters(),
    this.onFiltersChanged,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _index = 0;
  GoogleMapController? _mapCtrl;
  // Evita apilar el modal de permisos.
  bool _permOpen = false;
  // Estado de carga inicial (loader del shell). Se captura en initState para no
  // depender del context tras awaits.
  late final AppLoadingState _loading = context.read<AppLoadingState>();
  final TextEditingController _searchCtrl = TextEditingController();
  List<_Prediction> _predictions = [];
  bool _showSearch = false;
  bool _locating = false;

  // DEV: modo prueba de ubicación. Con esto activo, tocar el mapa mueve tu
  // ubicación simulada a ese punto para probar el radio y las canchas.
  bool _mockMode = false;

  // Stream de ubicación para mover el punto azul en vivo (como otras apps).
  StreamSubscription<Position>? _posStream;
  // Para escuchar fixes publicados por otros (el modal de permisos al conceder
  // ubicación) y reaccionar centrando el mapa sin esperar el botón.
  LocationService? _locSvc;

  Position? _userPos;

  // Marca de ruta (waypoint estilo GTA): cancha destino, modo elegido y la
  // ruta calculada. La polyline violeta se dibuja de _userPos a la cancha.
  Court? _waypointCourt;
  String _waypointMode = 'walking';
  RouteResult? _route;
  // Posición desde la que se calculó la última ruta: si el usuario se aleja
  // lo suficiente de ese punto, se recalcula (throttle por distancia).
  Position? _routeOrigin;
  bool _routeLoading = false;
  static const Color _kWaypointColor = Color(0xFFB16CEA);

  // Punto de "mi ubicación" con animación de pulso. _userScreen es la posición
  // en pantalla (px lógicos) de _userPos, recalculada al mover la cámara.
  // Es un ValueNotifier para que reposicionar el punto en cada frame del
  // arrastre no reconstruya todo el Stack (y sus BackdropFilter), que es lo
  // que tiraba los FPS al deslizar el mapa.
  late final AnimationController _pulseCtrl;
  final ValueNotifier<Offset?> _userScreen = ValueNotifier(null);
  // Cámara vigente y tamaño del mapa: permiten proyectar _userPos a pantalla de
  // forma SÍNCRONA (Web Mercator) en cada frame del arrastre. Antes esto se
  // resolvía con getScreenCoordinate (async, platform channel) en cada
  // onCameraMove: la respuesta llegaba tarde y se descartaban llamadas en
  // vuelo, así que el punto quedaba congelado y "saltaba" detrás del mapa.
  late CameraPosition _lastCam;

  // Cámara con la que se crea el mapa: sobre el usuario si ya se conoce su
  // última posición (LocationService.warmUp corre al arrancar la app), así el
  // mapa abre centrado sin esperar ningún fix ni animar desde el default.
  late final CameraPosition _initialCam;
  // Ya se centró en el usuario una vez (no volver a mover la cámara después).
  bool _centeredOnUser = false;
  // Si ese centrado salió de una posición VIEJA (la última conocida), el primer
  // fix fresco recentra cuando se alejó bastante: p. ej. la última posición
  // era de ayer en otro barrio.
  Position? _staleCenter;
  // Centro pendiente si la posición llegó antes de que el mapa exista.
  LatLng? _pendingCenter;
  Size? _mapSize;

  // Canchas visibles tras aplicar los filtros activos. Alimenta tanto los
  // marcadores del mapa como la tarjeta inferior.
  List<Court> _filtered = [];

  // Íconos custom de los marcadores (disco con pelota, dibujados con Canvas).
  // Hasta que terminan de rasterizar se usa el pin default como fallback.
  BitmapDescriptor? _markerIcon;
  BitmapDescriptor? _markerIconSel;

  // Reseñas de la cancha seleccionada (máx. 2, rating ≥ 4). Se cargan al
  // cambiar de cancha y se muestran como burbujas sobre el punto GPS.
  List<Review> _courtReviews = [];
  bool _reviewsLoading = false;
  int _reviewRequestId = 0;

  // Toggle para mostrar/ocultar reseñas en el mapa (persistido en local).
  bool _showMapReviews = true;
  // Estado de expansión de las burbujas de reseñas (tap para colapsar).
  bool _reviewsExpanded = true;

  // Carrusel de tarjetas: el PageView permite arrastrar con el dedo y hace
  // snap. _skipNextPageCamera evita que un cambio de página programático
  // (foco desde el detalle, sync por filtros) pise una cámara ya animada.
  late final PageController _pageCtrl;
  bool _skipNextPageCamera = false;

  Court? get _court => _filtered.isEmpty
      ? null
      : _filtered[_index.clamp(0, _filtered.length - 1)];

  // Markers cacheados: solo se recalculan cuando cambian las canchas o el
  // índice seleccionado, no en cada setState (buscar, spinner, etc.).
  Set<Marker> _markers = {};

  // Círculos del radio de detección de "jugando" (110m) alrededor de cada cancha.
  Set<Circle> _circles = {};

  void _applyFilters() {
    final list = widget.courts
        .where((c) => widget.filters.matches(c,
            lat: _userPos?.latitude, lng: _userPos?.longitude))
        .toList();

    if (widget.filters.near && _userPos != null) {
      final p = _userPos!;
      list.sort(
        (a, b) =>
            Geolocator.distanceBetween(
              p.latitude,
              p.longitude,
              a.lat,
              a.lng,
            ).compareTo(
              Geolocator.distanceBetween(p.latitude, p.longitude, b.lat, b.lng),
            ),
      );
    }

    _filtered = list;
    if (_index >= _filtered.length) _index = 0;
    _rebuildMarkers();
  }

  /// Chip rápido: cambia un filtro. La lista se recalcula en didUpdateWidget,
  /// igual que cuando se aplican desde la pantalla de filtros.
  Future<void> _toggleFilter(String label, CourtFilters next) async {
    // Al activar "Cerca" sin ubicación todavía, la pedimos para poder ordenar.
    if (next.near && !widget.filters.near && _userPos == null) {
      await _ensureUserPosition();
      if (!mounted) return;
    }
    widget.onFiltersChanged?.call(next);
    AnalyticsService.event('map_filter', {
      'filter': label,
      'active': next.count > widget.filters.count ||
          (next.near && !widget.filters.near),
      'results': widget.courts
          .where((c) => next.matches(c,
              lat: _userPos?.latitude, lng: _userPos?.longitude))
          .length,
    });
  }

  /// Reposiciona el carrusel al índice actual tras cambios en la lista
  /// (filtros, orden por cercanía). Se hace post-frame para que el PageView ya
  /// tenga el nuevo itemCount.
  void _syncPageToIndex() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageCtrl.hasClients || _filtered.isEmpty) return;
      final target = _index.clamp(0, _filtered.length - 1);
      if (_pageCtrl.page?.round() != target) {
        _skipNextPageCamera = true;
        _pageCtrl.jumpToPage(target);
      }
    });
  }

  Future<void> _ensureUserPosition() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always &&
          perm != LocationPermission.whileInUse) {
        // Sin permiso: no lo pedimos acá, abrimos el modal de permisos.
        await _maybeShowPerms();
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
        ),
      );
      if (!mounted) return;
      _userPos = pos;
      context.read<LocationService>().update(pos);
      _updateUserScreenPos();
    } catch (_) {}
  }

  Future<void> _loadInitialPosition() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return;
      }
      // Primero la última posición que conoce el sistema (instantánea): con eso
      // ya se ordena "Cerca" y se libera el loader. Antes se esperaba un fix
      // fresco (1-3 s) con el mapa tapado. El fresco llega igual por el stream
      // de _startLocationUpdates y reordena si hace falta.
      final last = _locSvc?.last ?? await Geolocator.getLastKnownPosition();
      if (last != null && mounted) {
        _setInitialPosition(last, fresh: false);
        _loading.markGpsReady();
      }
      // Sin última posición: un fix fresco, con tope para no colgar el loader.
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: last == null ? const Duration(milliseconds: 1500) : null,
        ),
      );
      if (!mounted) return;
      _setInitialPosition(pos, fresh: true);
    } catch (_) {
      // Ignoramos el error: el loader no debe quedarse esperando el GPS.
    } finally {
      // Listo (con o sin punto): liberamos el loader del primer GPS.
      _loading.markGpsReady();
    }
  }

  void _setInitialPosition(Position pos, {required bool fresh}) {
    _centerOnUser(pos, fresh: fresh);
    setState(() {
      _userPos = pos;
      _applyFilters();
    });
    context.read<LocationService>().update(pos);
    _syncPageToIndex();
    _updateUserScreenPos();
  }

  /// Centra la cámara en el usuario la primera vez que se conoce su posición
  /// (sin animar: es el arranque). Viniendo desde el detalle de una cancha o en
  /// modo prueba no se toca: ahí manda la cancha / el pin.
  void _centerOnUser(Position pos, {required bool fresh}) {
    if (_mockMode || widget.focusCourtId != null) return;
    final target = LatLng(pos.latitude, pos.longitude);
    if (!_centeredOnUser) {
      _centeredOnUser = true;
      _staleCenter = fresh ? null : pos;
      if (_mapCtrl == null) {
        _pendingCenter = target;
      } else {
        _mapCtrl!.moveCamera(CameraUpdate.newLatLngZoom(target, 14));
      }
      return;
    }
    final stale = _staleCenter;
    if (fresh && stale != null) {
      _staleCenter = null;
      final moved = Geolocator.distanceBetween(stale.latitude,
          stale.longitude, pos.latitude, pos.longitude);
      if (moved > 200) _mapCtrl?.animateCamera(CameraUpdate.newLatLng(target));
    }
  }

  @override
  void initState() {
    super.initState();
    final last = context.read<LocationService>().last;
    if (last != null && widget.focusCourtId == null) {
      _initialCam = CameraPosition(
          target: LatLng(last.latitude, last.longitude), zoom: 14);
      _centeredOnUser = true;
      _staleCenter = last;
    } else {
      _initialCam = _kInitialCam;
    }
    _lastCam = _initialCam;
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    // Cargar preferencia de visibilidad de reseñas en mapa.
    SharedPreferences.getInstance().then((sp) {
      final saved = sp.getBool('map_reviews_toggle');
      if (saved != null && mounted) setState(() => _showMapReviews = saved);
    });
    // Si venimos desde el detalle con una cancha en foco, seleccionarla.
    _applyFilters();
    final fid = widget.focusCourtId;
    if (fid != null) {
      final idx = _filtered.indexWhere((c) => c.id == fid);
      if (idx >= 0) _index = idx;
    }
    _pageCtrl = PageController(initialPage: _index);
    _rebuildMarkers();
    _openSig = _openSignature();
    _openStateTimer = Timer.periodic(
        const Duration(minutes: 1), (_) => _checkOpenStates());
    _loadInitialPosition();
    _startLocationUpdates();
    // El mapa reacciona a que el permiso de ubicación se conceda en caliente
    // (el modal publica el primer fix en LocationService): centra y levanta el
    // stream sin que el usuario tenga que tocar "mi ubicación".
    _locSvc = context.read<LocationService>()..addListener(_onLocationFix);
    // La detección de partidos (presencia, batch, sembrado y canchas) la cablea
    // SyncCoordinator al arrancar la app; HomeScreen ya no orquesta nada de eso.
    WidgetsBinding.instance.addObserver(this);
    // DEV: si el servicio restauró una ubicación simulada tras un reinicio del
    // proceso, retomamos el modo prueba en la UI (el pin sigue gobernando).
    _syncMockMode();
    // El modal de permisos del primer ingreso ya no se pide acá: lo pide
    // MainShell en orden (bienvenida → permisos → tour) para que no se pisen.
    // Rasterizar los íconos custom de marcador (necesitan el dpr del device,
    // por eso post-frame). Mientras tanto se ve el pin default.
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadMarkerIcons());
  }

  Future<void> _loadMarkerIcons() async {
    if (!mounted) return;
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final normal = await buildCourtMarker(selected: false, dpr: dpr);
    final sel = await buildCourtMarker(selected: true, dpr: dpr);
    if (!mounted) return;
    setState(() {
      _markerIcon = normal;
      _markerIconSel = sel;
      _rebuildMarkers();
    });
  }

  /// DEV: alinea el flag de UI del modo prueba con el estado del servicio (el
  /// mock puede haberse restaurado tras morir el proceso, y el servicio arranca
  /// async: re-chequeamos también al volver al frente).
  void _syncMockMode() {
    if (!_mockMode && context.read<PlaySessionService>().mockActive) {
      setState(() => _mockMode = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _syncMockMode();
      // OJO: acá NO se re-muestra el modal de permisos (molestaba en cada
      // minimizar/maximizar). Solo se muestra una vez, en initState.
    }
  }

  /// Muestra el modal de permisos una única vez por usuario. Evita apilarlo.
  Future<void> _maybeShowPerms() async {
    if (_permOpen || !mounted) return;
    _permOpen = true;
    await PermissionsModal.showOnceIfNeeded(context);
    if (!mounted) return;
    _permOpen = false;
    // Red de seguridad: si la ubicación se concedió dentro del modal y el
    // stream todavía no corre, lo levantamos acá (su primer fix centra el
    // mapa). El camino principal es _onLocationFix; esto cubre el caso de que
    // el fix del modal haya fallado.
    if (_posStream == null) unawaited(_startLocationUpdates());
  }

  /// LocationService notificó un fix nuevo. El caso que nos importa: el modal
  /// de permisos publicó el PRIMER fix tras conceder ubicación — centramos el
  /// mapa y levantamos el stream en vivo, sin esperar el botón "mi ubicación".
  /// Con el stream ya corriendo (o en modo prueba) es un no-op.
  void _onLocationFix() {
    if (!mounted || _mockMode) return;
    final pos = _locSvc?.last;
    if (pos == null) return;
    if (_posStream == null) unawaited(_startLocationUpdates());
    if (_userPos == null) {
      _userPos = pos;
      _updateUserScreenPos();
      _mapCtrl?.animateCamera(
        CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 15),
      );
      // Igual que el primer fix del stream: aplicar el orden "Cerca" una vez.
      setState(_applyFilters);
      _syncPageToIndex();
    }
  }

  /// Sigue la ubicación en vivo para mover el punto azul a medida que el usuario
  /// se desplaza (no solo al tocar "mi ubicación"). En modo prueba se ignora el
  /// GPS real: la ubicación la fija el tap en el mapa.
  Future<void> _startLocationUpdates() async {
    try {
      // NO pedimos permiso acá: lo pide el modal de permisos cuando el usuario
      // activa el switch. Solo arrancamos el stream si ya está concedido.
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always &&
          perm != LocationPermission.whileInUse) {
        return;
      }
      _posStream =
          // Por el hub y no directo al plugin: si no, este stream le ganaba de
          // mano al de la sesión y el foreground service no arrancaba.
          PositionHub.instance.stream(
            const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 5,
            ),
          ).listen((pos) {
            if (!mounted || _mockMode) return;
            // Solo movemos el punto (ValueNotifier): reconstruir todo el árbol por
            // cada update de GPS producía jank sobre el mapa.
            final firstFix = _userPos == null;
            _userPos = pos;
            context.read<LocationService>().update(pos);
            _updateUserScreenPos();
            _onPositionForWaypoint(pos);
            _autoSelectNearCourt(pos);
            // Centra la primera vez (o corrige un centrado con posición vieja).
            _centerOnUser(pos, fresh: true);
            if (firstFix) {
              // Aplicar el orden "Cerca" una única vez.
              setState(_applyFilters);
              _syncPageToIndex();
            }
          }, onError: (_) {});
    } catch (_) {}
  }

  @override
  void didUpdateWidget(HomeScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.courts, widget.courts) ||
        old.courts.length != widget.courts.length ||
        !identical(old.filters, widget.filters)) {
      _applyFilters();
      _syncPageToIndex();
    }
    final fid = widget.focusCourtId;
    if (fid != null && fid != old.focusCourtId) {
      _focusOnCourt(fid);
    }
  }

  void _rebuildMarkers() {
    _markers = {
      for (var i = 0; i < _filtered.length; i++)
        Marker(
          markerId: MarkerId(_filtered[i].id),
          position: LatLng(_filtered[i].lat, _filtered[i].lng),
          // Ícono propio (disco con pelota); pin default solo mientras
          // termina de rasterizar en el arranque.
          icon: (i == _index ? _markerIconSel : _markerIcon) ??
              BitmapDescriptor.defaultMarkerWithHue(
                i == _index ? 22.0 : BitmapDescriptor.hueAzure,
              ),
          // La puntita del disco apunta al punto exacto de la cancha.
          anchor: const Offset(0.5, 1.0),
          onTap: () => _selectIndex(i),
        ),
    };
    _circles = {
      for (var i = 0; i < _filtered.length; i++)
        Circle(
          circleId: CircleId('radius_${_filtered[i].id}'),
          center: LatLng(_filtered[i].lat, _filtered[i].lng),
          radius: PlaySessionService.radiusMeters,
          // Cerrada por horario: azul frío (ahí no se detectan sesiones).
          fillColor: (_filtered[i].closedNow
                  ? AppColors.closedZone
                  : AppColors.accent)
              .withAlpha(i == _index ? 46 : 18),
          strokeColor: (_filtered[i].closedNow
                  ? AppColors.closedZone
                  : AppColors.accent)
              .withAlpha(i == _index ? 170 : 80),
          strokeWidth: 1,
        ),
    };
  }

  void _focusOnCourt(String courtId) {
    final idx = _filtered.indexWhere((c) => c.id == courtId);
    if (idx >= 0) {
      // Movemos el carrusel sin que su cámara (zoom default) pise el zoom 16
      // que queremos al enfocar desde el detalle.
      if (idx != _index && _pageCtrl.hasClients) {
        _skipNextPageCamera = true;
        _pageCtrl.jumpToPage(idx);
      } else {
        setState(() {
          _index = idx;
          _rebuildMarkers();
        });
      }
      final c = _filtered[idx];
      _mapCtrl?.animateCamera(
        CameraUpdate.newLatLngZoom(LatLng(c.lat, c.lng), 16),
      );
    }
    widget.onFocusConsumed?.call();
  }

  // Las canchas abren y cierran con la hora: cada minuto se revisa si cambió
  // alguna y, solo entonces, se repintan los radios.
  Timer? _openStateTimer;
  String _openSig = '';

  String _openSignature() =>
      [for (final c in _filtered) if (c.closedNow) c.id].join(',');

  void _checkOpenStates() {
    final sig = _openSignature();
    if (sig == _openSig || !mounted) return;
    _openSig = sig;
    setState(_rebuildMarkers);
  }

  @override
  void dispose() {
    _openStateTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _locSvc?.removeListener(_onLocationFix);
    _posStream?.cancel();
    _pulseCtrl.dispose();
    _mapCtrl?.dispose();
    _searchCtrl.dispose();
    _userScreen.dispose();
    _pageCtrl.dispose();
    super.dispose();
  }

  // Reproyecta _userPos a coordenadas de pantalla y mueve el punto (vía el
  // ValueNotifier, sin rebuild del Stack). Es SÍNCRONO y barato (unas pocas
  // operaciones trigonométricas), así que se puede llamar en cada frame de
  // onCameraMove y el punto queda pegado al mapa, sin el lag/salto que tenía
  // el round-trip async por platform channel.
  void _updateUserScreenPos() {
    final pos = _userPos;
    if (pos == null) {
      _userScreen.value = null;
      return;
    }
    _userScreen.value = _projectToScreen(pos.latitude, pos.longitude);
  }

  /// Proyección Web Mercator de un lat/lng a píxeles lógicos de pantalla, según
  /// la cámara vigente ([_lastCam]) y el tamaño del mapa. El target de la cámara
  /// cae en el centro de la vista (no usamos padding de cámara) y el tilt está
  /// deshabilitado, así que la proyección plana es exacta. Soporta la rotación
  /// del mapa (bearing) y el cruce del antimeridiano.
  Offset? _projectToScreen(double lat, double lng) {
    final size = _mapSize;
    if (size == null || size.isEmpty) return null;
    final cam = _lastCam;

    // Mundo Web Mercator normalizado [0,1) con tile base de 256 px lógicos.
    double worldX(double lng) => (lng + 180.0) / 360.0;
    double worldY(double lat) {
      final s = math.sin(lat * math.pi / 180.0).clamp(-0.9999, 0.9999);
      return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
    }

    final scale = 256.0 * math.pow(2.0, cam.zoom);
    var dx = worldX(lng) - worldX(cam.target.longitude);
    // Antimeridiano: elegimos el delta más corto (el mundo se repite cada 1.0).
    if (dx > 0.5) {
      dx -= 1.0;
    } else if (dx < -0.5) {
      dx += 1.0;
    }
    final dy = worldY(lat) - worldY(cam.target.latitude);
    var px = dx * scale;
    var py = dy * scale;

    // Rotación del mapa (bearing, horaria): rotamos el delta al marco de pantalla.
    if (cam.bearing != 0) {
      final b = cam.bearing * math.pi / 180.0;
      final cosB = math.cos(b);
      final sinB = math.sin(b);
      final rx = px * cosB + py * sinB;
      final ry = -px * sinB + py * cosB;
      px = rx;
      py = ry;
    }
    return Offset(size.width / 2 + px, size.height / 2 + py);
  }

  /// Selección externa (tap en marker, flechas): anima el carrusel a la página
  /// i; el resto (índice, markers, cámara) lo resuelve _onPageChanged.
  void _selectIndex(int i) {
    if (!_pageCtrl.hasClients) {
      _onPageChanged(i);
      return;
    }
    _pageCtrl.animateToPage(
      i,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  /// Se dispara cuando el PageView asienta una página (arrastre con el dedo o
  /// animación programática). Actualiza índice, markers y centra la cámara.
  void _onPageChanged(int i) {
    setState(() {
      _index = i;
      _courtReviews = [];
      _reviewsLoading = true;
      _rebuildMarkers();
    });
    _loadCourtReviews();
    if (_skipNextPageCamera) {
      _skipNextPageCamera = false;
      return;
    }
    _mapCtrl?.animateCamera(
      CameraUpdate.newLatLng(LatLng(_filtered[i].lat, _filtered[i].lng)),
    );
  }

  /// Carga las mejores reseñas de la cancha seleccionada (vía backend).
  Future<void> _loadCourtReviews() async {
    final court = _court;
    if (court == null) {
      setState(() { _courtReviews = []; _reviewsLoading = false; });
      return;
    }
    // Guard: incrementar requestId para descartar respuestas stale.
    final myRequestId = ++_reviewRequestId;
    // Resetear expansión al cambiar de cancha.
    _reviewsExpanded = true;
    try {
      final all =
          await context.read<CourtRatingService>().listReviews(court.id);
      // Si cambió la cancha mientras cargaba, descartar este resultado.
      if (myRequestId != _reviewRequestId) return;
      // Solo 4-5 estrellas, ordenadas por rating desc, máximo 2.
      final best = all
          .where((r) => r.rating >= 4.0)
          .toList()
        ..sort((a, b) => b.rating.compareTo(a.rating));
      if (mounted) setState(() { _courtReviews = best.take(2).toList(); _reviewsLoading = false; });
    } catch (_) {
      if (myRequestId != _reviewRequestId) return;
      if (mounted) setState(() { _courtReviews = []; _reviewsLoading = false; });
    }
  }

  Future<void> _onSearch(String query) async {
    if (query.isEmpty) {
      setState(() => _predictions = []);
      return;
    }
    try {
      final uri = Uri.https(
        'maps.googleapis.com',
        '/maps/api/place/autocomplete/json',
        {
          'input': query,
          'types': '(regions)',
          'components': 'country:ar',
          'language': 'es',
          'key': _kApiKey,
        },
      );
      final response = await http.get(uri);
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final raw = data['predictions'] as List<dynamic>;
      final predictions = raw.map((p) {
        final fmt = p['structured_formatting'] as Map<String, dynamic>;
        return _Prediction(
          placeId: p['place_id'] as String,
          mainText: fmt['main_text'] as String,
          secondaryText: (fmt['secondary_text'] ?? '') as String,
        );
      }).toList();
      setState(() => _predictions = predictions);
    } catch (_) {}
  }

  Future<void> _onSelectPrediction(_Prediction pred) async {
    setState(() {
      _showSearch = false;
      _predictions = [];
      _searchCtrl.text = pred.mainText;
    });
    FocusScope.of(context).unfocus();
    try {
      final uri = Uri.https(
        'maps.googleapis.com',
        '/maps/api/place/details/json',
        {'place_id': pred.placeId, 'fields': 'geometry', 'key': _kApiKey},
      );
      final response = await http.get(uri);
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final loc =
          (data['result'] as Map)['geometry']['location']
              as Map<String, dynamic>;
      _mapCtrl?.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(
            (loc['lat'] as num).toDouble(),
            (loc['lng'] as num).toDouble(),
          ),
          14,
        ),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Tamaño real del área del mapa (el Stack lo llena): lo necesita la
          // proyección síncrona del punto de ubicación.
          _mapSize = constraints.biggest;
          return Stack(
            children: [
              GoogleMap(
                style: _kMapStyle,
                onMapCreated: (ctrl) {
                  _mapCtrl = ctrl;
                  final pending = _pendingCenter;
                  if (pending != null) {
                    _pendingCenter = null;
                    ctrl.moveCamera(CameraUpdate.newLatLngZoom(pending, 14));
                  }
                  final c = _court;
                  if (widget.focusCourtId != null && c != null) {
                    ctrl.animateCamera(
                      CameraUpdate.newLatLngZoom(LatLng(c.lat, c.lng), 16),
                    );
                    widget.onFocusConsumed?.call();
                  }
                  _updateUserScreenPos();
                  _loading.markMapReady();
                },
                // Cada frame de arrastre/animación: guardamos la cámara y
                // reproyectamos el punto en forma síncrona (sin platform channel).
                onCameraMove: (cam) {
                  _lastCam = cam;
                  _updateUserScreenPos();
                },
                onTap: _mockMode ? _onMockTap : null,
                initialCameraPosition: _initialCam,
                markers: _markers,
                circles: _circles,
                // Ruta de la marca activa (waypoint): violeta estilo GTA. Si
                // Directions no está disponible cae a línea recta punteada.
                polylines: {
                  if (_waypointCourt != null && _route != null)
                    Polyline(
                      polylineId: const PolylineId('waypoint'),
                      points: _route!.points,
                      color: _kWaypointColor,
                      width: 5,
                      startCap: Cap.roundCap,
                      endCap: Cap.roundCap,
                      jointType: JointType.round,
                      patterns: _route!.straightLine
                          ? [PatternItem.dash(18), PatternItem.gap(10)]
                          : const [],
                    ),
                },
                zoomControlsEnabled: false,
                myLocationButtonEnabled: false,
                compassEnabled: false,
                mapToolbarEnabled: false,
                tiltGesturesEnabled: false,
              ),
               _userLocationDot(),
               _courtReviewBubbles(),
              // Offline, el buscador (Google Places, sin red no anda) se
              // reemplaza por el botón para reconectar.
              Positioned(
                top: 54,
                left: 16,
                right: 16,
                child: KeyedSubtree(
                  key: TourKeys.search,
                  child: Builder(builder: _searchBar),
                ),
              ),
              if (_showSearch && _predictions.isNotEmpty)
                Positioned(
                  top: 112,
                  left: 16,
                  right: 16,
                  child: _predictionsOverlay(),
                ),
              if (!_showSearch)
                Positioned(
                  top: 112,
                  left: 0,
                  right: 0,
                  child: Builder(
                    builder: (context) {
                      final ps = context.watch<PlaySessionService>();
                      final active = ps.isPlaying || ps.isDwelling;
                      // Estado actual del banner, para que AnimatedSwitcher
                      // detecte el cambio y haga el cross-fade entre estados.
                      final bannerKey = ps.isPlaying
                          ? 'playing'
                          : ps.isDwelling
                              ? 'dwell'
                              : ps.manualStartCourt != null
                                  ? 'manual'
                                  : 'idle';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // El cronómetro se muestra SIEMPRE. Estar dentro del radio
                          // solo lo "activa" (arranca la cuenta regresiva y el
                          // partido); fuera del radio queda inactivo pero visible.
                          // El cambio de estado (empieza → jugando → reposo) se
                          // funde progresivamente en vez de saltar de golpe.
                          KeyedSubtree(
                            key: TourKeys.timer,
                            child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 380),
                            switchInCurve: Curves.easeOut,
                            switchOutCurve: Curves.easeIn,
                            child: KeyedSubtree(
                              key: ValueKey(bannerKey),
                              child: ps.isPlaying
                                  ? _playingBanner(context)
                                  : ps.isDwelling
                                      ? _dwellBanner(context)
                                      : ps.manualStartCourt != null
                                          ? _manualStartBanner(context)
                                          : _idleTimer(context),
                            ),
                          ),
                          ),
                          if (!active) ...[
                            const SizedBox(height: 10),
                            _quickChips(),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              // Siempre presente (vacío sin marca): insertar/quitar un hijo en
              // el medio del Stack re-crea los siguientes — el carrusel perdía
              // su página y volvía a la primera cancha.
              Positioned(
                left: 16,
                bottom: _controlsBottom,
                child: _waypointCourt != null
                    ? _routeChip()
                    : const SizedBox.shrink(),
              ),
              Positioned(
                right: 16,
                bottom: _controlsBottom,
                child: Builder(builder: _mapControls),
              ),
              if (_mockMode)
                Positioned(
                  bottom: _controlsBottom - 16,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 16),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.glass,
                        borderRadius: BorderRadius.circular(AppShape.rBtn),
                        border:
                            Border.all(color: AppColors.accent, width: 1),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.touch_app,
                            size: 14,
                            color: AppColors.accent,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Modo prueba · tocá el mapa para moverte',
                            style: AppText.grotesk(
                              size: 11,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 10),
                          PressableWidget(
                            onTap: _toggleMockMode,
                            child: Text(
                              'SALIR',
                              style: AppText.archivo(
                                size: 11,
                                weight: FontWeight.w900,
                                color: AppColors.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Positioned(
                bottom: _cardBottom,
                left: 0,
                right: 0,
                child: _filtered.isEmpty
                    ? _emptyFilterCard()
                    : KeyedSubtree(
                        key: TourKeys.courtCard, child: _bottomSwipe()),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Va dentro de un Builder (ídem [_mapControls]): `context.select` no se puede
  /// usar con el contexto de afuera desde el LayoutBuilder del mapa.
  Widget _searchBar(BuildContext context) {
    final offline = context.select<Session, bool>((s) => s.offline);
    final active = widget.filters.count;
    return Row(
      children: [
        if (offline)
          const Expanded(child: Center(child: OfflinePill()))
        else
          Expanded(
            child: _glassContainer(
              height: 50,
              padding: const EdgeInsets.only(left: 16),
              radius: AppShape.rBtn,
              child: Row(
                children: [
                  Icon(Icons.search, size: 22, color: AppColors.white(0.75)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onTap: () => setState(() => _showSearch = true),
                      onChanged: _onSearch,
                      style: AppText.grotesk(size: 16),
                      cursorColor: AppColors.accent,
                      decoration: InputDecoration(
                        hintText: 'Buscar barrio',
                        hintStyle: AppText.grotesk(
                          size: 16,
                          color: AppColors.white(0.65),
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                  if (_showSearch)
                    IconButton(
                      tooltip: 'Cerrar búsqueda',
                      onPressed: () {
                        setState(() {
                          _showSearch = false;
                          _predictions = [];
                          _searchCtrl.clear();
                        });
                        FocusScope.of(context).unfocus();
                      },
                      icon: Icon(Icons.close,
                          size: 20, color: AppColors.white(0.75)),
                    )
                  else
                    const SizedBox(width: 16),
                ],
              ),
            ),
          ),
        const SizedBox(width: 10),
        Semantics(
          button: true,
          label: active == 0 ? 'Filtros' : 'Filtros, $active activos',
          child: PressableWidget(
            onTap: widget.onOpenFilters,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                _glassContainer(
                  width: 50,
                  height: 50,
                  radius: AppShape.rBtn,
                  child: const Icon(Icons.tune, color: AppColors.ink, size: 22),
                ),
                // Cuántos hay puestos: si faltan canchas en el mapa, se
                // entiende por qué.
                if (active > 0)
                  Positioned(
                    top: -2,
                    right: -2,
                    child: Container(
                      constraints:
                          const BoxConstraints(minWidth: 20, minHeight: 20),
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: AppColors.accent,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '$active',
                        style: AppText.grotesk(
                          size: 13,
                          weight: FontWeight.w700,
                          color: AppColors.onAccent,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _predictionsOverlay() {
    return _glassContainer(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final pred in _predictions.take(5))
            InkWell(
              onTap: () => _onSelectPrediction(pred),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.place_outlined,
                      size: 20,
                      color: AppColors.white(0.7),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(pred.mainText, style: AppText.grotesk(size: 16)),
                          if (pred.secondaryText.isNotEmpty)
                            Text(
                              pred.secondaryText,
                              style: AppText.grotesk(
                                size: 14,
                                color: AppColors.white(0.65),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _playingBanner(BuildContext context) {
    final ps = context.watch<PlaySessionService>();
    // El banner NO cambia de color al salir del radio: sigue siendo el mismo
    // verde de "Jugando" (gris si está pausado), y el tiempo del partido sigue
    // corriendo. La salida de la cancha se muestra como una línea ámbar DENTRO
    // del mismo banner (sin swaps bruscos de color/layout).
    final ending = ps.isEndingSoon;
    final paused = ps.isPaused;
    // Pregunta de partido largo (3h): el banner cambia a modo pregunta con
    // SÍ/NO (espejo de la notificación, que al tocarla abre la app acá).
    final awaiting = ps.awaitingConfirm;
    final secs = ps.elapsedSeconds;
    final mm = (secs ~/ 60).toString().padLeft(2, '0');
    final ss = (secs % 60).toString().padLeft(2, '0');
    // Cuenta regresiva de salida (solo cuando estás fuera del radio).
    final exit = ps.endRemainingSeconds;
    final emm = (exit ~/ 60).toString().padLeft(2, '0');
    final ess = (exit % 60).toString().padLeft(2, '0');
    const amber = AppColors.busy;
    // El color de estado (verde jugando / gris pausado) transiciona suave en
    // vez de saltar de golpe al pausar/reanudar.
    final targetAccent = paused ? AppColors.white(0.7) : AppColors.open;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: targetAccent),
      duration: const Duration(milliseconds: 450),
      builder: (context, animated, _) {
        final accent = animated ?? targetAccent;
        return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        // Plano: fill sólido sin borde ni sombra; el color de estado vive en
        // el dot y el cronómetro (con transición suave).
        decoration: BoxDecoration(
          color: AppColors.glass,
          borderRadius: BorderRadius.circular(AppShape.rBtn),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: accent,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$mm:$ss',
                        style: AppText.archivo(
                          size: 13,
                          weight: FontWeight.w800,
                          color: accent,
                        ),
                      ),
                      // Multiplicador por duración, creciendo en vivo.
                      if (!paused) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          // Tinte plano, sin borde (lenguaje editorial).
                          decoration: BoxDecoration(
                            color: AppColors.accent.withAlpha(38),
                            borderRadius:
                                BorderRadius.circular(AppShape.rChip),
                          ),
                          child: Text(
                            'x${ps.currentMultiplier.toStringAsFixed(2)}',
                            style: AppText.grotesk(
                              size: 10,
                              weight: FontWeight.w800,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                        // Puntos por tiempo acumulándose en vivo, con animación.
                        const SizedBox(width: 8),
                        _LivePoints(ps.currentTimePoints),
                      ],
                    ],
                  ),
                  // Segunda línea: si estás saliendo, la cuenta regresiva de
                  // salida en ámbar (dentro del mismo banner verde); si no, el
                  // estado normal.
                  if (ending && !paused)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.directions_run, size: 11, color: amber),
                        const SizedBox(width: 3),
                        Text('Sale de la cancha en $emm:$ess',
                            style: AppText.grotesk(
                                size: 10,
                                weight: FontWeight.w700,
                                color: amber)),
                      ],
                    )
                  else if (awaiting)
                    Text(
                      '¿Seguís jugando? Si no respondés, la guardamos',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.grotesk(
                          size: 10,
                          weight: FontWeight.w700,
                          color: amber),
                    )
                  else
                    // El nombre de la cancha en acento: es el estado más
                    // importante de la app y hasta ahora era texto plano.
                    Text.rich(
                      paused
                          ? TextSpan(
                              text: 'Pausado',
                              style: AppText.grotesk(
                                  size: 10, color: AppColors.white(0.6)),
                            )
                          : TextSpan(
                              text: 'Jugando en ',
                              style: AppText.grotesk(
                                  size: 10, color: AppColors.white(0.6)),
                              children: [
                                TextSpan(
                                  text: ps.courtName ?? '',
                                  style: AppText.grotesk(
                                    size: 10,
                                    weight: FontWeight.w700,
                                    color: AppColors.accent,
                                  ),
                                ),
                              ],
                            ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  // Con Salud conectada dejamos claro que estamos midiendo el
                  // desempeño físico (calorías/pulso) durante el partido.
                  if (ps.healthEnabled) ...[
                    const SizedBox(height: 1),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.monitor_heart_outlined,
                          size: 10,
                          color: AppColors.accent,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          'Midiendo tu desempeño',
                          style: AppText.grotesk(
                            size: 9,
                            weight: FontWeight.w600,
                            color: AppColors.accent,
                          ),
                        ),
                      ],
                    ),
                  ],
                  // El ahorro de energía puede congelar el cronómetro: avisarlo
                  // acá, que es donde el usuario mira mientras juega.
                  if (ps.powerSaveOn) ...[
                    const SizedBox(height: 1),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.battery_saver,
                            size: 10, color: AppColors.busy),
                        const SizedBox(width: 3),
                        Flexible(
                          child: Text(
                            'Ahorro de energía: puede frenarse',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.grotesk(
                              size: 9,
                              weight: FontWeight.w600,
                              color: AppColors.busy,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (awaiting) ...[
              // Modo pregunta: responder acá equivale a los botones de la
              // notificación (el partido sigue pausado hasta responder).
              PressableWidget(
                onTap: () => unawaited(
                    context.read<PlaySessionService>().confirmContinue()),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.open,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                  ),
                  child: Text(
                    'SÍ, SIGO',
                    style: AppText.archivo(
                      size: 10,
                      weight: FontWeight.w800,
                      letterSpacing: 0.04,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              PressableWidget(
                onTap: () => unawaited(
                    context.read<PlaySessionService>().confirmStop()),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                  ),
                  child: Text(
                    'NO, TERMINÉ',
                    style: AppText.archivo(
                      size: 10,
                      weight: FontWeight.w800,
                      letterSpacing: 0.04,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ] else ...[
              // Botón pausa/reanudar (siempre visible: el banner es el mismo,
              // jugues o estés saliendo del radio).
              PressableWidget(
                onTap: () => context.read<PlaySessionService>().togglePause(),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppColors.white(0.08),
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                  ),
                  child: Icon(
                    paused ? Icons.play_arrow : Icons.pause,
                    size: 18,
                    color: AppColors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              PressableWidget(
                onTap: () => context.read<PlaySessionService>().stopNow(),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: BorderRadius.circular(AppShape.rBtn),
                  ),
                  child: Text(
                    'DETENER',
                    style: AppText.archivo(
                      size: 10,
                      weight: FontWeight.w800,
                      letterSpacing: 0.04,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
        );
      },
    );
  }

  /// Cronómetro en reposo: visible siempre que no haya partido ni cuenta
  /// regresiva en curso (incluso fuera del radio de cualquier cancha). Muestra
  /// 00:00 e indica que hay que acercarse a una cancha; el partido (y el botón
  /// para arrancarlo manualmente) recién se habilitan al entrar al radio.
  Widget _idleTimer(BuildContext context) {
    // Parado en una cancha cerrada por horario: se avisa por qué no arranca.
    final closed = context.watch<PlaySessionService>().closedCourtNearby;
    final opens = closed?.openTod;
    final idleText = closed == null
        ? 'Acercate a una cancha para jugar'
        : opens == null
            ? '${closed.name} está cerrada ahora'
            : '${closed.name} está cerrada · abre a las '
                '${opens.hour.toString().padLeft(2, '0')}:'
                '${opens.minute.toString().padLeft(2, '0')}';
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        // Plano: fill sólido sin borde (estado inactivo = todo atenuado).
        decoration: BoxDecoration(
          color: AppColors.glass,
          borderRadius: BorderRadius.circular(AppShape.rBtn),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.timer_outlined, size: 17, color: AppColors.white(0.7)),
            const SizedBox(width: 8),
            Text(
              '00:00',
              style: AppText.archivo(
                size: 13,
                weight: FontWeight.w800,
                color: AppColors.white(0.85),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                idleText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.grotesk(size: 14, color: AppColors.white(0.75)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Banner de cuenta regresiva: aparece al llegar a una cancha, antes de que el
  /// partido arranque solo. Muestra cuánto falta y un botón para empezar ya.
  Widget _dwellBanner(BuildContext context) {
    final ps = context.watch<PlaySessionService>();
    final s = ps.dwellRemainingSeconds;
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return _arrivalBanner(
      title: 'Empieza en $mm:$ss',
      court: ps.dwellCourtName ?? 'En una cancha',
      text: 'Entrá en calor tranquilo: la app registra tu sesión de juego sola.',
      actions: [
        // "No juego": cancela la cuenta y silencia esta cancha por 1 h
        // (mientras sigas adentro queda el arranque manual).
        _bannerBtn('No juego', false,
            () => context.read<PlaySessionService>().declineDwell()),
        _bannerBtn('Empezar ya', true,
            () => context.read<PlaySessionService>().startNow()),
      ],
    );
  }

  /// Banner tras "No juego": la detección de esta cancha queda silenciada 1 h,
  /// con el arranque manual a un tap por si el usuario cambia de opinión.
  Widget _manualStartBanner(BuildContext context) {
    final court = context.watch<PlaySessionService>().manualStartCourt;
    return _arrivalBanner(
      title: 'Detección pausada',
      court: court?.name ?? 'En una cancha',
      actions: [
        _bannerBtn('Empezar ya', true,
            () => context.read<PlaySessionService>().startManualNow()),
      ],
    );
  }

  Widget _arrivalBanner({
    required String title,
    required String court,
    String? text,
    required List<Widget> actions,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: _glassContainer(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: AppText.archivo(size: 18, weight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(
              court,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.grotesk(size: 15, weight: FontWeight.w600),
            ),
            if (text != null) ...[
              const SizedBox(height: 4),
              Text(
                text,
                style: AppText.grotesk(
                    size: 14, color: AppColors.white(0.7), height: 1.35),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: actions[i]),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _bannerBtn(String label, bool primary, VoidCallback onTap) =>
      _MapButton(label: label, primary: primary, onTap: onTap);

  Widget _quickChips() {
    final f = widget.filters;
    final chips = [
      ('Cerca', f.near, f.copyWith(near: !f.near)),
      ('Abierto ahora', f.openNow, f.copyWith(openNow: !f.openNow)),
      ('Iluminada', f.lit, f.copyWith(lit: !f.lit)),
      ('Gratis', f.free, f.copyWith(free: !f.free)),
      (
        'Interior',
        f.type == 'Interior',
        f.copyWith(type: () => f.type == 'Interior' ? null : 'Interior'),
      ),
    ];
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: chips.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final (label, active, next) = chips[i];
          return AppChip(
            label: label,
            active: active,
            onTap: () => _toggleFilter(label, next),
          );
        },
      ),
    );
  }

  Widget _emptyFilterCard() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: _glassContainer(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
        child: Row(
          children: [
            Expanded(
              child: Text(
                widget.filters.count == 0
                    ? 'Todavía no hay canchas para mostrar'
                    : 'Ninguna cancha coincide con los filtros',
                style: AppText.grotesk(size: 16, height: 1.3),
              ),
            ),
            if (widget.filters.count > 0) ...[
              const SizedBox(width: 12),
              SizedBox(
                width: 104,
                child: _bannerBtn(
                  'Limpiar',
                  true,
                  () => widget.onFiltersChanged
                      ?.call(CourtFilters(near: widget.filters.near)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _goToMyLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      var permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) {
        // Pedido EN CONTEXTO: el usuario tocó "mi ubicación", este es el
        // momento natural para el diálogo del sistema (si quedó denegado
        // permanente, requestLocation abre los ajustes de la app).
        await app_perms.requestLocation();
        permission = await Geolocator.checkPermission();
        final granted = permission == LocationPermission.always ||
            permission == LocationPermission.whileInUse;
        AnalyticsService.event('permission_result',
            {'perm': 'location', 'granted': granted, 'source': 'map'});
        if (!granted) return;
        // Recién concedido: el stream en vivo del arranque se había salteado
        // por falta de permiso — lo levantamos ahora.
        if (_posStream == null) unawaited(_startLocationUpdates());
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );
      if (!mounted) return;
      // Sin esto el indicador de ubicación nunca se dibuja: el punto se ancla a
      // _userPos y se reposiciona vía _updateUserScreenPos.
      _userPos = pos;
      context.read<LocationService>().update(pos);
      await _mapCtrl?.animateCamera(
        CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 15),
      );
      _updateUserScreenPos();
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  // Última cancha auto-seleccionada por entrar a su radio: dispara UNA vez
  // por entrada (el usuario puede swipear a otra sin que se lo pelee).
  String? _autoSelectedCourtId;

  /// Al entrar al radio de una cancha, el carrusel salta solo a su miniatura.
  void _autoSelectNearCourt(Position pos) {
    var idx = -1;
    var best = PlaySessionService.radiusMeters + 1;
    for (var i = 0; i < _filtered.length; i++) {
      final c = _filtered[i];
      if (c.lat == 0 && c.lng == 0) continue;
      final d = Geolocator.distanceBetween(
          pos.latitude, pos.longitude, c.lat, c.lng);
      if (d <= PlaySessionService.radiusMeters && d < best) {
        best = d;
        idx = i;
      }
    }
    if (idx < 0) {
      _autoSelectedCourtId = null; // fuera de todo radio: re-arma el disparo
      return;
    }
    final id = _filtered[idx].id;
    if (id == _autoSelectedCourtId) return; // ya disparado en esta entrada
    _autoSelectedCourtId = id;
    if (_index != idx) _selectIndex(idx);
  }

  // ── Marca de ruta (waypoint estilo GTA) ──────────────────────────────────

  /// Coloca la marca hacia [court] y calcula la ruta desde la posición actual.
  Future<void> _setWaypoint(Court court, String mode) async {
    final pos = _userPos;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Todavía no hay señal de GPS para trazar la ruta'),
      ));
      return;
    }
    setState(() {
      _waypointCourt = court;
      _waypointMode = mode;
      _route = null;
    });
    await _refreshRoute(pos);
    // Encuadrar la ruta completa (usuario + cancha) en el mapa.
    final r = _route;
    // Solo la primera ruta: los recálculos al caminar no son "pedir una ruta".
    AnalyticsService.event('route_start', {
      'court_id': court.id,
      'mode': mode,
      'straight_line': r?.straightLine ?? true,
    });
    if (r != null && _mapCtrl != null && _waypointCourt?.id == court.id) {
      var minLat = double.infinity, maxLat = -double.infinity;
      var minLng = double.infinity, maxLng = -double.infinity;
      for (final p in r.points) {
        if (p.latitude < minLat) minLat = p.latitude;
        if (p.latitude > maxLat) maxLat = p.latitude;
        if (p.longitude < minLng) minLng = p.longitude;
        if (p.longitude > maxLng) maxLng = p.longitude;
      }
      _mapCtrl!.animateCamera(CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        60,
      ));
    }
  }

  void _clearWaypoint() {
    if (_waypointCourt == null) return;
    setState(() {
      _waypointCourt = null;
      _route = null;
      _routeOrigin = null;
    });
  }

  /// Pide la ruta a Directions (o línea recta de fallback) desde [pos].
  Future<void> _refreshRoute(Position pos) async {
    final court = _waypointCourt;
    if (court == null || _routeLoading) return;
    _routeLoading = true;
    _routeOrigin = pos;
    final r = await RouteService.fetchRoute(
      origin: LatLng(pos.latitude, pos.longitude),
      dest: LatLng(court.lat, court.lng),
      mode: _waypointMode,
    );
    _routeLoading = false;
    // Puede haberse quitado/cambiado la marca mientras esperábamos la red.
    if (!mounted || _waypointCourt?.id != court.id) return;
    setState(() => _route = r);
  }

  /// Cada fix de GPS con marca activa: recalcular si nos movimos bastante del
  /// origen de la última ruta, y auto-quitar la marca al llegar a la cancha.
  void _onPositionForWaypoint(Position pos) {
    final court = _waypointCourt;
    if (court == null) return;
    final toCourt = Geolocator.distanceBetween(
        pos.latitude, pos.longitude, court.lat, court.lng);
    if (toCourt <= PlaySessionService.radiusMeters) {
      _clearWaypoint();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Llegaste a ${court.name} 🏀'),
      ));
      return;
    }
    final origin = _routeOrigin;
    final moved = origin == null
        ? double.infinity
        : Geolocator.distanceBetween(
            origin.latitude, origin.longitude, pos.latitude, pos.longitude);
    // ~2 cuadras. Cada recálculo es una llamada a Google Directions (paga);
    // con 35 m eran ~28 por km caminado.
    if (moved > 200) _refreshRoute(pos);
  }

  /// Sheet para elegir el modo de la marca (caminando / en auto), con la
  /// opción de quitarla si ya está puesta en esta cancha.
  void _onWaypointTap(Court court) {
    if (_waypointCourt?.id == court.id) {
      _clearWaypoint();
      return;
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
      ),
      builder: (sheetCtx) {
        Widget option(IconData icon, String label, String mode) {
          return PressableWidget(
            onTap: () {
              Navigator.of(sheetCtx).pop();
              _setWaypoint(court, mode);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Row(
                children: [
                  Icon(icon, size: 24, color: _kWaypointColor),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(label,
                        style:
                            AppText.grotesk(size: 16, weight: FontWeight.w600)),
                  ),
                  Icon(Icons.chevron_right,
                      size: 22, color: AppColors.white(0.5)),
                ],
              ),
            ),
          );
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Cómo vas a ${court.name}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.archivo(
                            size: 18, weight: FontWeight.w800, height: 1.2),
                      ),
                    ),
                  ],
                ),
              ),
              option(Icons.directions_walk, 'Caminando', 'walking'),
              Container(height: 1, color: AppColors.white(0.06)),
              option(
                  Icons.directions_car_filled_outlined, 'En auto', 'driving'),
              if (_waypointCourt != null) ...[
                Container(height: 1, color: AppColors.white(0.06)),
                PressableWidget(
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _clearWaypoint();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 16),
                    child: Row(
                      children: [
                        Icon(Icons.close, size: 24, color: AppColors.busy),
                        const SizedBox(width: 14),
                        Text('Quitar marca actual',
                            style: AppText.grotesk(
                                size: 16,
                                weight: FontWeight.w600,
                                color: AppColors.busy)),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Widget _userLocationDot() {
    return ValueListenableBuilder<Offset?>(
      valueListenable: _userScreen,
      builder: (context, p, _) {
        if (p == null) return const SizedBox.shrink();
        const box = 96.0;
        return Positioned(
          left: p.dx - box / 2,
          top: p.dy - box / 2,
          width: box,
          height: box,
          child: IgnorePointer(
            // El pulso anima a 60 fps: el RepaintBoundary aísla su repaint en su
            // propia capa para no invalidar el resto del Stack en cada frame.
            child: RepaintBoundary(
              child: Center(
                child: AnimatedBuilder(
                  animation: _pulseCtrl,
                  builder: (context, child) {
                    final t = _pulseCtrl.value;
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        // Anillo de pulso que crece y se desvanece.
                        Container(
                          width: 20 + t * 56,
                          height: 20 + t * 56,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.accent.withAlpha(
                              ((1 - t) * 90).round(),
                            ),
                          ),
                        ),
                        child!,
                      ],
                    );
                  },
                  // Punto central fijo.
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.accent,
                      border: Border.all(color: AppColors.line, width: 3),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.accent.withAlpha(140),
                          blurRadius: 12,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Burbujas con las 2 mejores reseñas de la cancha seleccionada,
  /// posicionadas justo arriba del marcador de la cancha en el mapa.
  Widget _courtReviewBubbles() {
    if (!_showMapReviews || context.read<Session>().offline) {
      return const SizedBox.shrink();
    }
    final court = _court;
    if (court == null) return const SizedBox.shrink();
    // Mostrar loader mientras se cargan reseñas.
    if (_reviewsLoading && _courtReviews.isEmpty) {
      return ValueListenableBuilder<Offset?>(
        valueListenable: _userScreen,
        builder: (context, _, _) {
          final pos = _projectToScreen(court.lat, court.lng);
          if (pos == null) return const SizedBox.shrink();
          return Positioned(
            left: (pos.dx - 20).clamp(8.0, 9999.0),
            top: pos.dy - 72,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.bgElev,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.line, width: 1),
                ),
                child: const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.accent,
                  ),
                ),
              ),
            ),
          );
        },
      );
    }
    if (_courtReviews.isEmpty) return const SizedBox.shrink();
    return ValueListenableBuilder<Offset?>(
      key: ValueKey('reviews:${court.id}'),
      valueListenable: _userScreen,
      builder: (context, _, _) {
        final pos = _projectToScreen(court.lat, court.lng);
        if (pos == null) return const SizedBox.shrink();
        return Positioned(
          left: (pos.dx - 100).clamp(8.0, 9999.0),
          top: pos.dy - 72 - (_reviewsExpanded ? _courtReviews.length * 64.0 : 40),
          width: 200,
          child: GestureDetector(
            onTap: () => setState(() => _reviewsExpanded = !_reviewsExpanded),
            child: IgnorePointer(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < _courtReviews.length; i++)
                      if (_reviewsExpanded)
                        _reviewBubble(_courtReviews[i], i)
                      else
                        _reviewBubbleMini(_courtReviews[i]),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _reviewBubble(Review r, int index) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.bgElev,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.line, width: 1),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(80),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                for (var s = 0; s < 5; s++)
                  Icon(
                    s < r.rating.round()
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    size: 12,
                    color: AppColors.accent,
                  ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    r.userHandle.isNotEmpty
                        ? r.userHandle
                        : r.userEmail.split('@').first,
                    style: AppText.grotesk(
                      size: 11,
                      color: AppColors.ink.withAlpha(180),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            if (r.comment.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                r.comment,
                style: AppText.grotesk(
                  size: 11,
                  color: AppColors.ink.withAlpha(200),
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _reviewBubbleMini(Review r) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.bgElev,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.line, width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var s = 0; s < 5; s++)
              Icon(
                s < r.rating.round()
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
                size: 10,
                color: AppColors.accent,
              ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                r.userHandle.isNotEmpty
                    ? r.userHandle
                    : r.userEmail.split('@').first,
                style: AppText.grotesk(
                  size: 10,
                  color: AppColors.ink.withAlpha(180),
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Dónde apoyan los controles: justo arriba de la tarjeta de la cancha.
  static const double _cardBottom = 128;
  static const double _cardHeight = 138;
  static const double _controlsBottom = _cardBottom + _cardHeight + 50;

  /// Controles del mapa: una sola columna, en vez de globos sueltos tapando
  /// calles. En blanco, porque ninguno es la acción principal; el acento queda
  /// para el que está encendido.
  Widget _mapControls(BuildContext context) {
    final offline = context.select<Session, bool>((s) => s.offline);
    final items = <Widget>[
      // Ranking y reseñas en el mapa necesitan red.
      if (!offline) ...[
        KeyedSubtree(
          key: TourKeys.ranking,
          child: _controlBtn(
            Icons.emoji_events_outlined,
            'Ranking',
            () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const RankingScreen()),
            ),
          ),
        ),
        _controlBtn(
          _showMapReviews
              ? Icons.rate_review_rounded
              : Icons.rate_review_outlined,
          _showMapReviews ? 'Ocultar reseñas' : 'Mostrar reseñas',
          () async {
            setState(() => _showMapReviews = !_showMapReviews);
            final sp = await SharedPreferences.getInstance();
            await sp.setBool('map_reviews_toggle', _showMapReviews);
          },
          active: _showMapReviews,
        ),
      ],
      if (context.read<Session>().isAdmin)
        _controlBtn(Icons.bug_report_outlined, 'Herramientas de prueba',
            _openDevTools,
            active: _mockMode),
      _controlBtn(Icons.my_location, 'Mi ubicación', _goToMyLocation,
          loading: _locating),
    ];
    return _glassContainer(
      width: 50,
      radius: 25,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Container(width: 26, height: 1, color: AppColors.white(0.12)),
            items[i],
          ],
        ],
      ),
    );
  }

  Widget _controlBtn(IconData icon, String label, VoidCallback onTap,
      {bool active = false, bool loading = false}) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 50,
          height: 52,
          child: Center(
            child: loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: AppColors.accent),
                  )
                : Icon(icon,
                    size: 23,
                    color: active ? AppColors.accent : AppColors.ink),
          ),
        ),
      ),
    );
  }

  // ── DEV: prueba de ubicación ──────────────────────────────────────────────

  /// Tocar el mapa en modo prueba: mueve la ubicación simulada (y el punto azul)
  /// a ese punto y dispara la detección de cercanía.
  void _onMockTap(LatLng p) {
    context.read<PlaySessionService>().setMock(p.latitude, p.longitude);
    // Solo el punto se mueve (ValueNotifier): sin setState, sin rebuild global.
    _userPos = Position(
      latitude: p.latitude,
      longitude: p.longitude,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
    context.read<LocationService>().update(_userPos!);
    _updateUserScreenPos();
    _onPositionForWaypoint(_userPos!);
    _autoSelectNearCourt(_userPos!);
  }

  void _toggleMockMode() {
    final play = context.read<PlaySessionService>();
    setState(() => _mockMode = !_mockMode);
    if (!_mockMode) {
      play.clearMock();
      _loadInitialPosition(); // volvemos al GPS real
    }
  }

  /// DEV: estado de la detección en background — permiso real y momento del
  /// último fix de GPS recibido con la app minimizada (radar o stream). Permite
  /// verificar en la calle que el background funciona, sin conectar el USB.
  Future<void> _showBgDiagnostics() async {
    final perms = await checkPermissions(); // refresca el permiso de alarmas
    final log = await readAlarmLog();
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    String ago(int? ms) =>
        ms == null ? 'nunca' : 'hace ${(now - ms) ~/ 60000} min';
    String hhmm(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      String p(int n) => n.toString().padLeft(2, '0');
      return '${p(d.day)}/${p(d.month)} ${p(d.hour)}:${p(d.minute)}';
    }

    const names = {
      kAlarmStartId: 'Arranque',
      kAlarmDwellExitId: 'Salida antes de arrancar',
      kAlarmWarnId: 'Aviso de cierre',
      kAlarmEndId: 'Cierre',
      kAlarmConfirmId: '¿Seguís jugando?',
      kAlarmConfirmTimeoutId: 'Sin respuesta',
      kAlarmHardEndId: 'Tope de 4 h',
    };
    String result(AlarmLogEntry e) => switch (e.outcome(now)) {
          AlarmOutcome.onTime => 'a tiempo',
          AlarmOutcome.late => 'TARDE, ${e.delay!.inMinutes} min',
          AlarmOutcome.cancelled => 'cancelada',
          AlarmOutcome.lost => 'NO DISPARÓ',
          AlarmOutcome.pending => 'pendiente',
        };
    final text = [
      'Ubicación siempre: ${perms.background ? 'sí' : 'NO'}',
      'Alarmas exactas: ${perms.alarm ? 'sí' : 'NO (pueden demorar)'}',
      'Batería sin restricciones: ${perms.battery ? 'sí' : 'NO'}',
      'Último GPS en segundo plano: ${ago(prefs.getInt(kLastBgFixKey))}',
      'Último chequeo del radar: ${ago(prefs.getInt(kLastRadarTickKey))}',
      '',
      'ALARMAS (más nuevas primero)',
      if (log.isEmpty) 'Todavía no se programó ninguna.',
      for (final e in log.reversed)
        '${hhmm(e.at)} · ${names[e.id] ?? e.id} · ${result(e)}'
            '${e.exact ? '' : ' · inexacta'}',
    ].join('\n');

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        title: Text('Diagnóstico de background',
            style: AppText.archivo(size: 16, weight: FontWeight.w900)),
        content: SingleChildScrollView(
          child: Text(text, style: AppText.grotesk(size: 13, height: 1.5)),
        ),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: text)),
            child: Text('COPIAR',
                style: AppText.archivo(size: 12, color: AppColors.accent)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('CERRAR',
                style: AppText.archivo(size: 12, color: AppColors.white(0.6))),
          ),
        ],
      ),
    );
  }

  /// Un solo botón de debug (solo admins): abre el menú de herramientas. Antes
  /// las opciones se desplegaban como más botones en la columna, que crecía
  /// hacia arriba hasta meterse debajo de los filtros, y el de salir del modo
  /// prueba era un ícono que no se entendía.
  void _openDevTools() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppShape.rCard)),
      ),
      builder: (sheetCtx) {
        Widget option(IconData icon, String title, String sub,
            VoidCallback onTap,
            {Color? color}) {
          return PressableWidget(
            onTap: () {
              Navigator.of(sheetCtx).pop();
              onTap();
            },
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: Row(
                children: [
                  Icon(icon, size: 22, color: color ?? AppColors.accent),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: AppText.grotesk(
                                size: 14,
                                weight: FontWeight.w700,
                                color: color ?? AppColors.ink)),
                        const SizedBox(height: 2),
                        Text(sub,
                            style: AppText.grotesk(
                                size: 12, color: AppColors.white(0.5))),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Text('HERRAMIENTAS DE ADMIN',
                    style: AppText.archivo(
                        size: 12,
                        weight: FontWeight.w800,
                        letterSpacing: 0.06)),
              ),
              option(
                _mockMode ? Icons.wrong_location : Icons.touch_app,
                _mockMode ? 'Salir del modo prueba' : 'Modo prueba de ubicación',
                _mockMode
                    ? 'Volver al GPS real'
                    : 'Tocá el mapa para moverte y probar la detección',
                _toggleMockMode,
              ),
              option(
                Icons.gps_fixed,
                'Diagnóstico de background',
                'Permisos y registro de las alarmas de detección',
                _showBgDiagnostics,
              ),
              option(
                Icons.notifications_active,
                'Probar notificación',
                'Si aparece, el permiso y el canal funcionan',
                () => NotificationsService.instance
                    .show('Prueba', 'Las notificaciones funcionan ✅'),
              ),
              Container(height: 1, color: AppColors.white(0.06)),
              option(
                Icons.restart_alt,
                'Borrar datos locales',
                'Flags, tours, caché e historial local. Seguís logueado',
                () => _confirmWipe(keepSession: true),
                color: AppColors.accentDark,
              ),
              option(
                Icons.delete_forever_outlined,
                'Reiniciar como recién instalada',
                'Lo mismo y además cierra la sesión',
                () => _confirmWipe(keepSession: false),
                color: AppColors.accentDark,
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmWipe({required bool keepSession}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElev,
        title: Text(
            keepSession ? 'Borrar datos locales' : 'Reiniciar como nueva',
            style: AppText.archivo(size: 17, weight: FontWeight.w900)),
        content: Text(
          'Se borra todo lo que la app guarda en el celu (flags, tours, caché, '
          'historial y salud locales) y se reinicia. Lo que está respaldado en '
          'el servidor vuelve al loguear.'
          '${keepSession ? '' : ' También se cierra la sesión.'}\n\n'
          'Los permisos del sistema no se tocan.',
          style: AppText.grotesk(
              size: 13.5, color: AppColors.white(0.8), height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('CANCELAR',
                style: AppText.archivo(
                    size: 12, color: AppColors.white(0.6))),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('BORRAR Y REINICIAR',
                style: AppText.archivo(
                    size: 12,
                    weight: FontWeight.w900,
                    color: AppColors.accentDark)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await wipeLocalDataAndRestart(keepSession: keepSession);
  }

  /// Chip flotante de la marca activa: modo + ETA/distancia de Google y ✕
  /// para quitarla. Si la ruta es de fallback (línea recta) muestra la
  /// distancia geodésica calculada localmente.
  Widget _routeChip() {
    final court = _waypointCourt!;
    final r = _route;
    final meters = metersTo(_userPos, court.lat, court.lng);
    final dist = (r != null && r.distText.isNotEmpty)
        ? r.distText
        : (meters != null ? formatDist(meters) : '');
    final eta = r?.durationText ?? '';
    return _glassContainer(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      radius: AppShape.rBtn,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _waypointMode == 'driving'
                ? Icons.directions_car_filled_outlined
                : Icons.directions_walk,
            size: 20,
            color: _kWaypointColor,
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  r == null ? 'Trazando ruta…' : [
                    if (eta.isNotEmpty) eta,
                    if (dist.isNotEmpty) dist,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.archivo(
                      size: 14, weight: FontWeight.w800, color: _kWaypointColor),
                ),
                Text(
                  court.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.grotesk(size: 13, color: AppColors.white(0.7)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          PressableWidget(
            onTap: _clearWaypoint,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(Icons.close, size: 20, color: AppColors.white(0.8)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomSwipe() {
    return Column(
      children: [
        // Carrusel: se arrastra con el dedo y hace snap. clipBehavior.none deja
        // ver la sombra del card (queda fuera del alto fijo del PageView).
        SizedBox(
          height: _cardHeight,
          child: PageView.builder(
            controller: _pageCtrl,
            onPageChanged: _onPageChanged,
            clipBehavior: Clip.none,
            itemCount: _filtered.length,
            itemBuilder: (context, i) {
              final court = _filtered[i];
              // Distancia REAL al usuario; sin GPS aún, cae al texto de Notion.
              final meters = metersTo(_userPos, court.lat, court.lng);
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: _CourtSwipeCard(
                  court: court,
                  distLabel: meters != null ? formatDist(meters) : court.dist,
                  isWaypoint: _waypointCourt?.id == court.id,
                  waypointColor: _kWaypointColor,
                  onWaypoint: () => _onWaypointTap(court),
                  onSelect: () => widget.onSelectCourt?.call(court.id),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        // En números: los puntitos se iban de la pantalla con muchas canchas.
        _glassContainer(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          radius: AppShape.rChip,
          child: Text(
            '${_index + 1} de ${_filtered.length}',
            style: AppText.grotesk(
              size: 13,
              weight: FontWeight.w600,
              color: AppColors.white(0.85),
            ),
          ),
        ),
      ],
    );
  }

  Widget _glassContainer({
    required Widget child,
    double? width,
    double? height,
    double radius = AppShape.rCard,
    EdgeInsetsGeometry? padding,
  }) {
    // Fill sólido (nada de blur: tiraba los FPS) y un filo tenue, que es lo que
    // lo despega del mapa, también oscuro.
    return Container(
      width: width,
      height: height,
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.glass,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: AppColors.line),
      ),
      child: child,
    );
  }
}

class _CourtSwipeCard extends StatelessWidget {
  final Court court;
  final VoidCallback onSelect;
  // Distancia ya formateada (real si hay GPS; texto de Notion si no).
  final String distLabel;
  // Marca de ruta: si esta cancha es el waypoint activo y el tap del botón.
  final bool isWaypoint;
  final Color waypointColor;
  final VoidCallback onWaypoint;

  const _CourtSwipeCard({
    required this.court,
    required this.onSelect,
    required this.distLabel,
    required this.isWaypoint,
    required this.waypointColor,
    required this.onWaypoint,
  });

  @override
  Widget build(BuildContext context) {
    // Un tap en la tarjeta entra al detalle (como "Ver detalle"); los botones
    // internos ganan el tap por ser hijos más específicos, y el drag horizontal
    // sigue yendo al PageView del carrusel.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onSelect,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: AppColors.glass,
          borderRadius: BorderRadius.circular(AppShape.rCard),
          // Sombra difusa: sin ella el corte contra el mapa queda a filo y la
          // tarjeta parece pegada al fondo en vez de flotar sobre él.
          boxShadow: AppFx.ambientShadow(),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // La foto va pegada al borde, con el corte en diagonal de la lista
            // de canchas.
            SizedBox(
              width: 108,
              child: CourtPhoto(
                tag: 'home:${court.id}',
                url: court.img,
                slant: const SlantClipper(
                    right: 16, leftRadius: AppShape.rCard),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 12, 10, 10),
                child: Column(
                  children: [
                    Expanded(child: _info()),
                    _actions(context),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _info() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          court.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.archivo(
              size: 16, weight: FontWeight.w800, height: 1.2),
        ),
        const SizedBox(height: 3),
        Row(
          children: [
            StatusDot(status: court.status),
            Flexible(
              child: Text(
                '  ·  ${dotJoin([distLabel, court.area])}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.grotesk(
                    size: 13, color: AppColors.white(0.75)),
              ),
            ),
            // El rating viene con el catálogo (GET /courts): sin una llamada
            // por tarjeta del carrusel.
            if (court.reviews > 0) ...[
              const SizedBox(width: 8),
              RatingBadge(value: court.rating, size: 12),
            ],
          ],
        ),
        _leaders(),
      ],
    );
  }

  /// Rey y clan de la temporada, en una línea. Arranca con lo que haya en
  /// memoria para no parpadear; si nadie la conquistó, no ocupa lugar.
  Widget _leaders() {
    String join(String? king, String? clan) => dotJoin([
          if ((king ?? '').isNotEmpty) 'Rey: $king',
          if ((clan ?? '').isNotEmpty) '[$clan]',
        ]);
    return FutureBuilder<String>(
      future: () async {
        final king = await CourtOwnerCache.kingFor(court.id);
        return join(king, await CourtOwnerCache.ownerFor(court.id));
      }(),
      initialData: join(
        CourtOwnerCache.peekKing(court.id)?['name']?.toString(),
        CourtOwnerCache.peekOwner(court.id)?['clan']?.toString(),
      ),
      builder: (context, snap) {
        final text = snap.data ?? '';
        if (text.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.grotesk(
              size: 13,
              weight: FontWeight.w700,
              color: AppColors.accent,
            ),
          ),
        );
      },
    );
  }

  Widget _actions(BuildContext context) {
    return Row(
      children: [
        // Un poco más ancho: es el texto más largo.
        Expanded(
          flex: 6,
          child: _MapButton(
            label: 'Ver detalle',
            primary: true,
            compact: true,
            onTap: onSelect,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          flex: 5,
          child: _MapButton(
            label: 'Pickup',
            primary: false,
            compact: true,
            onTap: () {
              if (!requireOnline(context)) return;
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => PickupCreateScreen(initialCourt: court),
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 6),
        // Marca de ruta (waypoint estilo GTA): elegir modo y trazar el camino
        // hasta la cancha; re-tap con marca puesta la quita.
        Semantics(
          button: true,
          label: isWaypoint ? 'Quitar la ruta' : 'Cómo llegar',
          child: PressableWidget(
            onTap: onWaypoint,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: isWaypoint ? waypointColor : AppColors.white(0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isWaypoint ? Icons.flag : Icons.flag_outlined,
                size: 21,
                color: isWaypoint ? AppColors.bg : waypointColor,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Botón de lo que flota sobre el mapa: 44 px en los avisos y 40 en la tarjeta
/// de la cancha ([compact]), para que tape menos mapa.
class _MapButton extends StatelessWidget {
  final String label;
  final bool primary;
  final bool compact;
  final VoidCallback onTap;

  const _MapButton({
    required this.label,
    required this.primary,
    this.compact = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return PressableWidget(
      onTap: onTap,
      child: Container(
        height: compact ? 40 : 44,
        alignment: Alignment.center,
        padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 12),
        decoration: BoxDecoration(
          color: primary ? AppColors.accent : AppColors.white(0.08),
          borderRadius: BorderRadius.circular(AppShape.rBtn),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.archivo(
            size: compact ? 13 : 14,
            weight: FontWeight.w800,
            color: primary ? AppColors.onAccent : AppColors.ink,
          ),
        ),
      ),
    );
  }
}

/// Puntos por tiempo acumulándose en vivo: cuenta suavemente hasta el valor
/// nuevo y da un pequeño "pop" cada vez que incrementa.
class _LivePoints extends StatefulWidget {
  final int points;
  const _LivePoints(this.points);

  @override
  State<_LivePoints> createState() => _LivePointsState();
}

class _LivePointsState extends State<_LivePoints>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 1.25,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 1,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.25,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeIn)),
      weight: 1,
    ),
  ]).animate(_pop);

  @override
  void didUpdateWidget(_LivePoints old) {
    super.didUpdateWidget(old);
    if (old.points != widget.points) _pop.forward(from: 0);
  }

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _scale,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: widget.points.toDouble()),
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeOut,
        builder: (_, v, _) => Text(
          '+${v.round()} EXP',
          style: AppText.archivo(
            size: 12,
            weight: FontWeight.w900,
            color: AppColors.accent,
          ),
        ),
      ),
    );
  }
}
