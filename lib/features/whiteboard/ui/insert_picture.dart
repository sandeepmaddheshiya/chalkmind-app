import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../../core/storage/asset_store.dart';
import '../models/image_model.dart';
import '../rendering/background_painter.dart';
import '../state/whiteboard_notifier.dart';

/// Lets the user take a photo or pick one, then places it on the board in
/// the middle of what is visible and selects it (ready to move or resize).
Future<void> insertPicture(
  BuildContext context,
  WidgetRef ref, {
  required Size viewport,
}) async {
  final source = await showModalBottomSheet<ImageSource>(
    context: context,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Insert picture',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Take a photo'),
            subtitle: const Text('Worksheet, textbook page, diagram'),
            onTap: () => Navigator.pop(ctx, ImageSource.camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose from gallery'),
            onTap: () => Navigator.pop(ctx, ImageSource.gallery),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (source == null || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  try {
    final picked = await ImagePicker().pickImage(
      source: source,
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 88,
    );
    if (picked == null) return;
    final image = await _store(picked, ref, viewport);
    ref.read(whiteboardControllerProvider.notifier).insertImage(image);
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text('Could not add the picture: $e')),
    );
  }
}

Future<ImageObject> _store(XFile picked, WidgetRef ref, Size viewport) async {
  final bytes = await picked.readAsBytes();
  // Read the size to keep the picture's shape.
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final w = frame.image.width.toDouble(), h = frame.image.height.toDouble();
  frame.image.dispose();
  codec.dispose();

  final id = const Uuid().v4();
  final docId = 'img_$id';
  final ext = picked.name.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
  final dir = await AssetStore.docDir(docId);
  await File('${dir.path}/image.$ext').writeAsBytes(bytes, flush: true);

  final s = ref.read(whiteboardControllerProvider);
  final rect = placeImage(
    aspect: w / h,
    viewport: viewport,
    zoom: s.zoomScale,
    pan: s.panOffset,
    onPage: !s.isInfiniteCanvas,
  );
  return ImageObject(id: id, path: '$docId/image.$ext', rect: rect);
}

/// Where a new picture goes: centred in view, about 60% of the visible
/// width (at most 700 board units), kept on the page sheet in page mode.
Rect placeImage({
  required double aspect,
  required Size viewport,
  required double zoom,
  required Offset pan,
  required bool onPage,
}) {
  final z = zoom <= 0 ? 1.0 : zoom;
  final center = (viewport.center(Offset.zero) - pan) / z;
  final visibleW = viewport.width / z;
  var w = (visibleW * 0.6).clamp(160.0, 700.0);
  var h = w / (aspect <= 0 ? 1 : aspect);
  final maxH = viewport.height / z * 0.7;
  if (h > maxH) {
    h = maxH;
    w = h * aspect;
  }
  var r = Rect.fromCenter(center: center, width: w, height: h);
  if (onPage) {
    final sheet = BackgroundPainter.defaultPageRect.deflate(20);
    if (r.width > sheet.width) {
      r = Rect.fromCenter(
        center: r.center,
        width: sheet.width,
        height: sheet.width / aspect,
      );
    }
    final dx = r.left < sheet.left
        ? sheet.left - r.left
        : (r.right > sheet.right ? sheet.right - r.right : 0.0);
    final dy = r.top < sheet.top
        ? sheet.top - r.top
        : (r.bottom > sheet.bottom ? sheet.bottom - r.bottom : 0.0);
    r = r.shift(Offset(dx, dy));
  }
  return r;
}
