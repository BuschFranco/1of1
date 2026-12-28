import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../data/badge_style.dart';
import '../data/cosmetics.dart';
import '../data/models.dart';
import '../services/session.dart';
import '../theme/app_theme.dart';
import 'busy_overlay.dart';
import 'clan_badge.dart';
import 'court_lines.dart';
import 'form_style.dart';
import 'pill_bar.dart';
import 'pressable_widget.dart';

/// Abre el editor de la insignia de clan. Devuelve true si se guardó.
///
/// A pantalla completa y no en una hoja: la vista previa tiene que quedar fija
/// mientras se recorren las opciones, y una hoja se cierra sin querer al
/// arrastrar, perdiendo el diseño.
Future<bool> showClanBadgeEditor(
  BuildContext context,
  Profile profile, {
  required int level,
}) async {
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => ClanBadgeEditor(profile: profile, level: level),
    ),
  );
  return saved ?? false;
}

enum _Tab {
  letters('Letras'),
  shape('Forma'),
  background('Fondo'),
  symbol('Símbolo'),
  frame('Marco');

  final String label;
  const _Tab(this.label);
}

class ClanBadgeEditor extends StatefulWidget {
  final Profile profile;
  final int level;
  const ClanBadgeEditor({
    super.key,
    required this.profile,
    required this.level,
  });

  @override
  State<ClanBadgeEditor> createState() => _ClanBadgeEditorState();
}

class _ClanBadgeEditorState extends State<ClanBadgeEditor> {
  late final TextEditingController _ctrl;
  late BadgeLook _look;
  _Tab _tab = _Tab.letters;
  bool _saving = false;

  String? _error;

  /// La insignia guardada: para saber si hay cambios y para volver atrás lo que
  /// todavía no se puede equipar.
  late final BadgeLook _saved;

  /// Pasos anteriores, para deshacer.
  final List<BadgeLook> _history = [];

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    String or(String v, String fallback) =>
        v.trim().isEmpty ? fallback : v.trim();
    _ctrl = TextEditingController(text: p.clan);
    _look = BadgeLook(
      text: p.clan,
      color: or(p.avatarColor, kBgColors.first.hex).toUpperCase(),
      textColor: or(p.clanTextColor, kTextColors.first.hex).toUpperCase(),
      font: or(p.clanFont, kFonts.first.family),
      frame: or(p.avatarFrame, 'none'),
      style: BadgeStyle.parse(p.badgeStyle),
    );
    _saved = _look;
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _set(BadgeLook look) => setState(() {
    // Lo que se escribe es un solo paso, no uno por letra.
    final typing = look.text != _look.text;
    final wasTyping = _history.isNotEmpty && _history.last.text != _look.text;
    if (!(typing && wasTyping)) _history.add(_look);
    _look = look;
    _error = null;
  });

  void _style(BadgeStyle s) => _set(_look.copyWith(style: s));

  void _undo() {
    if (_history.isEmpty) return;
    setState(() {
      _look = _history.removeLast();
      _ctrl.text = _look.text;
      _error = null;
    });
  }

  String _key(BadgeLook l) => [
    l.text,
    l.color,
    l.textColor,
    l.font,
    l.frame,
    l.style.encode(),
  ].join('|');

  bool get _dirty => _key(_look) != _key(_saved);

