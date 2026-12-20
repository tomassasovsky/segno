import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/pedal_setup/pedal_field.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// What a pedal drives: a heading with Add control, and nine places under it.
///
/// Nine controls fill the nine places. With more, eight show and the ninth
/// place says how many more there are and shows the next ones.
class PedalControlsGrid extends StatelessWidget {
  /// Creates a [PedalControlsGrid].
  const new({
    required this.controls,
    required this.position,
    required this.emptyNote,
    required this.page,
    required this.onAdd,
    required this.onOpen,
    required this.onPage,
    this.fxMode = false,
    super.key,
  });

  /// Whether the controls run in FX mode only, as a built-in pedal's do:
  /// the heading says so (SEG-197).
  final bool fxMode;

  /// The controls, in the order they show.
  final List<PedalControl> controls;

  /// Where the expression pedal is in its taught travel, or `null` when that
  /// is not known or the pedal is a switch.
  final double? position;

  /// What the places say while there are no controls.
  final String emptyNote;

  /// Which page of the controls shows.
  final int page;

  /// Starts choosing a control to add.
  final VoidCallback onAdd;

  /// Opens one control.
  final ValueChanged<PedalControl> onOpen;

  /// Shows another page.
  final ValueChanged<int> onPage;

  /// The grid's height: the heading, and three rows.
  static const double height = 304;

  static const double _headingHeight = 56;
  static const double _rowsTop = 68;
  static const double _rowGap = 10;
  static const int _columns = 3;
  static const int _places = 9;

  /// How many controls a page holds once they do not all fit.
  static const int _pageSize = _places - 1;

