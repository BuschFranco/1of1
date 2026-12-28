import 'package:flutter/material.dart';

/// Diseño de la insignia de clan más allá del texto, los colores, la tipografía
/// y el marco: forma, dibujo del fondo, símbolo y borde de las letras.
///
/// Viaja en UN solo campo del perfil (`badgeStyle`) como `clave=valor;…`, solo
/// con lo que no es el valor por defecto. Así sumar una opción no pide otra
/// columna, y una versión vieja de la app que no la conozca la ignora.
class BadgeStyle {
  final String shape;
  final String pattern;

  /// Segundo color del fondo (hex sin '#'). Solo se usa si hay dibujo.
  final String color2;
  final String symbol;

  /// true = grande detrás de las letras; false = arriba de ellas.
  final bool symbolBehind;

  /// Vacío = el mismo de las letras.
  final String symbolColor;

  /// Borde de las letras. Vacío = sin borde.
  final String outline;

  const BadgeStyle({
    this.shape = 'cuadrado',
    this.pattern = 'liso',
    this.color2 = 'FFFFFF',
    this.symbol = '',
    this.symbolBehind = false,
    this.symbolColor = '',
    this.outline = '',
  });

  static final _hex = RegExp(r'^[0-9A-F]{6}$');

  factory BadgeStyle.parse(String raw) {
    final m = <String, String>{};
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i > 0) m[part.substring(0, i)] = part.substring(i + 1);
    }
    String hex(String key, String fallback) {
      final v = (m[key] ?? '').toUpperCase();
      return _hex.hasMatch(v) ? v : fallback;
    }

    // Un id desconocido (de una versión más nueva) cae al valor por defecto.
    String id(String key, List<BadgeOption> options) =>
        options.any((o) => o.id == m[key]) ? m[key]! : options.first.id;

    return BadgeStyle(
      shape: id('forma', kBadgeShapes),
      pattern: id('fondo', kBadgePatterns),
      color2: hex('color2', 'FFFFFF'),
      symbol: id('simbolo', kBadgeSymbols),
      symbolBehind: m['detras'] == '1',
      symbolColor: hex('colorSimbolo', ''),
      outline: hex('borde', ''),
    );
  }

  String encode() => [
    if (shape != kBadgeShapes.first.id) 'forma=$shape',
    if (pattern != kBadgePatterns.first.id) ...[
      'fondo=$pattern',
      'color2=$color2',
    ],
    if (symbol.isNotEmpty) ...[
      'simbolo=$symbol',
      if (symbolBehind) 'detras=1',
      if (symbolColor.isNotEmpty) 'colorSimbolo=$symbolColor',
    ],
    if (outline.isNotEmpty) 'borde=$outline',
  ].join(';');

  BadgeStyle copyWith({
    String? shape,
    String? pattern,
    String? color2,
    String? symbol,
    bool? symbolBehind,
    String? symbolColor,
    String? outline,
  }) => BadgeStyle(
    shape: shape ?? this.shape,
    pattern: pattern ?? this.pattern,
    color2: color2 ?? this.color2,
    symbol: symbol ?? this.symbol,
    symbolBehind: symbolBehind ?? this.symbolBehind,
    symbolColor: symbolColor ?? this.symbolColor,
    outline: outline ?? this.outline,
  );
}

/// Una opción del editor, con el nivel que la desbloquea.
class BadgeOption {
  final String id;
  final String name;
  final int unlockLevel;

  /// Solo en los símbolos. La corona no tiene ícono: se dibuja.
  final IconData? icon;
  const BadgeOption(this.id, this.name, [this.unlockLevel = 1, this.icon]);
  bool unlockedAt(int level) => level >= unlockLevel;
}

// Los ids se guardan en el perfil: no renombrarlos. El primero es el default.

const List<BadgeOption> kBadgeShapes = [
  BadgeOption('cuadrado', 'Cuadrado'),
  BadgeOption('circulo', 'Círculo'),
  BadgeOption('escudo', 'Escudo'),
  BadgeOption('hexagono', 'Hexágono', 3),
  BadgeOption('banderin', 'Banderín', 6),
  BadgeOption('camiseta', 'Camiseta', 10),
  BadgeOption('octagono', 'Octágono', 14),
  BadgeOption('rombo', 'Rombo', 19),
];

const List<BadgeOption> kBadgePatterns = [
  BadgeOption('liso', 'Liso'),
  BadgeOption('degrade', 'Degradé'),
  BadgeOption('mitades', 'Mitades'),
  BadgeOption('contorno', 'Contorno', 2),
  BadgeOption('diagonal', 'Diagonal', 4),
  BadgeOption('rayas', 'Rayas', 6),
  BadgeOption('franja', 'Franja', 8),
  BadgeOption('cancha', 'Cancha', 11),
  BadgeOption('puntos', 'Puntos', 15),
  BadgeOption('cuadros', 'Cuadros', 21),
];

const List<BadgeOption> kBadgeSymbols = [
  BadgeOption('', 'Ninguno'),
  BadgeOption('pelota', 'Pelota', 1, Icons.sports_basketball),
  BadgeOption('estrella', 'Estrella', 1, Icons.star_rounded),
  BadgeOption('rayo', 'Rayo', 1, Icons.bolt),
  BadgeOption('fuego', 'Fuego', 3, Icons.local_fire_department),
  BadgeOption('huella', 'Huella', 5, Icons.pets),
  BadgeOption('montana', 'Montaña', 7, Icons.terrain),
  BadgeOption('corona', 'Corona', 9),
  BadgeOption('trofeo', 'Trofeo', 12, Icons.emoji_events),
  BadgeOption('ancla', 'Ancla', 14, Icons.anchor),
  BadgeOption('torre', 'Torre', 17, Icons.castle),
  BadgeOption('cohete', 'Cohete', 20, Icons.rocket_launch),
  BadgeOption('diamante', 'Diamante', 24, Icons.diamond),
  BadgeOption('infinito', 'Infinito', 30, Icons.all_inclusive),
];
