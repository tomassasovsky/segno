import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/theme/theme.dart';

/// One choice in a [LoopSelect] or [LoopMenu].
class LoopSelectItem<T> {
  /// Creates a choice. [key] lands on the menu row so tests can tap it.
  const new({
    required this.value,
    required this.label,
    this.enabled = true,
    this.key,
  });

  /// What choosing this row selects.
  final T value;

  /// The row's name.
  final String label;

  /// Whether the row can be chosen right now.
  final bool enabled;

  /// The menu row's key.
  final Key? key;
}

/// Builds the control that opens a [LoopMenu]: toggle the menu, and read
/// whether it is showing, through [controller].
typedef LoopMenuAnchorBuilder = Widget Function(
  BuildContext context,
  MenuController controller,
);

/// The app's one pick-one menu: Flutter's [MenuAnchor] drawn in the surface
/// tokens, anchored below whatever [builder] draws.
///
/// Rows are 64 tall with 24 px labels in the UI face; the current value is
/// filled blue with a check, and the focused or hovered row carries the sky
/// encoder outline. Opening focuses the current row, so arrows move, Enter
/// chooses and Escape closes — the traversal the physical encoder will drive.
class LoopMenu<T> extends StatefulWidget {
  /// Creates a menu anchored on [builder].
  const new({
    required this.value,
    required this.items,
    required this.onSelected,
    required this.builder,
    this.width = 240,
    this.childFocusNode,
    super.key,
  });

  /// The current choice: its row is marked.
  final T value;

  /// The choices, top to bottom.
  final List<LoopSelectItem<T>> items;

  /// Called with the chosen value; the menu closes itself.
  final ValueChanged<T> onSelected;

  /// Draws the anchor.
  final LoopMenuAnchorBuilder builder;

  /// The menu's minimum width.
  final double width;

  /// The anchor's focus node, so focus returns to it when the menu closes.
  final FocusNode? childFocusNode;

  @override
  State<LoopMenu<T>> createState() => _LoopMenuState<T>();
}

class _LoopMenuState<T> extends State<LoopMenu<T>> {
  final _controller = MenuController();

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return MenuAnchor(
      controller: _controller,
      childFocusNode: widget.childFocusNode,
      // An outside tap only closes the menu, as the modal menus it replaces
      // did; it must not also land on the stage or page underneath.
      consumeOutsideTap: true,
      alignmentOffset: const Offset(0, 8),
      // Rebuilds the anchor so it can draw itself open or closed.
      onOpen: () => setState(() {}),
      onClose: () => setState(() {}),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(surface.cardHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(surface.dropShadow),
        elevation: const WidgetStatePropertyAll(8),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        minimumSize: WidgetStatePropertyAll(Size(widget.width, 0)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: surface.borderSubtle),
          ),
        ),
      ),
      menuChildren: [
        for (final item in widget.items)
          _LoopMenuRow<T>(
            item: item,
            selected: item.value == widget.value,
            onSelected: widget.onSelected,
          ),
      ],
      builder: (context, controller, _) => widget.builder(context, controller),
    );
  }
}

/// One row of a [LoopMenu]: [item]'s label, filled and checked when it is
/// the current choice.
class _LoopMenuRow<T> extends StatefulWidget {
  const new({
    required this.item,
    required this.selected,
    required this.onSelected,
  });

  final LoopSelectItem<T> item;

  /// Whether [item] is the current choice.
  final bool selected;

  final ValueChanged<T> onSelected;

  @override
  State<_LoopMenuRow<T>> createState() => _LoopMenuRowState<T>();
}

class _LoopMenuRowState<T> extends State<_LoopMenuRow<T>> {
  final _focus = FocusNode(debugLabel: 'LoopMenuRow');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final item = widget.item;
    final selected = widget.selected;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: FocusRing(
        radius: 6,
        gap: FocusRing.inside,
        focusNode: _focus,
        child: MenuItemButton(
          key: item.key,
          focusNode: _focus,
          autofocus: selected,
          onPressed: item.enabled ? () => widget.onSelected(item.value) : null,
          style: ButtonStyle(
            fixedSize: const WidgetStatePropertyAll(Size.fromHeight(64)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 20),
            ),
            backgroundColor: WidgetStatePropertyAll(
              selected ? surface.accentSurface : Colors.transparent,
            ),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.disabled)
                  ? surface.textPrimary.withValues(
                      alpha: surface.disabledOpacity,
                    )
                  : surface.textPrimary,
            ),
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.hovered)
                  ? BorderSide(color: surface.encoderFocus, width: 2)
                  : BorderSide.none,
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
            ),
          ),
          trailingIcon: selected
              ? Padding(
                  padding: const EdgeInsets.only(left: 24),
                  child: Icon(
                    LucideIcons.check,
                    size: 24,
                    color: surface.accent,
                  ),
                )
              : null,
          child: AppText(
            item.label,
            // The face is named rather than inherited, so the menu reads the
            // same over the stage, whose theme sets the legend face, as over
            // every page (#1524).
            style: const TextStyle(
              fontFamily: SurfaceTheme.displayFont,
              fontSize: 24,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// The app's dropdown: a card showing the current choice's label and a
/// chevron, opening a [LoopMenu] of the choices below itself.
class LoopSelect<T> extends StatefulWidget {
  /// Creates a select showing [value]'s label.
  const new({
    required this.value,
    required this.items,
    required this.onSelected,
    this.width = 240,
    this.height = 64,
    this.enabled = true,
    super.key,
  });

  /// The current choice.
  final T value;

  /// The choices, top to bottom; one of them carries [value].
  final List<LoopSelectItem<T>> items;

  /// Called with the chosen value.
  final ValueChanged<T> onSelected;

  /// The trigger's width, and the menu's minimum.
  final double width;

  /// The trigger's height.
  final double height;

  /// Whether the select opens.
  final bool enabled;

  @override
  State<LoopSelect<T>> createState() => _LoopSelectState<T>();
}

class _LoopSelectState<T> extends State<LoopSelect<T>> {
  final _focus = FocusNode(debugLabel: 'LoopSelect');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final label =
        widget.items
            .where((item) => item.value == widget.value)
            .firstOrNull
            ?.label ??
        '';
    return LoopMenu<T>(
      value: widget.value,
      items: widget.items,
      onSelected: widget.onSelected,
      width: widget.width,
      childFocusNode: _focus,
      builder: (context, controller) {
        final open = controller.isOpen;
        return Semantics(
          button: true,
          enabled: widget.enabled,
          expanded: open,
          label: label,
          excludeSemantics: true,
          child: Opacity(
            opacity: widget.enabled ? 1 : surface.disabledOpacity,
            child: Material(
              color: surface.card,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: open ? surface.accent : surface.borderSubtle,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                focusNode: _focus,
                canRequestFocus: widget.enabled,
                onTap: widget.enabled
                    ? () => open ? controller.close() : controller.open()
                    : null,
                child: FocusRing(
                  radius: 8,
                  gap: FocusRing.inside,
                  child: SizedBox(
                    width: widget.width,
                    height: widget.height,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: [
                          Expanded(
                            // A translation longer than the box scales down
                            // rather than overflowing.
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: AppText(
                                label,
                                style: TextStyle(
                                  fontFamily: SurfaceTheme.displayFont,
                                  color: surface.textPrimary,
                                  fontSize: 24,
                                  height: 1,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Icon(
                            open
                                ? LucideIcons.chevronUp
                                : LucideIcons.chevronDown,
                            size: 28,
                            color: surface.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
