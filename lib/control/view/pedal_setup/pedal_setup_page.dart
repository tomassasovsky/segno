import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/pedal_setup/pedal_board_drawing.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_blocks.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// Setup > Pedals, the SetupPedals board: the pedal board, and beside it
/// what the selected pedal does; under them Pedal lights, Hold time and
/// External pedals (SEG-197, SEG-234, SEG-173).
///
/// One draft for what the page edits, one Save. The CTRL jacks and the
/// Custom assignments have pages of their own, External pedals and Custom
/// setup, each with its own Save; this page's Save leaves both as they are
/// saved, except for a Clear or a default put in the Custom map here. Every
/// edit stays local and nothing reaches the rig until Save, which is what lets
/// Clear custom assignments offer Restore and lets Cancel mean something. An
/// unfinished draft cannot ride out on someone else's save either: it lives
/// here, not in the cubit.
class PedalSetupPage extends StatefulWidget {
  /// Creates a [PedalSetupPage].
  const new({super.key});

  @override
  State<PedalSetupPage> createState() => _PedalSetupPageState();
}

class _PedalSetupPageState extends State<PedalSetupPage> {
  late final Future<void> _initialLoad;

  @override
  void initState() {
    super.initState();
    _control = context.read<ControlCubit>();
    _initialLoad = _control.load();
  }

  late final ControlCubit _control;

  /// The edit in progress, or `null` when nothing has been touched since the
  /// last Save or Cancel.
  ///
  /// Nullable rather than forked at init: the setup is restored from settings
  /// asynchronously, so a draft forked in `initState` would be the defaults
  /// on a rig that has a saved setup. While it is null the page reads the
  /// live one, and the first edit forks from whatever is current then.
  PedalSetup? _draft;

  /// The hold time chosen since the last Save or Cancel, or null while it is
  /// the saved one.
  PedalHoldTime? _holdTime;

  /// The setup from before the latest Clear custom assignments emptied or
  /// replaced its Custom map, until the draft is saved or cancelled.
  PedalSetup? _replaced;

  /// Whether the draft's Custom map is this page's: a Clear, a default or a
  /// Restore since the last Save. Otherwise the saved one shows and stays.
  bool _customEdited = false;

  /// The pedal being edited. The page opens on the first track pedal.
  PedalButton _selected = PedalButton.track1;

  /// The bank the track pedals are named and edited in.
  int _bank = 0;

  bool _saved = false;
  bool _saving = false;
  bool _saveFailed = false;

  /// The pedal board's and the selected pedal's share of the top row, as
  /// the board draws them (1108 and 752 of 1872).
  static const int _boardFlex = 1108;
  static const int _selectedFlex = 752;

  /// The gap between blocks.
  static const double _gap = 12;

