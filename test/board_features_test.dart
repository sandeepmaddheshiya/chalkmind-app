// Resize / rotate / recolour, pictures, lasso, ruler, page reorder and
// classroom mode.
import 'dart:math' as math;

import 'package:boardflow/features/whiteboard/canvas/geometry_instruments.dart';
import 'package:boardflow/features/whiteboard/canvas/whiteboard_canvas.dart';
import 'package:boardflow/features/whiteboard/models/geometry.dart';
import 'package:boardflow/features/whiteboard/models/image_model.dart';
import 'package:boardflow/features/whiteboard/models/page_model.dart';
import 'package:boardflow/features/whiteboard/models/project_model.dart';
import 'package:boardflow/features/whiteboard/models/shape_model.dart';
import 'package:boardflow/features/whiteboard/models/stroke_model.dart';
import 'package:boardflow/features/whiteboard/models/stroke_point.dart';
import 'package:boardflow/features/whiteboard/models/text_model.dart';
import 'package:boardflow/features/whiteboard/models/tool_type.dart';
import 'package:boardflow/features/whiteboard/state/whiteboard_notifier.dart';
import 'package:boardflow/features/whiteboard/ui/insert_picture.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'whiteboard_interaction_test.dart' show pumpBoard, drag, lineAcross;

Stroke line(String id, Offset a, Offset b, {double width = 4}) => Stroke(
  id: id,
  points: [
    for (var i = 0; i <= 10; i++)
      () {
        final p = Offset.lerp(a, b, i / 10)!;
        return StrokePoint(x: p.dx, y: p.dy, timestamp: i);
      }(),
  ],
  colorValue: 0xFF111827,
  width: width,
  toolType: ToolType.pen,
);

void expectOffset(Offset a, Offset b, [double tol = 0.01]) {
  expect((a - b).distance, lessThan(tol), reason: '$a vs $b');
}

