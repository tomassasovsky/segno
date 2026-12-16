import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/named_value_endpoint_choice.dart';
import 'package:segno/control/view/pedal_setup/control_row_list.dart';
import 'package:segno/control/view/playback_endpoint_choice.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// How one mapping reads: what it points at, and whether the rig still has it.
class ExpressionRow {
  /// Creates an [ExpressionRow].
  const new({
    required this.mapping,
    required this.destination,
    required this.control,
    required this.available,
    this.disabledReason,
    this.art,
  });

  /// The mapping itself.
  final ExpressionMapping mapping;

  /// The picture of the pedal it sweeps, or `null`.
  final FxArt? art;

  /// Where it points — shown above the control's own name.
  final String destination;

  /// What it sweeps there.
  final String control;

  /// Whether the rig still has it. A mapping that lost its effect keeps its
  /// row and says so; it is never quietly repointed at whatever replaced it.
  final bool available;

  /// A temporary owner lock; the target still exists and keeps its mapping.
  final String? disabledReason;
}

/// Everything an expression pedal sweeps, and the endpoints of the one being
/// edited.
class ExpressionControlsPanel extends StatelessWidget {
  /// Creates an [ExpressionControlsPanel].
  const new({
    required this.rows,
    required this.selected,
    required this.position,
    required this.onSelect,
    required this.onAdd,
    required this.onChange,
    required this.onRemove,
    required this.onEndpoint,
    required this.onEndpointCancel,
    super.key,
  });

  /// The mappings, in the order they were added.
  final List<ExpressionRow> rows;

  /// The target whose range is open, or `null` when the list is empty.
  final ControlValueTarget? selected;

  /// Where the pedal is in its taught travel, or `null` when that is not known
  /// — which is what decides whether a row can show a live value.
  final double? position;

  /// Opens a row's range.
  final ValueChanged<ControlValueTarget> onSelect;

  /// Starts choosing something to add.
  final VoidCallback onAdd;

  /// Repoints the open row at something else.
  final VoidCallback onChange;

  /// Drops the open row.
  final VoidCallback onRemove;

  /// Moves one endpoint of the open row. `true` is the heel.
  final void Function({required bool isHeel, required double value}) onEndpoint;

  /// Restores the exact opening endpoint after an unfinished keyboard edit.
  final void Function({required bool isHeel, required double value})
  onEndpointCancel;

  /// The pen's column width.
  static const double penWidth = 1290;

  /// The pen's list geometry: rows this tall, this far apart, inside a region
  /// that never grows past this.
  static const double _listMax = 318;
  static const double _rangeHeight = 213;

  /// The region's height: tall enough for the rows it has, capped so a long
  /// list scrolls rather than pushing the range off the screen. An empty list
  /// takes the full height, because that is where its invitation sits.
  double get _listHeight {
    if (rows.isEmpty) return _listMax;
    final wanted =
        rows.length * (ControlRowTile.height + ControlRowList.gap) +
        ControlRowList.padding * 2;
    return wanted < _listMax ? wanted : _listMax;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final open = _openRow;
    return SizedBox(
      width: penWidth,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 64,
            child: Row(
              children: [
                AppText(
                  l10n.expressionControls,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 32,
                    height: 1.15,
                  ),
                ),
                const Spacer(),
                LoopOutlinedButton(
                  key: const Key('expression_add'),
                  width: 212,
                  leadingIcon: LucideIcons.plus,
                  label: l10n.expressionAddControl,
                  onTap: onAdd,
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: _listHeight,
            child: _ExpressionList(
              rows: rows,
              selected: selected,
              position: position,
              onSelect: onSelect,
            ),
          ),
          if (open != null) ...[
            const SizedBox(height: 24),
            SizedBox(
              height: _rangeHeight,
              child: _ExpressionRange(
                row: open,
                onChange: onChange,
                onRemove: onRemove,
                onEndpoint: onEndpoint,
                onEndpointCancel: onEndpointCancel,
              ),
            ),
          ],
        ],
      ),
    );
  }

  ExpressionRow? get _openRow {
    for (final row in rows) {
      if (row.mapping.target == selected) return row;
    }
    return null;
  }
}

/// The mappings as rows, or the invitation to add one when there are none.
class _ExpressionList extends StatelessWidget {
  const new({
    required this.rows,
    required this.selected,
    required this.position,
    required this.onSelect,
  });

  final List<ExpressionRow> rows;
  final ControlValueTarget? selected;
  final double? position;
  final ValueChanged<ControlValueTarget> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    if (rows.isEmpty) {
      return Center(
        child: AppText(
          l10n.expressionEmpty,
          key: const Key('expression_empty'),
          style: TextStyle(
            color: surface.textSecondary,
            fontSize: 26,
            height: 1.3,
          ),
        ),
      );
    }
    final openIndex = rows.indexWhere((row) => row.mapping.target == selected);
    final at = position;
    return ControlRowList(
      itemCount: rows.length,
      selectedIndex: openIndex < 0 ? null : openIndex,
      itemBuilder: (context, index) {
        final row = rows[index];
        return ControlRowTile(
          destination: row.destination,
          name: row.control,
          art: row.art,
          artSize: const Size(52, 68),
          selected: row.mapping.target == selected,
          available: row.available,
          valueKey: Key(
            'expression_value_${row.mapping.target.canonicalString()}',
          ),
          value: !row.available
              ? l10n.expressionUnavailable
              : row.disabledReason != null
              ? row.disabledReason!
              : at == null
              ? l10n.expressionNoReading
              : controlValueReadout(
                  l10n,
                  row.mapping.target,
                  row.mapping.valueAt(at),
                ),
          onTap: () => onSelect(row.mapping.target),
        );
      },
    );
  }
}