  /// The bottom row's height.
  static const double _bottomHeight = 244;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.watch<ControlCubit>();
    final (frame, link) = context
        .select<PedalCubit, (PedalStateFrame?, PedalLinkStatus)>(
          (cubit) => (cubit.state.frame, cubit.state.status),
        );
    return FutureBuilder<void>(
      future: _initialLoad,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.hasError) {
          return SetupFrame(
            title: l10n.pedalSetupTitle,
            body: Center(
              child: Text(
                snapshot.hasError
                    ? l10n.pedalSetupLoadFailed
                    : l10n.pedalSetupLoading,
                key: const Key('pedal_setup_loading'),
                style: SetupText.help(context).copyWith(fontSize: 26),
              ),
            ),
          );
        }
        final setup = _setup;
        // The rig may not hold the setup shown, so it can be saved again with
        // nothing edited.
        final pending =
            control.state.pedalSetupPersistenceUncertain ||
            control.state.pedalSetupUnavailable ||
            control.state.pedalSetupRuntimeUnsaved;
        // One message place, so the first thing to act on is the one said.
        // First a save whose result is not known, a save
        // that failed, and a saved setup that could not be read.
        final (warning, warningKey) = switch (control.state) {
          final state when state.pedalSetupPersistenceUncertain => (
            l10n.pedalSetupSaveUncertain,
            'pedal_setup_save_uncertain',
          ),
          // The rest of the Save is stored by the time the hold time is.
          final state
              when _saveFailed &&
                  !state.pedalSetupRuntimeUnsaved &&
                  _draft == null &&
                  _holdTime != null =>
            (l10n.setupPedalsHoldTimeSaveFailed, 'pedal_setup_save_failed'),
          final state when _saveFailed || state.pedalSetupRuntimeUnsaved => (
            l10n.pedalSetupSaveFailed,
            'pedal_setup_save_failed',
          ),
          final state when state.pedalSetupUnavailable => (
            l10n.pedalSetupUnavailable,
            'pedal_setup_unavailable',
          ),
          _ => (null, null),
        };
        final dirty = _draft != null || _holdTime != null;
        final canSave = (dirty || pending) && !_saving;
        final message = switch (warning) {
          final warning? => _SetupMessage(
            warning,
            key: Key(warningKey!),
            color: context.setupPalette.amber,
          ),
          _ when _saved && !dirty && !pending => _SetupMessage(
            l10n.pedalSetupSaved,
            key: const Key('pedal_setup_saved'),
            color: context.setupPalette.muted,
          ),
          _ => null,
        };
        final cancelButton = SetupButton(
          key: const Key('pedal_setup_cancel'),
          label: l10n.pedalSetupCancel,
          onTap: dirty && !_saving ? _cancel : null,
        );
        final saveButton = SetupMorphButton(
          key: const Key('pedal_setup_save'),
          label: _saving ? l10n.pedalSetupSaving : l10n.pedalSetupSave,
          primary: true,
          anchor: SetupMorphAnchor.end,
          onTap: canSave ? () => unawaited(_save(control)) : null,
        );
        final page = SetupFrame(
          key: const Key('pedal_setup_page'),
          title: l10n.pedalSetupTitle,
          trailing: _DraftActions(
            message: message,
            buttons: [
              if (_replaced != null)
                SetupButton(
                  key: const Key('pedal_setup_restore_custom'),
                  label: l10n.pedalSetupRestoreCustom,
                  onTap: _restoreReplaced,
                ),
              SetupButton(
                key: const Key('pedal_setup_clear_custom'),
                label: l10n.pedalSetupClearCustom,
                onTap: () => unawaited(_confirmClear(setup)),
              ),
              cancelButton,
              saveButton,
            ],
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: _boardFlex,
                      child: SetupBlock(
                        title: l10n.setupPedalsBoardTitle,
                        help: l10n.setupPedalsBoardHelp,
                        headRight: SetupStatus(
                          key: const Key('pedal_setup_link'),
                          label: switch (link) {
                            PedalLinkStatus.connected =>
                              l10n.setupPedalsConnected,
                            PedalLinkStatus.disconnected =>
                              l10n.setupPedalsNotConnected,
                            PedalLinkStatus.incompatible =>
                              l10n.setupPedalsIncompatible,
                          },
                          ok: link == PedalLinkStatus.connected,
                        ),
                        children: [
                          // The board's 14 under the head, which the block
                          // leaves out before an Expanded child.
                          const SizedBox.shrink(),
                          Expanded(
                            child: Center(
                              child: PedalBoardDrawing(
                                frame: frame,
                                selected: _selected,
                                bank: _bank,
                                onSelect: _select,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: _gap),
                    Expanded(
                      flex: _selectedFlex,
                      child: PedalSelectedBlock(
                        selected: _selected,
                        setup: setup,
                        bank: _bank,
                        onEditModePress: () => unawaited(_editModePress(setup)),
                        onEditModeHold: () => unawaited(_editModeHold(setup)),
                        onEditRecordHold: () =>
                            unawaited(_editRecordHold(setup)),
                        onEditTrackHold: () => unawaited(_editTrackHold(setup)),
                        onOpenCustom: _openCustom,
                        onToggleBank: _toggleBank,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: _gap),
              SizedBox(
                height: _bottomHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: PedalLightsBlock(
                        leds: control.state.pedalSetup.leds,
                        colours: control.state.pedalSetup.colours.set,
                        onOpenLights: () => unawaited(openPedalLights()),
                        onOpenColours: () => unawaited(openPedalColours()),
                      ),
                    ),
                    const SizedBox(width: _gap),
                    Expanded(
                      child: PedalHoldTimeBlock(
                        time: _holdTime ?? control.state.holdTime,
                        onChanged: _chooseHoldTime,
                      ),
                    ),
                    const SizedBox(width: _gap),
                    Expanded(
                      child: ExternalPedalsBlock(
                        external: setup.external,
                        onOpen: (jack) =>
                            unawaited(openExternalPedals(jack: jack)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        return LeaveGuard(
          changed: _setup != control.state.pedalSetup || _holdTime != null,
          busy: _saving,
          onSave: () => unawaited(_saveAndLeave(control)),
          child: AbsorbPointer(
            absorbing: _saving,
            child: ExcludeFocus(excluding: _saving, child: page),
          ),
        );
      },
    );
  }

  /// The setup the page shows: the draft, or the live one until there is
  /// one, always with the parts other pages save as they are saved.
  PedalSetup get _setup => _onto(_control.state.pedalSetup);

  /// The draft's own parts over [current].
  PedalSetup _onto(PedalSetup current) =>
      _draft?.copyWith(
        external: current.external,
        leds: current.leds,
        colours: current.colours,
        custom: _customEdited ? null : current.custom,
      ) ??
      current;

  /// Opens Custom setup on the selected pedal. It starts from a Clear or a
  /// default not saved yet, and once it saves, its map is the saved one.
  void _openCustom() => unawaited(
    openCustomSetup(
      button: _selected,
      bank: _bank,
      custom: _customEdited ? _setup.custom : null,
      onSaved: () {
        if (!mounted) return;
        setState(() {
          _customEdited = false;
          _replaced = null;
          if (_setup == _control.state.pedalSetup) _draft = null;
        });
      },
    ),
  );

  void _chooseHoldTime(PedalHoldTime time) => setState(() {
    _holdTime = time == _control.state.holdTime ? null : time;
    _saved = false;
    // Back on the saved time with no draft, no change is left to save.
    if (_holdTime == null && _draft == null) _saveFailed = false;
  });

  void _cancel() => setState(() {
    _draft = null;
    _holdTime = null;
    _replaced = null;
    _customEdited = false;
    _saved = false;
    _saveFailed = false;
  });

  Future<void> _save(ControlCubit control) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      final holdTime = _holdTime;
      // A new hold time alone leaves a saved setup that cannot be read as it
      // is, but still confirms one whose save is not certain.
      if (_draft != null ||
          holdTime == null ||
          control.state.pedalSetupPersistenceUncertain ||
          control.state.pedalSetupRuntimeUnsaved) {
        await control.changePedalSetup(_onto);
        if (mounted) {
          setState(() {
            _draft = null;
            _replaced = null;
            _customEdited = false;
          });
        }
      }
      // Last, so a setup that is refused leaves the hold time as it was. It
      // is saved even if the page closed meanwhile.
      if (holdTime != null) await control.setHoldTime(holdTime);
      if (!mounted) return;
      setState(() {
        _holdTime = null;
        _saved = true;
      });
    } on Object {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveAndLeave(ControlCubit control) async {
    await _save(control);
    // A save that failed keeps the page, which says so.
    if (mounted && !_saveFailed) Navigator.of(context).pop();
  }

  void _restoreReplaced() => setState(() {
    _draft = _setup.copyWith(custom: _replaced!.custom);
    _customEdited = true;
    _replaced = null;
    _saved = false;
  });

  Future<void> _confirmClear(PedalSetup setup) async {
    final choice = await showPedalClearDialog(
      context,
      canClear: setup.hasCustomAssignments,
      canUseDefault: !setup.hasDefaultCustom,
    );
    if (choice == null || !mounted) return;
    setState(() {
      // Restore keeps the Custom draft from before this Clear or default,
      // edits made since an earlier one included. Later edits to MODE and to
      // the Record and Mute holds remain independent of restoring this map.
      _replaced = setup;
      _customEdited = true;
      _draft = switch (choice) {
        PedalClearChoice.clear => setup.clearedCustom(),
        PedalClearChoice.useDefault => setup.withDefaultCustom(),
      };
      _saved = false;
    });
  }

  // ---------------------------------------------------------------------------
  // Selection
  // ---------------------------------------------------------------------------

  /// Selects [button] on the board. A second tap on BANK shows the other
  /// bank, as a press of BANK does on the console.
  void _select(PedalButton button) => setState(() {
    if (button == PedalButton.bank && _selected == PedalButton.bank) {
      _bank = 1 - _bank;
    }
    _selected = button;
  });

  /// Shows the track pedals in the other bank.
  void _toggleBank() => setState(() => _bank = 1 - _bank);

  /// The title of the picker for [control]'s Press or Hold.
  String _pickerTitle(String control, {required bool hold}) {
    final l10n = context.l10n;
    return l10n.pedalSetupChooser(
      control,
      hold ? l10n.pedalSetupHold : l10n.pedalSetupPress,
    );
  }

  String get _selectedName => pedalSwitchLabel(context.l10n, _selected, _bank);

  // ---------------------------------------------------------------------------
  // Pickers
  // ---------------------------------------------------------------------------

  Future<void> _editModePress(PedalSetup setup) async {
    final l10n = context.l10n;
    final names = context.read<TracksCubit>().state.names;
    final chosen = await showPedalChoicePicker<InteractionMode>(
      context,
      title: _pickerTitle(_selectedName, hold: false),
      current: setup.modePress,
      groups: [
        PedalChoiceGroup(
          label: l10n.actionGroupFunctions,
          id: 'modes',
          choices: [
            for (final mode in PedalSetup.modeChoices)
              PedalChoice(
                value: mode,
                id: 'mode_${ModeAction(mode).token}',
                label: controlActionLabel(l10n, names, ModeAction(mode)),
                detail: controlActionDetail(l10n, ModeAction(mode)),
              ),
          ],
        ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(() => _draft = setup.copyWith(modePress: chosen.value));
  }

  Future<void> _editModeHold(PedalSetup setup) async {
    final l10n = context.l10n;
    final names = context.read<TracksCubit>().state.names;
    final chosen = await showPedalChoicePicker<InteractionMode?>(
      context,
      title: _pickerTitle(_selectedName, hold: true),
      current: setup.modeHold,
      groups: [
        PedalChoiceGroup(
          label: l10n.actionGroupFunctions,
          id: 'modes',
          choices: [
            PedalChoice(value: null, id: 'none', label: l10n.actionNone),
            for (final mode in PedalSetup.modeChoices)
              PedalChoice(
                value: mode,
                id: 'mode_${ModeAction(mode).token}',
                label: controlActionLabel(l10n, names, ModeAction(mode)),
                detail: controlActionDetail(l10n, ModeAction(mode)),
              ),
          ],
        ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(
      () => _draft = setup.copyWith(
        modeHold: chosen.value,
        clearModeHold: chosen.value == null,
      ),
    );
  }

  Future<void> _editRecordHold(PedalSetup setup) async {
    final l10n = context.l10n;
    final chosen = await showPedalChoicePicker<RecordHold>(
      context,
      title: _pickerTitle(_selectedName, hold: true),
      current: setup.recordHold,
      groups: [
        PedalChoiceGroup(
          label: l10n.actionGroupFunctions,
          id: 'record_hold',
          choices: [
            for (final hold in RecordHold.values)
              PedalChoice(
                value: hold,
                id: 'record_hold_${hold.name}',
                label: recordHoldLabel(l10n, hold),
              ),
          ],
        ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(() => _draft = setup.copyWith(recordHold: chosen.value));
  }

  Future<void> _editTrackHold(PedalSetup setup) async {
    final l10n = context.l10n;
    final chosen = await showPedalChoicePicker<TrackHold>(
      context,
      // One hold for all four track pedals, so the picker names the group.
      title: _pickerTitle(l10n.pedalSetupTrackGroup, hold: true),
      current: setup.trackHold,
      groups: [
        PedalChoiceGroup(
          label: l10n.actionGroupFunctions,
          id: 'track_hold',
          choices: [
            for (final hold in TrackHold.values)
              PedalChoice(
                value: hold,
                id: 'track_hold_${hold.name}',
                label: trackHoldLabel(l10n, hold),
                detail: hold == TrackHold.armOverdub
                    ? l10n.actionHelpArmOverdub
                    : null,
              ),
          ],
        ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(() => _draft = setup.copyWith(trackHold: chosen.value));
  }
}

/// The band's end: the message place, then the page's buttons, Cancel and
/// Save last.
class _DraftActions extends StatelessWidget {
  const new({required this.message, required this.buttons});

  /// What was saved or what is wrong, or `null`.
  final Widget? message;

  /// The page's buttons, left to right.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (message case final message?) ...[
        Flexible(child: message),
        const SizedBox(width: 24),
      ],
      for (final (i, button) in buttons.indexed) ...[
        if (i > 0) const SizedBox(width: 12),
        button,
      ],
    ],
  );
}

/// The band's message: that the draft was saved, or what is wrong with the
/// draft, the saved setup or the last Save. Right-aligned against the
/// buttons.
class _SetupMessage extends StatelessWidget {
  const new(this.text, {required this.color, super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: SetupText.help(context).copyWith(color: color),
    ),
  );
}

/// What the Clear custom assignments dialog was asked to do.
enum PedalClearChoice {
  /// Empty every Custom assignment.
  clear,

  /// Replace the Custom assignments with [PedalSetup.defaultCustom].
  useDefault,
}

/// The Clear custom assignments question: what it covers, what
/// it keeps, and that it is undoable until Save. Its second action puts the
/// default map back (#1908). Returns `null` when it is dismissed.
///
/// [canClear] is whether anything is assigned; [canUseDefault] is whether
/// the map differs from the default. One of the two always holds.
Future<PedalClearChoice?> showPedalClearDialog(
  BuildContext context, {
  required bool canClear,
  required bool canUseDefault,
}) => showSystemSheet<PedalClearChoice>(
  context,
  builder: (context) =>
      _PedalClearSheet(canClear: canClear, canUseDefault: canUseDefault),
);

class _PedalClearSheet extends StatelessWidget {
  const new({required this.canClear, required this.canUseDefault});

  final bool canClear;
  final bool canUseDefault;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final navigator = Navigator.of(context);
    return QuestionSheet(
      key: const Key('pedal_setup_clear_dialog'),
      title: l10n.pedalSetupClearTitle,
      body: l10n.pedalSetupClearBody,
      cancelKey: const Key('pedal_setup_clear_cancel'),
      answers: [
        SystemButton(
          key: const Key('pedal_setup_clear_default'),
          label: l10n.pedalSetupUseDefault,
          onPressed: canUseDefault
              ? () => navigator.pop(PedalClearChoice.useDefault)
              : null,
        ),
        SystemButton(
          key: const Key('pedal_setup_clear_confirm'),
          label: l10n.pedalSetupClearConfirm,
          destructive: true,
          onPressed: canClear
              ? () => navigator.pop(PedalClearChoice.clear)
              : null,
        ),
      ],
    );
  }
}
