import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';

/// Líneas de una cancha FIBA a escala, en metros (28 × 15). Es el motivo gráfico
/// de la marca, el mismo que usa la web (`web/src/components/CourtLines.astro`).
class CourtLinesPainter extends CustomPainter {
  /// Color de la mitad izquierda (la que se usa siempre).
  final Color color;

  /// Color de la mitad derecha. Se atenúa cuando el partido es en media cancha.
  final Color farColor;

  final double strokeWidth;

  /// Cuánto de la mitad derecha ya tomó [color], desde el medio hacia el aro
  /// (0 a 1). Para animar el paso de media cancha a cancha completa.
  final double farReveal;

  const CourtLinesPainter({
    required this.color,
    Color? farColor,
    this.strokeWidth = 1.5,
    this.farReveal = 0,
  }) : farColor = farColor ?? color;

  static const double courtW = 28;
  static const double courtH = 15;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / courtW;
    Paint pen(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..isAntiAlias = true;

    _half(canvas, s, pen(color));
    // La otra mitad es la misma, espejada. El límite entre lo encendido y lo
    // atenuado avanza con [farReveal].
    final edge = size.width / 2 * (1 + farReveal);
    void far(Color c, double from, double to) {
      if (to <= from) return;
      canvas.save();
      // El margen deja pasar el grosor de las líneas de borde.
      canvas.clipRect(Rect.fromLTRB(
          from, -strokeWidth, to, size.height + strokeWidth));
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
      _half(canvas, s, pen(c));
      canvas.restore();
    }

    if (farReveal > 0) far(color, size.width / 2, edge);
    if (farReveal < 1) far(farColor, edge, size.width + strokeWidth);

    // Medio campo: compartido, va con el color de la mitad en uso.
    final p = pen(color);
    canvas.drawLine(Offset(14 * s, 0), Offset(14 * s, 15 * s), p);
    canvas.drawCircle(Offset(14 * s, 7.5 * s), 1.8 * s, p);
  }

  void _half(Canvas canvas, double s, Paint p) {
    // Contorno hasta el medio.
    canvas.drawPath(
      Path()
        ..moveTo(14 * s, 0)
        ..lineTo(0, 0)
        ..lineTo(0, 15 * s)
        ..lineTo(14 * s, 15 * s),
      p,
    );
    // Zona pintada (4,90 × 5,80) y semicírculo de tiro libre.
    canvas.drawRect(Rect.fromLTWH(0, 5.05 * s, 5.8 * s, 4.9 * s), p);
    canvas.drawArc(
      Rect.fromCircle(center: Offset(5.8 * s, 7.5 * s), radius: 1.8 * s),
      -1.5708,
      3.1416,
      false,
      p,
    );
    // Línea de 3: recta hasta 2,99 m y arco de 6,75.
    canvas.drawPath(
      Path()
        ..moveTo(0, .9 * s)
        ..lineTo(2.99 * s, .9 * s)
        ..arcToPoint(Offset(2.99 * s, 14.1 * s),
            radius: Radius.circular(6.75 * s))
        ..lineTo(0, 14.1 * s),
      p,
    );
    // Tablero y aro.
    canvas.drawLine(Offset(1.2 * s, 6.6 * s), Offset(1.2 * s, 8.4 * s), p);
    canvas.drawCircle(Offset(1.575 * s, 7.5 * s), .23 * s, p);
  }

  @override
  bool shouldRepaint(CourtLinesPainter old) =>
      old.color != color ||
      old.farColor != farColor ||
      old.strokeWidth != strokeWidth ||
      old.farReveal != farReveal;
}

/// Corte en diagonal, la otra marca de la casa. Va SOLO en fotos y bloques de
/// color; los controles (botones, chips) siguen siendo píldoras.
class SlantClipper extends CustomClipper<Path> {
  /// Cuánto sube el borde de abajo hacia la derecha.
  final double bottom;

  /// Cuánto entra el borde derecho hacia abajo.
  final double right;

  /// Redondeo de las dos esquinas izquierdas (la foto pegada al borde de una
  /// tarjeta redondeada).
  final double leftRadius;

  const SlantClipper({this.bottom = 0, this.right = 0, this.leftRadius = 0});

  static SlantClipper lerp(SlantClipper a, SlantClipper b, double t) =>
      SlantClipper(
        bottom: lerpDouble(a.bottom, b.bottom, t)!,
        right: lerpDouble(a.right, b.right, t)!,
        leftRadius: lerpDouble(a.leftRadius, b.leftRadius, t)!,
      );

  @override
  Path getClip(Size size) {
    final r = leftRadius;
    final low = Offset(size.width - right, size.height - bottom);
    final corner = Offset(0, size.height);
    final path = Path()
      ..moveTo(r, 0)
      ..lineTo(size.width, 0)
      ..lineTo(low.dx, low.dy);
    if (r <= 0) return path..lineTo(corner.dx, corner.dy)..close();
    // Llega a la esquina por el borde inclinado y la redondea (peso de un
    // cuarto de círculo, así calza justo con la esquina de la tarjeta).
    final start = corner + (low - corner) / (low - corner).distance * r;
    return path
      ..lineTo(start.dx, start.dy)
      ..conicTo(corner.dx, corner.dy, 0, size.height - r, .7071)
      ..lineTo(0, r)
      ..conicTo(0, 0, r, 0, .7071)
      ..close();
  }

  @override
  bool shouldReclip(SlantClipper old) =>
      old.bottom != bottom ||
      old.right != right ||
      old.leftRadius != leftRadius;
}
