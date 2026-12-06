import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../core/storage/asset_store.dart';
import '../pdf/pdf_page_renderer.dart';
import '../models/geometry.dart';
import '../models/image_model.dart';
import 'geometry_instruments.dart';
import '../models/page_model.dart';
import '../models/pdf_page_attachment.dart';
import '../models/shape_model.dart';
import '../models/stroke_model.dart';
import '../models/stroke_point.dart';
import '../models/text_model.dart';
import '../models/tool_type.dart';
import '../rendering/active_stroke_painter.dart';
import '../rendering/background_painter.dart';
import '../rendering/board_painter.dart';
import '../rendering/selection_painter.dart';
import '../models/plot_model.dart';
import '../state/whiteboard_notifier.dart';
import '../ui/canvas_zoom_controls.dart';
import '../ui/interactive_plot_widget.dart';

/// Transient, high-frequency gesture state (active ink, previews, cursors).
///
/// Lives outside the widget tree's build cycle: pointer moves mutate it and
/// call [changed], which repaints only the overlay painters listening to it.
/// This avoids rebuilding the whole canvas subtree on every pointer event.
class _LiveGesture extends ChangeNotifier {
  final List<StrokePoint> points = [];
  Offset? shapeStart;
  Offset? shapeEnd;
  Offset? eraser;
  Offset? laser;
  Rect? marquee;
  List<Offset>? lasso;

  /// Live move / resize / rotate of the selection (applied on release).
  SimilarityTransform xf = SimilarityTransform.identity;

  void changed() => notifyListeners();

  void clearAll() {
    points.clear();
    shapeStart = null;
    shapeEnd = null;
    eraser = null;
    laser = null;
    marquee = null;
    lasso = null;
    xf = SimilarityTransform.identity;
    notifyListeners();
  }
}

class WhiteboardCanvas extends ConsumerStatefulWidget {
  const WhiteboardCanvas({super.key});

  @override
  ConsumerState<WhiteboardCanvas> createState() => _WhiteboardCanvasState();
}

class _WhiteboardCanvasState extends ConsumerState<WhiteboardCanvas> {
  final TransformationController _transformController =
      TransformationController();
  final _LiveGesture _gesture = _LiveGesture();

  // Selection drag
  Offset? _dragStart;
  bool _isPressingSelection = false; // pointer down on selection, not yet moved
  bool _isMovingSelected = false; // drag preview active (hides originals)
  _SelDrag _selDrag = _SelDrag.move;
  Offset _selPivot = Offset.zero;
  double _selStartDist = 1;
  double _selStartAngle = 0;

  // Ruler / protractor (shown from the menu; not saved with the board)
  RulerTool? _ruler;
  ProtractorTool? _protractor;
  final ValueNotifier<int> _instrumentsTick = ValueNotifier(0);
  InstrumentGrab? _instrumentGrab;
  Offset _instrumentLast = Offset.zero;
  double _instrumentAngleOffset = 0;
  int? _rulerSide; // edge the current pen stroke is locked to

  // Eraser
  Offset? _lastErasePoint;

  // Double-tap-to-edit text (select tool)
  String? _lastTapTextId;
  DateTime? _lastTapTime;

  // Robust pointer & palm rejection tracking
  int? _drawingPointerId;
  bool _isDrawingWithStylus = false;
  DateTime? _drawingStartTime;
  final Map<int, Offset> _activePointers = {}; // local coordinates
  Offset? _handPanLastPos;
  bool _twoFingerActive = false;
  double? _lastPinchDistance;
  Offset? _lastTwoFingerMidpoint;

  // Trackpad pan/zoom
  double _lastTrackpadScale = 1.0;

  // --- Page viewport ---------------------------------------------------
  //
  // In page mode the sheet is fitted to the screen width, can't be dragged
  // off-screen, and only accepts ink on the sheet itself.

  static const Rect _sheet = BackgroundPainter.defaultPageRect;
  static const double _sideMargin = 10;
  static const double _topMargin = 10;
  // Room under the page so its bottom edge can scroll above the bottom bar.
  static const double _bottomMargin = 96;

  Size? _viewport;
  bool _pendingFit = true;

  bool get _isPaged => !ref.read(whiteboardControllerProvider).isInfiniteCanvas;

  double _fitWidthScale(Size v) =>
      ((v.width - 2 * _sideMargin) / _sheet.width).clamp(0.05, 8.0);

  double _fitPageScale(Size v) => math
      .min(
        _fitWidthScale(v),
        (v.height - _topMargin - _bottomMargin) / _sheet.height,
      )
      .clamp(0.05, 8.0);

  ({double min, double max}) _scaleLimits(bool isInfinite) {
    final v = _viewport;
    if (isInfinite) return (min: 0.10, max: 6.0);
    if (v == null) return (min: 0.40, max: 3.5);
    final fit = _fitWidthScale(v);
    return (min: math.min(fit, _fitPageScale(v)) * 0.9, max: fit * 5);
  }

  /// Keeps the sheet on screen: centred when it's smaller than the view,
  /// otherwise its edges can't be pulled inside the margins.
  Matrix4 _clamped(Matrix4 m) {
    final v = _viewport;
    if (v == null || !_isPaged) return m;
    final s = _scaleOf(m);

    double axis(
      double pos,
      double len,
      double view,
      double lead,
      double trail,
    ) {
      final avail = view - lead - trail;
      if (len <= avail) return lead + (avail - len) / 2;
      return pos.clamp(view - trail - len, lead).toDouble();
    }

    final left = axis(
      m.entry(0, 3) + _sheet.left * s,
      _sheet.width * s,
      v.width,
      _sideMargin,
      _sideMargin,
    );
    final top = axis(
      m.entry(1, 3) + _sheet.top * s,
      _sheet.height * s,
      v.height,
      _topMargin,
      _bottomMargin,
    );
    return m.clone()
      ..setEntry(0, 3, left - _sheet.left * s)
      ..setEntry(1, 3, top - _sheet.top * s);
  }

  /// Uniform 2D zoom of [m]. (Matrix4.getMaxScaleOnAxis would include the
  /// untouched z axis and never report less than 1.)
  static double _scaleOf(Matrix4 m) => m.entry(0, 0).abs();

  void _setTransform(Matrix4 m) => _transformController.value = _clamped(m);

  /// Page mode's "100%": the sheet fills the width, top edge in view.
  void _fitWidth() {
    final v = _viewport;
    if (v == null) return;
    final s = _fitWidthScale(v);
    _setTransform(
      Matrix4.identity()
        ..setEntry(0, 0, s)
        ..setEntry(1, 1, s)
        ..setEntry(0, 3, (v.width - _sheet.width * s) / 2 - _sheet.left * s)
        ..setEntry(1, 3, _topMargin - _sheet.top * s),
    );
  }

