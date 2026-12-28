import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../data/badge_style.dart';
import '../data/cosmetics.dart';
import '../data/models.dart';
import '../theme/app_theme.dart';
import 'court_lines.dart';

/// Todo lo que define cómo se ve una insignia.
class BadgeLook {
  final String text;
  final String color;
  final String textColor;
  final String font;
  final String frame;
  final BadgeStyle style;

  const BadgeLook({
    required this.text,
    this.color = '',
    this.textColor = '',
    this.font = '',
    this.frame = '',
    this.style = const BadgeStyle(),
  });

  BadgeLook copyWith({
    String? text,
    String? color,
    String? textColor,
    String? font,
    String? frame,
    BadgeStyle? style,
  }) => BadgeLook(
    text: text ?? this.text,
    color: color ?? this.color,
    textColor: textColor ?? this.textColor,
    font: font ?? this.font,
    frame: frame ?? this.frame,
    style: style ?? this.style,
  );
}

/// Imagen de un jugador: insignia de clan, si no su foto, si no su inicial.
/// Es la única que se usa en toda la app (perfil, amigos, pickups, canchas),
/// así la insignia se ve igual en todos lados.
class PlayerBadge extends StatelessWidget {
  final Profile? profile;

  /// Si no hay perfil o no tiene nombre.
  final String initial;
  final double size;

  /// Apagada: el jugador del pickup que todavía no confirmó.
  final bool grey;

  const PlayerBadge({
    super.key,
    required this.profile,
    this.initial = '?',
    this.size = 44,
    this.grey = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = profile;
    final clan = (p?.clan ?? '').trim().toUpperCase();
    final name = p?.name ?? '';
    final look = BadgeLook(
      text: clan.isNotEmpty
          ? clan
          : (name.isNotEmpty ? name[0].toUpperCase() : initial),
      color: p?.avatarColor ?? '',
      textColor: p?.clanTextColor ?? '',
      font: p?.clanFont ?? '',
      frame: p?.avatarFrame ?? '',
      // Sin insignia no hay diseño: la foto o la inicial van en el cuadrado.
      style: clan.isEmpty
          ? const BadgeStyle()
          : BadgeStyle.parse(p?.badgeStyle ?? ''),
    );
    return ClanBadge(
      look: look,
      size: size,
      grey: grey,
      photo: clan.isEmpty && !grey ? p?.avatar ?? '' : '',
    );
  }
}

/// Dibuja una insignia.
class ClanBadge extends StatelessWidget {
  final BadgeLook look;
  final double size;
  final bool grey;

  /// URL de la foto: tapa el fondo y las letras.
  final String photo;

  const ClanBadge({
    super.key,
    required this.look,
    required this.size,
    this.grey = false,
    this.photo = '',
  });

