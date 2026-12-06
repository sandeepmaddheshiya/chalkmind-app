import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/background_style.dart';
import '../models/tool_type.dart';
import '../state/whiteboard_notifier.dart';
import '../state/whiteboard_state.dart';

/// Whether [tool] has an options panel (opened by tapping it again).
bool toolHasOptions(ToolType tool) =>
    tool.isDrawingTool ||
    tool.isEraser ||
    tool == ToolType.shape ||
    tool == ToolType.text ||
    tool == ToolType.select;

/// The options for one tool only: pens get colour and thickness, the eraser
/// its mode and size, shapes their type and fill, text its size.
class ToolOptionsPanel extends ConsumerWidget {
  final ToolType tool;
  final VoidCallback onClose;
  final double maxWidth;
  final double maxHeight;

  const ToolOptionsPanel({
    super.key,
    required this.tool,
    required this.onClose,
    this.maxWidth = 300,
    this.maxHeight = 600,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final title = tool.isEraser ? 'Eraser' : tool.displayName;

    return Material(
      color: isDark ? const Color(0xFF1F2937) : Colors.white,
      elevation: 12,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(300, maxWidth),
          maxHeight: maxHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 4, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$title options',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: _body(context, ref),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, WidgetRef ref) {
    if (tool.isEraser) return const _EraserOptions();
    if (tool == ToolType.shape) return const _ShapeOptions();
    if (tool == ToolType.text) return const _TextOptions();
    if (tool == ToolType.select) return const _SelectOptions();
    return _InkOptions(tool: tool);
  }
}

// ---------------------------------------------------------------------------
// Per-tool bodies

class _InkOptions extends ConsumerWidget {
  final ToolType tool;
  const _InkOptions({required this.tool});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whiteboardControllerProvider);
    final n = ref.read(whiteboardControllerProvider.notifier);
    final highlighter = tool == ToolType.highlighter;
    final (min, max, presets) = switch (tool) {
      ToolType.highlighter => (
        8.0,
        40.0,
        const [(14.0, 'Fine'), (22.0, 'Medium'), (32.0, 'Broad')],
      ),
      ToolType.marker => (
        4.0,
        24.0,
        const [(6.0, 'Fine'), (8.0, 'Medium'), (12.0, 'Bold'), (18.0, 'Thick')],
      ),
      ToolType.pencil => (
        1.0,
        8.0,
        const [(1.5, 'Fine'), (2.0, 'Medium'), (3.0, 'Bold'), (5.0, 'Soft')],
      ),
      _ => (
        1.0,
        16.0,
        const [(2.0, 'Fine'), (3.5, 'Medium'), (6.0, 'Bold'), (12.0, 'Thick')],
      ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Label('Colour'),
        _ColorRow(
          palette: highlighter
              ? WhiteboardState.highlighterPalette
              : WhiteboardState.standardPalette,
          selected: s.selectedColorValue,
          onPick: n.setColor,
        ),
        const SizedBox(height: 14),
        _SizeSlider(
          label: 'Thickness',
          value: s.selectedStrokeWidth,
          min: min,
          max: max,
          unit: 'pt',
          onChanged: n.setStrokeWidth,
          preview: _Dot(
            size: s.selectedStrokeWidth,
            color: s.selectedColor.withValues(alpha: highlighter ? 0.5 : 1),
          ),
        ),
        _PresetChips(
          presets: presets,
          value: s.selectedStrokeWidth,
          onPick: n.setStrokeWidth,
        ),
      ],
    );
  }
}