  void _onViewportChanged(Size size) {
    final old = _viewport;
    if (old == size) return;
    _viewport = size;
    // Re-fit on first layout and rotation; ignore height-only changes such
    // as the keyboard opening.
    if (old == null || old.width != size.width) _pendingFit = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pendingFit) {
        _pendingFit = false;
        _resetTransform();
      }
    });
  }

  bool _offSheet(Offset scenePoint) => _isPaged && !_sheet.contains(scenePoint);

  @override
  void initState() {
    super.initState();
    _transformController.addListener(_onTransformChanged);
  }

  void _onTransformChanged() {
    final scale = _scaleOf(_transformController.value);
    final v = _viewport;
    ref
        .read(whiteboardControllerProvider.notifier)
        .setZoomAndPan(
          scale,
          Offset(
            _transformController.value.entry(0, 3),
            _transformController.value.entry(1, 3),
          ),
          base: _isPaged && v != null ? _fitWidthScale(v) : 1.0,
        );
  }

  void _panBy(Offset screenDelta) {
    final matrix = _transformController.value.clone();
    final currentTx = matrix.entry(0, 3);
    final currentTy = matrix.entry(1, 3);
    matrix.setEntry(0, 3, currentTx + screenDelta.dx);
    matrix.setEntry(1, 3, currentTy + screenDelta.dy);
    _setTransform(matrix);
  }

  void _zoomAround(
    Offset focalPoint,
    double factor, {
    required bool isInfinite,
  }) {
    final matrix = _transformController.value.clone();
    final currentScale = _scaleOf(matrix);
    final limits = _scaleLimits(isInfinite);
    final targetScale = (currentScale * factor).clamp(limits.min, limits.max);
    final actualRatio = targetScale / currentScale;

    final currentTx = matrix.entry(0, 3);
    final currentTy = matrix.entry(1, 3);

    final newTx = focalPoint.dx - (focalPoint.dx - currentTx) * actualRatio;
    final newTy = focalPoint.dy - (focalPoint.dy - currentTy) * actualRatio;

    matrix.scaleByDouble(actualRatio, actualRatio, 1.0, 1.0);
    matrix.setEntry(0, 3, newTx);
    matrix.setEntry(1, 3, newTy);
    _setTransform(matrix);
  }

  void _zoomBy(double factor) {
    final renderBox = context.findRenderObject() as RenderBox?;
    final center = renderBox != null
        ? renderBox.size.center(Offset.zero)
        : const Offset(400, 600);
    final isInfinite = ref.read(whiteboardControllerProvider).isInfiniteCanvas;
    _zoomAround(center, factor, isInfinite: isInfinite);
  }

  void _resetTransform() {
    if (_isPaged && _viewport != null) {
      _fitWidth();
    } else {
      _transformController.value = Matrix4.identity();
    }
  }

  /// Zooms and pans so all content on the page is visible.
  void _fitToContent() {
    final page = ref.read(whiteboardControllerProvider).project.currentPage;
    final bounds = _contentBounds(page);
    final renderBox = context.findRenderObject() as RenderBox?;
    if (bounds == null || renderBox == null) {
      _resetTransform();
      return;
    }
    final viewport = renderBox.size;
    final padded = bounds.inflate(48);
    final isInfinite = ref.read(whiteboardControllerProvider).isInfiniteCanvas;
    final limits = _scaleLimits(isInfinite);
    final scale = (viewport.width / padded.width)
        .clamp(0.0, viewport.height / padded.height)
        .clamp(limits.min, math.min(limits.max, isInfinite ? 2.0 : limits.max))
        .toDouble();
    final tx =
        (viewport.width - padded.width * scale) / 2 - padded.left * scale;
    final ty =
        (viewport.height - padded.height * scale) / 2 - padded.top * scale;
    _setTransform(
      Matrix4.identity()
        ..setEntry(0, 0, scale)
        ..setEntry(1, 1, scale)
        ..setEntry(0, 3, tx)
        ..setEntry(1, 3, ty),
    );
  }

  static Rect? _contentBounds(PageModel page) {
    Rect? r;
    void add(Rect b) => r = r == null ? b : r!.expandToInclude(b);
    for (final s in page.strokes) {
      add(s.bounds);
    }
    for (final s in page.shapes) {
      add(s.bounds);
    }
    for (final t in page.texts) {
      add(t.bounds);
    }
    for (final p in page.plots) {
      add(p.rect);
    }
    for (final i in page.images) {
      add(i.bounds);
    }
    return r;
  }

  /// PDF pages just before and after the current one, for prefetching.
  List<PdfPageAttachment> _neighbourPdfPages() {
    final project = ref.read(whiteboardControllerProvider).project;
    final i = project.currentPageIndex;
    return [
      for (final j in [i + 1, i - 1, i + 2])
        if (j >= 0 && j < project.pages.length && project.pages[j].pdf != null)
          project.pages[j].pdf!,
    ];
  }

  /// Board point at the middle of the visible area.
  Offset _viewCenter() {
    final v = _viewport;
    return v == null ? _sheet.center : _toCanvasPoint(v.center(Offset.zero));
  }

  Offset _toCanvasPoint(Offset screenPoint) {
    try {
      return _transformController.toScene(screenPoint);
    } catch (_) {
      final matrix = _transformController.value;
      final inverse = Matrix4.inverted(matrix);
      return MatrixUtils.transformPoint(inverse, screenPoint);
    }
  }

  @override
  void dispose() {
    _transformController.removeListener(_onTransformChanged);
    _transformController.dispose();
    _gesture.dispose();
    _instrumentsTick.dispose();
    super.dispose();
  }

  void _cancelActiveGesture() {
    final notifier = ref.read(whiteboardControllerProvider.notifier);
    if (_lastErasePoint != null) {
      notifier.endEraseGesture();
      _lastErasePoint = null;
    }
    if (_isMovingSelected) {
      setState(() => _isMovingSelected = false);
    }
    _isPressingSelection = false;
    _dragStart = null;
    _instrumentGrab = null;
    _rulerSide = null;
    _gesture.clearAll();
  }

  @override
  Widget build(BuildContext context) {
    // Watch only what the canvas renders. Zoom/pan are deliberately excluded:
    // they're applied through the TransformationController, so pinch-zoom
    // never rebuilds this subtree.
    final view = ref.watch(
      whiteboardControllerProvider.select(
        (s) => (
          page: s.project.currentPage,
          tool: s.currentTool,
          selected: s.selectedObjectIds,
          infinite: s.isInfiniteCanvas,
          color: s.selectedColorValue,
          width: s.selectedStrokeWidth,
          shapeType: s.selectedShapeType,
          filled: s.isShapeFilled,
          eraser: s.eraserRadius,
          ruler: s.showRuler,
          protractor: s.showProtractor,
        ),
      ),
    );
    final currentPage = view.page;
    final isInfinite = view.infinite;

    // Switching between page and infinite canvas resets the view.
    ref.listen<bool>(
      whiteboardControllerProvider.select((s) => s.isInfiniteCanvas),
      (prev, next) {
        if (prev == next) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _resetTransform();
        });
      },
    );

    // Listen for zoom actions from floating zoom toolbar
    ref.listen<CanvasZoomAction>(canvasZoomActionProvider, (prev, next) {
      if (next == CanvasZoomAction.none) return;
      switch (next) {
        case CanvasZoomAction.zoomIn:
          _zoomBy(1.25);
        case CanvasZoomAction.zoomOut:
          _zoomBy(0.80);
        case CanvasZoomAction.reset:
          _resetTransform();
        case CanvasZoomAction.fitContent:
          _fitToContent();
        case CanvasZoomAction.panLeft:
          _panBy(const Offset(300, 0));
        case CanvasZoomAction.panRight:
          _panBy(const Offset(-300, 0));
        case CanvasZoomAction.panUp:
          _panBy(const Offset(0, 300));
        case CanvasZoomAction.panDown:
          _panBy(const Offset(0, -300));
        case CanvasZoomAction.none:
          break;
      }
      ref.read(canvasZoomActionProvider.notifier).reset();
    });

    // Bounding box for selected elements
    final selectedIds = view.selected;
    Rect? selectedBounds;
    if (selectedIds.isNotEmpty) {
      void add(Rect b) => selectedBounds = selectedBounds == null
          ? b
          : selectedBounds!.expandToInclude(b);
      for (final s in currentPage.strokes) {
        if (selectedIds.contains(s.id)) add(s.bounds);
      }
      for (final s in currentPage.shapes) {
        if (selectedIds.contains(s.id)) add(s.bounds);
      }
      for (final t in currentPage.texts) {
        if (selectedIds.contains(t.id)) add(t.bounds);
      }
      for (final p in currentPage.plots) {
        if (selectedIds.contains(p.id)) add(p.rect);
      }
      for (final i in currentPage.images) {
        if (selectedIds.contains(i.id)) add(i.bounds);
      }
    }

    // Show / hide the geometry instruments, placed in view when opened.
    if (view.ruler != (_ruler != null)) {
      _ruler = view.ruler
          ? RulerTool(center: _viewCenter() + const Offset(0, 120))
          : null;
    }
    if (view.protractor != (_protractor != null)) {
      _protractor = view.protractor
          ? ProtractorTool(center: _viewCenter() + const Offset(0, -40))
          : null;
    }

    final tool = view.tool;
    final hiddenIds = _isMovingSelected ? selectedIds : const <String>{};

    return LayoutBuilder(
      builder: (context, constraints) {
        _onViewportChanged(constraints.biggest);
        return _buildLayers(
          currentPage: currentPage,
          isInfinite: isInfinite,
          selectedBounds: selectedBounds,
          selectedIds: selectedIds,
          hiddenIds: hiddenIds,
          tool: tool,
          color: view.color,
          width: view.width,
          shapeType: view.shapeType,
          filled: view.filled,
          eraserRadius: view.eraser,
        );
      },
    );
  }

  Widget _buildLayers({
    required PageModel currentPage,
    required bool isInfinite,
    required Rect? selectedBounds,
    required Set<String> selectedIds,
    required Set<String> hiddenIds,
    required ToolType tool,
    required int color,
    required double width,
    required ShapeType shapeType,
    required bool filled,
    required double eraserRadius,
  }) {
    return Stack(
      children: [
        // Layer 0: Background surface (Infinite Canvas or Paginated Desk + Sheet)
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: BackgroundPainter(
                background: currentPage.background,
                isInfiniteCanvas: isInfinite,
                transformListenable: _transformController,
              ),
            ),
          ),
        ),

        // Layer 1: Interactive canvas content & full-screen touch surface
        Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerSignal: (event) => _onPointerSignal(event, isInfinite),
            onPointerPanZoomStart: (_) => _lastTrackpadScale = 1.0,
            onPointerPanZoomUpdate: (event) {
              _panBy(event.panDelta);
              final ratio = event.scale / _lastTrackpadScale;
              if ((ratio - 1).abs() > 0.0005) {
                _zoomAround(event.localPosition, ratio, isInfinite: isInfinite);
              }
              _lastTrackpadScale = event.scale;
            },
            onPointerDown: (event) => _onPointerDown(event, selectedBounds),
            onPointerMove: (event) => _onPointerMove(event, isInfinite),
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: ClipRect(
              child: AnimatedBuilder(
                animation: _transformController,
                child: SizedBox.expand(
                  child: ClipRect(
                    clipper: isInfinite ? null : const _SheetClipper(_sheet),
                    clipBehavior: isInfinite ? Clip.none : Clip.hardEdge,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // Imported PDF page: the "paper" under all ink.
                        if (currentPage.pdf != null)
                          _PdfPageImage(
                            key: ValueKey(currentPage.pdf!.imagePath),
                            pdf: currentPage.pdf!,
                            neighbours: _neighbourPdfPages(),
                          ),

                        // Pictures (under shapes and ink)
                        for (final img in currentPage.images)
                          if (_isMovingSelected && selectedIds.contains(img.id))
                            AnimatedBuilder(
                              key: ValueKey(img.id),
                              animation: _gesture,
                              builder: (context, _) => _BoardImage(
                                image: img.transformed(_gesture.xf),
                              ),
                            )
                          else
                            _BoardImage(key: ValueKey(img.id), image: img),

                        // Committed board content
                        Positioned.fill(
                          child: IgnorePointer(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: BoardPainter(
                                  strokes: currentPage.strokes,
                                  shapes: currentPage.shapes,
                                  texts: currentPage.texts,
                                  hiddenIds: hiddenIds,
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Interactive math function plots
                        for (final plot in currentPage.plots)
                          if (_isMovingSelected &&
                              selectedIds.contains(plot.id))
                            AnimatedBuilder(
                              key: ValueKey(plot.id),
                              animation: _gesture,
                              builder: (context, _) => InteractivePlotWidget(
                                plot: _previewPlot(plot),
                                isDarkCanvas: currentPage.background.isDark,
                              ),
                            )
                          else
                            InteractivePlotWidget(
                              key: ValueKey(plot.id),
                              plot: plot,
                              isDarkCanvas: currentPage.background.isDark,
                            ),

                        // Dragged selection preview
                        if (_isMovingSelected)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _DragPreviewPainter(
                                  gesture: _gesture,
                                  page: currentPage,
                                  ids: selectedIds,
                                ),
                              ),
                            ),
                          ),

                        // Selection bounding box & marquee
                        if (tool == ToolType.select)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _LiveSelectionPainter(
                                  gesture: _gesture,
                                  bounds: selectedBounds,
                                  isDragging: _isMovingSelected,
                                  view: _transformController,
                                ),
                              ),
                            ),
                          ),

                        // Ruler / protractor
                        if (_ruler != null || _protractor != null)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: InstrumentsPainter(
                                  ruler: _ruler,
                                  protractor: _protractor,
                                  isDark: currentPage.background.isDark,
                                  repaint: _instrumentsTick,
                                ),
                              ),
                            ),
                          ),

                        // Active stroke / gesture in progress
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: _LiveGesturePainter(
                                gesture: _gesture,
                                tool: tool,
                                color: Color(color),
                                width: width,
                                shapeType: shapeType,
                                filled: filled,
                                eraserRadius: eraserRadius,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                builder: (context, child) => Transform(
                  transform: _transformController.value,
                  alignment: Alignment.topLeft,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // --- Pointer routing -------------------------------------------------

  void _onPointerSignal(PointerSignalEvent event, bool isInfinite) {
    if (event is PointerScrollEvent) {
      final keys = HardwareKeyboard.instance;
      if (keys.isControlPressed || keys.isMetaPressed) {
        // Ctrl/Cmd + wheel: zoom around the cursor.
        final factor = event.scrollDelta.dy > 0 ? 0.9 : 1.1;
        _zoomAround(event.localPosition, factor, isInfinite: isInfinite);
      } else if (keys.isShiftPressed) {
        _panBy(Offset(-event.scrollDelta.dy, 0));
      } else {
        _panBy(-event.scrollDelta);
      }
    } else if (event is PointerScaleEvent) {
      _zoomAround(event.localPosition, event.scale, isInfinite: isInfinite);
    }
  }

  bool _isTouchingPlot(Offset canvasPoint) {
    final page = ref.read(whiteboardControllerProvider).project.currentPage;
    return page.plots.any((p) {
      final touchRect = Rect.fromLTRB(
        p.rect.left - 16,
        p.rect.top - 54, // Includes floating toolbar above plot
        p.rect.right + 16,
        p.rect.bottom + 16,
      );
      return touchRect.contains(canvasPoint);
    });
  }

  void _startTwoFinger() {
    final points = _activePointers.values.toList();
    if (points.length < 2) return;
    _lastTwoFingerMidpoint = (points[0] + points[1]) / 2;
    _lastPinchDistance = (points[0] - points[1]).distance;
    _twoFingerActive = true;
  }

  void _onPointerDown(PointerDownEvent event, Rect? selectedBounds) {
    final tool = ref.read(whiteboardControllerProvider).currentTool;
    final isStylus =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    final isMouse = event.kind == PointerDeviceKind.mouse;

    _activePointers[event.pointer] = event.localPosition;

    // Middle mouse button (or right button) pans with any tool.
    if (isMouse &&
        (event.buttons & (kMiddleMouseButton | kSecondaryMouseButton)) != 0) {
      _handPanLastPos = event.localPosition;
      return;
    }

    final canvasPoint = _toCanvasPoint(event.localPosition);

    // Touching an interactive plot or its toolbar: let the plot handle it.
    if (_isTouchingPlot(canvasPoint) && tool != ToolType.select) {
      _drawingPointerId = null;
      return;
    }

    if (tool == ToolType.hand) {
      if (_activePointers.length >= 2) {
        _startTwoFinger();
      } else {
        _handPanLastPos = event.localPosition;
      }
      return;
    }

    // Stylus takes absolute priority for drawing (palm rejection).
    if (isStylus) {
      if (_drawingPointerId != null && !_isDrawingWithStylus) {
        _cancelActiveGesture();
      }
      _drawingPointerId = event.pointer;
      _isDrawingWithStylus = true;
      _drawingStartTime = DateTime.now();
      _handlePointerDown(canvasPoint, event, selectedBounds);
      return;
    }

    // While drawing with stylus, ignore all touch inputs (palm rejection).
    if (_isDrawingWithStylus) return;

    if (_drawingPointerId == null) {
      if (_activePointers.length >= 2) {
        _startTwoFinger();
        return;
      }
      _drawingPointerId = event.pointer;
      _drawingStartTime = DateTime.now();
      _handlePointerDown(canvasPoint, event, selectedBounds);
    } else {
      // A second contact while drawing: a near-simultaneous 2-finger touch
      // means pan/zoom; otherwise it's a palm and the stroke continues.
      final elapsed = _drawingStartTime != null
          ? DateTime.now().difference(_drawingStartTime!).inMilliseconds
          : 999;
      if (elapsed < 120 && _gesture.points.length <= 2) {
        _drawingPointerId = null;
        _cancelActiveGesture();
        _startTwoFinger();
      }
    }
  }

  void _onPointerMove(PointerMoveEvent event, bool isInfinite) {
    _activePointers[event.pointer] = event.localPosition;

    if (_isDrawingWithStylus && event.pointer != _drawingPointerId) return;

    if (_twoFingerActive && _activePointers.length >= 2) {
      final points = _activePointers.values.toList();
      final mid = (points[0] + points[1]) / 2;
      final dist = (points[0] - points[1]).distance;
      if (_lastTwoFingerMidpoint != null) {
        _panBy(mid - _lastTwoFingerMidpoint!);
      }
      _lastTwoFingerMidpoint = mid;
      if (_lastPinchDistance != null && _lastPinchDistance! > 10 && dist > 10) {
        _zoomAround(mid, dist / _lastPinchDistance!, isInfinite: isInfinite);
      }
      _lastPinchDistance = dist;
      return;
    }

    if (_handPanLastPos != null && event.pointer != _drawingPointerId) {
      _panBy(event.localPosition - _handPanLastPos!);
      _handPanLastPos = event.localPosition;
      return;
    }

    if (event.pointer == _drawingPointerId) {
      _handlePointerMove(_toCanvasPoint(event.localPosition), event);
    }
  }

  void _resetPointerTracking(PointerEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.length < 2) {
      _twoFingerActive = false;
      _lastTwoFingerMidpoint = null;
      _lastPinchDistance = null;
    }
    if (_activePointers.isEmpty) {
      _handPanLastPos = null;
      _twoFingerActive = false;
      _drawingPointerId = null;
      _isDrawingWithStylus = false;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer == _drawingPointerId) {
      _handlePointerUp(_toCanvasPoint(event.localPosition));
      _drawingPointerId = null;
      _isDrawingWithStylus = false;
    }
    _resetPointerTracking(event);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _drawingPointerId) {
      final tool = ref.read(whiteboardControllerProvider).currentTool;
      // Commit a substantial stroke rather than losing it.
      if (tool.isDrawingTool && _gesture.points.length >= 2) {
        _handlePointerUp(_toCanvasPoint(event.localPosition));
      } else {
        _cancelActiveGesture();
      }
      _drawingPointerId = null;
      _isDrawingWithStylus = false;
    }
    _resetPointerTracking(event);
  }

  // --- Tool behaviour ----------------------------------------------------

  StrokePoint _point(Offset p, PointerEvent event) => StrokePoint(
    x: p.dx,
    y: p.dy,
    pressure: event.pressure > 0.0 ? event.pressure : 1.0,
    timestamp: DateTime.now().millisecondsSinceEpoch,
  );

  void _handlePointerDown(
    Offset point,
    PointerDownEvent event,
    Rect? selectedBounds,
  ) {
    final state = ref.read(whiteboardControllerProvider);
    final notifier = ref.read(whiteboardControllerProvider.notifier);
    final tool = state.currentTool;
    final isStylus =
        event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;

    // Ruler / protractor: knob turns it, body moves it (a pen on the ruler
    // still draws).
    if (_grabInstrument(point, isStylus: isStylus, tool: tool)) return;

    // On a page, ink, shapes and text start only on the sheet.
    if ((tool.isDrawingTool || tool == ToolType.shape) && _offSheet(point)) {
      return;
    }

    if (tool.isDrawingTool) {
      // Starting next to a ruler edge draws straight along it.
      _rulerSide = _ruler?.edgeNear(point);
      _gesture.points
        ..clear()
        ..add(_point(_snapToRuler(point), event));
      _gesture.changed();
    } else if (tool.isEraser) {
      notifier.beginEraseGesture();
      notifier.eraseAlong(
        point,
        point,
        radius: ref.read(whiteboardControllerProvider).eraserRadius,
      );
      _lastErasePoint = point;
      _gesture.eraser = point;
      _gesture.changed();
    } else if (tool == ToolType.shape) {
      _gesture.shapeStart = point;
      _gesture.shapeEnd = point;
      _gesture.changed();
    } else if (tool == ToolType.laser) {
      _gesture.laser = point;
      _gesture.changed();
    } else if (tool == ToolType.select) {
      final additive = HardwareKeyboard.instance.isShiftPressed;
      _selDrag = _SelDrag.move;
      if (!additive &&
          selectedBounds != null &&
          _grabSelectionHandle(point, selectedBounds)) {
        _isPressingSelection = true;
        _dragStart = point;
      } else if (!additive &&
          selectedBounds != null &&
          selectedBounds.contains(point)) {
        _isPressingSelection = true;
        _dragStart = point;
      } else {
        final hitId = _findObjectAt(point);
        if (hitId != null) {
          if (additive) {
            final next = Set.of(state.selectedObjectIds);
            if (!next.remove(hitId)) next.add(hitId);
            notifier.setSelectedObjects(next);
          } else {
            notifier.setSelectedObjects({hitId});
            _isPressingSelection = true;
            _dragStart = point;
          }
        } else {
          if (!additive) notifier.setSelectedObjects({});
          if (state.lassoSelect) {
            _gesture.lasso = [point];
          } else {
            _gesture.marquee = Rect.fromPoints(point, point);
          }
          _gesture.changed();
        }
      }
    }
  }

  void _handlePointerMove(Offset point, PointerMoveEvent event) {
    final tool = ref.read(whiteboardControllerProvider).currentTool;
    if (_instrumentGrab != null) {
      _dragInstrument(point);
      return;
    }

    if (tool.isDrawingTool) {
      point = _snapToRuler(point);
      if (_gesture.points.isEmpty) return;
      final last = _gesture.points.last;
      // Skip sub-pixel jitter: keeps stroke data lean without visible loss.
      if ((last.x - point.dx).abs() < 0.35 &&
          (last.y - point.dy).abs() < 0.35) {
        return;
      }
      _gesture.points.add(_point(point, event));
      _gesture.changed();
    } else if (tool.isEraser) {
      final from = _lastErasePoint ?? point;
      ref
          .read(whiteboardControllerProvider.notifier)
          .eraseAlong(
            from,
            point,
            radius: ref.read(whiteboardControllerProvider).eraserRadius,
          );
      _lastErasePoint = point;
      _gesture.eraser = point;
      _gesture.changed();
    } else if (tool == ToolType.shape) {
      if (_gesture.shapeStart == null) return;
      _gesture.shapeEnd = point;
      _gesture.changed();
    } else if (tool == ToolType.laser) {
      _gesture.laser = point;
      _gesture.changed();
    } else if (tool == ToolType.select) {
      if (_isPressingSelection && _dragStart != null) {
        final delta = point - _dragStart!;
        if (!_isMovingSelected && delta.distance > 2.0) {
          setState(() => _isMovingSelected = true);
        }
        if (_isMovingSelected) {
          _gesture.xf = _selectionTransform(point, delta);
          _gesture.changed();
        }
      } else if (_gesture.lasso != null) {
        if ((point - _gesture.lasso!.last).distance > 3) {
          _gesture.lasso!.add(point);
          _gesture.changed();
        }
      } else if (_gesture.marquee != null) {
        _gesture.marquee = Rect.fromPoints(_gesture.marquee!.topLeft, point);
        _gesture.changed();
      }
    }
  }

  void _handlePointerUp(Offset point) {
    final state = ref.read(whiteboardControllerProvider);
    final notifier = ref.read(whiteboardControllerProvider.notifier);
    const uuid = Uuid();
    final tool = state.currentTool;
    if (_instrumentGrab != null) {
      _instrumentGrab = null;
      return;
    }

    if (tool.isDrawingTool) {
      final alongRuler = _rulerSide != null;
      _rulerSide = null;
      if (_gesture.points.isNotEmpty) {
        final stroke = Stroke(
          id: uuid.v4(),
          points: List.of(_gesture.points),
          colorValue: state.selectedColorValue,
          width: state.selectedStrokeWidth,
          opacity: tool == ToolType.highlighter
              ? 0.35
              : (tool == ToolType.pencil ? 0.7 : 1.0),
          toolType: tool,
        );
        notifier.addStroke(stroke, recognize: !alongRuler);
      }
      _gesture.points.clear();
      _gesture.changed();
    } else if (tool.isEraser) {
      notifier.endEraseGesture();
      _lastErasePoint = null;
      _gesture.eraser = null;
      _gesture.changed();
    } else if (tool == ToolType.shape) {
      final start = _gesture.shapeStart, end = _gesture.shapeEnd;
      if (start != null && end != null && (end - start).distance > 5.0) {
        notifier.addShape(
          ShapeObject(
            id: uuid.v4(),
            shapeType: state.selectedShapeType,
            start: start,
            end: end,
            strokeColorValue: state.selectedColorValue,
            strokeWidth: state.selectedStrokeWidth,
            fillColorValue: state.isShapeFilled
                ? state.selectedColor.withValues(alpha: 0.25).toARGB32()
                : null,
            isFilled: state.isShapeFilled,
          ),
        );
      }
      _gesture.shapeStart = null;
      _gesture.shapeEnd = null;
      _gesture.changed();
    } else if (tool == ToolType.text) {
      if (_offSheet(point)) return;
      final existing = _findTextAt(point);
      _showTextDialog(position: point, existing: existing);
    } else if (tool == ToolType.laser) {
      _gesture.laser = null;
      _gesture.changed();
    } else if (tool == ToolType.select) {
      if (_gesture.marquee != null) {
        final inMarquee = _findObjectsInsideMarquee(_gesture.marquee!);
        final additive = HardwareKeyboard.instance.isShiftPressed;
        notifier.setSelectedObjects(
          additive ? {...state.selectedObjectIds, ...inMarquee} : inMarquee,
        );
        _gesture.marquee = null;
      }
      if (_gesture.lasso != null) {
        final poly = _gesture.lasso!;
        final inside = poly.length >= 3
            ? _findObjectsInLasso(poly)
            : <String>{};
        final additive = HardwareKeyboard.instance.isShiftPressed;
        notifier.setSelectedObjects(
          additive ? {...state.selectedObjectIds, ...inside} : inside,
        );
        _gesture.lasso = null;
      }
      if (_isMovingSelected) {
        // One undoable step for the whole drag.
        if (_selDrag == _SelDrag.move) {
          notifier.translateSelected(_gesture.xf.translation);
        } else {
          notifier.transformSelected(_gesture.xf);
        }
        setState(() => _isMovingSelected = false);
      } else if (_isPressingSelection) {
        _maybeEditOnDoubleTap(point);
      }
      _gesture.xf = SimilarityTransform.identity;
      _isPressingSelection = false;
      _dragStart = null;
      _gesture.changed();
    }
  }

  void _maybeEditOnDoubleTap(Offset point) {
    final text = _findTextAt(point);
    final now = DateTime.now();
    if (text != null &&
        text.id == _lastTapTextId &&
        _lastTapTime != null &&
        now.difference(_lastTapTime!).inMilliseconds < 400) {
      _lastTapTextId = null;
      _showTextDialog(position: text.position, existing: text);
      return;
    }
    _lastTapTextId = text?.id;
    _lastTapTime = now;
  }

  TextObject? _findTextAt(Offset point) {
    final page = ref.read(whiteboardControllerProvider).project.currentPage;
    for (final text in page.texts.reversed) {
      if (text.hitTest(point)) return text;
    }
    return null;
  }

  String? _findObjectAt(Offset point) {
    final currentPage = ref
        .read(whiteboardControllerProvider)
        .project
        .currentPage;
    for (final text in currentPage.texts.reversed) {
      if (text.hitTest(point)) return text.id;
    }
    for (final stroke in currentPage.strokes.reversed) {
      if (stroke.hitTest(point, threshold: 12.0)) return stroke.id;
    }
    for (final shape in currentPage.shapes.reversed) {
      if (shape.hitTest(point)) return shape.id;
    }
    for (final plot in currentPage.plots.reversed) {
      if (plot.rect.contains(point)) return plot.id;
    }
    for (final img in currentPage.images.reversed) {
      if (img.hitTest(point)) return img.id;
    }
    return null;
  }

  Set<String> _findObjectsInsideMarquee(Rect marquee) {
    final currentPage = ref
        .read(whiteboardControllerProvider)
        .project
        .currentPage;
    final ids = <String>{};
    for (final text in currentPage.texts) {
      if (marquee.overlaps(text.bounds)) ids.add(text.id);
    }
    for (final shape in currentPage.shapes) {
      if (marquee.overlaps(shape.bounds)) ids.add(shape.id);
    }
    for (final stroke in currentPage.strokes) {
      if (marquee.overlaps(stroke.bounds)) ids.add(stroke.id);
    }
    for (final plot in currentPage.plots) {
      if (marquee.overlaps(plot.rect)) ids.add(plot.id);
    }
    for (final img in currentPage.images) {
      if (marquee.overlaps(img.bounds)) ids.add(img.id);
    }
    return ids;
  }

  /// Elements inside a free-hand lasso: ink when most of it is inside,
  /// everything else when its centre is.
  Set<String> _findObjectsInLasso(List<Offset> poly) {
    final page = ref.read(whiteboardControllerProvider).project.currentPage;
    final ids = <String>{};
    bool centre(Rect r) => pointInPolygon(r.center, poly);
    for (final s in page.strokes) {
      final pts = s.points;
      if (pts.isEmpty) continue;
      final step = math.max(1, pts.length ~/ 40);
      var total = 0, inside = 0;
      for (var i = 0; i < pts.length; i += step) {
        total++;
        if (pointInPolygon(pts[i].offset, poly)) inside++;
      }
      if (inside >= total * 0.6) ids.add(s.id);
    }
    for (final e in page.shapes) {
      if (centre(e.bounds)) ids.add(e.id);
    }
    for (final e in page.texts) {
      if (centre(e.bounds)) ids.add(e.id);
    }
    for (final e in page.plots) {
      if (centre(e.rect)) ids.add(e.id);
    }
    for (final e in page.images) {
      if (centre(e.bounds)) ids.add(e.id);
    }
    return ids;
  }

  // --- Selection handles ---------------------------------------------

  /// Board units per screen pixel (handles keep a constant on-screen size).
  double get _px => 1 / _scaleOf(_transformController.value);

  /// Starts a resize (corner) or rotate (knob above the box) drag.
  bool _grabSelectionHandle(Offset point, Rect b) {
    final k = _px;
    final knob = _rotateKnob(b, k);
    if ((point - knob).distance <= 24 * k) {
      _selDrag = _SelDrag.rotate;
      _selPivot = b.center;
      _selStartAngle = (point - _selPivot).direction;
      return true;
    }
    final corners = [b.topLeft, b.topRight, b.bottomRight, b.bottomLeft];
    for (var i = 0; i < 4; i++) {
      if ((point - corners[i]).distance <= 22 * k) {
        _selDrag = _SelDrag.scale;
        _selPivot = corners[(i + 2) % 4];
        _selStartDist = math.max(1, (point - _selPivot).distance);
        return true;
      }
    }
    return false;
  }

  static Offset _rotateKnob(Rect b, double k) =>
      Offset(b.center.dx, b.top - 40 * k);

  SimilarityTransform _selectionTransform(Offset point, Offset delta) {
    switch (_selDrag) {
      case _SelDrag.move:
        return SimilarityTransform.move(delta);
      case _SelDrag.scale:
        final s = ((point - _selPivot).distance / _selStartDist).clamp(
          0.1,
          20.0,
        );
        return SimilarityTransform(pivot: _selPivot, scale: s);
      case _SelDrag.rotate:
        final a = snapAngle((point - _selPivot).direction - _selStartAngle);
        return SimilarityTransform(pivot: _selPivot, rotation: a);
    }
  }

  PlotObject _previewPlot(PlotObject p) => p.transformed(_gesture.xf);

  // --- Ruler & protractor -----------------------------------------------

  bool _grabInstrument(
    Offset p, {
    required bool isStylus,
    required ToolType tool,
  }) {
    final r = _ruler, pr = _protractor;
    if (r == null && pr == null) return false;
    // A pen on the ruler draws (straight along its edge).
    final penDraws = isStylus && tool.isDrawingTool;
    InstrumentGrab? g;
    if (r != null && (p - r.knob).distance <= 30) {
      g = InstrumentGrab.rotateRuler;
    } else if (pr != null && (p - pr.knob).distance <= 30) {
      g = InstrumentGrab.rotateProtractor;
    } else if (r != null && r.contains(p) && !penDraws) {
      g = InstrumentGrab.moveRuler;
    } else if (pr != null && pr.contains(p) && !penDraws) {
      g = InstrumentGrab.moveProtractor;
    }
    if (g == null) return false;
    _instrumentGrab = g;
    _instrumentLast = p;
    if (g == InstrumentGrab.rotateRuler) {
      _instrumentAngleOffset = (p - r!.center).direction - r.angle;
    } else if (g == InstrumentGrab.rotateProtractor) {
      _instrumentAngleOffset = (p - pr!.center).direction - pr.angle;
    }
    return true;
  }

  void _dragInstrument(Offset p) {
    final d = p - _instrumentLast;
    _instrumentLast = p;
    switch (_instrumentGrab!) {
      case InstrumentGrab.moveRuler:
        _ruler!.center += d;
      case InstrumentGrab.moveProtractor:
        _protractor!.center += d;
      case InstrumentGrab.rotateRuler:
        _ruler!.angle = snapAngle(
          (p - _ruler!.center).direction - _instrumentAngleOffset,
        );
      case InstrumentGrab.rotateProtractor:
        _protractor!.angle = snapAngle(
          (p - _protractor!.center).direction - _instrumentAngleOffset,
        );
    }
    _instrumentsTick.value++;
  }

  Offset _snapToRuler(Offset p) {
    final side = _rulerSide, r = _ruler;
    if (side == null || r == null) return p;
    final w = ref.read(whiteboardControllerProvider).selectedStrokeWidth;
    return r.projectOnEdge(p, side, w / 2 + 1);
  }

  Future<void> _showTextDialog({
    required Offset position,
    TextObject? existing,
  }) async {
    final content = await showDialog<String>(
      context: context,
      builder: (ctx) => _TextEditDialog(
        initialText: existing?.text ?? '',
        isEdit: existing != null,
      ),
    );
    if (content == null || !mounted) return; // cancelled
    final notifier = ref.read(whiteboardControllerProvider.notifier);
    if (existing != null) {
      if (content.isEmpty) {
        notifier.setSelectedObjects({existing.id});
        notifier.deleteSelected();
      } else if (content != existing.text) {
        notifier.updateText(existing, existing.copyWith(text: content));
      }
    } else if (content.isNotEmpty) {
      final state = ref.read(whiteboardControllerProvider);
      notifier.addText(
        TextObject(
          id: const Uuid().v4(),
          text: content,
          position: position,
          fontSize: state.selectedFontSize,
          colorValue: state.selectedColorValue,
        ),
      );
    }
  }
}

