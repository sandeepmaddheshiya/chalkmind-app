import 'package:flutter/material.dart';

import 'geometry.dart';

class TextObject {
  final String id;
  final String text;
  final Offset position;
  final double fontSize;
  final int colorValue;
  final bool isBold;
  final bool isItalic;

  /// Turn about the text's centre, in radians.
  final double rotation;

  const TextObject({
    required this.id,
    required this.text,
    required this.position,
    this.fontSize = 20.0,
    required this.colorValue,
    this.isBold = false,
    this.isItalic = false,
    this.rotation = 0,
  });

  Color get color => Color(colorValue);

  TextStyle get style => TextStyle(
    fontSize: fontSize,
    color: color,
    fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
    fontStyle: isItalic ? FontStyle.italic : FontStyle.normal,
    fontFamily: 'Roboto',
  );

  // Text layout is expensive (~40µs per object). Bounds are immutable for a
  // given TextObject, so cache them per instance.
  static final Expando<Rect> _boundsCache = Expando<Rect>('TextObject.bounds');
  static final Expando<TextPainter> _painterCache = Expando<TextPainter>(
    'TextObject.painter',
  );

  /// Laid-out painter, cached per instance (used for painting and bounds).
  TextPainter get layoutPainter => _painterCache[this] ??= TextPainter(
    text: TextSpan(text: text.isEmpty ? ' ' : text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();

  Rect get bounds =>
      _boundsCache[this] ??= rotatedBounds(unrotatedBounds, rotation);

  /// The text's box before [rotation] is applied.
  Rect get unrotatedBounds => _computeBounds();

  Rect _computeBounds() {
    final textPainter = layoutPainter;

    final padding = 8.0;
    return Rect.fromLTWH(
      position.dx - padding,
      position.dy - padding,
      textPainter.width + (padding * 2),
      textPainter.height + (padding * 2),
    );
  }

  bool hitTest(Offset point) {
    if (rotation == 0) return bounds.contains(point);
    final r = unrotatedBounds;
    return r.contains(rotateAround(point, r.center, -rotation));
  }

  /// Paints the text, turned by [rotation] about its centre.
  void paint(Canvas canvas) {
    if (rotation == 0) {
      layoutPainter.paint(canvas, position);
      return;
    }
    final c = unrotatedBounds.center;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(rotation);
    canvas.translate(-c.dx, -c.dy);
    layoutPainter.paint(canvas, position);
    canvas.restore();
  }

  /// Rotated/scaled/moved copy (font size scales).
  TextObject transformed(SimilarityTransform t) {
    final c = t.apply(unrotatedBounds.center);
    final next = copyWith(
      fontSize: fontSize * t.scale,
      rotation: rotation + t.rotation,
    );
    final p = next.layoutPainter;
    return next.copyWith(position: c - Offset(p.width / 2, p.height / 2));
  }

  TextObject translate(Offset delta) {
    final moved = TextObject(
      id: id,
      text: text,
      position: position + delta,
      fontSize: fontSize,
      colorValue: colorValue,
      isBold: isBold,
      isItalic: isItalic,
      rotation: rotation,
    );
    // Translation doesn't change size: carry the cached layout over.
    final cached = _boundsCache[this];
    if (cached != null) _boundsCache[moved] = cached.shift(delta);
    final painter = _painterCache[this];
    if (painter != null) _painterCache[moved] = painter;
    return moved;
  }

  TextObject copyWith({
    String? id,
    String? text,
    Offset? position,
    double? fontSize,
    int? colorValue,
    bool? isBold,
    bool? isItalic,
    double? rotation,
  }) {
    return TextObject(
      id: id ?? this.id,
      text: text ?? this.text,
      position: position ?? this.position,
      fontSize: fontSize ?? this.fontSize,
      colorValue: colorValue ?? this.colorValue,
      isBold: isBold ?? this.isBold,
      isItalic: isItalic ?? this.isItalic,
      rotation: rotation ?? this.rotation,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'position': {'dx': position.dx, 'dy': position.dy},
    'fontSize': fontSize,
    'colorValue': colorValue,
    'isBold': isBold,
    'isItalic': isItalic,
    if (rotation != 0) 'rotation': rotation,
  };

  factory TextObject.fromJson(Map<String, dynamic> json) {
    final pos = json['position'] as Map<String, dynamic>;
    return TextObject(
      id: json['id'] as String,
      text: json['text'] as String,
      position: Offset(
        (pos['dx'] as num).toDouble(),
        (pos['dy'] as num).toDouble(),
      ),
      fontSize: (json['fontSize'] as num?)?.toDouble() ?? 20.0,
      colorValue: json['colorValue'] as int,
      isBold: json['isBold'] as bool? ?? false,
      isItalic: json['isItalic'] as bool? ?? false,
      rotation: (json['rotation'] as num?)?.toDouble() ?? 0,
    );
  }
}