class _EraserOptions extends ConsumerWidget {
  const _EraserOptions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whiteboardControllerProvider);
    final n = ref.read(whiteboardControllerProvider.notifier);
    final partial = s.currentTool == ToolType.areaEraser;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Label('Erase'),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.auto_fix_normal_rounded, size: 16),
                label: Text('Whole stroke', style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.cleaning_services_rounded, size: 16),
                label: Text('Partial', style: TextStyle(fontSize: 12)),
              ),
            ],
            selected: {partial},
            onSelectionChanged: (v) => n.setTool(
              v.first ? ToolType.areaEraser : ToolType.strokeEraser,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          partial
              ? 'Rubs out only the ink under your finger.'
              : 'Removes any stroke you touch, in one go.',
          style: const TextStyle(fontSize: 11, color: Colors.grey),
        ),
        const SizedBox(height: 14),
        _SizeSlider(
          label: 'Size',
          value: s.eraserRadius,
          min: 6,
          max: 60,
          unit: '',
          onChanged: n.setEraserRadius,
          preview: _Dot(
            size: s.eraserRadius * 0.45,
            color: Colors.grey,
            outline: true,
          ),
        ),
        _PresetChips(
          presets: const [(10.0, 'Small'), (18.0, 'Medium'), (36.0, 'Large')],
          value: s.eraserRadius,
          onPick: n.setEraserRadius,
        ),
      ],
    );
  }
}

class _ShapeOptions extends ConsumerWidget {
  const _ShapeOptions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whiteboardControllerProvider);
    final n = ref.read(whiteboardControllerProvider.notifier);
    final primary = Theme.of(context).colorScheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Label('Shape'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final t in ShapeType.values)
              Tooltip(
                message: t.displayName,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => n.setShapeType(t),
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: s.selectedShapeType == t
                          ? primary.withValues(alpha: 0.15)
                          : null,
                      border: Border.all(
                        color: s.selectedShapeType == t
                            ? primary
                            : Colors.grey.withValues(alpha: 0.35),
                        width: s.selectedShapeType == t ? 1.5 : 1,
                      ),
                    ),
                    child: CustomPaint(
                      painter: _ShapeGlyph(
                        t,
                        s.selectedShapeType == t ? primary : Colors.grey,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        const _Label('Colour'),
        _ColorRow(
          palette: WhiteboardState.standardPalette,
          selected: s.selectedColorValue,
          onPick: n.setColor,
        ),
        const SizedBox(height: 14),
        _SizeSlider(
          label: 'Line width',
          value: s.selectedStrokeWidth,
          min: 1,
          max: 16,
          unit: 'pt',
          onChanged: n.setStrokeWidth,
          preview: _Dot(size: s.selectedStrokeWidth, color: s.selectedColor),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Fill shape', style: TextStyle(fontSize: 13)),
          value: s.isShapeFilled,
          onChanged: (_) => n.toggleShapeFilled(),
        ),
      ],
    );
  }
}

class _SelectOptions extends ConsumerWidget {
  const _SelectOptions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lasso = ref.watch(
      whiteboardControllerProvider.select((s) => s.lassoSelect),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Label('Select by'),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: true,
                icon: Icon(Icons.gesture_rounded, size: 16),
                label: Text('Lasso', style: TextStyle(fontSize: 12)),
              ),
              ButtonSegment(
                value: false,
                icon: Icon(Icons.crop_square_rounded, size: 16),
                label: Text('Rectangle', style: TextStyle(fontSize: 12)),
              ),
            ],
            selected: {lasso},
            onSelectionChanged: (v) => ref
                .read(whiteboardControllerProvider.notifier)
                .setLassoSelect(v.first),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          lasso
              ? 'Draw a loop around what you want to select.'
              : 'Drag a box over what you want to select.',
          style: const TextStyle(fontSize: 11, color: Colors.grey),
        ),
        const SizedBox(height: 6),
        const Text(
          'Then drag a corner dot to resize, the round handle on top to '
          'rotate, or use the bar below to recolour.',
          style: TextStyle(fontSize: 11, color: Colors.grey),
        ),
      ],
    );
  }
}