/// Add / edit text dialog. Owns its controller so it is disposed only after
/// the dialog's exit animation finishes.
class _TextEditDialog extends StatefulWidget {
  final String initialText;
  final bool isEdit;
  const _TextEditDialog({required this.initialText, required this.isEdit});

  @override
  State<_TextEditDialog> createState() => _TextEditDialogState();
}

class _TextEditDialogState extends State<_TextEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.isEdit ? 'Edit Text' : 'Add Text Note'),
      content: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter, control: true):
              _submit,
          const SingleActivator(LogicalKeyboardKey.enter, meta: true): _submit,
        },
        child: TextField(
          controller: _controller,
          autofocus: true,
          maxLines: 4,
          decoration: InputDecoration(
            hintText: 'Type lesson note or equation...',
            helperText: widget.isEdit
                ? 'Clear the text to delete it. Ctrl+Enter to save.'
                : 'Ctrl+Enter to add.',
            border: const OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.isEdit ? 'Save' : 'Add to Board'),
        ),
      ],
    );
  }
}

/// An imported PDF page drawn at its place on the board, scaling with zoom.
/// Pages are rendered on first view (a white page with a small spinner shows
/// meanwhile; drawing works throughout), and the neighbouring pages are
/// prefetched so flipping pages is instant.
class _PdfPageImage extends StatefulWidget {
  final PdfPageAttachment pdf;
  final List<PdfPageAttachment> neighbours;
  const _PdfPageImage({
    super.key,
    required this.pdf,
    this.neighbours = const [],
  });

