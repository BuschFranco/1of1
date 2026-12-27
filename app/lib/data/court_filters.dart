import 'package:geolocator/geolocator.dart';
import 'courts.dart';

/// Filtros del mapa. Los comparten los chips rápidos y la pantalla de filtros,
/// así lo que se elige en un lado se ve en el otro. Inmutable: cada cambio es
/// una instancia nueva.
class CourtFilters {
  /// Ordenar por cercanía (no descarta canchas).
  final bool near;
  final bool openNow;
  final bool lit;
  final bool free;

  /// "Exterior" / "Interior"; null = cualquiera. Ídem piso y ambiente.
  final String? type;
  final String? surface;
  final String? vibe;

  /// Servicios que tiene que tener, TODOS (Vestuarios, Bebedero…).
  final Set<String> badges;

  /// Distancia máxima en km; null = sin límite.
  final int? maxKm;

  const CourtFilters({
    this.near = true,
    this.openNow = false,
    this.lit = false,
    this.free = false,
    this.type,
    this.surface,
    this.vibe,
    this.badges = const {},
    this.maxKm,
  });

  /// Los opcionales van envueltos en una función para poder volver a null.
  CourtFilters copyWith({
    bool? near,
    bool? openNow,
    bool? lit,
    bool? free,
    String? Function()? type,
    String? Function()? surface,
    String? Function()? vibe,
    Set<String>? badges,
    int? Function()? maxKm,
  }) =>
      CourtFilters(
        near: near ?? this.near,
        openNow: openNow ?? this.openNow,
        lit: lit ?? this.lit,
        free: free ?? this.free,
        type: type != null ? type() : this.type,
        surface: surface != null ? surface() : this.surface,
        vibe: vibe != null ? vibe() : this.vibe,
        badges: badges ?? this.badges,
        maxKm: maxKm != null ? maxKm() : this.maxKm,
      );

  /// Cuántos filtros descartan canchas ("Cerca" solo ordena, no cuenta).
  int get count =>
      [openNow, lit, free, type != null, surface != null, vibe != null, maxKm != null]
          .where((x) => x)
          .length +
      badges.length;

  bool matches(Court c, {double? lat, double? lng}) {
    if (openNow && c.status != CourtStatus.open) return false;
    if (lit && !isLit(c)) return false;
    if (free && !c.free) return false;
    if (type != null && c.type != type) return false;
    if (surface != null && c.surface != surface) return false;
    if (vibe != null && c.vibe != vibe) return false;
    if (!c.badges.toSet().containsAll(badges)) return false;
    // Sin ubicación no se puede medir: no se descarta nada.
    if (maxKm != null && lat != null && lng != null) {
      final m = Geolocator.distanceBetween(lat, lng, c.lat, c.lng);
      if (m > maxKm! * 1000) return false;
    }
    return true;
  }

  static bool isLit(Court c) => c.lit || c.badges.contains('Iluminada');
}