class _TextOptions extends ConsumerWidget {
  const _TextOptions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whiteboardControllerProvider);
    final n = ref.read(whiteboardControllerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Label('Colour'),
        _ColorRow(
          palette: WhiteboardState.standardPalette,
          selected: s.selectedColorValue,
          onPick: n.setColor,
        ),
        const SizedBox(height: 14),
        _SizeSlider(
          label: 'Text size',
          value: s.selectedFontSize,
          min: 12,
          max: 72,
          unit: 'pt',
          onChanged: n.setFontSize,
          preview: Text(
            'Aa',
            style: TextStyle(
              fontSize: (s.selectedFontSize * 0.5).clamp(10, 22).toDouble(),
              color: s.selectedColor.computeLuminance() > 0.8
                  ? Colors.grey
                  : s.selectedColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        _PresetChips(
          presets: const [
            (16.0, 'Small'),
            (22.0, 'Normal'),
            (32.0, 'Large'),
            (48.0, 'Title'),
          ],
          value: s.selectedFontSize,
          onPick: n.setFontSize,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Page & background (opened from the menu, not from a tool)

/// Shows the page background and canvas mode settings as a bottom sheet.
Future<void> showPageSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => const SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: _PageSettings(),
      ),
    ),
  );
}

class _PageSettings extends ConsumerWidget {
  const _PageSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whiteboardControllerProvider);
    final n = ref.read(whiteboardControllerProvider.notifier);
    final bg = s.project.currentPage.background;
    final primary = Theme.of(context).colorScheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Page & background',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 16),
        const _Label('Pattern'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final style in BackgroundStyle.values)
              ChoiceChip(
                label: Text(style.displayName),
                selected: bg.style == style,
                onSelected: (_) => n.setBackground(bg.copyWith(style: style)),
              ),
          ],
        ),
        if (bg.style != BackgroundStyle.plain) ...[
          const SizedBox(height: 10),
          _SizeSlider(
            label: 'Spacing',
            value: bg.spacing.clamp(16.0, 72.0),
            min: 16,
            max: 72,
            unit: 'pt',
            divisions: 14,
            onChanged: (v) => n.setBackground(bg.copyWith(spacing: v)),
          ),
        ],
        const SizedBox(height: 14),
        const _Label('Paper colour'),
        Wrap(
          spacing: 10,
          children: [
            for (final c in CanvasBackground.presetColors)
              GestureDetector(
                onTap: () => n.setBackground(bg.copyWith(colorValue: c)),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Color(c),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: bg.colorValue == c
                          ? primary
                          : Colors.grey.shade400,
                      width: bg.colorValue == c ? 2.5 : 1,
                    ),
                  ),
                  child: bg.colorValue == c
                      ? Icon(
                          Icons.check,
                          size: 16,
                          color: Color(c).computeLuminance() > 0.5
                              ? Colors.black87
                              : Colors.white,
                        )
                      : null,
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        const _Label('Canvas'),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.auto_stories_rounded, size: 16),
                label: Text('Pages'),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.all_inclusive_rounded, size: 16),
                label: Text('Infinite'),
              ),
            ],
            selected: {s.isInfiniteCanvas},
            onSelectionChanged: (v) => n.setInfiniteCanvas(v.first),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          s.isInfiniteCanvas
              ? 'One boundless board you can pan and zoom freely.'
              : 'Neat page sheets you can flip through like a notebook.',
          style: const TextStyle(fontSize: 12, color: Colors.grey),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Small building blocks

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
  );
}

class _ColorRow extends StatelessWidget {
  final List<int> palette;
  final int selected;
  final ValueChanged<int> onPick;

  const _ColorRow({
    required this.palette,
    required this.selected,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final c in palette)
          GestureDetector(
            onTap: () => onPick(c),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: Color(c),
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected == c
                      ? primary
                      : (Color(c).computeLuminance() > 0.8
                            ? Colors.grey.shade400
                            : Colors.transparent),
                  width: selected == c ? 3 : 1,
                ),
              ),
              child: selected == c
                  ? Icon(
                      Icons.check,
                      size: 16,
                      color: Color(c).computeLuminance() > 0.5
                          ? Colors.black87
                          : Colors.white,
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}

class _SizeSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final String unit;
  final int? divisions;
  final ValueChanged<double> onChanged;
  final Widget? preview;

