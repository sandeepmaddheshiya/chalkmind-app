// 1. The crash-recovery draft is removed once the board is really saved, so
//    the home screen doesn't offer to "restore" work that isn't lost.
// 2. Android Back closes an open tool panel before leaving the board.
import 'package:boardflow/core/storage/project_storage_service.dart';
import 'package:boardflow/core/storage/recovery_service.dart';
import 'package:boardflow/features/whiteboard/models/project_model.dart';
import 'package:boardflow/features/whiteboard/models/stroke_model.dart';
import 'package:boardflow/features/whiteboard/models/stroke_point.dart';
import 'package:boardflow/features/whiteboard/models/tool_type.dart';
import 'package:boardflow/features/whiteboard/state/whiteboard_notifier.dart';
import 'package:boardflow/features/whiteboard/ui/tool_properties_panel.dart';
import 'package:boardflow/features/whiteboard/ui/whiteboard_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'whiteboard_interaction_test.dart' show pumpBoard;

class _FakeStorage extends ProjectStorageService {
  int saves = 0;
  bool fail = false;
  @override
  Future<void> saveProject(ProjectModel project) async {
    if (fail) throw Exception('disk full');
    saves++;
  }
}

class _FakeRecovery extends RecoveryService {
  bool hasDraft = false;
  @override
  void scheduleRecoverySave(ProjectModel project) => hasDraft = true;
  @override
  Future<void> clearRecoveryDraft() async => hasDraft = false;
}

Stroke _ink(String id) => Stroke(
  id: id,
  points: [
    for (var i = 0; i < 5; i++)
      StrokePoint(x: 100.0 + i * 10, y: 100, timestamp: i),
  ],
  colorValue: 0xFF000000,
  width: 3,
  toolType: ToolType.pen,
);

void main() {
  group('recovery draft', () {
    late _FakeStorage storage;
    late _FakeRecovery recovery;
    late ProviderContainer c;

    setUp(() {
      storage = _FakeStorage();
      recovery = _FakeRecovery();
      c = ProviderContainer(
        overrides: [
          projectStorageProvider.overrideWithValue(storage),
          recoveryServiceProvider.overrideWithValue(recovery),
        ],
      );
      final n = c.read(whiteboardControllerProvider.notifier);
      n.loadProject(ProjectModel.createEmpty());
      n.setAutoShape(false);
      n.setAutoMath(false);
    });
    tearDown(() => c.dispose());

    test('is removed after the automatic save succeeds', () async {
      c.read(whiteboardControllerProvider.notifier).addStroke(_ink('a'));
      expect(recovery.hasDraft, isTrue, reason: 'kept until saved');
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(storage.saves, 1);
      expect(recovery.hasDraft, isFalse, reason: 'no false "restore" offer');
    });

    test('is kept when saving fails', () async {
      storage.fail = true;
      c.read(whiteboardControllerProvider.notifier).addStroke(_ink('a'));
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(recovery.hasDraft, isTrue, reason: 'the only copy of the work');
    });
  });

  testWidgets('Back closes an open tool panel instead of leaving', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'tutorial.board.completed.v1': true,
    });
    await pumpBoard(tester);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message ?? '').startsWith('Pen (P)'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ToolOptionsPanel), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ToolOptionsPanel), findsNothing);
    expect(find.byType(WhiteboardScreen), findsOneWidget, reason: 'still here');
  });
}
