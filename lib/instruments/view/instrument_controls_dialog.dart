import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/instrument_assignments.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/controller_editor_state.dart';
import 'package:segno/instruments/view/controller_editor_dialog.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// Opens instrument [instrumentId]'s Pedals & controls over the page (pen
/// `J2uTq`): the notes its buttons play, the controls assigned to it, and
/// the way to the pages that assign them.
Future<void> showInstrumentControls(
  BuildContext context, {
  required String instrumentId,
}) {
  final settings = context.read<InstrumentSettings>();
  final notices = context.read<NoticesCubit>();
  return showDialog<void>(
    context: context,
    barrierColor: context.surface.scrim.withValues(alpha: 0.79),
    builder: (_) => RepositoryProvider.value(
      value: settings,
      child: BlocProvider.value(
        value: notices,
        child: InstrumentSheetOverlay(
          child: InstrumentControlsSheet(instrumentId: instrumentId),
        ),
      ),
    ),
  );
}

/// The Pedals & controls sheet (pen `J2uTq`). It reads the assignments where
/// they are kept, the control setup, and never edits one: each is made on
/// its own page, from the shared action picker.
class InstrumentControlsSheet extends StatelessWidget {
  /// Creates an [InstrumentControlsSheet].
  const new({required this.instrumentId, super.key});

  /// The instrument shown.
  final String instrumentId;

  /// The pen's box, with room for the empty list.
  static const Size _size = Size(1200, 551);
  static const double _listHeight = 80;
  static const double _rowHeight = 48;

  /// How many assignments show before the list scrolls.
  static const int _rows = 5;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final state = context.watch<ControlCubit>().state;
    final notes = state.rig.instrumentNotes[instrumentId];
    final played = (notes ?? const []).map(noteName).join(' ');
    final assignments = instrumentAssignments(l10n, state, instrumentId);
    final height = math.max(
      _listHeight,
      _rowHeight * math.min(assignments.length, _rows),
    );
    // The box grows around its middle to hold the list.
    final grown = height - _listHeight;
    return InstrumentSheet(
      sheetKey: const Key('instruments_controls_sheet'),
      origin: Offset(360, 265 - grown / 2),
      size: Size(_size.width, _size.height + grown),
      children: [
        Positioned(
          left: 41,
          top: 41,
          child: PanelText(l10n.instrumentsPedals, size: 34),
        ),
        Positioned(
          left: 41,
          top: 104,
          child: PanelButton(
            key: const Key('instruments_button_notes'),
            width: 1118,
            height: 60,
            padding: 20,
            autofocus: true,
            semanticLabel: '${l10n.instrumentsButtonNotes}, $played',
            // Null once the instrument is gone, such as by a session load.
            onTap: notes == null
                ? null
                : () => unawaited(
                    showControllerEditor(
                      context,
                      instrumentId: instrumentId,
                      kind: ControllerKind.buttons,
                    ),
                  ),
            child: Row(
              children: [
                PanelText(l10n.instrumentsButtonNotes, size: 24),
                const SizedBox(width: 24),
                Expanded(
                  child: PanelText(played, size: 19, color: surface.panelValue),
                ),
                const SizedBox(width: 16),
                Icon(
                  LucideIcons.chevronRight,
                  size: 24,
                  color: surface.frameText,
                ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 41,
          top: 188,
          width: 1118,
          height: height,
          child: assignments.isEmpty
              ? Align(
                  alignment: Alignment.topLeft,
                  child: PanelText(
                    l10n.instrumentsNoAssignments,
                    key: const Key('instruments_no_assignments'),
                    size: 22,
                    color: surface.panelQuiet,
                  ),
                )
              : ListView(
                  key: const Key('instruments_assignments'),
                  padding: EdgeInsets.zero,
                  itemExtent: _rowHeight,
                  children: [
                    for (final assignment in assignments)
                      Row(
                        children: [
                          SizedBox(
                            width: 500,
                            child: PanelText(assignment.control, size: 22),
                          ),
                          const SizedBox(width: 24),
                          Expanded(
                            child: PanelText(
                              assignment.does,
                              size: 22,
                              color: surface.panelValue,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
        ),
        Positioned(
          left: 41,
          top: 290 + grown,
          width: 1118,
          child: PanelText(
            l10n.instrumentsPedalsHint,
            size: 19,
            color: surface.panelValue,
          ),
        ),
        Positioned(
          left: 41,
          top: 357 + grown,
          child: Row(
            spacing: 16,
            children: [
              PanelButton(
                key: const Key('instruments_open_pedals'),
                padding: 24,
                label: l10n.instrumentsBuiltInPedals,
                onTap: () => unawaited(openPedalSetup()),
              ),
              PanelButton(
                key: const Key('instruments_open_external'),
                padding: 24,
                label: l10n.externalPedalsTitle,
                onTap: () => unawaited(openExternalPedals()),
              ),
              PanelButton(
                key: const Key('instruments_open_midi'),
                padding: 24,
                label: l10n.midiControlsTitle,
                onTap: () => unawaited(openMidiControls()),
              ),
            ],
          ),
        ),
        Positioned(
          right: 40,
          top: 445 + grown,
          child: PanelButton(
            key: const Key('instruments_controls_done'),
            width: 108,
            tone: PanelButtonTone.selected,
            label: l10n.done,
            onTap: () => Navigator.of(context).pop(),
          ),
        ),
      ],
    );
  }
}