  /// Lo que se está probando sin tener el nivel. Se ve en la vista previa pero
  /// no se puede equipar. [back] devuelve esa parte a como estaba guardada.
  List<({String name, int level, BadgeLook Function(BadgeLook) back})>
  get _locked {
    final out =
        <({String name, int level, BadgeLook Function(BadgeLook) back})>[];
    void check(
      String name,
      int? needs,
      String now,
      String saved,
      BadgeLook Function(BadgeLook) back,
    ) {
      // Lo que ya estaba equipado no se le saca a nadie.
      if (needs == null || needs <= widget.level || now == saved) return;
      out.add((name: name, level: needs, back: back));
    }

    int? color(List<CosmeticColor> all, String hex) =>
        all.where((c) => c.hex == hex).firstOrNull?.unlockLevel;
    BadgeOption? option(List<BadgeOption> all, String id) =>
        all.where((o) => o.id == id).firstOrNull;

    final a = _look, b = _saved;
    final s = a.style, t = b.style;
    BadgeLook st(BadgeLook l, BadgeStyle Function(BadgeStyle) f) =>
        l.copyWith(style: f(l.style));

    final font = kFonts.where((f) => f.family == a.font).firstOrNull;
    check(
      'Tipografía ${a.font}',
      font?.unlockLevel,
      a.font,
      b.font,
      (l) => l.copyWith(font: b.font),
    );
    check(
      'Color de las letras',
      color(kTextColors, a.textColor),
      a.textColor,
      b.textColor,
      (l) => l.copyWith(textColor: b.textColor),
    );
    check(
      'Color del borde',
      color(kTextColors, s.outline),
      s.outline,
      t.outline,
      (l) => st(l, (x) => x.copyWith(outline: t.outline)),
    );
    final shape = option(kBadgeShapes, s.shape);
    check(
      '${shape?.name}',
      shape?.unlockLevel,
      s.shape,
      t.shape,
      (l) => st(l, (x) => x.copyWith(shape: t.shape)),
    );
    check(
      'Color principal',
      color(kBgColors, a.color),
      a.color,
      b.color,
      (l) => l.copyWith(color: b.color),
    );
    final pattern = option(kBadgePatterns, s.pattern);
    check(
      '${pattern?.name}',
      pattern?.unlockLevel,
      s.pattern,
      t.pattern,
      (l) => st(l, (x) => x.copyWith(pattern: t.pattern)),
    );
    if (s.pattern != 'liso') {
      check(
        'Segundo color',
        color(kBgColors, s.color2),
        s.color2,
        t.color2,
        (l) => st(l, (x) => x.copyWith(color2: t.color2)),
      );
    }
    if (s.symbol.isNotEmpty) {
      final symbol = option(kBadgeSymbols, s.symbol);
      check(
        '${symbol?.name}',
        symbol?.unlockLevel,
        s.symbol,
        t.symbol,
        (l) => st(l, (x) => x.copyWith(symbol: t.symbol)),
      );
      check(
        'Color del símbolo',
        color(kTextColors, s.symbolColor),
        s.symbolColor,
        t.symbolColor,
        (l) => st(l, (x) => x.copyWith(symbolColor: t.symbolColor)),
      );
    }
    final frame = frameById(a.frame);
    check(
      'Marco ${frame.name}',
      frame.unlockLevel,
      a.frame,
      b.frame,
      (l) => l.copyWith(frame: b.frame),
    );
    return out;
  }

  void _removeLocked() {
    var l = _look;
    for (final it in _locked) {
      l = it.back(l);
    }
    _set(l);
  }

