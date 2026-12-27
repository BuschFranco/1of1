import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/court_filters.dart';
import '../data/courts.dart';
import '../services/location_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_chip.dart';
import '../widgets/form_style.dart';
import '../widgets/pressable_widget.dart';
import '../widgets/section_title.dart';

/// Filtros del mapa. Trabaja sobre un borrador y lo aplica recién con el botón
/// de abajo, que dice cuántas canchas quedan. Las opciones salen del catálogo:
/// no se ofrece nada que no tenga ninguna cancha.
class FiltersScreen extends StatefulWidget {
  final List<Court> courts;
  final CourtFilters filters;
  final ValueChanged<CourtFilters> onApply;
  final VoidCallback? onBack;

  const FiltersScreen({
    super.key,
    required this.courts,
    required this.filters,
    required this.onApply,
    this.onBack,
  });

  @override
  State<FiltersScreen> createState() => _FiltersScreenState();
}

class _FiltersScreenState extends State<FiltersScreen> {
  late CourtFilters _f = widget.filters;

  /// Tope del control de distancia: al llegar ahí es "sin límite".
  static const int _maxKm = 20;

  void _set(CourtFilters f) => setState(() => _f = f);

  List<String> _values(String Function(Court) of) =>
      {for (final c in widget.courts) of(c).trim()}
          .where((v) => v.isNotEmpty)
          .toList()
        ..sort();

  @override
  Widget build(BuildContext context) {
    final pos = context.watch<LocationService>().last;
    final n = widget.courts
        .where((c) => _f.matches(c, lat: pos?.latitude, lng: pos?.longitude))
        .length;
    final types = _values((c) => c.type);
    final surfaces = _values((c) => c.surface);
    final vibes = _values((c) => c.vibe);
    final badges = [
      for (final b in kAllowedBadges)
        // Estos dos ya son filtros propios.
        if (b != 'Gratis' &&
            b != 'Iluminada' &&
            widget.courts.any((c) => c.badges.contains(b)))
          b,
    ];
    final anyLit = widget.courts.any(CourtFilters.isLit);
    final anyFree = widget.courts.any((c) => c.free);

    return Material(
      color: AppColors.bg,
      child: Column(
        children: [
          _header(context),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              children: [
                displayTitle('Filtros', size: 44),
                const SizedBox(height: 24),
                Wrap(
                  spacing: 8,
                  runSpacing: 10,
                  children: [
                    AppChip(
                      label: 'Abiertas ahora',
                      active: _f.openNow,
                      onTap: () => _set(_f.copyWith(openNow: !_f.openNow)),
                    ),
                    if (anyLit)
                      AppChip(
                        label: 'Iluminadas',
                        active: _f.lit,
                        onTap: () => _set(_f.copyWith(lit: !_f.lit)),
                      ),
                    if (anyFree)
                      AppChip(
                        label: 'Gratis',
                        active: _f.free,
                        onTap: () => _set(_f.copyWith(free: !_f.free)),
                      ),
                  ],
                ),
                if (pos != null) _distance(),
                _options('Tipo', types, _f.type,
                    (v) => _set(_f.copyWith(type: () => v))),
                _options('Piso', surfaces, _f.surface,
                    (v) => _set(_f.copyWith(surface: () => v))),
                _options('Ambiente', vibes, _f.vibe,
                    (v) => _set(_f.copyWith(vibe: () => v))),
                if (badges.isNotEmpty)
                  _section(
                    'Que tenga',
                    Wrap(
                      spacing: 8,
                      runSpacing: 10,
                      children: [
                        for (final b in badges)
                          AppChip(
                            label: b,
                            active: _f.badges.contains(b),
                            onTap: () => _set(_f.copyWith(
                              badges: _f.badges.contains(b)
                                  ? ({..._f.badges}..remove(b))
                                  : {..._f.badges, b},
                            )),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          _bottomBar(context, n),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
          8, MediaQuery.of(context).viewPadding.top + 4, 12, 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: 'Cerrar sin aplicar',
            onPressed: widget.onBack,
            icon: const Icon(Icons.close, color: AppColors.ink, size: 24),
          ),
          // Solo si hay algo para limpiar. Conserva el orden por cercanía.
          if (_f.count > 0)
            TextButton(
              onPressed: () => _set(CourtFilters(near: _f.near)),
              child: Text(
                'Limpiar',
                style: AppText.grotesk(
                  size: 16,
                  weight: FontWeight.w700,
                  color: AppColors.accent,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _section(String title, Widget child) => Padding(
        padding: const EdgeInsets.only(top: 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [SectionTitle(title: title), child],
        ),
      );

  /// Opciones de a una: tocar la elegida la saca. Con una sola posible no hay
  /// nada para elegir y no se muestra.
  Widget _options(
    String title,
    List<String> values,
    String? selected,
    ValueChanged<String?> onSelect,
  ) {
    if (values.length < 2) return const SizedBox.shrink();
    return _section(
      title,
      Wrap(
        spacing: 8,
        runSpacing: 10,
        children: [
          for (final v in values)
            AppChip(
              label: v,
              active: selected == v,
              onTap: () => onSelect(selected == v ? null : v),
            ),
        ],
      ),
    );
  }

  Widget _distance() {
    final km = _f.maxKm;
    final label = km == null ? 'Sin límite de distancia' : 'Hasta $km km';
    return _section(
      label,
      SliderTheme(
        data: SliderThemeData(
          trackHeight: 4,
          activeTrackColor: AppColors.accent,
          inactiveTrackColor: AppColors.white(0.16),
          thumbColor: AppColors.ink,
          overlayColor: AppColors.accent.withAlpha(40),
          // Sin marcas ni margen: la barra arranca alineada con los chips.
          tickMarkShape: SliderTickMarkShape.noTickMark,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
        child: Slider(
          value: (km ?? _maxKm).toDouble(),
          min: 1,
          max: _maxKm.toDouble(),
          divisions: _maxKm - 1,
          semanticFormatterCallback: (v) =>
              v >= _maxKm ? 'Sin límite' : '${v.round()} kilómetros',
          onChanged: (v) => _set(_f.copyWith(
              maxKm: () => v.round() >= _maxKm ? null : v.round())),
        ),
      ),
    );
  }

  Widget _bottomBar(BuildContext context, int n) {
    return Container(
      padding: EdgeInsets.fromLTRB(
          20, 12, 20, 12 + MediaQuery.of(context).viewPadding.bottom),
      decoration: BoxDecoration(
        color: AppColors.bgElev,
        border: Border(top: BorderSide(color: AppColors.white(0.08))),
      ),
      child: PressableWidget(
        onTap: n == 0 ? null : () => widget.onApply(_f),
        child: primaryButton(
          switch (n) {
            0 => 'Ninguna cancha coincide',
            1 => 'Ver 1 cancha',
            _ => 'Ver $n canchas',
          },
          enabled: n > 0,
        ),
      ),
    );
  }
}
