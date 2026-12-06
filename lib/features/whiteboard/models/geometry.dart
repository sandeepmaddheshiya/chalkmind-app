import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/rendering.dart' show Matrix4;

/// Move + uniform scale + rotation about [pivot]: what the selection handles
/// do. Applying it to a point: rotate and scale around [pivot], then shift.
class SimilarityTransform {
  final Offset pivot;
  final double scale;
  final double rotation; // radians, clockwise on screen
  final Offset translation;

  const SimilarityTransform({
    this.pivot = Offset.zero,
    this.scale = 1,
    this.rotation = 0,
    this.translation = Offset.zero,
  });

  static const identity = SimilarityTransform();

  factory SimilarityTransform.move(Offset by) =>
      SimilarityTransform(translation: by);

  bool get isIdentity =>
      scale == 1 && rotation == 0 && translation == Offset.zero;

  Offset apply(Offset p) {
    final d = p - pivot;
    final c = math.cos(rotation), s = math.sin(rotation);
    return pivot +
        Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c) * scale +
        translation;
  }

  Matrix4 get matrix => Matrix4.identity()
    ..translateByDouble(
      pivot.dx + translation.dx,
      pivot.dy + translation.dy,
      0,
      1,
    )
    ..rotateZ(rotation)
    ..scaleByDouble(scale, scale, 1, 1)
    ..translateByDouble(-pivot.dx, -pivot.dy, 0, 1);
}

Offset rotateAround(Offset p, Offset center, double angle) {
  if (angle == 0) return p;
  final d = p - center;
  final c = math.cos(angle), s = math.sin(angle);
  return center + Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c);
}

/// Corners of [r] rotated by [angle] about its centre.
List<Offset> rotatedCorners(Rect r, double angle) => [
  for (final p in [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft])
    rotateAround(p, r.center, angle),
];

/// Axis-aligned box around [r] rotated by [angle] about its centre.
Rect rotatedBounds(Rect r, double angle) {
  if (angle == 0) return r;
  final pts = rotatedCorners(r, angle);
  var minX = pts.first.dx, maxX = minX, minY = pts.first.dy, maxY = minY;
  for (final p in pts) {
    minX = math.min(minX, p.dx);
    maxX = math.max(maxX, p.dx);
    minY = math.min(minY, p.dy);
    maxY = math.max(maxY, p.dy);
  }
  return Rect.fromLTRB(minX, minY, maxX, maxY);
}

/// Even-odd point-in-polygon test.
bool pointInPolygon(Offset p, List<Offset> poly) {
  if (poly.length < 3) return false;
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.dy > p.dy) != (b.dy > p.dy) &&
        p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
      inside = !inside;
    }
  }
  return inside;
}
