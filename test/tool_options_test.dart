// Each tool has its own options panel (tap the active tool again), and the
// board lays out without overflow on phones, tablets and in landscape.
import 'package:boardflow/features/whiteboard/models/tool_type.dart';
import 'package:boardflow/features/whiteboard/state/whiteboard_notifier.dart';
import 'package:boardflow/features/whiteboard/ui/tool_properties_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'whiteboard_interaction_test.dart' show pumpBoard;

Finder toolButton(String tooltipStart) => find.byWidgetPredicate(
  (w) => w is Tooltip && (w.message ?? '').startsWith(tooltipStart),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'tutorial.board.completed.v1': true}));

  testWidgets('tapping the active tool opens only that tool\'s options', (
    tester,
  ) async {
    final c = await pumpBoard(tester);
    expect(find.byType(ToolOptionsPanel), findsNothing);

    // Pen is active: tap it again.
    await tester.tap(toolButton('Pen (P)'));
    await tester.pumpAndSettle();
    expect(find.text('Pen options'), findsOneWidget);
    expect(find.text('Thickness'), findsOneWidget);
    expect(find.text('Shape'), findsNothing);
    expect(find.textContaining('Background'), findsNothing);

    // Switching tool while open shows that tool's options instead.
    await tester.tap(toolButton('Eraser (E)'));
    await tester.pumpAndSettle();
    expect(find.text('Eraser options'), findsOneWidget);
    expect(find.text('Partial'), findsOneWidget);
    expect(find.text('Colour'), findsNothing);

    await tester.tap(find.text('Partial'));
    await tester.pumpAndSettle();
    expect(
      c.read(whiteboardControllerProvider).currentTool,
      ToolType.areaEraser,
    );
    expect(find.text('Eraser options'), findsOneWidget, reason: 'stays open');

    await tester.tap(toolButton('Shapes (S)'));
    await tester.pumpAndSettle();
    expect(find.text('Shapes options'), findsOneWidget);
    expect(find.text('Fill shape'), findsOneWidget);

    // A tool without options closes the panel.
    await tester.tap(toolButton('Select (V)'));
    await tester.pumpAndSettle();
    expect(find.byType(ToolOptionsPanel), findsNothing);
  });

  testWidgets('pen and marker keep their own colour', (tester) async {
    final c = await pumpBoard(tester);
    final n = c.read(whiteboardControllerProvider.notifier);
    n.setTool(ToolType.pen);
    n.setColor(0xFFB91C1C);
    n.setTool(ToolType.marker);
    expect(c.read(whiteboardControllerProvider).selectedColorValue,
        isNot(0xFFB91C1C));
    n.setTool(ToolType.shape);
    n.setColor(0xFF047857);
    n.setTool(ToolType.pen);
    expect(c.read(whiteboardControllerProvider).selectedColorValue, 0xFFB91C1C);
    n.setTool(ToolType.shape);
    expect(c.read(whiteboardControllerProvider).selectedColorValue, 0xFF047857);
  });

  testWidgets('touching the board closes the options panel', (tester) async {
    await pumpBoard(tester);
    await tester.tap(toolButton('Pen (P)'));
    await tester.pumpAndSettle();
    expect(find.byType(ToolOptionsPanel), findsOneWidget);
    await tester.tapAt(const Offset(200, 500));
    await tester.pumpAndSettle();
    expect(find.byType(ToolOptionsPanel), findsNothing);
    await tester.pump(const Duration(seconds: 1)); // let autosave run
  });

  for (final (name, size) in [
    ('small phone portrait', const Size(360, 740)),
    ('phone landscape', const Size(780, 360)),
    ('tablet portrait', const Size(800, 1280)),
    ('large panel', const Size(1920, 1080)),
  ]) {
    testWidgets('lays out on a $name with options open', (tester) async {
      await pumpBoard(tester, size: size);
      await tester.tap(toolButton('Pen (P)'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final panel = tester.getRect(find.byType(ToolOptionsPanel));
      final screen = Offset.zero & size;
      expect(screen.contains(panel.topLeft), isTrue, reason: '$panel');
      expect(panel.right, lessThanOrEqualTo(size.width));
      expect(panel.bottom, lessThanOrEqualTo(size.height));
    });
  }
}