void main() {
  group('transforms', () {
    test('a stroke rotates and scales about the pivot; width scales', () {
      final s = line('s', const Offset(100, 0), const Offset(200, 0));
      final t = const SimilarityTransform(
        pivot: Offset.zero,
        rotation: math.pi / 2,
        scale: 2,
      );
      final r = s.transformed(t);
      expectOffset(r.points.first.offset, const Offset(0, 200));
      expectOffset(r.points.last.offset, const Offset(0, 400));
      expect(r.width, 8);
    });

    test('a rotated rectangle keeps its box, grows its bounds, hit-tests '
        'along its turned edge', () {
      const rect = ShapeObject(
        id: 'r',
        shapeType: ShapeType.rectangle,
        start: Offset(0, 0),
        end: Offset(200, 100),
        strokeColorValue: 0xFF000000,
        strokeWidth: 2,
      );
      final turned = rect.transformed(
        const SimilarityTransform(
          pivot: Offset(100, 50),
          rotation: math.pi / 2,
        ),
      );
      expect(turned.rotation, closeTo(math.pi / 2, 1e-9));
      expect(turned.box, rect.box, reason: 'turned about its own centre');
      expect(turned.bounds.height, greaterThan(190));
      // The left edge (x=0) now runs along the bottom: y = 150.
      expect(turned.hitTest(const Offset(100, 150)), isTrue);
      expect(turned.hitTest(const Offset(0, 50)), isFalse);
      expect(
        ShapeObject.fromJson(turned.toJson()).rotation,
        closeTo(math.pi / 2, 1e-9),
      );
    });

    test('text scales its font and keeps its centre', () {
      const t = TextObject(
        id: 't',
        text: 'Hello',
        position: Offset(100, 100),
        fontSize: 20,
        colorValue: 0xFF000000,
      );
      final c = t.unrotatedBounds.center;
      final big = t.transformed(SimilarityTransform(pivot: c, scale: 2));
      expect(big.fontSize, 40);
      expectOffset(big.unrotatedBounds.center, c, 1.5);
      final turned = t.transformed(
        SimilarityTransform(pivot: c, rotation: math.pi / 2),
      );
      expect(turned.bounds.height, greaterThan(t.bounds.height));
      expect(TextObject.fromJson(turned.toJson()).rotation, turned.rotation);
    });

    test('pictures round-trip through JSON and hit-test when turned', () {
      const img = ImageObject(
        id: 'i',
        path: 'img_x/image.jpg',
        rect: Rect.fromLTWH(0, 0, 400, 100),
        rotation: math.pi / 2,
      );
      final back = ImageObject.fromJson(img.toJson());
      expect(back.rect, img.rect);
      expect(back.rotation, img.rotation);
      expect(back.docId, 'img_x');
      expect(img.hitTest(const Offset(200, 200)), isTrue); // turned upright
      expect(img.hitTest(const Offset(20, 50)), isFalse);
      final page = PageModel(id: 'p', pageNumber: 1, images: [img]);
      expect(PageModel.fromJson(page.toJson()).images.single.path, img.path);
      expect(page.isEmpty, isFalse);
    });
  });

  group('notifier', () {
    late ProviderContainer c;
    late WhiteboardNotifier n;
    setUp(() {
      c = ProviderContainer();
      n = c.read(whiteboardControllerProvider.notifier);
      n.loadProject(ProjectModel.createEmpty());
    });
    tearDown(() => c.dispose());
    PageModel page() =>
        c.read(whiteboardControllerProvider).project.currentPage;

    test('resize, rotate and recolour are single undo steps', () {
      n.addStroke(line('a', const Offset(100, 100), const Offset(300, 100)));
      n.setSelectedObjects({'a'});
      final before = page().strokes.single.bounds;

      n.transformSelected(SimilarityTransform(pivot: before.topLeft, scale: 2));
      expect(page().strokes.single.bounds.width, closeTo(before.width * 2, 1));
      n.undo();
      expect(page().strokes.single.bounds, before);

      n.rotateSelected(math.pi / 2);
      final r = page().strokes.single.bounds;
      expect(r.height, greaterThan(r.width), reason: 'now vertical');
      n.undo();

      n.recolorSelected(0xFFB91C1C);
      expect(page().strokes.single.colorValue, 0xFFB91C1C);
      expect(page().strokes.single.id, 'a', reason: 'same element, in place');
      n.undo();
      expect(page().strokes.single.colorValue, 0xFF111827);
    });

    test('pictures can be inserted, copied, deleted and restored', () {
      const img = ImageObject(
        id: 'i',
        path: 'img_i/image.jpg',
        rect: Rect.fromLTWH(100, 100, 300, 200),
      );
      n.insertImage(img);
      expect(page().images.single.id, 'i');
      expect(c.read(whiteboardControllerProvider).selectedObjectIds, {'i'});

      n.duplicateSelected();
      expect(page().images, hasLength(2));
      n.undo();

      n.setSelectedObjects({'i'});
      n.deleteSelected();
      expect(page().images, isEmpty);
      n.undo();
      expect(page().images.single.id, 'i');

      n.clearCurrentPage();
      expect(page().images, isEmpty);
      n.undo();
      expect(page().images, hasLength(1));
    });

    test('pages can be reordered; the open page stays open', () {
      n.addNewPage();
      n.addNewPage(); // pages: 0,1,2 — page 2 open
      final ids = [
        for (final p in c.read(whiteboardControllerProvider).project.pages)
          p.id,
      ];
      n.movePage(2, 0);
      final project = c.read(whiteboardControllerProvider).project;
      expect([for (final p in project.pages) p.id], [ids[2], ids[0], ids[1]]);
      expect(project.currentPage.id, ids[2]);
      expect([for (final p in project.pages) p.pageNumber], [1, 2, 3]);
    });
  });

  group('ruler', () {
    test('points near an edge snap onto it; elsewhere they do not', () {
      final r = RulerTool(center: const Offset(500, 500));
      final top = 500 - RulerTool.width / 2;
      expect(r.edgeNear(Offset(450, top - 10)), -1);
      expect(r.edgeNear(Offset(450, top - 200)), isNull);
      final p = r.projectOnEdge(Offset(450, top - 25), -1, 2);
      expect(p.dy, closeTo(top - 2, 1e-6));
      expect(p.dx, closeTo(450, 1e-6));
    });

    test('angles near a multiple of 15° snap to it', () {
      expect(snapAngle(44.0 * math.pi / 180), closeTo(math.pi / 4, 1e-9));
      expect(
        snapAngle(40.0 * math.pi / 180),
        closeTo(40 * math.pi / 180, 1e-9),
      );
    });
  });

  test('a new picture is centred in view and kept on the page', () {
    final r = placeImage(
      aspect: 2,
      viewport: const Size(800, 1200),
      zoom: 0.7,
      pan: const Offset(-10, 0),
      onPage: true,
    );
    expect(r.width / r.height, closeTo(2, 0.01));
    expect(r.center.dx, closeTo((400 + 10) / 0.7, 1));
    final far = placeImage(
      aspect: 1,
      viewport: const Size(800, 1200),
      zoom: 1,
      pan: const Offset(-5000, 0),
      onPage: true,
    );
    expect(far.right, lessThanOrEqualTo(1140));
  });

  group('on the board', () {
    setUp(
      () => SharedPreferences.setMockInitialValues({
        'tutorial.board.completed.v1': true,
      }),
    );

    /// Screen position of a board point.
    Offset Function(Offset) screenOf(WidgetTester t, ProviderContainer c) {
      final origin = t.getTopLeft(find.byType(WhiteboardCanvas));
      final s = c.read(whiteboardControllerProvider);
      return (p) => origin + p * s.zoomScale + s.panOffset;
    }

    testWidgets('lasso selects only what is inside the loop', (tester) async {
      final c = await pumpBoard(tester);
      final n = c.read(whiteboardControllerProvider.notifier);
      // Draw two strokes on screen, then lasso around the first.
      await drag(
        tester,
        lineAcross(const Offset(300, 300), const Offset(420, 300)),
      );
      await drag(
        tester,
        lineAcross(const Offset(300, 520), const Offset(420, 520)),
      );
      final strokes = c
          .read(whiteboardControllerProvider)
          .project
          .currentPage
          .strokes;
      expect(strokes, hasLength(2));
      n.setTool(ToolType.select);
      await tester.pump();
      final loop = <Offset>[
        for (var i = 0; i <= 24; i++)
          const Offset(360, 300) +
              Offset(
                math.cos(i / 24 * 2 * math.pi) * 110,
                math.sin(i / 24 * 2 * math.pi) * 70,
              ),
      ];
      await drag(tester, loop);
      expect(c.read(whiteboardControllerProvider).selectedObjectIds, {
        strokes.first.id,
      });
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('dragging a corner handle resizes the selection', (
      tester,
    ) async {
      final c = await pumpBoard(tester);
      final n = c.read(whiteboardControllerProvider.notifier);
      await drag(
        tester,
        lineAcross(const Offset(300, 300), const Offset(500, 380)),
      );
      final id = c
          .read(whiteboardControllerProvider)
          .project
          .currentPage
          .strokes
          .single
          .id;
      final before = c
          .read(whiteboardControllerProvider)
          .project
          .currentPage
          .strokes
          .single
          .bounds;
      n.setTool(ToolType.select);
      n.setSelectedObjects({id});
      await tester.pump();

      final corner = screenOf(tester, c)(before.bottomRight);
      await drag(
        tester,
        lineAcross(corner, corner + const Offset(120, 60)),
        kind: PointerDeviceKind.touch,
      );
      final after = c
          .read(whiteboardControllerProvider)
          .project
          .currentPage
          .strokes
          .single
          .bounds;
      expect(after.width, greaterThan(before.width * 1.2));
      expectOffset(after.topLeft, before.topLeft, 2);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a stroke drawn along the ruler is straight', (tester) async {
      final c = await pumpBoard(tester);
      final n = c.read(whiteboardControllerProvider.notifier);
      n.toggleRuler();
      await tester.pump();
      final s = c.read(whiteboardControllerProvider);
      // The ruler opens centred in view, 120 units below the centre.
      final view = tester.getSize(find.byType(WhiteboardCanvas));
      final centreScene =
          (view.center(Offset.zero) - s.panOffset) / s.zoomScale;
      final topEdge = centreScene.dy + 120 - RulerTool.width / 2;
      final screen = screenOf(tester, c);
      // A wobbly line just above the top edge.
      final pts = [
        for (var i = 0; i <= 12; i++)
          screen(
            Offset(
              centreScene.dx - 200 + i * 30,
              topEdge - 12 + (i.isEven ? 8 : -6),
            ),
          ),
      ];
      await drag(tester, pts);
      final stroke = c
          .read(whiteboardControllerProvider)
          .project
          .currentPage
          .strokes
          .single;
      final ys = stroke.points.map((p) => p.y).toSet();
      expect(
        ys.reduce(math.max) - ys.reduce(math.min),
        lessThan(0.01),
        reason: 'all points on one line',
      );
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('classroom mode hides the app bar and bottom bar', (
      tester,
    ) async {
      await pumpBoard(tester);
      expect(find.byType(AppBar), findsOneWidget);
      await tester.tap(find.byTooltip('Classroom mode (full screen)'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsNothing);
      expect(find.byTooltip('Exit classroom mode'), findsOneWidget);
      await tester.tap(find.byTooltip('Exit classroom mode'));
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
    });

    testWidgets('Select has lasso / rectangle options', (tester) async {
      final c = await pumpBoard(tester);
      c.read(whiteboardControllerProvider.notifier).setTool(ToolType.select);
      await tester.pump();
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is Tooltip && (w.message ?? '').startsWith('Select (V)'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Lasso'), findsOneWidget);
      await tester.tap(find.text('Rectangle'));
      await tester.pumpAndSettle();
      expect(c.read(whiteboardControllerProvider).lassoSelect, isFalse);
    });
  });
}