/// The open row's range: its title, Change and Remove, and its two endpoints.
class _ExpressionRange extends StatelessWidget {
  const new({
    required this.row,
    required this.onChange,
    required this.onRemove,
    required this.onEndpoint,
    required this.onEndpointCancel,
  });

  final ExpressionRow row;
  final VoidCallback onChange;
  final VoidCallback onRemove;
  final void Function({required bool isHeel, required double value}) onEndpoint;
  final void Function({required bool isHeel, required double value})
  onEndpointCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final compactChoices =
        row.mapping.target is ClickModeValueTarget ||
        row.mapping.target is CountInValueTarget;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: compactChoices ? 10 : 27),
        SizedBox(
          height: 58,
          child: Row(
            children: [
              Expanded(
                child: AppText(
                  row.available
                      ? row.disabledReason ?? l10n.expressionRange
                      : l10n.expressionUnavailableNote,
                  key: const Key('expression_range_title'),
                  maxLines: 1,
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 24,
                    height: 1.15,
                  ),
                ),
              ),
              LoopOutlinedButton(
                key: const Key('expression_change'),
                width: 188,
                height: 58,
                label: l10n.expressionChangeControl,
                onTap: onChange,
              ),
              const SizedBox(width: 11),
              LoopOutlinedButton(
                key: const Key('expression_remove'),
                width: 120,
                height: 58,
                label: l10n.expressionRemoveControl,
                onTap: onRemove,
              ),
            ],
          ),
        ),
        SizedBox(height: compactChoices ? 10 : 30),
        Row(
          children: [
            _ExpressionEndpoint(
              row: row,
              isHeel: true,
              onEndpoint: onEndpoint,
              onEndpointCancel: onEndpointCancel,
            ),
            const SizedBox(width: 40),
            _ExpressionEndpoint(
              row: row,
              isHeel: false,
              onEndpoint: onEndpoint,
              onEndpointCancel: onEndpointCancel,
            ),
          ],
        ),
      ],
    );
  }
}

/// One endpoint of the open row: its name, its value, and the control that
/// moves it.
class _ExpressionEndpoint extends StatelessWidget {
  const new({
    required this.row,
    required this.isHeel,
    required this.onEndpoint,
    required this.onEndpointCancel,
  });

  final ExpressionRow row;

  /// Whether this is the heel endpoint; otherwise the toe.
  final bool isHeel;
  final void Function({required bool isHeel, required double value}) onEndpoint;
  final void Function({required bool isHeel, required double value})
  onEndpointCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final value = isHeel ? row.mapping.heel : row.mapping.toe;
    final name = isHeel ? l10n.expressionHeel : l10n.expressionToe;
    final endpointId = isHeel ? 'heel' : 'toe';
    final targetKey = row.mapping.target.canonicalString();
    // What the endpoint is when the control is first added.
    final fresh = ExpressionMapping(target: row.mapping.target);
    return SizedBox(
      width: 625,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 28,
            child: Row(
              children: [
                AppText(
                  name,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 28,
                    height: 1,
                  ),
                ),
                const Spacer(),
                AppText(
                  controlValueReadout(l10n, row.mapping.target, value),
                  key: Key(
                    'expression_endpoint_${isHeel ? 'heel' : 'toe'}_value',
                  ),
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 20,
                    height: 1,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height:
                row.mapping.target is ClickModeValueTarget ||
                    row.mapping.target is CountInValueTarget
                ? 9
                : 14,
          ),
          if (row.mapping.target is ClickModeValueTarget ||
              row.mapping.target is CountInValueTarget)
            NamedValueEndpointChoice(
              key: Key('expression_endpoint_${endpointId}_$targetKey'),
              target: row.mapping.target,
              value: value,
              width: 625,
              enabled: row.available && row.disabledReason == null,
              keyPrefix: 'expression_endpoint_$endpointId',
              onChanged: (next) => onEndpoint(isHeel: isHeel, value: next),
            )
          else if (row.mapping.target is OneShotValueTarget)
            PlaybackEndpointChoice(
              key: Key('expression_endpoint_${endpointId}_$targetKey'),
              value: value,
              width: 625,
              enabled: row.available && row.disabledReason == null,
              keyPrefix: 'expression_endpoint_$endpointId',
              onChanged: (next) => onEndpoint(isHeel: isHeel, value: next),
            )
          else
            LoopSlider(
              key: Key('expression_endpoint_${isHeel ? 'heel' : 'toe'}'),
              value: value,
              width: 625,
              semanticLabel: '${row.control} $name',
              semanticValueBuilder: (normalized) =>
                  controlValueReadout(l10n, row.mapping.target, normalized),
              // A control the rig no longer has cannot be auditioned, so its
              // endpoints are shown and not movable: the row is there to be
              // repointed or removed, not tuned.
              enabled: row.available && row.disabledReason == null,
              max: row.mapping.target.mappingTop,
              keyboardStep: row.mapping.target is RecordLengthValueTarget
                  ? 1 / 64
                  : row.mapping.target is RecordTimingValueTarget
                  ? 1 / 6
                  : 0.01,
              onChanged: (next) => onEndpoint(isHeel: isHeel, value: next),
              onEditCancel: (opening) =>
                  onEndpointCancel(isHeel: isHeel, value: opening),
              onDoubleTap: () => onEndpoint(
                isHeel: isHeel,
                value: isHeel ? fresh.heel : fresh.toe,
              ),
            ),
        ],
      ),
    );
  }
}