  /// The page that shows the control at [index] of [count].
  static int pageOf(int index, {required int count}) =>
      count <= _places ? 0 : index ~/ _pageSize;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final paged = controls.length > _places;
    final page = paged
        ? this.page.clamp(
            0,
            pageOf(controls.length - 1, count: controls.length),
          )
        : 0;
    final first = page * _pageSize;
    final shown = paged
        ? controls.skip(first).take(_pageSize).toList()
        : controls;
    final left = controls.length - first - shown.length;
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: _headingHeight,
            child: Row(
              children: [
                Expanded(
                  child: _ControlsHeading(
                    count: controls.length,
                    fxMode: fxMode,
                  ),
                ),
                LoopOutlinedButton(
                  key: const Key('external_add_control'),
                  width: 190,
                  height: _headingHeight,
                  fontSize: 21,
                  leadingIcon: LucideIcons.plus,
                  label: l10n.expressionAddControl,
                  onTap: onAdd,
                ),
              ],
            ),
          ),
          if (controls.isEmpty)
            Positioned(
              left: 0,
              right: 0,
              top: _rowsTop + 22,
              child: AppText(
                emptyNote,
                key: const Key('external_controls_empty'),
                style: TextStyle(
                  color: context.surface.textSecondary,
                  fontSize: 21,
                  height: 28 / 21,
                ),
              ),
            ),
          for (var row = 0; row * _columns < _places; row++)
            Positioned(
              left: 0,
              right: 0,
              top: _rowsTop + row * (PedalFieldSurface.height + _rowGap),
              height: PedalFieldSurface.height,
              child: Row(
                children: [
                  for (var column = 0; column < _columns; column++) ...[
                    if (column > 0) SizedBox(width: context.spacing.lg),
                    Expanded(
                      child: switch (row * _columns + column) {
                        final place when place < shown.length => _ControlTile(
                          control: shown[place],
                          position: position,
                          onOpen: onOpen,
                        ),
                        _pageSize when paged => _MoreTile(
                          left: left,
                          first: first + 1,
                          last: first + shown.length,
                          total: controls.length,
                          onTap: () => onPage(left > 0 ? page + 1 : 0),
                        ),
                        _ => const SizedBox.shrink(),
                      },
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// `Controls · 3`, the count in the primary colour.
class _ControlsHeading extends StatelessWidget {
  const new({required this.count, required this.fxMode});

  final int count;
  final bool fxMode;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final l10n = context.l10n;
    final text = fxMode
        ? l10n.pedalControlsHeadingFx(count)
        : l10n.pedalControlsHeading(count);
    final at = count == 0 ? text.length : text.lastIndexOf('$count');
    return AppText.rich(
      key: const Key('pedal_controls_heading'),
      TextSpan(
        text: text.substring(0, at),
        children: [
          TextSpan(
            text: text.substring(at),
            style: TextStyle(color: surface.textPrimary),
          ),
        ],
      ),
      maxLines: 1,
      style: TextStyle(
        color: surface.textSecondary,
        fontSize: 22,
        height: 28 / 22,
      ),
    );
  }
}

/// The box of one place in the grid.
class _PlaceSurface extends StatelessWidget {
  const new({
    required this.semanticLabel,
    required this.color,
    required this.line,
    required this.onTap,
    required this.child,
    super.key,
  });

  final String semanticLabel;
  final Color color;
  final Color line;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: semanticLabel,
    child: LoopFocusable(
      onActivate: onTap,
      radius: 10,
      child: Material(
        color: color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: onTap,
          child: ExcludeSemantics(child: child),
        ),
      ),
    ),
  );
}

/// One control: where it lives, what it is, and when it is on or what it is
/// set to.
class _ControlTile extends StatelessWidget {
  const new({
    required this.control,
    required this.position,
    required this.onOpen,
  });

  final PedalControl control;
  final double? position;
  final ValueChanged<PedalControl> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final labels = PedalControlLabels.watch(context, control);
    final at = position;
    final state = !labels.available
        ? l10n.expressionUnavailable
        : switch (control) {
            PedalActivation(:final activation) => conditionLabel(
              l10n,
              activation.condition,
            ),
            PedalParameter(:final parameter) => controlValueReadout(
              l10n,
              parameter.target,
              parameter.active,
            ),
            PedalSweep() when at == null => l10n.expressionNoReading,
            PedalSweep(:final mapping) => controlValueReadout(
              l10n,
              mapping.target,
              mapping.valueAt(at!),
            ),
          };
    final id = externalControlKey(control.target);
    return _PlaceSurface(
      key: Key('external_control_$id'),
      semanticLabel: '${labels.destination} ${labels.name}, $state',
      color: surface.card,
      line: labels.available ? surface.borderSubtle : surface.warning,
      onTap: () => onOpen(control),
      child: Row(
        children: [
          if (labels.art case final art?) ...[
            const SizedBox(width: 22),
            SizedBox(
              width: 35,
              height: 52,
              child: FxArtView(key: const Key('control_row_art'), art: art),
            ),
            const SizedBox(width: 23),
          ] else
            const SizedBox(width: 20),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  labels.destination,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 16,
                    height: 20 / 16,
                  ),
                ),
                const SizedBox(height: 2),
                AppText(
                  labels.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 23,
                    height: 28 / 23,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: AppText(
              state,
              key: Key('external_control_value_$id'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: labels.available ? surface.textPrimary : surface.warning,
                fontSize: 23,
                height: 28 / 23,
              ),
            ),
          ),
          const SizedBox(width: 20),
        ],
      ),
    );
  }
}

/// The ninth place when the controls do not all fit: how many more there are
/// and which are showing. A tap shows the next ones, then the first again.
class _MoreTile extends StatelessWidget {
  const new({
    required this.left,
    required this.first,
    required this.last,
    required this.total,
    required this.onTap,
  });

  /// How many controls come after the ones showing.
  final int left;

  /// The first and last control showing, counted from one.
  final int first;
  final int last;
  final int total;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final label = left > 0
        ? l10n.pedalControlsMore(left)
        : l10n.pedalControlsBackToFirst(PedalControlsGrid._pageSize);
    final range = l10n.pedalControlsRange(first, last, total);
    return _PlaceSurface(
      key: const Key('pedal_controls_more'),
      semanticLabel: '$label, $range',
      color: surface.cardHigh,
      line: surface.borderStrong,
      onTap: onTap,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppText(
                  label,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 23,
                    height: 28 / 23,
                  ),
                ),
                const SizedBox(width: 14),
                AppText(
                  range,
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 17,
                    height: 24 / 17,
                  ),
                ),
                const SizedBox(width: 14),
                Icon(
                  LucideIcons.chevronRight,
                  size: 24,
                  color: surface.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