  @override
  Widget build(BuildContext context) {
    final style = look.style;
    final shape = BadgeShapeBorder(style.shape);
    final frame = frameById(look.frame);
    final inner = SizedBox(
      width: size,
      height: size,
      child: ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: CustomPaint(
          painter: _BackgroundPainter(
            shape: style.shape,
            pattern: grey ? 'liso' : style.pattern,
            color: grey ? AppColors.white(0.1) : clanColor(look.color),
            color2: clanTextColor(style.color2),
          ),
          child: photo.isNotEmpty
              ? Image.network(
                  photo,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  // Sin red queda el color de fondo con la inicial.
                  errorBuilder: (_, _, _) => _content(),
                )
              : _content(),
        ),
      ),
    );
    if (frame.isNone) return inner;
    return Padding(
      padding: const EdgeInsets.all(4),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: frame.ring,
          ),
          shadows: [
            BoxShadow(color: frame.glow.withAlpha(140), blurRadius: 16),
          ],
        ),
        child: Padding(padding: const EdgeInsets.all(3), child: inner),
      ),
    );
  }

  Widget _content() {
    final style = look.style;
    final fg = grey ? AppColors.white(0.3) : clanTextColor(look.textColor);
    final symbolColor = grey
        ? fg
        : (style.symbolColor.isEmpty ? fg : clanTextColor(style.symbolColor));
    final hasSymbol = style.symbol.isNotEmpty;
    final stacked = hasSymbol && !style.symbolBehind;
    var area = _textArea(style.shape);
    if (stacked) {
      // Dos pisos: se usa un poco más de alto que para las letras solas.
      area = Rect.fromLTRB(
        area.left,
        math.max(0.08, area.top - 0.12),
        area.right,
        math.min(0.92, area.bottom + 0.06),
      );
    }
    final text = _BadgeText(
      look.text,
      style: clanFontStyle(
        look.font,
        size: size * (stacked ? 0.29 : 0.36),
        color: fg,
      ),
      outline: grey || style.outline.isEmpty
          ? null
          : clanTextColor(style.outline),
    );
    return Stack(
      children: [
        if (hasSymbol && style.symbolBehind)
          Positioned.fromRect(
            rect: Rect.fromCenter(
              center: Offset(size / 2, area.center.dy * size),
              width: size * 0.74,
              height: size * 0.74,
            ),
            child: Opacity(
              opacity: 0.38,
              child: BadgeSymbol(
                style.symbol,
                size: size * 0.74,
                color: symbolColor,
              ),
            ),
          ),
        Positioned.fromRect(
          rect: Rect.fromLTRB(
            area.left * size,
            area.top * size,
            area.right * size,
            area.bottom * size,
          ),
          child: stacked
              ? Column(
                  children: [
                    Expanded(
                      flex: 11,
                      child: FittedBox(
                        child: BadgeSymbol(
                          style.symbol,
                          size: 40,
                          color: symbolColor,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 10,
                      child: FittedBox(fit: BoxFit.scaleDown, child: text),
                    ),
                  ],
                )
              : FittedBox(fit: BoxFit.scaleDown, child: text),
        ),
      ],
    );
  }

  /// Zona donde entran las letras según la forma (fracciones del lado).
  static Rect _textArea(String shape) => switch (shape) {
    'circulo' => const Rect.fromLTRB(0.12, 0.2, 0.88, 0.8),
    'escudo' => const Rect.fromLTRB(0.12, 0.16, 0.88, 0.7),
    'hexagono' => const Rect.fromLTRB(0.12, 0.24, 0.88, 0.76),
    'octagono' => const Rect.fromLTRB(0.09, 0.2, 0.91, 0.8),
    'banderin' => const Rect.fromLTRB(0.15, 0.14, 0.85, 0.74),
    'camiseta' => const Rect.fromLTRB(0.16, 0.38, 0.84, 0.92),
    'rombo' => const Rect.fromLTRB(0.2, 0.3, 0.8, 0.7),
    _ => const Rect.fromLTRB(0.08, 0.12, 0.92, 0.88),
  };
}

/// Letras con borde opcional (el trazo va detrás del relleno).
class _BadgeText extends StatelessWidget {
  final String text;
  final TextStyle style;
  final Color? outline;
  const _BadgeText(this.text, {required this.style, this.outline});

  @override
  Widget build(BuildContext context) {
    // La insignia es un dibujo: no crece con el tamaño de letra del celu.
    final fill = Text(
      text,
      maxLines: 1,
      style: style,
      textScaler: TextScaler.noScaling,
    );
    final o = outline;
    if (o == null) return fill;
    final w = (style.fontSize ?? 14) * 0.2;
    return Stack(
      alignment: Alignment.center,
      children: [
        ExcludeSemantics(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: w / 2),
            child: Text(
              text,
              maxLines: 1,
              textScaler: TextScaler.noScaling,
              style: style.copyWith(
                foreground: Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeJoin = StrokeJoin.round
                  ..strokeWidth = w
                  ..color = o,
              ),
            ),
          ),
        ),
        fill,
      ],
    );
  }
}

