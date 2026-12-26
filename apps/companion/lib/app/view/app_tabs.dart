import 'package:companion/app/view/app_tab.dart';
import 'package:companion/app/view/tab_icon.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

/// The row of tabs above the page of a wide screen.
class const TopTabs({
  required final AppTab current,
  required final ValueChanged<AppTab> onOpen,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // A short screen, 1280x800 with its system bars, gives the page more room.
    final short = MediaQuery.sizeOf(context).height <= 790;
    return _TabBar(
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, short ? 4 : 10, 18, 0),
        child: Row(
          spacing: 4,
          children: [
            for (final tab in AppTab.values)
              Flexible(
                child: _TopTab(
                  label: tab.label(context.l10n),
                  selected: tab == current,
                  minHeight: short ? 44 : 46,
                  onTap: () => onOpen(tab),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The bar of tabs below the page of a phone.
class const BottomTabs({
  required final AppTab current,
  required final ValueChanged<AppTab> onOpen,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerLowest,
    child: SafeArea(
      top: false,
      child: _TabBar(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            spacing: 2,
            children: [
              for (final tab in AppTab.values)
                Expanded(
                  child: _BottomTab(
                    tab: tab,
                    selected: tab == current,
                    onTap: () => onOpen(tab),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// What both bars share: a name for screen readers, and labels that stop
/// growing where six of them no longer fit beside each other.
class const _TabBar({required final Widget child}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      label: context.l10n.tabsLabel,
      child: child,
    ),
  );
}

class const _TopTab({
  required final String label,
  required final bool selected,
  required final double minHeight,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _TabButton(
      selected: selected,
      shape: const StadiumBorder(),
      ground: selected ? colors.surfaceContainerHighest : Colors.transparent,
      onTap: onTap,
      child: Container(
        constraints: BoxConstraints(minHeight: minHeight),
        padding: const EdgeInsets.symmetric(horizontal: 17),
        // As wide as its label: a Center would take the row's whole width.
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            maxLines: 1,
            style: theme.textTheme.labelLarge?.copyWith(
              color: selected ? colors.onSurface : colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class const _BottomTab({
  required final AppTab tab,
  required final bool selected,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final color = selected ? colors.onSurface : colors.onSurfaceVariant;
    return _TabButton(
      selected: selected,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(15)),
      ),
      ground: Colors.transparent,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 58),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 4,
          children: [
            TabIcon(tab, color: color),
            // "Canciones" is a little wider than a sixth of a small phone.
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                tab.label(context.l10n),
                maxLines: 1,
                style: theme.textTheme.labelSmall?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class const _TabButton({
  required final bool selected,
  required final ShapeBorder shape,
  required final Color ground,
  required final VoidCallback onTap,
  required final Widget child,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: ground,
        shape: shape,
        child: InkWell(customBorder: shape, onTap: onTap, child: child),
      ),
    ),
  );
}
