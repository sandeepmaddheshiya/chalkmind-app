import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../core/storage/asset_store.dart';
import '../models/image_model.dart';

/// Draws board pictures into a canvas (export, AI snapshots). On the live
/// board pictures are widgets instead.
class ImagePainting {
  /// Decodes the pictures' files (missing or broken files are skipped).
  /// Dispose the returned images after use.
  static Future<Map<String, ui.Image>> load(List<ImageObject> images) async {
    final out = <String, ui.Image>{};
    for (final img in images) {
      final path = AssetStore.resolve(img.path);
      if (path == null || out.containsKey(img.path)) continue;
      try {
        final codec = await ui.instantiateImageCodec(
          await File(path).readAsBytes(),
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        out[img.path] = frame.image;
      } catch (_) {
        // Leave it out.
      }
    }
    return out;
  }

  static void paint(
    Canvas canvas,
    List<ImageObject> images,
    Map<String, ui.Image> loaded,
  ) {
    final paint = Paint()..filterQuality = FilterQuality.high;
    for (final img in images) {
      final pic = loaded[img.path];
      if (pic == null) continue;
      final c = img.rect.center;
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(img.rotation);
      canvas.translate(-c.dx, -c.dy);
      canvas.drawImageRect(
        pic,
        Rect.fromLTWH(0, 0, pic.width.toDouble(), pic.height.toDouble()),
        img.rect,
        paint,
      );
      canvas.restore();
    }
  }

  static void dispose(Map<String, ui.Image> loaded) {
    for (final i in loaded.values) {
      i.dispose();
    }
  }
}
