import 'package:companion_ui/src/icons/companion_icon.dart';
import 'package:companion_ui/src/icons/companion_icons.dart';
import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_tap.dart';
import 'package:material_ui/material_ui.dart';

/// A tab: its picture, which only a phone shows, and its word.
typedef CompanionTab = ({CompanionIcons icon, String label});

/// The row of tabs above the page of a wide screen.
class CompanionTopTabs extends StatelessWidget {
  /// Creates a [CompanionTopTabs].
  const new({
    required this.label,
    required this.tabs,
    required this.current,
    required this.onOpen,
    this.trailing,
    super.key,
  });

  /// What a screen reader calls the row.
  final String label;

  /// The tabs, in their order.
  final List<CompanionTab> tabs;

  /// The place of the chosen one.
  final int current;

  /// Called with the place of the one that was tapped, the chosen one too.
  final ValueChanged<int> onOpen;

  /// At the other end of the row, such as whether the console is on.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    // A short screen, 1280x800 with its system bars, gives the page more room.
    final short = MediaQuery.heightOf(context) <= 790;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        scale(18),
        scale(short ? 4 : 10),
        scale(18),
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: _TabRow(
              label: label,
              spacing: scale(4),
              children: [
                for (final (index, tab) in tabs.indexed)
                  Flexible(
                    child: CompanionTap(
                      onTap: () => onOpen(index),
                      selected: index == current,
                      radius: context.spacing.pill,
                      ground: index == current
                          ? colors.raised
                          : Colors.transparent,
                      minSize: Size(44, scale(short ? 44 : 46)),
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: scale(17)),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              tab.label,
                              style: context.type.button.copyWith(
                                color: index == current
                                    ? colors.ink
                                    : colors.sub,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// The bar of tabs below the page of a phone.
class CompanionBottomTabs extends StatelessWidget {
  /// Creates a [CompanionBottomTabs].
  const new({
    required this.label,
    required this.tabs,
    required this.current,
    required this.onOpen,
    super.key,
  });

  /// What a screen reader calls the bar.
  final String label;

  /// The tabs, in their order.
  final List<CompanionTab> tabs;

  /// The place of the chosen one.
  final int current;

  /// Called with the place of the one that was tapped, the chosen one too.
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ColoredBox(
      color: colors.well,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: _TabRow(
            label: label,
            spacing: 2,
            children: [
              for (final (index, tab) in tabs.indexed)
                Expanded(
                  child: CompanionTap(
                    onTap: () => onOpen(index),
                    selected: index == current,
                    radius: 15,
                    minSize: const Size(0, 58),
                    child: _BottomTab(
                      tab: tab,
                      color: index == current ? colors.ink : colors.sub,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class const _BottomTab({
  required final CompanionTab tab,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    spacing: 4,
    children: [
      CompanionIcon(tab.icon, size: 23, color: color),
      // "Canciones" is a little wider than a sixth of a small phone.
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          tab.label,
          maxLines: 1,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
        ),
      ),
    ],
  );
}

/// What both share: a name for screen readers, and labels that stop growing
/// where six of them no longer fit beside each other.
class const _TabRow({
  required final String label,
  required final double spacing,
  required final List<Widget> children,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      label: label,
      child: Row(spacing: spacing, children: children),
    ),
  );
}
