import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_led_labels.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/pedal_setup/pedal_board_drawing.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/control/view/pedal_setup/pedal_color_dialog.dart';
import 'package:segno/control/view/pedal_setup/pedal_led_editor.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_blocks.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_map.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// What the page shows under its band.
///
/// The pedal colours take the whole page. They are a state of this page, not
/// a route, so they edit its one draft, and Back steps out of them.
enum _PedalSetupView {
  /// The SetupPedals board: the pedal board, the selected pedal, Pedal
  /// lights and External pedals.
  map,

  /// The pedal colours: per mode, a colour for every state each pedal group
  /// can show.
  leds,
}

/// Setup > Pedals, the SetupPedals board: the pedal board, and beside it
/// what the selected pedal does; under them Pedal lights and External
/// pedals (SEG-197, SEG-234).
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
    // LED colours edits Tracks and Custom; every other mode shows the
    // pedals' own colours.
    _ledMode = PedalLedMap.editableModes.contains(_control.state.mode)
        ? _control.state.mode
        : InteractionMode.record;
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

  /// The setup from before the latest Clear custom assignments emptied or
  /// replaced its Custom map, until the draft is saved or cancelled.
  PedalSetup? _replaced;

  /// Whether the draft's Custom map is this page's: a Clear, a default or a
  /// Restore since the last Save. Otherwise the saved one shows and stays.
  bool _customEdited = false;

  /// The pedal being edited. The page opens on the first track pedal.
  PedalButton _selected = PedalButton.track1;

  /// The pedal selected on the board when the pedal colours opened, selected
  /// again when they close.
  PedalButton _boardSelected = PedalButton.track1;

  /// The bank the track pedals are named and edited in.
  int _bank = 0;

  _PedalSetupView _view = _PedalSetupView.map;

  /// The mode whose colours the pedal colours show: the console's mode when
  /// the page opened, so the map shown is the one the pedals are lit from.
  late InteractionMode _ledMode;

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
                style: SetupText.help.copyWith(fontSize: 26),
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
        final dirty = _draft != null;
        final canSave = (dirty || pending) && !_saving;
        final message = switch (warning) {
          final warning? => _SetupMessage(
            warning,
            key: Key(warningKey!),
            color: SetupPalette.amber,
          ),
          _ when _saved && !dirty && !pending => _SetupMessage(
            l10n.pedalSetupSaved,
            key: const Key('pedal_setup_saved'),
            color: SetupPalette.muted,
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
        final Widget page = switch (_view) {
          _PedalSetupView.leds => SetupFrame(
            key: const Key('pedal_setup_leds'),
            title: l10n.setupPedalsColours,
            onLeading: _back,
            trailing: _DraftActions(
              message: message,
              buttons: [
                SetupButton(
                  key: const Key('pedal_led_reset'),
                  label: l10n.pedalLedReset,
                  onTap: setup.leds.isEdited(_ledMode) ? _resetLeds : null,
                ),
                cancelButton,
                saveButton,
              ],
            ),
            body: _LedsBody(
              mode: _ledMode,
              setup: setup,
              selected: _selected,
              editable: _editable,
              group: _selectedGroup,
              onMode: _showLedMode,
              onSelect: _select,
              onEdit: (state) => unawaited(_editLedColor(state)),
            ),
          ),
          _PedalSetupView.map => SetupFrame(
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
                          colors: {
                            for (final state in PedalLedMap.customStates)
                              state: setup.leds.customColorFor(
                                _customKey,
                                state,
                              ),
                          },
                          onEditModePress: () =>
                              unawaited(_editModePress(setup)),
                          onEditModeHold: () => unawaited(_editModeHold(setup)),
                          onEditRecordHold: () =>
                              unawaited(_editRecordHold(setup)),
                          onEditTrackHold: () =>
                              unawaited(_editTrackHold(setup)),
                          onOpenCustom: _openCustom,
                          onEditColor: (state) =>
                              unawaited(_editCustomColor(state)),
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
                          leds: setup.leds,
                          colours: setup.colours.set,
                          onOpenLights: _openLeds,
                          onOpenColours: () => unawaited(openPedalColours()),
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
          ),
        };
        return PopScope(
          canPop: !_saving && _view == _PedalSetupView.map,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !_saving) _back();
          },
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

  void _cancel() => setState(() {
    _draft = null;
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
      await control.changePedalSetup(_onto);
      if (!mounted) return;
      setState(() {
        _draft = null;
        _replaced = null;
        _customEdited = false;
        _saved = true;
      });
    } on Object {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
  // Tabs and selection
  // ---------------------------------------------------------------------------

  /// Opens the pedal colours on a pedal the shown mode colours: the pedal
  /// colours dim the pedals the shown mode does not colour.
  void _openLeds() => setState(() {
    _boardSelected = _selected;
    _view = _PedalSetupView.leds;
    if (!_editable.contains(_selected)) _selected = _firstLedButton(_ledMode);
  });

  /// Selects [button] on the board. A second tap on BANK shows the other
  /// bank, as a press of BANK does on the console.
  void _select(PedalButton button) => setState(() {
    if (_view == _PedalSetupView.map &&
        button == PedalButton.bank &&
        _selected == PedalButton.bank) {
      _bank = 1 - _bank;
    }
    _selected = button;
  });

  /// Shows the track pedals in the other bank.
  void _toggleBank() => setState(() => _bank = 1 - _bank);

  /// The first pedal [mode] colours: Track 1 wherever the track pedals have a
  /// state, MODE in Custom, where only MODE and Bank are the mode's own.
  static PedalButton _firstLedButton(InteractionMode mode) =>
      PedalButton.values.firstWhere(
        (button) =>
            PedalLedMap.groupOf(button) == PedalLedMap.schema(mode).keys.first,
      );

  /// The pedals the pedal colours can select.
  ///
  /// Colour is the performer's only where the function is: Record, Mute and
  /// FX light in fixed state colours, so only the switches Custom mode can
  /// assign take a colour.
  Set<PedalButton> get _editable => {
    for (final button in PedalButton.values)
      if (PedalLedMap.schema(_ledMode).containsKey(PedalLedMap.groupOf(button)))
        button,
  };

  /// The pedals the pedal colours draw as selected.
  ///
  /// The four track caps light together, because one colour map covers all
  /// four and marking only the tapped one would promise a colour per pedal
  /// that does not exist.
  Set<PedalButton> get _selectedGroup =>
      kTrackSwitches.contains(_selected) ? kTrackSwitches.toSet() : {_selected};

  // ---------------------------------------------------------------------------
  // The editor
  // ---------------------------------------------------------------------------

  void _showLedMode(InteractionMode mode) => setState(() {
    _ledMode = mode;
    if (!_editable.contains(_selected)) {
      _selected = _firstLedButton(_ledMode);
    }
  });

  void _resetLeds() => setState(() {
    _draft = _setup.copyWith(leds: _setup.leds.resetMode(_ledMode));
    _saved = false;
  });

  /// Opens the colour editor on one state of the selected group in the shown
  /// mode.
  Future<void> _editLedColor(PedalLedState state) async {
    final mode = _ledMode;
    final group = PedalLedMap.groupOf(_selected);
    await _editColor(
      (leds) => leds.colorFor(mode, group, state),
      (leds, color) => leds.withColor(mode, group, state, color),
    );
  }

  /// Opens the colour editor on the selected Custom assignment's [state].
  Future<void> _editCustomColor(PedalLedState state) async {
    final key = _customKey;
    await _editColor(
      (leds) => leds.customColorFor(key, state),
      (leds, color) => leds.withCustomColor(key, state, color),
    );
  }

  PedalBindingKey get _customKey => PedalBindingKey(
    button: _selected,
    bank: PedalBindingKey.isBankKeyed(_selected) ? _bank : null,
  );

  /// Mixes one colour and merges it into the latest draft, without
  /// resurrecting a setup replaced while the dialog was open.
  Future<void> _editColor(
    PedalColor Function(PedalLedMap leds) read,
    PedalLedMap Function(PedalLedMap leds, PedalColor color) write,
  ) async {
    final control = context.read<ControlCubit>();
    final liveAtOpen = control.state.pedalSetup;
    final chosen = await showPedalColorDialog(
      context,
      initial: read((_draft ?? liveAtOpen).leds),
      defaultColor: read(const PedalLedMap()),
    );
    if (chosen == null || !mounted) return;
    // A setup replaced while the dialog was open is not brought back. A press
    // that only turned a CTRL switch on or off did not replace it.
    final live = control.state.pedalSetup;
    final external = live.external.withConfigurationFrom(liveAtOpen.external);
    if (live != liveAtOpen.copyWith(external: external)) return;
    setState(() {
      final latest = _draft ?? control.state.pedalSetup;
      _draft = latest.copyWith(leds: write(latest.leds, chosen));
      _saved = false;
    });
  }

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
              ),
          ],
        ),
      ],
    );
    if (chosen == null || !mounted) return;
    setState(() => _draft = setup.copyWith(trackHold: chosen.value));
  }

  /// Steps out of a view that takes the whole page.
  void _back() {
    switch (_view) {
      case _PedalSetupView.map:
        break;
      case _PedalSetupView.leds:
        setState(() {
          _view = _PedalSetupView.map;
          _selected = _boardSelected;
        });
    }
  }
}

