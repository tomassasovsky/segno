import 'package:controller_repository/controller_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// How one saved mapping reads in the list.
class MidiMappingRow {
  /// Creates a [MidiMappingRow].
  const new({
    required this.mapping,
    required this.name,
    required this.targets,
    this.warning,
    this.removedKey,
    this.works = true,
  });

  /// The mapping.
  final MidiMapping mapping;

  /// The control it reads, named.
  final String name;

  /// Everything it drives, named and joined.
  final String targets;

  /// Why it may not do what it says — a control the rig lost, or a controller
  /// that is not connected — or `null`.
  final String? warning;

  /// The first control whose effect was removed, or `null`. The row then
  /// offers to choose another.
  final String? removedKey;

  /// Whether anything it drives is still there, so turning it on or off does
  /// something.
  final bool works;
}

/// The saved mappings of the input in use, as the SetupMidi board lists
/// them: the control, an arrow, what it drives, what it last received, and
/// the chevron into the editor, each row 84 high over a rule. The switch
/// before the chevron turns a mapping on or off at once. A mapping that lost
/// an effect offers "Choose another" where its last message was.
class MidiMappingRows extends StatelessWidget {
  /// Creates a [MidiMappingRows].
  const new({
    required this.rows,
    required this.levels,
    required this.onEdit,
    required this.onEnabled,
    required this.onChooseAnother,
    super.key,
  });

  /// The rows, in the order the mappings were added.
  final List<MidiMappingRow> rows;

  /// The last reading a control sent, or `null` before it sent one.
  final Map<MidiSource, MidiControlEvent> levels;

  /// Opens a mapping in the editor.
  final ValueChanged<MidiMapping> onEdit;

  /// Turns a mapping on or off.
  final void Function(MidiMapping mapping, {required bool enabled}) onEnabled;

  /// Chooses something else for the control `key` of a mapping, whose effect
  /// was removed.
  final void Function(MidiMapping mapping, String key) onChooseAnother;

  @override
  Widget build(BuildContext context) => ListView.builder(
    padding: EdgeInsets.zero,
    itemCount: rows.length,
    itemBuilder: (context, index) {
      final row = rows[index];
      return _Row(
        row: row,
        last: index == rows.length - 1,
        reading: levels[row.mapping.source],
        onEdit: () => onEdit(row.mapping),
        onEnabled: (enabled) => onEnabled(row.mapping, enabled: enabled),
        onChooseAnother: (key) => onChooseAnother(row.mapping, key),
      );
    },
  );
}

class _Row extends StatelessWidget {
  const new({
    required this.row,
    required this.last,
    required this.reading,
    required this.onEdit,
    required this.onEnabled,
    required this.onChooseAnother,
  });

  final MidiMappingRow row;
  final bool last;
  final MidiControlEvent? reading;
  final VoidCallback onEdit;
  final ValueChanged<bool> onEnabled;
  final ValueChanged<String> onChooseAnother;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final id = row.mapping.id;
    final enabled = row.mapping.enabled;
    final warning = row.warning;
    final removedKey = row.removedKey;
    // A mapping that is off keeps its row, drawn back, so it can be turned
    // on again where it was; its switch stays at full strength.
    final dim = enabled ? 1.0 : 0.4;
    return Container(
      key: Key('midi_row_$id'),
      constraints: BoxConstraints(minHeight: 84 + (last ? 0 : 2)),
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.setupPalette.rule, width: 2),
              ),
            ),
      child: Semantics(
        button: true,
        label: row.name,
        value: row.targets,
        onTap: onEdit,
        child: SetupFocusable(
          key: Key('midi_row_edit_$id'),
          ringGap: SetupFocusable.rowGap,
          onActivate: onEdit,
          child: Row(
            children: [
              Expanded(
                child: Opacity(
                  opacity: dim,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 190,
                        child: Text(
                          row.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: context.setupPalette.ink,
                            height: 1.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 18),
                      SetupGlyphIcon(
                        SetupGlyph.arrow,
                        size: 24,
                        stroke: 2.4,
                        color: context.setupPalette.dim,
                      ),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              row.targets,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SetupText.rowLabel(context),
                            ),
                            if (warning != null) ...[
                              const SizedBox(height: 3),
                              Text(
                                warning,
                                key: Key('midi_row_warning_$id'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SetupText.rowSub(
                                  context,
                                ).copyWith(color: context.setupPalette.amber),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (removedKey == null) ...[
                        const SizedBox(width: 18),
                        _Level(
                          key: Key('midi_row_meter_$id'),
                          reading: reading,
                          continuous:
                              row.mapping.behavior == MidiBehavior.continuous,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (removedKey != null) ...[
                const SizedBox(width: 18),
                SetupButton(
                  key: Key('midi_row_choose_$id'),
                  label: l10n.bindingChooseAnother,
                  onTap: () => onChooseAnother(removedKey),
                ),
              ],
              if (row.works) ...[
                const SizedBox(width: 18),
                SetupSwitch(
                  key: Key('midi_row_enable_$id'),
                  on: enabled,
                  semanticLabel: enabled
                      ? l10n.a11yMidiDisableMapping(row.name)
                      : l10n.a11yMidiEnableMapping(row.name),
                  onChanged: onEnabled,
                ),
              ],
              const SizedBox(width: 18),
              SetupGlyphIcon(
                SetupGlyph.chevron,
                size: 26,
                stroke: 2.6,
                color: context.setupPalette.dim,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What a mapping last received, 140 wide: a knob's level as a green bar,
/// a button's last press as a green dot, or that nothing came yet.
class _Level extends StatelessWidget {
  const new({required this.reading, required this.continuous, super.key});

  final MidiControlEvent? reading;
  final bool continuous;

  static TextStyle _note(BuildContext context) =>
      TextStyle(fontSize: 18, color: context.setupPalette.dim, height: 1.2);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final reading = this.reading;
    return Semantics(
      label: l10n.a11yMidiLastReceived(reading?.value ?? 0),
      excludeSemantics: true,
      child: SizedBox(
        width: 140,
        child: switch (reading) {
          null => Text(
            l10n.setupMidiNoMessage,
            textAlign: TextAlign.right,
            maxLines: 1,
            style: _note(context),
          ),
          final reading when continuous => Container(
            height: 10,
            decoration: BoxDecoration(
              color: context.setupPalette.rule,
              borderRadius: BorderRadius.circular(5),
            ),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: (reading.value / reading.maximum).clamp(0.0, 1.0),
              heightFactor: 1,
              child: ColoredBox(color: context.setupPalette.green),
            ),
          ),
          _ => Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: Text(
                  l10n.setupMidiLastPress,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _note(context),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: context.setupPalette.green,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ),
        },
      ),
    );
  }
}