  @override
  State<_PdfPageImage> createState() => _PdfPageImageState();
}

class _PdfPageImageState extends State<_PdfPageImage> {
  String? _path;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _PdfPageImage old) {
    super.didUpdateWidget(old);
    if (old.pdf.imagePath != widget.pdf.imagePath) _load();
  }

  void _load() {
    final renderer = PdfPageRenderer.instance;
    _failed = false;
    _path = renderer.cachedImagePath(widget.pdf);
    if (_path == null) {
      final target = widget.pdf.imagePath;
      renderer.ensureImage(widget.pdf).then((path) {
        if (!mounted || widget.pdf.imagePath != target) return;
        setState(() {
          _path = path;
          _failed = path == null;
        });
        renderer.prefetch(widget.neighbours);
      });
    } else {
      renderer.prefetch(widget.neighbours);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pdf = widget.pdf;
    Widget message(String text) => Container(
      color: Colors.white,
      alignment: Alignment.center,
      child: Text(
        text,
        style: const TextStyle(color: Color(0xFF6B7280), fontSize: 18),
      ),
    );
    final Widget child;
    if (_path != null) {
      child = Image.file(
        File(_path!),
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) =>
            message('PDF page ${pdf.pageIndex + 1} could not be loaded'),
      );
    } else if (_failed) {
      child = message('PDF page ${pdf.pageIndex + 1} could not be loaded');
    } else {
      child = Container(
        color: Colors.white,
        alignment: Alignment.topCenter,
        padding: const EdgeInsets.only(top: 40),
        child: const SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      );
    }
    return Positioned.fromRect(
      rect: pdf.rect,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: Color(0x22000000),
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Paints in-progress ink, shape previews, eraser and laser cursors.
/// Repaints from [_LiveGesture] notifications without widget rebuilds.
class _LiveGesturePainter extends CustomPainter {
  final _LiveGesture gesture;
  final ToolType tool;
  final Color color;
  final double width;
  final ShapeType shapeType;
  final bool filled;
  final double eraserRadius;

  _LiveGesturePainter({
    required this.gesture,
    required this.tool,
    required this.color,
    required this.width,
    required this.shapeType,
    required this.filled,
    required this.eraserRadius,
  }) : super(repaint: gesture);

  @override
  void paint(Canvas canvas, Size size) {
    ActiveStrokePainter(
      activePoints: gesture.points.isNotEmpty ? gesture.points : null,
      toolType: tool,
      color: color,
      width: width,
      opacity: tool == ToolType.highlighter
          ? 0.35
          : (tool == ToolType.pencil ? 0.7 : 1.0),
      activeShapeType: tool == ToolType.shape ? shapeType : null,
      shapeStart: gesture.shapeStart,
      shapeEnd: gesture.shapeEnd,
      isShapeFilled: filled,
      eraserPosition: gesture.eraser,
      eraserRadius: eraserRadius,
      laserPosition: gesture.laser,
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _LiveGesturePainter old) =>
      old.tool != tool ||
      old.color != color ||
      old.width != width ||
      old.shapeType != shapeType ||
      old.filled != filled ||
      old.eraserRadius != eraserRadius ||
      !identical(old.gesture, gesture);
}

class _LiveSelectionPainter extends CustomPainter {
  final _LiveGesture gesture;
  final Rect? bounds;
  final bool isDragging;
  final TransformationController view;

  _LiveSelectionPainter({
    required this.gesture,
    required this.bounds,
    required this.isDragging,
    required this.view,
  }) : super(repaint: Listenable.merge([gesture, view]));

  @override
  void paint(Canvas canvas, Size size) {
    SelectionPainter(selectionMarquee: gesture.marquee).paint(canvas, size);
    final k = 1 / view.value.entry(0, 0).abs();
    const blue = Color(0xFF2563EB);

    final lasso = gesture.lasso;
    if (lasso != null && lasso.length > 1) {
      final path = Path()..addPolygon(lasso, true);
      canvas.drawPath(path, Paint()..color = const Color(0x1F3B82F6));
      canvas.drawPath(
        path,
        Paint()
          ..color = blue
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6 * k,
      );
    }

    final b = bounds;
    if (b == null) return;
    final xf = gesture.xf;
    final corners = [
      for (final c in [b.topLeft, b.topRight, b.bottomRight, b.bottomLeft])
        xf.apply(c),
    ];
    final line = Paint()
      ..color = blue
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * k;
    canvas.drawPath(Path()..addPolygon(corners, true), line);
    // Resize handles at the corners, rotate knob above the top edge.
    final topMid = xf.apply(b.topCenter);
    final knob = xf.apply(_WhiteboardCanvasState._rotateKnob(b, k));
    canvas.drawLine(topMid, knob, line);
    final fill = Paint()..color = Colors.white;
    for (final c in corners) {
      canvas.drawCircle(c, 7 * k, fill);
      canvas.drawCircle(c, 7 * k, line..strokeWidth = 2 * k);
    }
    canvas.drawCircle(knob, 11 * k, Paint()..color = blue);
    final arrow = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * k
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: knob, radius: 5 * k),
      -2.4,
      4.4,
      false,
      arrow,
    );
  }

  @override
  bool shouldRepaint(covariant _LiveSelectionPainter old) =>
      old.bounds != bounds || old.isDragging != isDragging;
}

/// Paints the selected elements at the current drag offset while the
/// originals are hidden, so dragging never rewrites the page per frame.
class _DragPreviewPainter extends CustomPainter {
  final _LiveGesture gesture;
  final List<Stroke> strokes;
  final List<ShapeObject> shapes;
  final List<TextObject> texts;

  _DragPreviewPainter({
    required this.gesture,
    required PageModel page,
    required Set<String> ids,
  }) : strokes = page.strokes.where((e) => ids.contains(e.id)).toList(),
       shapes = page.shapes.where((e) => ids.contains(e.id)).toList(),
       texts = page.texts.where((e) => ids.contains(e.id)).toList(),
       super(repaint: gesture);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.transform(gesture.xf.matrix.storage);
    BoardPainter.paintElements(
      canvas,
      strokes: strokes,
      shapes: shapes,
      texts: texts,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DragPreviewPainter old) => true;
}

/// Clips board content to the page sheet (scene coordinates).
class _SheetClipper extends CustomClipper<Rect> {
  final Rect sheet;
  const _SheetClipper(this.sheet);

  @override
  Rect getClip(Size size) => sheet;

  @override
  bool shouldReclip(_SheetClipper oldClipper) => oldClipper.sheet != sheet;
}

enum _SelDrag { move, scale, rotate }

/// A picture on the board, turned about its centre.
class _BoardImage extends StatelessWidget {
  final ImageObject image;
  const _BoardImage({super.key, required this.image});

  @override
  Widget build(BuildContext context) {
    final path = AssetStore.resolve(image.path);
    final placeholder = Container(
      color: const Color(0x14000000),
      alignment: Alignment.center,
      child: const Icon(Icons.image_outlined, color: Colors.grey),
    );
    return Positioned.fromRect(
      rect: image.rect,
      child: IgnorePointer(
        child: Transform.rotate(
          angle: image.rotation,
          child: path == null
              ? placeholder
              : Image.file(
                  File(path),
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) => placeholder,
                ),
        ),
      ),
    );
  }
}