/// Un símbolo de `kBadgeSymbols`.
class BadgeSymbol extends StatelessWidget {
  final String id;
  final double size;
  final Color color;
  const BadgeSymbol(
    this.id, {
    super.key,
    required this.size,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    if (id == 'corona') {
      return CustomPaint(
        size: Size.square(size),
        painter: _CrownPainter(color),
      );
    }
    for (final s in kBadgeSymbols) {
      if (s.id == id && s.icon != null) {
        return Icon(s.icon, size: size, color: color);
      }
    }
    return SizedBox.square(dimension: size);
  }
}

class _CrownPainter extends CustomPainter {
  final Color color;
  const _CrownPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final p = Paint()..color = color;
    canvas.drawPath(
      Path()
        ..moveTo(0.2 * s, 0.7 * s)
        ..lineTo(0.1 * s, 0.3 * s)
        ..lineTo(0.32 * s, 0.47 * s)
        ..lineTo(0.5 * s, 0.18 * s)
        ..lineTo(0.68 * s, 0.47 * s)
        ..lineTo(0.9 * s, 0.3 * s)
        ..lineTo(0.8 * s, 0.7 * s)
        ..close(),
      p,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(0.2 * s, 0.75 * s, 0.8 * s, 0.84 * s),
        Radius.circular(0.03 * s),
      ),
      p,
    );
  }

  @override
  bool shouldRepaint(_CrownPainter old) => old.color != color;
}

/// Contorno de cada forma. Lo comparten el recorte de la insignia y su marco.
class BadgeShapeBorder extends ShapeBorder {
  final String shape;
  const BadgeShapeBorder(this.shape);

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  ShapeBorder scale(double t) => this;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final w = rect.width;
    final h = rect.height;
    Offset at(double x, double y) =>
        Offset(rect.left + x * w, rect.top + y * h);

    switch (shape) {
      case 'circulo':
        return Path()..addOval(rect);
      case 'hexagono':
        return _polygon([
          at(0.5, 0), at(0.95, 0.25), at(0.95, 0.75), //
          at(0.5, 1), at(0.05, 0.75), at(0.05, 0.25),
        ], w * 0.08);
      case 'octagono':
        return _polygon([
          at(0.29, 0), at(0.71, 0), at(1, 0.29), at(1, 0.71), //
          at(0.71, 1), at(0.29, 1), at(0, 0.71), at(0, 0.29),
        ], w * 0.05);
      case 'rombo':
        return _polygon([
          at(0.5, 0),
          at(1, 0.5),
          at(0.5, 1),
          at(0, 0.5),
        ], w * 0.12);
      case 'banderin':
        return _polygon([
          at(0.07, 0), at(0.93, 0), at(0.93, 1), //
          at(0.5, 0.8), at(0.07, 1),
        ], w * 0.05);
      case 'escudo':
        final a = at(0.06, 0.14), b = at(0.94, 0.14);
        final tip = at(0.5, 1);
        return Path()
          ..moveTo(a.dx, a.dy)
          ..quadraticBezierTo(
            at(0.3, 0.13).dx,
            at(0, 0.12).dy,
            at(0.5, 0).dx,
            at(0, 0).dy,
          )
          ..quadraticBezierTo(at(0.7, 0).dx, at(0, 0.12).dy, b.dx, b.dy)
          ..lineTo(b.dx, at(0, 0.52).dy)
          ..cubicTo(
            b.dx,
            at(0, 0.78).dy,
            at(0.72, 0).dx,
            at(0, 0.91).dy,
            tip.dx,
            tip.dy,
          )
          ..cubicTo(
            at(0.28, 0).dx,
            at(0, 0.91).dy,
            a.dx,
            at(0, 0.78).dy,
            a.dx,
            at(0, 0.52).dy,
          )
          ..close();
      case 'camiseta':
        Offset p(double x, double y) => at(x, y);
        void curve(Path path, Offset c, Offset to) =>
            path.quadraticBezierTo(c.dx, c.dy, to.dx, to.dy);
        final path = Path()..moveTo(p(0.2, 0).dx, p(0, 0).dy);
        path.lineTo(p(0.34, 0).dx, p(0, 0).dy);
        // Escote, sisa derecha, ruedo, sisa izquierda.
        curve(path, p(0.36, 0.26), p(0.5, 0.26));
        curve(path, p(0.64, 0.26), p(0.66, 0));
        path.lineTo(p(0.8, 0).dx, p(0, 0).dy);
        curve(path, p(0.78, 0.3), p(0.95, 0.38));
        path.lineTo(p(0.95, 0).dx, p(0, 0.94).dy);
        curve(path, p(0.95, 1), p(0.89, 1));
        path.lineTo(p(0.11, 0).dx, p(0, 1).dy);
        curve(path, p(0.05, 1), p(0.05, 0.94));
        path.lineTo(p(0.05, 0).dx, p(0, 0.38).dy);
        curve(path, p(0.22, 0.3), p(0.2, 0));
        return path..close();
      default:
        return Path()
          ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(w * 0.27)));
    }
  }

  /// Polígono con las puntas apenas redondeadas.
  static Path _polygon(List<Offset> pts, double r) {
    final path = Path();
    for (var i = 0; i < pts.length; i++) {
      final prev = pts[(i - 1 + pts.length) % pts.length];
      final cur = pts[i];
      final next = pts[(i + 1) % pts.length];
      Offset toward(Offset o) => cur + (o - cur) / (o - cur).distance * r;
      final from = toward(prev), to = toward(next);
      i == 0 ? path.moveTo(from.dx, from.dy) : path.lineTo(from.dx, from.dy);
      path.quadraticBezierTo(cur.dx, cur.dy, to.dx, to.dy);
    }
    return path..close();
  }

  @override
  bool operator ==(Object other) =>
      other is BadgeShapeBorder && other.shape == shape;

  @override
  int get hashCode => shape.hashCode;
}

