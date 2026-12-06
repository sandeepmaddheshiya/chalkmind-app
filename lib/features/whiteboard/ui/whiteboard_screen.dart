import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../canvas/whiteboard_canvas.dart';
import '../models/tool_type.dart';
import 'ai_assistant_panel.dart';
import '../../onboarding/coach_marks.dart';
import '../../onboarding/onboarding_prefs.dart';
import 'canvas_zoom_controls.dart';
import '../state/whiteboard_notifier.dart';
import 'ai_recognition_settings_dialog.dart';
import 'export_dialog.dart';
import 'insert_picture.dart';
import 'math_suggestion_overlay.dart';
import 'pdf_lookup_overlay.dart';
import '../pdf/pdf_import_flow.dart';
import 'shape_suggestion_overlay.dart';
import 'tool_properties_panel.dart';
import 'toolbar_widget.dart';
import 'unified_bottom_bar.dart';

class WhiteboardScreen extends ConsumerStatefulWidget {
  const WhiteboardScreen({super.key});

  @override
  ConsumerState<WhiteboardScreen> createState() => _WhiteboardScreenState();
}

class _WhiteboardScreenState extends ConsumerState<WhiteboardScreen> {
  // Targets for the step-by-step tutorial spotlight.
  final _toolbarKey = GlobalKey(debugLabel: 'tour-toolbar');
  final _undoRedoKey = GlobalKey(debugLabel: 'tour-undo');
  final _aiKey = GlobalKey(debugLabel: 'tour-ai');
  final _moreKey = GlobalKey(debugLabel: 'tour-more');
  final _bottomBarKey = GlobalKey(debugLabel: 'tour-bottom');
  final _toolKeys = <ToolType, GlobalKey>{
    for (final t in WhiteboardToolbar.tools)
      t.$1: GlobalKey(debugLabel: 'tool-${t.$1.name}'),
  };
  final _stackKey = GlobalKey(debugLabel: 'board-stack');
  final _panelKey = GlobalKey(debugLabel: 'tool-options');
  bool _tourRunning = false;