  const _SizeSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.unit,
    required this.onChanged,
    this.divisions,
    this.preview,
  });

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(min, max).toDouble();
    final shown = v == v.roundToDouble()
        ? '${v.round()}'
        : v.toStringAsFixed(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _Label(label)),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                unit.isEmpty ? shown : '$shown $unit',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Slider(
                value: v,
                min: min,
                max: max,
                divisions: divisions,
                // Smooth slider (no tick dots), snapped to half steps.
                onChanged: divisions != null
                    ? onChanged
                    : (x) => onChanged((x * 2).roundToDouble() / 2),
              ),
            ),
            if (preview != null)
              SizedBox(width: 36, height: 36, child: Center(child: preview)),
          ],
        ),
      ],
    );
  }
}

class _PresetChips extends StatelessWidget {
  final List<(double, String)> presets;
  final double value;
  final ValueChanged<double> onPick;

  const _PresetChips({
    required this.presets,
    required this.value,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final p in presets)
          ChoiceChip(
            label: Text(p.$2, style: const TextStyle(fontSize: 12)),
            visualDensity: VisualDensity.compact,
            selected: (value - p.$1).abs() < 0.3,
            onSelected: (_) => onPick(p.$1),
          ),
      ],
    );
  }
}

class _Dot extends StatelessWidget {
  final double size;
  final Color color;
  final bool outline;
  const _Dot({required this.size, required this.color, this.outline = false});

  @override
  Widget build(BuildContext context) {
    final d = size.clamp(2.0, 30.0);
    return Container(
      width: d,
      height: d,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: outline ? null : color,
        border: outline ? Border.all(color: color, width: 1.5) : null,
      ),
    );
  }
}

/// Small drawing of a [ShapeType] for the shape picker.
class _ShapeGlyph extends CustomPainter {
  final ShapeType type;
  final Color color;
  _ShapeGlyph(this.type, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final c = size.center(Offset.zero);
    const r = 12.0;

    Path polygon(int n, {double start = -math.pi / 2, double inner = 0}) {
      final path = Path();
      final pts = inner > 0 ? n * 2 : n;
      for (var i = 0; i < pts; i++) {
        final rr = inner > 0 && i.isOdd ? inner : r;
        final a = start + i * 2 * math.pi / pts;
        final o = c + Offset(math.cos(a), math.sin(a)) * rr;
        i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
      return path..close();
    }

    switch (type) {
      case ShapeType.line:
        canvas.drawLine(
          c + const Offset(-r, r * .6),
          c + const Offset(r, -r * .6),
          p,
        );
      case ShapeType.arrow:
        final a = c + const Offset(-r, 0), b = c + const Offset(r, 0);
        canvas.drawLine(a, b, p);
        canvas.drawLine(b, b + const Offset(-6, -5), p);
        canvas.drawLine(b, b + const Offset(-6, 5), p);
      case ShapeType.rectangle:
        canvas.drawRect(Rect.fromCenter(center: c, width: 24, height: 18), p);
      case ShapeType.circle:
        canvas.drawCircle(c, r, p);
      case ShapeType.triangle:
        canvas.drawPath(polygon(3), p);
      case ShapeType.star:
        canvas.drawPath(polygon(5, inner: r * 0.45), p);
      case ShapeType.diamond:
        canvas.drawPath(polygon(4), p);
      case ShapeType.pentagon:
        canvas.drawPath(polygon(5), p);
      case ShapeType.hexagon:
        canvas.drawPath(polygon(6, start: 0), p);
      case ShapeType.heptagon:
        canvas.drawPath(polygon(7), p);
      case ShapeType.octagon:
        canvas.drawPath(polygon(8, start: math.pi / 8), p);
    }
  }

  @override
  bool shouldRepaint(covariant _ShapeGlyph old) =>
      old.type != type || old.color != color;
}
