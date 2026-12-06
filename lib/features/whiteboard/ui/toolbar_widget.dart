import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/tool_type.dart';
import '../state/whiteboard_notifier.dart';
import 'tool_properties_panel.dart';

class WhiteboardToolbar extends ConsumerWidget {
  /// Opens the options panel for one tool.
  final ValueChanged<ToolType> onOpenOptions;

  /// Called after the user switches to another tool.
  final ValueChanged<ToolType>? onToolChanged;

  /// The tool whose options panel is open, if any.
  final ToolType? optionsOpenFor;
  final VoidCallback? onHideToolbar;
  final GestureDragUpdateCallback? onPanUpdate;

  /// Tallest the toolbar may be; the tool list scrolls beyond it.
  final double maxHeight;

  /// Smaller buttons for phones.
  final bool compact;

  /// Tool buttons per row (more when the screen is short).
  final int columns;

  /// Optional keys on individual tool buttons (tutorial and panel anchor).
  final Map<ToolType, GlobalKey> toolKeys;

  const WhiteboardToolbar({
    super.key,
    required this.onOpenOptions,
    this.onToolChanged,
    this.optionsOpenFor,
    this.onHideToolbar,
    this.onPanUpdate,
    this.maxHeight = double.infinity,
    this.compact = false,
    this.columns = 1,
    this.toolKeys = const {},
  });

  static double _button(bool compact) => compact ? 38 : 42;
  static double _pad(bool compact) => compact ? 4 : 6;

  /// Exact toolbar width for [columns] of tool buttons.
  static double widthFor(bool compact, [int columns = 1]) {
    final b = _button(compact);
    final inner = columns * b + (columns - 1) * 4;
    return (inner < 40 ? 40 : inner) + 2 * _pad(compact) + 2;
  }

  /// Full height of the toolbar with [columns] of buttons.
  static double heightFor(bool compact, int columns) {
    final rows = (tools.length / columns).ceil();
    // handle + tool rows + divider + dock/hide buttons + padding/border
    return 26 +
        rows * (_button(compact) + 4) +
        13 +
        (columns == 1 ? 80 : 40) +
        2 * _pad(compact) +
        2;
  }

  /// Fewest columns (1-3) that show every tool within [maxHeight].
  static int columnsFor(bool compact, double maxHeight) {
    for (var c = 1; c < 3; c++) {
      if (heightFor(compact, c) <= maxHeight) return c;
    }
    return 3;
  }