/// The band's end: the message place, then the view's buttons, Cancel and
/// Save last.
class _DraftActions extends StatelessWidget {
  const new({required this.message, required this.buttons});

  /// What was saved or what is wrong, or `null`.
  final Widget? message;

  /// The view's buttons, left to right.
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
      style: SetupText.help.copyWith(color: color),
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

/// The accepted Clear custom assignments confirmation: what it covers, what
/// it keeps, and that it is undoable until Save. Its second action puts the
/// default map back (#1908). Returns `null` when it is dismissed.
///
/// [canClear] is whether anything is assigned; [canUseDefault] is whether
/// the map differs from the default. One of the two always holds.
Future<PedalClearChoice?> showPedalClearDialog(
  BuildContext context, {
  required bool canClear,
  required bool canUseDefault,
}) {
  final surface = context.surface;
  return showDialog<PedalClearChoice>(
    context: context,
    barrierColor: surface.scrim.withValues(alpha: 0.86),
    builder: (context) =>
        _PedalClearDialog(canClear: canClear, canUseDefault: canUseDefault),
  );
}

class _PedalClearDialog extends StatelessWidget {
  const new({required this.canClear, required this.canUseDefault});

  final bool canClear;
  final bool canUseDefault;

  static const double _panelWidth = 1040;
  static const double _pad = 40;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final body = TextStyle(
      color: surface.textSecondary,
      fontSize: 24,
      height: 1.35,
    );
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox.fromSize(
          size: kLoopPenSize,
          child: Center(
            child: Material(
              key: const Key('pedal_setup_clear_dialog'),
              color: surface.card,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: surface.borderStrong),
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                width: _panelWidth,
                child: Padding(
                  padding: const EdgeInsets.all(_pad),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AppText(
                        l10n.pedalSetupClearTitle,
                        style: TextStyle(
                          color: surface.textPrimary,
                          fontSize: 38,
                          height: 1,
                        ),
                      ),
                      const SizedBox(height: 28),
                      AppText(l10n.pedalSetupClearScope, style: body),
                      const SizedBox(height: 16),
                      AppText(l10n.pedalSetupClearKeeps, style: body),
                      const SizedBox(height: 16),
                      AppText(l10n.pedalSetupClearDefault, style: body),
                      const SizedBox(height: 16),
                      AppText(l10n.pedalSetupClearDraft, style: body),
                      const SizedBox(height: 36),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          LoopOutlinedButton(
                            key: const Key('pedal_setup_clear_cancel'),
                            width: 160,
                            label: l10n.pedalSetupCancel,
                            onTap: () => Navigator.of(context).pop(),
                          ),
                          const SizedBox(width: 16),
                          Opacity(
                            opacity: canUseDefault
                                ? 1
                                : surface.disabledOpacity,
                            child: LoopOutlinedButton(
                              key: const Key('pedal_setup_clear_default'),
                              width: 440,
                              label: l10n.pedalSetupUseDefault,
                              onTap: canUseDefault
                                  ? () =>
                                        Navigator.of(context)
                                            .pop(PedalClearChoice.useDefault)
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Opacity(
                            opacity: canClear ? 1 : surface.disabledOpacity,
                            child: LoopOutlinedButton(
                              key: const Key('pedal_setup_clear_confirm'),
                              width: 300,
                              tone: LoopButtonTone.accent,
                              label: l10n.pedalSetupClearConfirm,
                              onTap: canClear
                                  ? () =>
                                        Navigator.of(context)
                                            .pop(PedalClearChoice.clear)
                                  : null,
                            ),
                          ),
                        ],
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
  }
}

/// The pedal colours: one tab per mode, the pedals the shown mode colours,
/// and the colour of each state of the selected group.
class _LedsBody extends StatelessWidget {
  const new({
    required this.mode,
    required this.setup,
    required this.selected,
    required this.editable,
    required this.group,
    required this.onMode,
    required this.onSelect,
    required this.onEdit,
  });

  /// The mode whose colours show.
  final InteractionMode mode;

  /// The draft.
  final PedalSetup setup;

  /// The pedal whose group is edited.
  final PedalButton selected;

  /// The pedals the shown mode colours.
  final Set<PedalButton> editable;

  /// The pedals drawn as selected.
  final Set<PedalButton> group;

  final ValueChanged<InteractionMode> onMode;
  final ValueChanged<PedalButton> onSelect;
  final ValueChanged<PedalLedState> onEdit;

  static const double _tabHeight = 64;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final schema = PedalLedMap.schema(mode);
    final selectedGroup = PedalLedMap.groupOf(selected);
    return Column(
      children: [
        _LedModeTabs(selected: mode, onShow: onMode, height: _tabHeight),
        const SizedBox(height: 24),
        // Each pedal the shown mode colours, in its first state's draft
        // colour.
        PedalSetupMap(
          frame: null,
          preview: {
            for (final button in PedalButton.values)
              if (schema[PedalLedMap.groupOf(button)] case final states?)
                button:
                    // A state the pedal lights in its own colour previews
                    // in it.
                    PedalLedMap.showsOwnColour(
                      mode,
                      PedalLedMap.groupOf(button),
                      states.keys.first,
                    )
                    ? setup.colours.of(button) ?? PedalColor.defaultColor
                    : setup.leds.colorFor(
                        mode,
                        PedalLedMap.groupOf(button),
                        states.keys.first,
                      ),
          },
          physicalLabels: true,
          selected: group,
          editable: editable,
          onSelect: onSelect,
          bank: 0,
        ),
        const SizedBox(height: 24),
        PedalLedEditor(
          title: pedalLedGroupLabel(l10n, selectedGroup),
          colors: {
            for (final state
                in schema[selectedGroup]?.keys ?? const <PedalLedState>[])
              // A state the pedal shows in its own colour has nothing here
              // to edit.
              if (!PedalLedMap.showsOwnColour(mode, selectedGroup, state))
                state: setup.leds.colorFor(mode, selectedGroup, state),
          },
          onEdit: onEdit,
        ),
      ],
    );
  }
}

/// The pedal colours' modes, one tab each across the body, every mode with
/// a colour map of its own.
class _LedModeTabs extends StatelessWidget {
  const new({
    required this.selected,
    required this.onShow,
    required this.height,
  });

  final InteractionMode selected;
  final ValueChanged<InteractionMode> onShow;
  final double height;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final gap = context.spacing.sm;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = fillingCardWidth(
          width: constraints.maxWidth,
          count: PedalLedMap.editableModes.length,
          gap: gap,
          minWidth: 0,
        );
        return Row(
          children: [
            for (final (i, mode) in PedalLedMap.editableModes.indexed) ...[
              if (i > 0) SizedBox(width: gap),
              LoopChoiceButton(
                key: Key('pedal_led_mode_${mode.name}'),
                label: pedalLedModeLabel(l10n, mode),
                selected: mode == selected,
                onTap: () => onShow(mode),
                width: width,
                height: height,
              ),
            ],
          ],
        );
      },
    );
  }
}
