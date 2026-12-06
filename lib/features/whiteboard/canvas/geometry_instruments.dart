import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/geometry.dart';

/// Board units per centimetre: the page sheet (1100 wide) is an A4 page.
const double kUnitsPerCm = 1100 / 21.0;

/// Rounds [a] to the nearest 15° when within 3° of it.
double snapAngle(double a) {
  const step = math.pi / 12, near = 3 * math.pi / 180;
  final s = (a / step).roundToDouble() * step;
  return (a - s).abs() <= near ? s : a;
}

/// What part of an instrument a pointer grabbed.
enum InstrumentGrab { moveRuler, rotateRuler, moveProtractor, rotateProtractor }

/// A straight ruler. Pen strokes started along an edge are drawn straight
/// along it.
class RulerTool {
  Offset center;
  double angle;
  static const double length = 15 * kUnitsPerCm + 140; // 15 cm + end margins
  static const double width = 92;
  static const double snapDistance = 40;

  RulerTool({required this.center, this.angle = 0});

  Offset toLocal(Offset p) => rotateAround(p, center, -angle) - center;
  Offset toScene(Offset l) => rotateAround(center + l, center, angle);

  bool contains(Offset p) {
    final l = toLocal(p);
    return l.dx.abs() <= length / 2 && l.dy.abs() <= width / 2;
  }

  Offset get knob => toScene(const Offset(length / 2 - 38, 0));

  /// -1 for the top edge, 1 for the bottom edge, null if [p] is not near
  /// either edge.
  int? edgeNear(Offset p) {
    final l = toLocal(p);
    if (l.dx.abs() > length / 2) return null;
    final dTop = (l.dy + width / 2).abs(), dBottom = (l.dy - width / 2).abs();
    if (dTop <= snapDistance && dTop <= dBottom) return -1;
    if (dBottom <= snapDistance) return 1;
    return null;
  }

  /// [p] moved onto edge [side], [inset] outside it (half the pen width).
  Offset projectOnEdge(Offset p, int side, double inset) {
    final l = toLocal(p);
    final x = l.dx.clamp(-length / 2, length / 2);
    return toScene(Offset(x, side * (width / 2 + inset)));
  }

  /// Angle shown to the user, 0..180°.
  int get degrees {
    var d = (angle * 180 / math.pi) % 180;
    if (d < 0) d += 180;
    return d.round() % 180;
  }
}

/// A 180° protractor; [center] is the middle of its baseline.
class ProtractorTool {
  Offset center;
  double angle;
  static const double radius = 300;

  ProtractorTool({required this.center, this.angle = 0});

  Offset toLocal(Offset p) => rotateAround(p, center, -angle) - center;
  Offset toScene(Offset l) => rotateAround(center + l, center, angle);

  bool contains(Offset p) {
    final l = toLocal(p);
    return l.dy <= 12 && l.distance <= radius;
  }

  Offset get knob => toScene(const Offset(0, -radius * 0.42));
}

/// Paints the ruler and protractor in board coordinates.
class InstrumentsPainter extends CustomPainter {
  final RulerTool? ruler;
  final ProtractorTool? protractor;
  final bool isDark;

  InstrumentsPainter({
    required this.ruler,
    required this.protractor,
    required this.isDark,
    super.repaint,
  });

  Color get _ink => isDark ? Colors.white : const Color(0xFF1F2937);
  Color get _body => isDark
      ? const Color(0xCC1F2937)
      : const Color(0xD9F8FAFC); // translucent so the page shows through

  @override
  void paint(Canvas canvas, Size size) {
    if (protractor != null) _paintProtractor(canvas, protractor!);
    if (ruler != null) _paintRuler(canvas, ruler!);
  }