  static const tools = [
    (ToolType.pen, Icons.edit_rounded, 'Pen (P)'),
    (ToolType.pencil, Icons.mode_edit_outline_rounded, 'Pencil'),
    (ToolType.marker, Icons.brush_rounded, 'Marker (M)'),
    (ToolType.highlighter, Icons.border_color_rounded, 'Highlighter (H)'),
    (ToolType.strokeEraser, Icons.auto_fix_normal_rounded, 'Eraser (E)'),
    (ToolType.shape, Icons.category_rounded, 'Shapes (S)'),
    (ToolType.text, Icons.title_rounded, 'Text (T)'),
    (ToolType.select, Icons.highlight_alt_rounded, 'Select (V)'),
    (ToolType.laser, Icons.flare_rounded, 'Laser (L)'),
    (ToolType.hand, Icons.pan_tool_rounded, 'Pan Canvas (Space)'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(whiteboardControllerProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final current = state.currentTool;
    final divider = Container(
      width: 24,
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: 6),
      color: isDark ? Colors.grey.shade800 : Colors.grey.shade300,
    );

    bool isActive(ToolType t) =>
        t == ToolType.strokeEraser ? current.isEraser : current == t;

    void tap(ToolType t) {
      if (isActive(t)) {
        if (toolHasOptions(t)) onOpenOptions(current);
        return;
      }
      ref.read(whiteboardControllerProvider.notifier).setTool(t);
      onToolChanged?.call(t);
    }

    void longPress(ToolType t) {
      if (!isActive(t)) {
        ref.read(whiteboardControllerProvider.notifier).setTool(t);
        onToolChanged?.call(t);
      }
      if (toolHasOptions(t)) {
        onOpenOptions(ref.read(whiteboardControllerProvider).currentTool);
      }
    }

    return Container(
      width: widthFor(compact, columns),
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: EdgeInsets.all(_pad(compact)),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1F2937) : Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.15),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
        border: Border.all(
          color: isDark ? Colors.grey.shade800 : Colors.grey.shade200,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Drag handle to place the toolbar anywhere
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: onPanUpdate,
            child: Tooltip(
              message: 'Drag to move the toolbar',
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                child: Icon(
                  Icons.drag_indicator_rounded,
                  size: 18,
                  color: isDark ? Colors.white38 : Colors.grey.shade400,
                ),
              ),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                alignment: WrapAlignment.center,
                children: [
                  for (final item in tools)
                    KeyedSubtree(
                      key: toolKeys[item.$1],
                      child: _ToolIconButton(
                        size: _button(compact),
                        icon:
                            item.$1 == ToolType.strokeEraser &&
                                current == ToolType.areaEraser
                            ? Icons.cleaning_services_rounded
                            : item.$2,
                        tooltip: toolHasOptions(item.$1)
                            ? (isActive(item.$1)
                                  ? '${item.$3} - tap again for options'
                                  : '${item.$3} - long-press for options')
                            : item.$3,
                        isSelected: isActive(item.$1),
                        hasOptions: toolHasOptions(item.$1),
                        isOptionsOpen:
                            optionsOpenFor != null &&
                            isActive(item.$1) &&
                            (optionsOpenFor == item.$1 ||
                                (item.$1 == ToolType.strokeEraser &&
                                    optionsOpenFor!.isEraser)),
                        presetColor: state.toolPresets[item.$1]?.color,
                        onPressed: () => tap(item.$1),
                        onLongPress: () => longPress(item.$1),
                      ),
                    ),
                ],
              ),
            ),
          ),
          divider,
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              IconButton(
                icon: Icon(
                  state.isLeftHanded ? Icons.dock_rounded : Icons.dock_outlined,
                  size: 19,
                ),
                tooltip: state.isLeftHanded
                    ? 'Switch to Right-Handed'
                    : 'Switch to Left-Handed',
                visualDensity: VisualDensity.compact,
                onPressed: () => ref
                    .read(whiteboardControllerProvider.notifier)
                    .toggleLeftHanded(),
              ),
              if (onHideToolbar != null)
                IconButton(
                  icon: Icon(
                    Icons.visibility_off_outlined,
                    size: 18,
                    color: isDark ? Colors.white60 : Colors.grey.shade600,
                  ),
                  tooltip: 'Hide Toolbar',
                  visualDensity: VisualDensity.compact,
                  onPressed: onHideToolbar,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ToolIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool isSelected;
  final Color? presetColor;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;
  final bool hasOptions;
  final bool isOptionsOpen;
  final double size;

  const _ToolIconButton({
    required this.icon,
    required this.tooltip,
    required this.isSelected,
    this.presetColor,
    required this.onPressed,
    this.onLongPress,
    this.hasOptions = false,
    this.isOptionsOpen = false,
    this.size = 42,
  });

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: isOptionsOpen
            ? primary.withValues(alpha: 0.28)
            : isSelected
            ? primary.withValues(alpha: 0.15)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onPressed,
          onLongPress: onLongPress,
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: isSelected
                  ? Border.all(color: primary, width: 1.5)
                  : null,
            ),
            child: Stack(
              children: [
                Center(
                  child: Icon(
                    icon,
                    size: size * 0.52,
                    color: isSelected ? primary : Colors.grey.shade600,
                  ),
                ),
                // Corner tick: this tool has its own options.
                if (hasOptions && isSelected)
                  Positioned(
                    right: 2,
                    top: 2,
                    child: Icon(
                      isOptionsOpen
                          ? Icons.arrow_drop_up_rounded
                          : Icons.arrow_drop_down_rounded,
                      size: 14,
                      color: primary,
                    ),
                  ),
                if (presetColor != null)
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: presetColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isDark
                              ? const Color(0xFF1F2937)
                              : Colors.white,
                          width: 1.2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: 2,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