  Future<void> _close() async {
    if (_saving) return;
    if (_dirty) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('¿Salir sin guardar?'),
          content: const Text('Vas a perder los cambios de tu insignia.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Seguir editando',
                style: AppText.grotesk(
                  weight: FontWeight.w700,
                  color: AppColors.accent,
                ),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                'Salir',
                style: AppText.grotesk(color: AppColors.white(0.7)),
              ),
            ),
          ],
        ),
      );
      if (leave != true || !mounted) return;
    }
    Navigator.pop(context, false);
  }

  Future<void> _save() async {
    if (_locked.isNotEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await context.read<Session>().setClanBadge(
      clan: _ctrl.text,
      color: _look.color,
      textColor: _look.textColor,
      font: _look.font,
      frame: _look.frame,
      style: _look.style.encode(),
    );
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = err;
      });
    }
  }

  /// Combina al azar lo ya desbloqueado, cuidando que las letras se lean.
  void _surprise() {
    final rnd = math.Random();
    final level = widget.level;
    T any<T>(Iterable<T> from) => from.elementAt(rnd.nextInt(from.length));
    double contrast(String a, String b) {
      final x = clanTextColor(a).computeLuminance() + 0.05;
      final y = clanTextColor(b).computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    final bgs = [
      for (final c in kBgColors)
        if (c.unlockedAt(level)) c.hex,
    ];
    final color = any(bgs);
    final color2 = any(bgs.where((c) => c != color));
    final pattern = any(kBadgePatterns.where((o) => o.unlockedAt(level))).id;
    // Con dos colores detrás, las letras tienen que contrastar con los dos; el
    // borde asegura el resto.
    final light = contrast('FFFFFF', color) >= contrast('000000', color);
    final readable = [
      for (final c in kTextColors)
        if (c.unlockedAt(level) &&
            contrast(c.hex, color) >= 4 &&
            (pattern == 'liso' || contrast(c.hex, color2) >= 3))
          c.hex,
    ];
    final textColor = readable.isEmpty
        ? (light ? 'FFFFFF' : '000000')
        : any(readable);
    final busy = pattern != 'liso' && pattern != 'contorno';
    final darkText = clanTextColor(textColor).computeLuminance() < 0.3;
    _set(
      BadgeLook(
        text: _look.text,
        color: color,
        textColor: textColor,
        font: any(kFonts.where((f) => f.unlockedAt(level))).family,
        frame: any(kFrames.where((f) => f.unlockedAt(level))).id,
        style: BadgeStyle(
          shape: any(kBadgeShapes.where((o) => o.unlockedAt(level))).id,
          pattern: pattern,
          color2: color2,
          symbol: any(kBadgeSymbols.where((o) => o.unlockedAt(level))).id,
          symbolBehind: rnd.nextBool(),
          outline: busy ? (darkText ? 'FFFFFF' : '000000') : '',
        ),
      ),
    );
  }

  /// La insignia como se vería, con un texto de muestra si no hay ninguno.
  BadgeLook get _preview =>
      _look.text.trim().isEmpty ? _look.copyWith(text: 'CLAN') : _look;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Row(
                  children: [
                    _roundButton(Icons.arrow_back, 'Volver', _close),
                    const SizedBox(width: 14),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: displayTitle('Tu insignia', size: 32),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _roundButton(
                      Icons.undo,
                      'Deshacer',
                      _saving || _history.isEmpty ? null : _undo,
                    ),
                    const SizedBox(width: 8),
                    _roundButton(
                      Icons.casino_outlined,
                      'Diseño al azar',
                      _saving ? null : _surprise,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              _stage(),
              const SizedBox(height: 14),
              _tabs(),
              const SizedBox(height: 4),
              Expanded(
                child: SingleChildScrollView(
                  // Cada pestaña empieza arriba.
                  key: ValueKey(_tab),
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: switch (_tab) {
                      _Tab.letters => _letters(),
                      _Tab.shape => _shapes(),
                      _Tab.background => _background(),
                      _Tab.symbol => _symbols(),
                      _Tab.frame => _frames(),
                    },
                  ),
                ),
              ),
              _footer(),
            ],
          ),
        ),
      ),
    );
  }

  /// Las cinco a la vez: con una fila deslizable, la última quedaba escondida.
  Widget _tabs() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.white(0.07),
        borderRadius: BorderRadius.circular(AppShape.rChip),
      ),
      child: Row(children: [for (final t in _Tab.values) _tabItem(t)]),
    ),
  );

  Widget _tabItem(_Tab t) => Expanded(
    child: Semantics(
      button: true,
      selected: _tab == t,
      child: PressableWidget(
        onTap: () {
          FocusScope.of(context).unfocus();
          setState(() => _tab = t);
        },
        child: Container(
          height: 44,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: _tab == t ? AppColors.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(AppShape.rChip),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              t.label,
              maxLines: 1,
              style: AppText.grotesk(
                size: 15,
                weight: FontWeight.w700,
                color: _tab == t ? AppColors.onAccent : AppColors.white(0.8),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// Vista previa fija: grande, y en los tamaños chicos en que la ven los demás.
  Widget _stage() {
    // Con el teclado abierto se achica para dejar lugar al campo de texto.
    final compact = MediaQuery.of(context).viewInsets.bottom > 0;
    Widget small(double size, String label) => Row(
      children: [
        SizedBox(
          width: 66,
          child: Center(
            child: ClanBadge(look: _preview, size: size),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.grotesk(size: 14, color: AppColors.white(0.75)),
          ),
        ),
      ],
    );
    return Container(
      height: compact ? 92 : 172,
      margin: const EdgeInsets.symmetric(horizontal: 20),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.bgElev,
        borderRadius: BorderRadius.circular(AppShape.rCard),
      ),
      child: Stack(
        children: [
          // Media cancha detrás: el círculo queda bajo la insignia.
          Positioned.fill(
            child: OverflowBox(
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              alignment: Alignment.centerLeft,
              child: Transform.translate(
                offset: const Offset(-116, 0),
                child: CustomPaint(
                  size: const Size(418, 224),
                  painter: CourtLinesPainter(color: AppColors.white(0.07)),
                ),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                flex: 5,
                child: Center(
                  child: ClanBadge(look: _preview, size: compact ? 60 : 112),
                ),
              ),
              Expanded(
                flex: 5,
                child: compact
                    ? small(38, 'En pickups')
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          small(52, 'En amigos'),
                          const SizedBox(height: 8),
                          small(38, 'En pickups'),
                        ],
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Guardar, o qué falta para poder equipar lo que se está probando.
  Widget _footer() {
    final locked = _locked;
    final needs = locked.fold<int>(0, (m, it) => it.level > m ? it.level : m);
    final error = _error;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.white(0.1))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (locked.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Estás probando: '
                      '${locked.map((it) => '${it.name} (nivel ${it.level})').join(', ')}.',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.grotesk(
                        size: 14,
                        height: 1.35,
                        color: AppColors.white(0.8),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _removeLocked,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 44),
                    ),
                    child: Text(
                      'Quitar',
                      style: AppText.grotesk(
                        size: 15,
                        weight: FontWeight.w700,
                        color: AppColors.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                error,
                style: AppText.grotesk(size: 14, color: AppColors.resultLoss),
              ),
            ),
          Semantics(
            button: true,
            enabled: locked.isEmpty,
            child: PressableWidget(
              onTap: _saving || locked.isNotEmpty ? null : _save,
              child: primaryButton(
                locked.isEmpty
                    ? 'Equipar insignia'
                    : 'Se desbloquea en el nivel $needs',
                enabled: locked.isEmpty,
                child: locked.isNotEmpty
                    ? Text(
                        'Se desbloquea en el nivel $needs',
                        style: AppText.archivo(
                          size: 15,
                          weight: FontWeight.w800,
                          color: AppColors.white(0.7),
                        ),
                      )
                    : _saving
                    ? const BusySpinner(size: 18, color: AppColors.onAccent)
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _roundButton(IconData icon, String label, VoidCallback? onTap) =>
      Semantics(
        button: true,
        enabled: onTap != null,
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
            child: Icon(
              icon,
              size: 20,
              color: onTap == null ? AppColors.white(0.35) : AppColors.ink,
            ),
          ),
        ),
      );

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      text,
      style: AppText.archivo(size: 16, weight: FontWeight.w800),
    ),
  );

  static const _gap = SizedBox(height: 26);

  // ── Pestañas ───────────────────────────────────────────────────────────

  List<Widget> _letters() => [
    _label('Texto'),
    TextField(
      controller: _ctrl,
      textAlign: TextAlign.center,
      style: AppText.archivo(size: 20, weight: FontWeight.w800),
      cursorColor: AppColors.accent,
      textInputAction: TextInputAction.done,
      textCapitalization: TextCapitalization.characters,
      onChanged: (v) => _set(_look.copyWith(text: v)),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9]')),
        LengthLimitingTextInputFormatter(4),
        TextInputFormatter.withFunction(
          (_, v) => v.copyWith(text: v.text.toUpperCase()),
        ),
      ],
      decoration: InputDecoration(
        hintText: 'CLAN',
        hintStyle: AppText.archivo(
          size: 20,
          weight: FontWeight.w800,
          color: AppColors.white(0.4),
        ),
        filled: true,
        fillColor: AppColors.white(0.08),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppShape.rBtn),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
      ),
    ),
    const SizedBox(height: 8),
    Text(
      'Hasta 4 letras o números. Sin texto no se muestra la insignia.',
      style: AppText.grotesk(size: 14, color: AppColors.white(0.7)),
    ),
    _gap,
    _label('Tipografía'),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [for (final f in kFonts) _fontChip(f)],
    ),
    _gap,
    _label('Color de las letras'),
    _Swatches(
      colors: kTextColors,
      level: widget.level,
      value: _look.textColor,
      onPick: (c) => _set(_look.copyWith(textColor: c.hex)),
    ),
    _gap,
    _label('Borde de las letras'),
    _Swatches(
      colors: kTextColors,
      level: widget.level,
      value: _look.style.outline,
      noneLabel: 'Sin borde',
      onNone: () => _style(_look.style.copyWith(outline: '')),
      onPick: (c) => _style(_look.style.copyWith(outline: c.hex)),
    ),
  ];

  Widget _fontChip(CosmeticFont f) {
    final unlocked = f.unlockedAt(widget.level);
    final selected = _look.font == f.family;
    return Semantics(
      button: true,
      selected: selected,
      label: unlocked ? f.family : '${f.family}, nivel ${f.unlockLevel}',
      child: PressableWidget(
        onTap: () => _set(_look.copyWith(font: f.family)),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.white(0.06),
            borderRadius: BorderRadius.circular(AppShape.rChip),
            border: Border.all(
              color: selected ? AppColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _preview.text,
                style: clanFontStyle(
                  f.family,
                  size: 18,
                  color: unlocked ? AppColors.ink : AppColors.white(0.45),
                ),
              ),
              if (!unlocked) ...[
                const SizedBox(width: 8),
                _LockLabel(f.unlockLevel),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _shapes() => [
    _options(
      kBadgeShapes,
      _look.style.shape,
      (o) => _look.style.copyWith(shape: o.id),
    ),
  ];

  List<Widget> _background() => [
    _label('Color principal'),
    _Swatches(
      colors: kBgColors,
      level: widget.level,
      value: _look.color,
      onPick: (c) => _set(_look.copyWith(color: c.hex)),
    ),
    _gap,
    _label('Dibujo'),
    _options(
      kBadgePatterns,
      _look.style.pattern,
      (o) => _look.style.copyWith(pattern: o.id),
    ),
    // El segundo color no hace nada en un fondo liso.
    if (_look.style.pattern != 'liso') ...[
      _gap,
      _label('Segundo color'),
      _Swatches(
        colors: kBgColors,
        level: widget.level,
        value: _look.style.color2,
        onPick: (c) => _style(_look.style.copyWith(color2: c.hex)),
      ),
    ],
  ];

  List<Widget> _symbols() => [
    _options(
      kBadgeSymbols,
      _look.style.symbol,
      (o) => _look.style.copyWith(symbol: o.id),
    ),
    if (_look.style.symbol.isNotEmpty) ...[
      _gap,
      _label('Posición'),
      Wrap(
        spacing: 8,
        children: [
          Pill(
            label: 'Arriba',
            active: !_look.style.symbolBehind,
            onTap: () => _style(_look.style.copyWith(symbolBehind: false)),
          ),
          Pill(
            label: 'Detrás de las letras',
            active: _look.style.symbolBehind,
            onTap: () => _style(_look.style.copyWith(symbolBehind: true)),
          ),
        ],
      ),
      _gap,
      _label('Color del símbolo'),
      _Swatches(
        colors: kTextColors,
        level: widget.level,
        value: _look.style.symbolColor,
        noneLabel: 'Igual que las letras',
        onNone: () => _style(_look.style.copyWith(symbolColor: '')),
        onPick: (c) => _style(_look.style.copyWith(symbolColor: c.hex)),
      ),
    ],
  ];

  List<Widget> _frames() => [
    _grid([
      for (final f in kFrames)
        _tile(
          name: f.name,
          look: _preview.copyWith(frame: f.id),
          selected: _look.frame == f.id,
          unlockLevel: f.unlockLevel,
          onTap: () => _set(_look.copyWith(frame: f.id)),
        ),
    ]),
  ];

  // ── Piezas ─────────────────────────────────────────────────────────────

  Widget _options(
    List<BadgeOption> options,
    String value,
    BadgeStyle Function(BadgeOption) apply,
  ) => _grid([
    for (final o in options)
      _tile(
        name: o.name,
        // Sin marco: acá se compara la opción, no el conjunto.
        look: _preview.copyWith(style: apply(o), frame: 'none'),
        selected: value == o.id,
        unlockLevel: o.unlockLevel,
        onTap: () => _style(apply(o)),
      ),
  ]);

  Widget _grid(List<Widget> tiles) => LayoutBuilder(
    builder: (context, c) {
      const gap = 8.0;
      final cols = math.max(3, (c.maxWidth / 104).floor());
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final t in tiles) SizedBox(width: w, child: t)],
      );
    },
  );

  /// Una opción, mostrada sobre la insignia del usuario.
  Widget _tile({
    required String name,
    required BadgeLook look,
    required bool selected,
    required int unlockLevel,
    required VoidCallback onTap,
  }) {
    final unlocked = widget.level >= unlockLevel;
    return Semantics(
      button: true,
      selected: selected,
      label: unlocked ? name : '$name, nivel $unlockLevel',
      excludeSemantics: true,
      child: PressableWidget(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? AppColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Column(
            children: [
              SizedBox(
                height: 66,
                child: Center(
                  child: Opacity(
                    opacity: unlocked || selected ? 1 : 0.45,
                    child: ClanBadge(look: look, size: 52),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.grotesk(
                  size: 14,
                  weight: FontWeight.w700,
                  color: unlocked ? AppColors.ink : AppColors.white(0.65),
                ),
              ),
              if (!unlocked) FittedBox(child: _LockLabel(unlockLevel)),
            ],
          ),
        ),
      ),
    );
  }
}

class _LockLabel extends StatelessWidget {
  final int level;
  const _LockLabel(this.level);

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.lock, size: 12, color: AppColors.white(0.65)),
      const SizedBox(width: 3),
      Text(
        'Nivel $level',
        style: AppText.grotesk(size: 13, color: AppColors.white(0.65)),
      ),
    ],
  );
}

/// Muestras de color de 44 px. Los bloqueados llevan candado.
class _Swatches extends StatelessWidget {
  final List<CosmeticColor> colors;
  final int level;
  final String value;
  final ValueChanged<CosmeticColor> onPick;

  /// Primera opción "sin color" (valor vacío), si corresponde.
  final String? noneLabel;
  final VoidCallback? onNone;

  const _Swatches({
    required this.colors,
    required this.level,
    required this.value,
    required this.onPick,
    this.noneLabel,
    this.onNone,
  });

  @override
  Widget build(BuildContext context) {
    final none = noneLabel;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (none != null)
          Pill(label: none, active: value.isEmpty, onTap: onNone ?? () {}),
        for (final c in colors) _swatch(c),
      ],
    );
  }

  Widget _swatch(CosmeticColor c) {
    final unlocked = c.unlockedAt(level);
    final selected = value == c.hex;
    final color = clanTextColor(c.hex);
    final on = color.computeLuminance() > 0.45 ? Colors.black : Colors.white;
    return Semantics(
      button: true,
      selected: selected,
      label: unlocked ? 'Color ${c.hex}' : 'Color, nivel ${c.unlockLevel}',
      child: PressableWidget(
        onTap: () => onPick(c),
        // El aro separado se ve sobre cualquier color, también el blanco.
        child: Container(
          width: 44,
          height: 44,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? AppColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.white(0.2)),
            ),
            child: !unlocked
                ? Icon(Icons.lock, size: 15, color: on.withAlpha(200))
                : selected
                ? Icon(Icons.check, size: 18, color: on)
                : null,
          ),
        ),
      ),
    );
  }
}
