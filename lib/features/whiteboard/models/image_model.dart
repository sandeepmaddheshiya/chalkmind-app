import 'package:flutter/material.dart';

import 'geometry.dart';

/// A picture placed on the board (photo of a worksheet, diagram, ...).
///
/// The image file lives in the app's asset store; [path] is relative to it
/// (`img_<id>/image.jpg`). [rect] is the unrotated frame; [rotation] turns it
/// about its centre.
@immutable
class ImageObject {
  final String id;
  final String path;
  final Rect rect;
  final double rotation;

  const ImageObject({
    required this.id,
    required this.path,
    required this.rect,
    this.rotation = 0,
  });

  /// Asset-store folder holding this image's file.
  String get docId => path.split('/').first;

  Rect get bounds => rotatedBounds(rect, rotation);

  bool hitTest(Offset point) =>
      rect.contains(rotateAround(point, rect.center, -rotation));

  List<Offset> get corners => rotatedCorners(rect, rotation);

  ImageObject translate(Offset d) => copyWith(rect: rect.shift(d));

  ImageObject transformed(SimilarityTransform t) {
    final c = t.apply(rect.center);
    return copyWith(
      rect: Rect.fromCenter(
        center: c,
        width: rect.width * t.scale,
        height: rect.height * t.scale,
      ),
      rotation: rotation + t.rotation,
    );
  }

  ImageObject copyWith({
    String? id,
    String? path,
    Rect? rect,
    double? rotation,
  }) => ImageObject(
    id: id ?? this.id,
    path: path ?? this.path,
    rect: rect ?? this.rect,
    rotation: rotation ?? this.rotation,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'rect': [rect.left, rect.top, rect.width, rect.height],
    if (rotation != 0) 'rotation': rotation,
  };

  factory ImageObject.fromJson(Map<String, dynamic> json) {
    final r = (json['rect'] as List).map((e) => (e as num).toDouble()).toList();
    return ImageObject(
      id: json['id'] as String,
      path: json['path'] as String,
      rect: Rect.fromLTWH(r[0], r[1], r[2], r[3]),
      rotation: (json['rotation'] as num?)?.toDouble() ?? 0,
    );
  }
}