  void _label(
    Canvas canvas,
    String text,
    Offset at,
    double size, {
    Color? color,
    FontWeight weight = FontWeight.w500,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: size,
          color: color ?? _ink,
          fontWeight: weight,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
  }

  void _knob(Canvas canvas, Offset at) {
    canvas.drawCircle(at, 20, Paint()..color = const Color(0xFF2563EB));
    final p = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(Rect.fromCircle(center: at, radius: 9), -2.4, 4.4, false, p);
    final tip = at + Offset(math.cos(2.0) * 9, math.sin(2.0) * 9);
    canvas.drawLine(tip, tip + const Offset(-5, -1), p);
    canvas.drawLine(tip, tip + const Offset(1, -5), p);
  }

  void _paintRuler(Canvas canvas, RulerTool r) {
    canvas.save();
    canvas.translate(r.center.dx, r.center.dy);
    canvas.rotate(r.angle);
    const w = RulerTool.width, l = RulerTool.length;
    final body = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: l, height: w),
      const Radius.circular(8),
    );
    canvas.drawShadow(Path()..addRRect(body), Colors.black, 4, false);
    canvas.drawRRect(body, Paint()..color = _body);
    canvas.drawRRect(
      body,
      Paint()
        ..color = _ink.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    final tick = Paint()
      ..color = _ink
      ..strokeWidth = 1.2;
    const mm = kUnitsPerCm / 10;
    final x0 = -l / 2 + 50;
    for (var i = 0; i <= 150; i++) {
      final x = x0 + i * mm;
      final len = i % 10 == 0 ? 22.0 : (i % 5 == 0 ? 15.0 : 9.0);
      canvas.drawLine(Offset(x, -w / 2), Offset(x, -w / 2 + len), tick);
      canvas.drawLine(Offset(x, w / 2), Offset(x, w / 2 - len), tick);
      if (i % 10 == 0) {
        _label(canvas, '${i ~/ 10}', Offset(x, -w / 2 + 32), 12);
      }
    }
    _label(canvas, 'cm', Offset(-l / 2 + 24, -w / 2 + 32), 11);
    _label(
      canvas,
      '${r.degrees}°',
      const Offset(0, 14),
      16,
      color: const Color(0xFF2563EB),
      weight: FontWeight.w700,
    );
    canvas.restore();
    _knob(canvas, r.knob);
  }

  void _paintProtractor(Canvas canvas, ProtractorTool p) {
    canvas.save();
    canvas.translate(p.center.dx, p.center.dy);
    canvas.rotate(p.angle);
    const r = ProtractorTool.radius;
    final arc = Path()
      ..moveTo(-r, 0)
      ..arcTo(
        Rect.fromCircle(center: Offset.zero, radius: r),
        math.pi,
        math.pi,
        false,
      )
      ..close();
    canvas.drawShadow(arc, Colors.black, 4, false);
    canvas.drawPath(arc, Paint()..color = _body);
    canvas.drawPath(
      arc,
      Paint()
        ..color = _ink.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    final tick = Paint()
      ..color = _ink
      ..strokeWidth = 1.1;
    for (var d = 0; d <= 180; d++) {
      final a = math.pi + d * math.pi / 180; // 0° on the left, 180° right
      final dir = Offset(math.cos(a), math.sin(a));
      final len = d % 10 == 0 ? 24.0 : (d % 5 == 0 ? 16.0 : 9.0);
      canvas.drawLine(dir * r, dir * (r - len), tick);
      if (d % 10 == 0) {
        // Outer scale counts from the right, inner from the left.
        _label(canvas, '${180 - d}', dir * (r - 38), 12);
        _label(
          canvas,
          '$d',
          dir * (r - 62),
          10,
          color: _ink.withValues(alpha: 0.6),
        );
      }
    }
    // Baseline and centre mark.
    final base = Paint()
      ..color = _ink
      ..strokeWidth = 1.5;
    canvas.drawLine(const Offset(-r, 0), const Offset(r, 0), base);
    canvas.drawLine(const Offset(0, -14), const Offset(0, 0), base);
    canvas.drawCircle(Offset.zero, 4, base);
    canvas.restore();
    _knob(canvas, p.knob);
  }

  @override
  bool shouldRepaint(covariant InstrumentsPainter old) => true;
}
