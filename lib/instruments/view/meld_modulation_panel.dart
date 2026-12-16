import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_panel.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/meld_editor_layout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Meld's modulation (pen 54 `Meld editor · Modulation`): for one engine,
/// every amount in use by its source, or all the targets of one source. A
/// source's name opens it, which is also how an amount is added.
class MeldModulationPanel extends StatefulWidget {
  /// Creates a [MeldModulationPanel].
  const new({
    required this.layout,
    required this.state,
    required this.rows,
    super.key,
  });

  /// Meld's layout.
  final DeviceEditorLayout layout;

  /// What the sound plays.
  final DeviceEditorState state;

  /// How many rows the panel has room for.
  final int rows;

  @override
  State<MeldModulationPanel> createState() => _MeldModulationPanelState();
}

class _MeldModulationPanelState extends State<MeldModulationPanel> {
  String _engine = 'A';

  /// The source whose targets show; null for every amount in use.
  String? _source;

  /// The amounts in use when this view opened: one turned down to zero stays
  /// under the finger until the view changes.
  late Set<String> _opened = _inUse;

  double _amount(String parameter) => widget.state.values[parameter] ?? 0;

  Set<String> get _inUse => {
    for (final row in meldModulationWhere(_engine, (p) => _amount(p) != 0))
      for (final control in row.controls) control.parameter,
  };

  void _show({required String engine, required String? source}) {
    // A slider dragged on the view being left would never be let go.
    context.read<DeviceEditorCubit>().dropMove();
    setState(() {
      _engine = engine;
      _source = source;
      _opened = _inUse;
    });
  }

  int _countOf(String source) => [
    for (final row in meldModulationRows(_engine, source))
      for (final control in row.controls)
        if (_amount(control.parameter) != 0) control,
  ].length;

  /// The sources in use first, each with how many amounts it gives.
  Future<void> _chooseSource() async {
    final l10n = context.l10n;
    final counts = {for (final s in meldModulationSources) s: _countOf(s)};
    final chosen = await showPedalChoicePicker<String?>(
      context,
      title: l10n.deviceEditorModTitle,
      current: _source,
      groups: [
        PedalChoiceGroup(
          label: l10n.deviceEditorModTitle,
          id: 'sources',
          choices: [
            for (final MapEntry(key: source, value: count) in counts.entries)
              if (count > 0)
                PedalChoice(
                  value: source,
                  id: source,
                  label: l10n.deviceEditorModSource(
                    l10n.deviceEditorRow(source),
                    count,
                  ),
                ),
            for (final MapEntry(key: source, value: count) in counts.entries)
              if (count == 0 && !meldMpeSources.contains(source))
                PedalChoice(
                  value: source,
                  id: source,
                  label: l10n.deviceEditorRow(source),
                ),
          ],
        ),
      ],
    );
    if (chosen != null && mounted) {
      _show(engine: _engine, source: chosen.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = _source;
    final rows = source == null
        ? meldModulationWhere(
            _engine,
            (p) => _amount(p) != 0 || _opened.contains(p),
          )
        : meldModulationRows(_engine, source);
    return Stack(
      children: [
        Positioned(
          right: 0,
          top: 0,
          child: Row(
            spacing: 12,
            children: [
              PanelButton(
                key: const Key('editor_mod_in_use'),
                padding: 24,
                selected: source == null,
                tone: source == null
                    ? PanelButtonTone.selected
                    : PanelButtonTone.plain,
                label: l10n.deviceEditorModInUse(_inUse.length),
                onTap: () => _show(engine: _engine, source: null),
              ),
              PanelButton(
                key: const Key('editor_mod_source'),
                padding: 24,
                selected: source != null,
                tone: source != null
                    ? PanelButtonTone.selected
                    : PanelButtonTone.plain,
                label: source == null
                    ? l10n.deviceEditorModBySource
                    : l10n.deviceEditorModSource(
                        l10n.deviceEditorRow(source),
                        _countOf(source),
                      ),
                trailingIcon: LucideIcons.chevronRight,
                onTap: () => unawaited(_chooseSource()),
              ),
              for (final engine in const ['A', 'B'])
                PanelButton(
                  key: Key('editor_mod_engine_$engine'),
                  padding: 22,
                  selected: engine == _engine,
                  tone: engine == _engine
                      ? PanelButtonTone.selected
                      : PanelButtonTone.plain,
                  label: l10n.deviceEditorRow('engine$engine'),
                  onTap: () => _show(engine: engine, source: _source),
                ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          top: EditorRows.panelTop,
          child: PanelBox(
            key: ValueKey((_engine, _source)),
            width: EditorRows.width,
            height: EditorRows.heightOf(widget.rows),
            child: rows.isEmpty
                ? Center(
                    child: PanelText(
                      l10n.deviceEditorModNone,
                      size: 22,
                      color: context.surface.panelQuiet,
                    ),
                  )
                : EditorPanelScroll(
                    child: EditorRows(
                      layout: widget.layout,
                      rows: rows,
                      state: widget.state,
                      onRow: source != null
                          ? null
                          : (row) => _show(engine: _engine, source: row.label),
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}