class _BackgroundPainter extends CustomPainter {
  final String shape;
  final String pattern;
  final Color color;
  final Color color2;
  const _BackgroundPainter({
    required this.shape,
    required this.pattern,
    required this.color,
    required this.color2,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final w = size.width;
    final h = size.height;
    canvas.drawRect(rect, Paint()..color = color);
    final p = Paint()..color = color2;
    final outline = BadgeShapeBorder(shape).getOuterPath(rect);
    Path poly(List<Offset> pts) => Path()..addPolygon(pts, true);

    switch (pattern) {
      case 'degrade':
        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [color, color2],
            ).createShader(rect),
        );
      case 'mitades':
        canvas.drawRect(Rect.fromLTRB(w / 2, 0, w, h), p);
      case 'diagonal':
        canvas.drawPath(poly([Offset(w, 0), Offset(w, h), Offset(0, h)]), p);
      case 'franja':
        canvas.drawPath(
          poly([
            Offset(0, h * 0.72),
            Offset(w * 0.72, 0),
            Offset(w * 1.12, 0),
            Offset(0, h * 1.12),
          ]),
          p,
        );
      case 'rayas':
        for (var i = 1; i < 7; i += 2) {
          canvas.drawRect(Rect.fromLTWH(w * i / 7, 0, w / 7, h), p);
        }
      case 'puntos':
        for (var y = 0; y < 6; y++) {
          for (var x = 0; x < 6; x++) {
            canvas.drawCircle(
              Offset(
                w * (x + (y.isEven ? 0.25 : 0.75)) / 5.5,
                h * (y + 0.5) / 6,
              ),
              w * 0.035,
              p,
            );
          }
        }
      case 'cuadros':
        for (var y = 0; y < 4; y++) {
          for (var x = 0; x < 4; x++) {
            if ((x + y).isOdd) {
              canvas.drawRect(
                Rect.fromLTWH(w * x / 4, h * y / 4, w / 4, h / 4),
                p,
              );
            }
          }
        }
      case 'cancha':
        // Media cancha vista desde arriba, con el aro abajo.
        canvas.save();
        canvas.translate(0, h);
        canvas.rotate(-math.pi / 2);
        CourtLinesPainter(
          color: color2,
          strokeWidth: math.max(1, w * 0.022),
        ).paint(
          canvas,
          Size(w * CourtLinesPainter.courtW / CourtLinesPainter.courtH, w),
        );
        canvas.restore();
      case 'contorno':
        canvas.drawPath(
          outline,
          Paint()
            ..color = color2
            ..style = PaintingStyle.stroke
            // La mitad de afuera la corta el recorte de la insignia.
            ..strokeWidth = w * 0.13,
        );
    }
    // Filo tenue: sin esto un fondo oscuro se pierde contra la pantalla.
    canvas.drawPath(
      outline,
      Paint()
        ..color = AppColors.white(0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_BackgroundPainter old) =>
      old.shape != shape ||
      old.pattern != pattern ||
      old.color != color ||
      old.color2 != color2;
}