  @override
  void initState() {
    super.initState();
    // First board visit: offer the step-by-step tutorial once.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (await OnboardingPrefs.isTutorialDone() || !mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (mounted) _startTour();
    });
  }

  List<CoachStep> _tourSteps() {
    return [
      const CoachStep(
        icon: Icons.waving_hand_rounded,
        title: 'Quick tour',
        body:
            'A 1-minute walk through the board. You can replay it any time from the menu.',
      ),
      CoachStep(
        target: _toolbarKey,
        icon: Icons.construction_rounded,
        title: 'Your toolbar',
        body:
            'All drawing tools live here. Drag the dots at the top to move it, or hide it from the menu.',
      ),
      CoachStep(
        target: _toolKeys[ToolType.pen],
        icon: Icons.edit_rounded,
        title: 'Write and draw',
        body:
            'Pen, pencil and marker. Tap the selected tool again (or long-press any tool) for its own colour and thickness.',
      ),
      CoachStep(
        target: _toolKeys[ToolType.highlighter],
        icon: Icons.border_color_rounded,
        title: 'Highlighter',
        body:
            'Mark important parts. On an imported PDF, highlight a word to see its meaning.',
      ),
      CoachStep(
        target: _toolKeys[ToolType.strokeEraser],
        icon: Icons.auto_fix_normal_rounded,
        title: 'Eraser',
        body:
            'Swipe to erase whole strokes. Tap the eraser again to switch to partial erasing or change its size.',
      ),
      CoachStep(
        target: _toolKeys[ToolType.shape],
        icon: Icons.category_rounded,
        title: 'Shapes',
        body:
            'Draw perfect shapes. Even with the pen, rough circles and boxes offer to snap into neat ones.',
      ),
      CoachStep(
        target: _toolKeys[ToolType.select],
        icon: Icons.highlight_alt_rounded,
        title: 'Select',
        body:
            'Circle anything to move, copy or delete it, or tap "Solve" to have the selection worked out.',
      ),
      CoachStep(
        target: _undoRedoKey,
        icon: Icons.undo_rounded,
        title: 'Undo & redo',
        body: 'Every page keeps its own history, so you can always step back.',
      ),
      CoachStep(
        target: _aiKey,
        icon: Icons.psychology_alt_rounded,
        title: 'AI Assistant',
        body:
            'Explain, give hints, check working, make quizzes or draw flowcharts from what is on the board.',
      ),
      CoachStep(
        target: _moreKey,
        icon: Icons.more_horiz_rounded,
        title: 'More actions',
        body:
            'Insert a photo, show a ruler or protractor, go full screen in classroom mode, import PDF pages, export and share.'),
      CoachStep(
        target: _bottomBarKey,
        icon: Icons.layers_outlined,
        title: 'Pages & zoom',
        body:
            'Add and switch pages, zoom in and out, or fit everything on screen. Pinch to zoom works too.',
      ),
      const CoachStep(
        icon: Icons.functions_rounded,
        title: 'Try it now',
        body:
            'Write 2 + 3 = with the pen. Chalkmind will offer the answer in your handwriting.',
      ),
    ];
  }

  Future<void> _startTour() async {
    if (_tourRunning) return;
    _tourRunning = true;
    // Make sure the targets are visible.
    if (!_isToolbarVisible || _isAssistantOpen) {
      setState(() {
        _isToolbarVisible = true;
        _isAssistantOpen = false;
      });
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    await CoachMarkTour.show(context, _tourSteps());
    _tourRunning = false;
    await OnboardingPrefs.markTutorialDone();
    if (mounted) _boardFocus.requestFocus();
  }

  final FocusNode _boardFocus = FocusNode(debugLabel: 'whiteboard');
  bool _isAssistantOpen = false;
  ToolType? _toolBeforeSpacePan;
  bool _isLeaving = false;
  bool _isToolbarVisible = true;

  /// Classroom mode: full screen, no app bar or bottom bar.
  bool _presenting = false;
  Size? _bodySize;

  void _setPresenting(bool on) {
    setState(() {
      _presenting = on;
      _optionsFor = null;
      if (on) _isAssistantOpen = false;
    });
    if (on) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
    }
  }

  /// Tool whose options panel is open (null = closed).
  ToolType? _optionsFor;

  // Toolbar placement, kept relative to the nearer side so it stays docked
  // when the screen rotates or resizes.
  bool? _toolbarOnRight;
  double _toolbarInset = 12;
  double _toolbarTop = 12;

  @override
  void dispose() {
    if (_presenting) {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
    }
    _boardFocus.dispose();
    super.dispose();
  }

  /// Saves, reporting failure. Returns true when saved.
  Future<bool> _save({bool showSuccess = false}) async {
    try {
      await ref.read(whiteboardControllerProvider.notifier).saveProject();
      if (showSuccess && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Board saved'),
            duration: Duration(seconds: 1),
          ),
        );
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not save the board: $e'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
      return false;
    }
  }

  /// Leaves the board after saving. If saving fails the user is asked
  /// whether to leave anyway (the crash-recovery draft is kept).
  Future<void> _leave() async {
    if (_isLeaving) return;
    _isLeaving = true;
    final saved = await _save();
    if (!mounted) return;
    if (!saved) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Leave without saving?'),
          content: const Text(
            'The board could not be saved. Your latest changes are kept as a recovery draft you can restore from the home screen.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Stay'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Leave'),
            ),
          ],
        ),
      );
      if (leave != true || !mounted) {
        _isLeaving = false;
        return;
      }
    }
    Navigator.of(context).pop();
  }

  bool get _isTyping {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final notifier = ref.read(whiteboardControllerProvider.notifier);
    final key = event.logicalKey;

    // Hold Space to pan temporarily.
    if (key == LogicalKeyboardKey.space && !_isTyping) {
      if (event is KeyDownEvent && _toolBeforeSpacePan == null) {
        final current = ref.read(whiteboardControllerProvider).currentTool;
        if (current != ToolType.hand) {
          _toolBeforeSpacePan = current;
          notifier.setTool(ToolType.hand);
        }
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent && _toolBeforeSpacePan != null) {
        notifier.setTool(_toolBeforeSpacePan!);
        _toolBeforeSpacePan = null;
        return KeyEventResult.handled;
      }
      return KeyEventResult.handled;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_isTyping) return KeyEventResult.ignored;

    final keys = HardwareKeyboard.instance;
    final mod = keys.isControlPressed || keys.isMetaPressed;
    final shift = keys.isShiftPressed;
    void zoom(CanvasZoomAction a) =>
        ref.read(canvasZoomActionProvider.notifier).trigger(a);

    if (mod) {
      if (key == LogicalKeyboardKey.keyZ) {
        shift ? notifier.redo() : notifier.undo();
      } else if (key == LogicalKeyboardKey.keyY) {
        notifier.redo();
      } else if (key == LogicalKeyboardKey.keyC) {
        notifier.copySelected();
      } else if (key == LogicalKeyboardKey.keyX) {
        notifier.cutSelected();
      } else if (key == LogicalKeyboardKey.keyV) {
        notifier.pasteClipboard();
      } else if (key == LogicalKeyboardKey.keyD) {
        notifier.duplicateSelected();
      } else if (key == LogicalKeyboardKey.keyA) {
        notifier.selectAll();
      } else if (key == LogicalKeyboardKey.keyS) {
        _save(showSuccess: true);
      } else if (key == LogicalKeyboardKey.keyK) {
        setState(() => _isAssistantOpen = !_isAssistantOpen);
      } else if (key == LogicalKeyboardKey.equal ||
          key == LogicalKeyboardKey.add ||
          key == LogicalKeyboardKey.numpadAdd) {
        zoom(CanvasZoomAction.zoomIn);
      } else if (key == LogicalKeyboardKey.minus ||
          key == LogicalKeyboardKey.numpadSubtract) {
        zoom(CanvasZoomAction.zoomOut);
      } else if (key == LogicalKeyboardKey.digit0 ||
          key == LogicalKeyboardKey.numpad0) {
        zoom(CanvasZoomAction.reset);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }

    if (shift && key == LogicalKeyboardKey.digit1) {
      zoom(CanvasZoomAction.fitContent);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      notifier.deleteSelected();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_presenting) _setPresenting(false);
      notifier.clearSelection();
      notifier.dismissShapeSuggestion();
      notifier.dismissHandwrittenMath();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      notifier.nextPage();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      notifier.previousPage();
      return KeyEventResult.handled;
    }
    final toolKeys = <LogicalKeyboardKey, ToolType>{
      LogicalKeyboardKey.keyP: ToolType.pen,
      LogicalKeyboardKey.keyM: ToolType.marker,
      LogicalKeyboardKey.keyH: ToolType.highlighter,
      LogicalKeyboardKey.keyE: ToolType.strokeEraser,
      LogicalKeyboardKey.keyS: ToolType.shape,
      LogicalKeyboardKey.keyT: ToolType.text,
      LogicalKeyboardKey.keyV: ToolType.select,
      LogicalKeyboardKey.keyL: ToolType.laser,
    };
    final tool = toolKeys[key];
    if (tool != null) {
      final current = ref.read(whiteboardControllerProvider).currentTool;
      // Pressing E again toggles whole-stroke / partial erasing.
      if (tool == ToolType.strokeEraser && current == ToolType.strokeEraser) {
        notifier.setTool(ToolType.areaEraser);
      } else {
        notifier.setTool(tool);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  List<({Widget icon, String label, VoidCallback onTap, bool pinned})>
  _secondaryActions(
    BuildContext context, {
    required bool autoOn,
    required bool infinite,
    required bool ruler,
    required bool protractor,
  }) {
    final primary = Theme.of(context).colorScheme.primary;
    final n = ref.read(whiteboardControllerProvider.notifier);
    Icon onOff(IconData i, bool on) => Icon(i, color: on ? primary : null);
    return [
      if (MediaQuery.sizeOf(context).width < 480)
        (
          icon: const Icon(Icons.cloud_done_outlined),
          label: 'Save board',
          onTap: () => _save(showSuccess: true),
          pinned: false,
        ),
      (
        icon: const Icon(Icons.add_photo_alternate_outlined),
        label: 'Insert picture',
        onTap: () {
          _closeOptions();
          insertPicture(
            context,
            ref,
            viewport: _bodySize ?? MediaQuery.sizeOf(context),
          );
        },
        pinned: true,
      ),
      (
        icon: onOff(Icons.straighten_rounded, ruler),
        label: ruler ? 'Hide ruler' : 'Ruler',
        onTap: n.toggleRuler,
        pinned: true,
      ),
      (
        icon: onOff(Icons.architecture_rounded, protractor),
        label: protractor ? 'Hide protractor' : 'Protractor',
        onTap: n.toggleProtractor,
        pinned: true,
      ),
      (
        icon: const Icon(Icons.co_present_outlined),
        label: 'Classroom mode (full screen)',
        onTap: () => _setPresenting(true),
        pinned: true,
      ),
      (
        icon: const Icon(Icons.school_outlined),
        label: 'Show tutorial',
        onTap: _startTour,
        pinned: false,
      ),
      (
        icon: const Icon(Icons.picture_as_pdf_outlined),
        label: 'Import PDF pages',
        onTap: _importPdfPages,
        pinned: false,
      ),
      (
        icon: const Icon(Icons.share_rounded),
        label: 'Export & Share',
        onTap: () => showDialog<void>(
          context: context,
          builder: (_) => const ExportDialog(),
        ),
        pinned: false,
      ),
      (
        icon: Icon(
          Icons.auto_awesome_rounded,
          color: autoOn ? const Color(0xFF059669) : Colors.grey,
        ),
        label: 'Smart Recognition & AI Settings',
        onTap: () => AiRecognitionSettingsDialog.show(context),
        pinned: false,
      ),
      (
        icon: Icon(
          infinite ? Icons.all_inclusive_rounded : Icons.auto_stories_rounded,
          color: infinite ? const Color(0xFF6366F1) : primary,
        ),
        label: infinite
            ? 'Canvas: Infinite (switch to Paginated)'
            : 'Canvas: Paginated (switch to Infinite)',
        onTap: () {
          ref.read(whiteboardControllerProvider.notifier).toggleCanvasMode();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                !infinite
                    ? 'Switched to Infinite Canvas'
                    : 'Switched to Paginated Mode',
              ),
              duration: const Duration(seconds: 1),
            ),
          );
        },
        pinned: false,
      ),
      (
        icon: Icon(
          _isToolbarVisible
              ? Icons.view_sidebar_rounded
              : Icons.view_sidebar_outlined,
          color: _isToolbarVisible ? primary : null,
        ),
        label: _isToolbarVisible ? 'Hide Toolbar' : 'Show Toolbar',
        onTap: () => setState(() => _isToolbarVisible = !_isToolbarVisible),
        pinned: false,
      ),
      (
        icon: const Icon(Icons.wallpaper_rounded),
        label: 'Page & background',
        onTap: () {
          _closeOptions();
          showPageSettingsSheet(context);
        },
        pinned: false,
      ),
    ];
  }

  /// Adds a PDF's pages after the current page.
  Future<void> _importPdfPages() async {
    final s = ref.read(whiteboardControllerProvider);
    final result = await PdfImportFlow.pickAndImport(
      context,
      background: s.project.currentPage.background,
      firstPageNumber: s.project.currentPageIndex + 2,
    );
    if (result == null || !mounted) return;
    ref.read(whiteboardControllerProvider.notifier).insertPages(result.pages);
    await _save();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Added ${result.pages.length} PDF page(s). Use the highlighter on text to look it up.',
          ),
        ),
      );
    }
  }

  void _closeOptions() {
    if (_optionsFor != null) setState(() => _optionsFor = null);
  }

  Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || stack == null || !box.hasSize || !box.attached) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: stack) & box.size;
  }

  /// Closes the tool options when the user touches anywhere else.
  void _onAnyPointerDown(PointerDownEvent e) {
    if (_optionsFor == null) return;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (stack == null) return;
    final p = stack.globalToLocal(e.position);
    for (final k in [_panelKey, _toolbarKey]) {
      if (_rectOf(k)?.contains(p) ?? false) return;
    }
    _closeOptions();
  }

  Size _toolbarSize(bool compact, [int columns = 1]) =>
      Size(WhiteboardToolbar.widthFor(compact, columns), 160);
  int _toolbarColumns = 1;

  /// Distance from the toolbar's top to the open tool's button.
  double _anchorOffset = 0;

  void _openOptions(ToolType? t) {
    if (t != null) {
      final key = _toolKeys[t.isEraser ? ToolType.strokeEraser : t];
      final b = key == null ? null : _rectOf(key);
      final bar = _rectOf(_toolbarKey);
      if (b != null && bar != null) _anchorOffset = b.top - bar.top;
    }
    setState(() => _optionsFor = t);
  }

  void _onToolbarDragUpdate(
    DragUpdateDetails details,
    Size body,
    bool compact,
  ) {
    final tb = _toolbarSize(compact, _toolbarColumns);
    final onRight = _toolbarOnRight ?? true;
    final left = onRight
        ? body.width - tb.width - _toolbarInset
        : _toolbarInset;
    final newLeft = (left + details.delta.dx).clamp(
      4.0,
      (body.width - tb.width - 4).clamp(4.0, double.infinity),
    );
    setState(() {
      _toolbarOnRight = newLeft + tb.width / 2 > body.width / 2;
      _toolbarInset = _toolbarOnRight!
          ? body.width - tb.width - newLeft
          : newLeft;
      _toolbarTop = (_toolbarTop + details.delta.dy).clamp(
        4.0,
        (body.height - 160).clamp(4.0, double.infinity),
      );
    });
  }

  void _editTitle(BuildContext context, String currentTitle) {
    final titleController = TextEditingController(text: currentTitle);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Board'),
        content: TextField(
          controller: titleController,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Board Title',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              ref
                  .read(whiteboardControllerProvider.notifier)
                  .renameProject(titleController.text);
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Watch only what the app bar and layout need, so zoom/pan and drawing
    // don't rebuild the whole screen.
    final state = ref.watch(
      whiteboardControllerProvider.select(
        (s) => (
          project: (title: s.project.title, id: s.project.id),
          canUndo: s.canUndo,
          canRedo: s.canRedo,
          isSaving: s.isSaving,
          isAutoMathEnabled: s.isAutoMathEnabled,
          isAutoShapeEnabled: s.isAutoShapeEnabled,
          isInfiniteCanvas: s.isInfiniteCanvas,
          isLeftHanded: s.isLeftHanded,
          showRuler: s.showRuler,
          showProtractor: s.showProtractor,
          page: s.project.currentPageIndex,
          pages: s.project.pages.length,
        ),
      ),
    );

    // Keep the options panel in step with the tool: switching to another
    // tool shows that tool's options (or closes the panel if it has none).
    ref.listen<ToolType>(
      whiteboardControllerProvider.select((s) => s.currentTool),
      (prev, next) {
        if (_optionsFor == null || prev == next) return;
        _openOptions(toolHasOptions(next) ? next : null);
      },
    );
    // The dock button moves the toolbar to the other side.
    ref.listen<bool>(
      whiteboardControllerProvider.select((s) => s.isLeftHanded),
      (prev, next) {
        if (prev == next) return;
        setState(() {
          _toolbarOnRight = !next;
          _toolbarInset = 12;
        });
      },
    );

    // Narrow phones: fewer app-bar buttons so the title still fits.
    final narrow = MediaQuery.sizeOf(context).width < 480;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Back closes an open panel or leaves classroom mode first.
        if (_presenting) {
          _setPresenting(false);
        } else if (_optionsFor != null) {
          _closeOptions();
        } else {
          _leave();
        }
      },
      child: Focus(
        focusNode: _boardFocus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          appBar: _presenting
              ? null
              : AppBar(
                  titleSpacing: narrow ? 0 : null,
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    tooltip: 'Back to Home',
                    onPressed: _leave,
                  ),
                  title: GestureDetector(
                    onTap: () => _editTitle(context, state.project.title),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            state.project.title,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (!narrow) ...[
                          const SizedBox(width: 6),
                          const Icon(
                            Icons.edit_outlined,
                            size: 16,
                            color: Colors.grey,
                          ),
                        ],
                      ],
                    ),
                  ),
                  actions: [
                    // Undo / Redo (grouped so the tutorial can point at both)
                    Row(
                      key: _undoRedoKey,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.undo_rounded),
                          tooltip: 'Undo (Ctrl+Z)',
                          onPressed: state.canUndo
                              ? () => ref
                                    .read(whiteboardControllerProvider.notifier)
                                    .undo()
                              : null,
                        ),

                        // Redo Button
                        IconButton(
                          icon: const Icon(Icons.redo_rounded),
                          tooltip: 'Redo (Ctrl+Shift+Z)',
                          onPressed: state.canRedo
                              ? () => ref
                                    .read(whiteboardControllerProvider.notifier)
                                    .redo()
                              : null,
                        ),
                      ],
                    ),

                    const SizedBox(width: 4),

                    // Save Button (in the menu on narrow phones)
                    if (!narrow)
                      IconButton(
                        icon: state.isSaving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.cloud_done_outlined),
                        tooltip: 'Save Board (Ctrl+S)',
                        onPressed: () => _save(showSuccess: true),
                      ),

                    // AI Assistant (board-aware tutor, generator, diagram maker)
                    IconButton(
                      key: _aiKey,
                      icon: Icon(
                        Icons.psychology_alt_rounded,
                        color: _isAssistantOpen
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                      tooltip: 'AI Assistant (Ctrl+K)',
                      onPressed: () =>
                          setState(() => _isAssistantOpen = !_isAssistantOpen),
                    ),

                    // Most-used extras as icons on wide screens; the rest (and
                    // everything on phones) in the overflow menu.
                    ...() {
                      final all = _secondaryActions(
                        context,
                        autoOn:
                            state.isAutoMathEnabled || state.isAutoShapeEnabled,
                        infinite: state.isInfiniteCanvas,
                        ruler: state.showRuler,
                        protractor: state.showProtractor,
                      );
                      final wide = MediaQuery.sizeOf(context).width >= 760;
                      final inline = wide
                          ? all.where((a) => a.pinned).toList()
                          : [];
                      final menu = wide
                          ? all.where((a) => !a.pinned).toList()
                          : all;
                      return <Widget>[
                        for (final a in inline)
                          IconButton(
                            icon: a.icon,
                            tooltip: a.label,
                            onPressed: a.onTap,
                          ),
                        PopupMenuButton<int>(
                          key: _moreKey,
                          tooltip: 'More actions',
                          icon: const Icon(Icons.more_vert_rounded),
                          itemBuilder: (menuContext) => [
                            for (final a in menu)
                              PopupMenuItem<int>(
                                onTap: a.onTap,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: a.icon,
                                  title: Text(a.label),
                                ),
                              ),
                          ],
                        ),
                      ];
                    }(),

                    const SizedBox(width: 8),
                  ],
                ),
          body: LayoutBuilder(
            builder: (context, constraints) {
              final body = constraints.biggest;
              _bodySize = body;
              final media = MediaQuery.of(context);
              final isDark = Theme.of(context).brightness == Brightness.dark;
              final compact = media.size.shortestSide < 600;
              // Space kept free for the bottom bar.
              final bottomReserve =
                  media.padding.bottom + (_presenting ? 72 : 88);

              final onRight = _toolbarOnRight ?? !state.isLeftHanded;
              // Use more columns when the screen is too short for one.
              final avail = body.height - bottomReserve - 8;
              final columns = WhiteboardToolbar.columnsFor(compact, avail);
              _toolbarColumns = columns;
              final tbHeight = WhiteboardToolbar.heightFor(
                compact,
                columns,
              ).clamp(0.0, avail);
              final tb = _toolbarSize(compact, columns);
              final tbLeft =
                  (onRight
                          ? body.width - tb.width - _toolbarInset
                          : _toolbarInset)
                      .clamp(
                        4.0,
                        (body.width - tb.width - 4).clamp(4.0, double.infinity),
                      )
                      .toDouble();
              final tbTop = _toolbarTop
                  .clamp(
                    4.0,
                    (body.height - bottomReserve - 4 - tbHeight).clamp(
                      4.0,
                      double.infinity,
                    ),
                  )
                  .toDouble();
              final tbMaxHeight = (body.height - tbTop - bottomReserve - 4)
                  .clamp(120.0, double.infinity);

              final anchorY = tbTop + _anchorOffset;
              final panelRoom = onRight
                  ? tbLeft - 16
                  : body.width - (tbLeft + tb.width) - 16;

              return Listener(
                onPointerDown: _onAnyPointerDown,
                child: Stack(
                  key: _stackKey,
                  children: [
                    // Canvas fills 100% of workspace
                    const Positioned.fill(child: WhiteboardCanvas()),

                    // Shape Suggestion Floating Overlay
                    const Positioned(
                      top: 14,
                      left: 0,
                      right: 0,
                      child: ShapeSuggestionOverlay(),
                    ),

                    // Handwritten Math Calculation Floating Overlay
                    const Positioned(
                      top: 14,
                      left: 0,
                      right: 0,
                      child: MathSuggestionOverlay(),
                    ),

                    // Look-up offer after highlighting text on a PDF page
                    const Positioned(
                      top: 14,
                      left: 12,
                      right: 12,
                      child: PdfLookupOverlay(),
                    ),

                    // Floating draggable toolbar
                    if (_isToolbarVisible)
                      Positioned(
                        left: tbLeft,
                        top: tbTop,
                        child: WhiteboardToolbar(
                          key: _toolbarKey,
                          toolKeys: _toolKeys,
                          compact: compact,
                          columns: columns,
                          maxHeight: tbMaxHeight.toDouble(),
                          optionsOpenFor: _optionsFor,
                          onOpenOptions: (t) =>
                              _openOptions(_optionsFor == null ? t : null),
                          onHideToolbar: () => setState(() {
                            _isToolbarVisible = false;
                            _optionsFor = null;
                          }),
                          onPanUpdate: (d) =>
                              _onToolbarDragUpdate(d, body, compact),
                        ),
                      ),

                    // Small button to bring the toolbar back
                    if (!_isToolbarVisible)
                      Positioned(
                        top: tbTop,
                        left: onRight ? null : 12,
                        right: onRight ? 12 : null,
                        child: Material(
                          elevation: 8,
                          borderRadius: BorderRadius.circular(24),
                          color: isDark
                              ? const Color(0xFF1F2937)
                              : Colors.white,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(24),
                            onTap: () =>
                                setState(() => _isToolbarVisible = true),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: isDark
                                      ? Colors.grey.shade800
                                      : Colors.grey.shade200,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.brush_rounded,
                                    size: 18,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    'Tools',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Options for the selected tool, beside its button
                    if (_optionsFor != null && _isToolbarVisible)
                      Positioned.fill(
                        child: CustomSingleChildLayout(
                          delegate: _BesideToolbarLayout(
                            anchorY: anchorY,
                            toolbarLeft: tbLeft,
                            toolbarRight: tbLeft + tb.width,
                            onRight: onRight,
                            bottomReserve: bottomReserve,
                          ),
                          child: ToolOptionsPanel(
                            key: _panelKey,
                            tool: _optionsFor!,
                            maxWidth: panelRoom.clamp(200.0, 300.0).toDouble(),
                            maxHeight: (body.height - bottomReserve - 12)
                                .clamp(200.0, 640.0)
                                .toDouble(),
                            onClose: _closeOptions,
                          ),
                        ),
                      ),

                    // Bottom floating controls (single slim bar)
                    if (_presenting)
                      Positioned(
                        bottom: media.padding.bottom + 14,
                        left: onRight ? 14 : null,
                        right: onRight ? null : 14,
                        child: _ClassroomControls(
                          page: state.page,
                          pages: state.pages,
                          onExit: () => _setPresenting(false),
                        ),
                      )
                    else
                      Positioned(
                        bottom: media.padding.bottom + 16,
                        left: compact ? 8 : 16,
                        right: compact ? 8 : 16,
                        child: UnifiedBottomBar(key: _bottomBarKey),
                      ),

                    // AI Assistant side panel (non-modal: drawing continues while
                    // the AI responds). Full width on narrow phones.
                    if (_isAssistantOpen)
                      Positioned(
                        top: 8,
                        bottom: bottomReserve,
                        right: 8,
                        width: body.width < 600
                            ? body.width - 16
                            : (body.width * 0.4).clamp(320.0, 440.0),
                        child: AiAssistantPanel(
                          onClose: () {
                            setState(() => _isAssistantOpen = false);
                            _boardFocus.requestFocus();
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Places the tool options panel next to the toolbar, level with the tool's
/// button, and keeps it fully on screen.
class _BesideToolbarLayout extends SingleChildLayoutDelegate {
  final double anchorY;
  final double toolbarLeft;
  final double toolbarRight;
  final bool onRight;
  final double bottomReserve;

  _BesideToolbarLayout({
    required this.anchorY,
    required this.toolbarLeft,
    required this.toolbarRight,
    required this.onRight,
    required this.bottomReserve,
  });

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size child) {
    final x = onRight ? toolbarLeft - 8 - child.width : toolbarRight + 8;
    final maxY = size.height - bottomReserve - child.height;
    final y = (anchorY - 8).clamp(8.0, maxY < 8 ? 8.0 : maxY);
    return Offset(
      x.clamp(4.0, (size.width - child.width - 4).clamp(4.0, double.infinity)),
      y,
    );
  }

  @override
  bool shouldRelayout(_BesideToolbarLayout old) =>
      old.anchorY != anchorY ||
      old.toolbarLeft != toolbarLeft ||
      old.toolbarRight != toolbarRight ||
      old.onRight != onRight ||
      old.bottomReserve != bottomReserve;
}

/// Small floating controls shown in classroom mode: exit and page turning.
class _ClassroomControls extends ConsumerWidget {
  final int page;
  final int pages;
  final VoidCallback onExit;
  const _ClassroomControls({
    required this.page,
    required this.pages,
    required this.onExit,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.read(whiteboardControllerProvider.notifier);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      elevation: 8,
      color: isDark ? const Color(0xE61F2937) : const Color(0xF2FFFFFF),
      borderRadius: BorderRadius.circular(28),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.close_rounded),
              tooltip: 'Exit classroom mode',
              onPressed: onExit,
            ),
            IconButton(
              icon: const Icon(Icons.chevron_left_rounded),
              tooltip: 'Previous page',
              onPressed: page > 0 ? n.previousPage : null,
            ),
            Text(
              '${page + 1} / $pages',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right_rounded),
              tooltip: 'Next page',
              onPressed: page < pages - 1 ? n.nextPage : null,
            ),
            IconButton(
              icon: const Icon(Icons.add_rounded),
              tooltip: 'New page',
              onPressed: n.addNewPage,
            ),
          ],
        ),
      ),
    );
  }
}
