import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/pedal_binding_key.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_led_labels.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/control_availability_view.dart';
import 'package:segno/control/view/pedal_setup/expression_calibration_panel.dart';
import 'package:segno/control/view/pedal_setup/expression_position_panel.dart';
import 'package:segno/control/view/pedal_setup/expression_target_picker.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_built_in_editor.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/control/view/pedal_setup/pedal_color_dialog.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/pedal_setup/pedal_control_dialog.dart';
import 'package:segno/control/view/pedal_setup/pedal_controls_grid.dart';
import 'package:segno/control/view/pedal_setup/pedal_jack_editor.dart';
import 'package:segno/control/view/pedal_setup/pedal_jack_tile.dart';
import 'package:segno/control/view/pedal_setup/pedal_led_editor.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_map.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';

/// Which tab of the Pedals page is open.
enum PedalSetupContext {
  /// What each of the ten pedals does: Press, Hold and colours in Custom
  /// mode, the holds Record and Mute leave open, and MODE's two modes. And
  /// what the pedals plugged into the two CTRL jacks do.
  pedals,

  /// The LED colour map: per mode, a colour for every state each pedal group
  /// can show. The four track pedals are one group.
  leds,
}

/// What the page shows under its top bar.
///
/// Calibrate and the two steps of choosing a control take the whole page: the
/// lists behind them are as long as the rig is. They are states of this page,
/// not routes, so they edit its one draft, and Back steps through them.
enum _PedalSetupView {
  /// The tabs, the pedal map and the editor under it.
  map,

  /// Teaching an expression pedal its travel.
  calibrate,

  /// Choosing where a control lives.
  destinations,

  /// Choosing the control itself.
  controls,
}

/// Why the last Save did not go through.
enum _SaveError {
  /// What a switch can turn on needs more processing than is left.
  overBudget,

  /// Anything else.
  failed,
}

/// Settings > Pedals: the pedal map stays on screen, and the pedal or CTRL
/// jack selected on it is edited under it (SEG-197).
///
/// One draft for assignments, jacks and colors, one Save. Every edit stays
/// local and nothing reaches the rig until Save, which is what lets Clear
/// custom assignments offer Restore and lets Cancel mean something. An
/// unfinished draft cannot ride out on someone else's save either: it lives
/// here, not in the cubit.
class PedalSetupPage extends StatefulWidget {
  /// Creates a [PedalSetupPage].
  const new({this.onStage, super.key});

  /// Closes the calling setup tray before returning to performance.
  final VoidCallback? onStage;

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
    _ledMode = _control.state.mode;
  }

  @override
  void dispose() {
    _endCalibration();
    super.dispose();
  }

  /// Remembered so [dispose] can end a calibration.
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

  PedalSetupContext _context = PedalSetupContext.pedals;

  /// The pedal being edited. The Pedals tab opens on the first track pedal.
  PedalButton _selected = PedalButton.track1;

  /// The CTRL jack being edited in place of [_selected], or `null`.
  PedalCtrlJack? _jack;

  /// The switch of [_jack] last chosen to edit.
  int _chosenButton = 0;

  /// Which page of the controls the editor shows.
  int _controlsPage = 0;

  /// The bank the Pedals tab shows the track pedals in.
  int _bank = 0;

  _PedalSetupView _view = _PedalSetupView.map;

  /// Which tab of the destination picker is open, kept across visits so adding
  /// two controls on one track does not start from the first tab twice.
  ExpressionDestinationKind _kind = ExpressionDestinationKind.liveInput;

  /// The destination whose controls are listed.
  ExpressionDestination? _destination;

  /// The control being pointed at something else, or `null` when adding one.
  PedalControl? _replacing;

  /// The travel being captured: the raw readings at each end, staged until Use
  /// calibration puts them in the draft.
  int? _captureHeel;
  int? _captureToe;

  /// Identifies this page's calibration to the cubit while one is open.
  Object? _calibrationToken;

  /// The mode whose colours LED colors is showing: the console's mode when
  /// the page opened, so the map shown is the one the pedals are lit from.
  late InteractionMode _ledMode;

  bool _saved = false;
  bool _saving = false;
  _SaveError? _saveError;

  /// The offsets inside the frame's content box on LED colors. The mode tabs
  /// take the row at [_modeTabsTop]; the map starts an xl gap under it, and
  /// the editor box ends at the content box's bottom edge.
  static const double _modeTabsTop = 120;
  static const double _modeTabHeight = 64;
  static const double _mapTop = 208;
  static const double _editorTop = 772;

  /// The same offsets on the Pedals tab, where the map is three quarters of
  /// that size and starts right under the title row.
  static const double _pedalsMapTop = 108;
  static const double _pedalsEditorTop = 526;

  /// Where the views that take the whole page start, and how tall they are.
  static const double _calibrateTop = 134;
  static const double _pickerTop = 122;
  static const double _pickerHeight = 814;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.watch<ControlCubit>();
    final frame = context.select<PedalCubit, PedalStateFrame?>(
      (cubit) => cubit.state.frame,
    );
    return FutureBuilder<void>(
      future: _initialLoad,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.hasError) {
          return Scaffold(
            body: LoopSettingsFrame(
              tabs: _ContextTabs(
                selected: _context,
                onOpen: _openContext,
                enabled: false,
              ),
              title: l10n.pedalSetupTitle,
              onBack: () => Navigator.of(context).maybePop(),
              onStage: _stage,
              children: [
                Positioned.fill(
                  child: Center(
                    child: AppText(
                      snapshot.hasError
                          ? l10n.pedalSetupLoadFailed
                          : l10n.pedalSetupLoading,
                      key: const Key('pedal_setup_loading'),
                      style: TextStyle(
                        color: context.surface.textSecondary,
                        fontSize: 28,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        if (_view != _PedalSetupView.map && (_jack != null || _fxKey != null)) {
          final jack = _jack;
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            child: Scaffold(
              body: _JackSubview(
                view: _view,
                jack: jack,
                setup: jack == null ? null : _jackSetup,
                controls: _controls,
                replacing: _replacing?.target,
                kind: _kind,
                destination: _destination,
                heel: _captureHeel,
                toe: _captureToe,
                onBack: _back,
                onStage: _stage,
                onKind: (kind) => setState(() => _kind = kind),
                onDestination: (destination) => setState(() {
                  _destination = destination;
                  _view = _PedalSetupView.controls;
                }),
                onSweep: _pickSweep,
                onActivation: _pickActivation,
                onParameter: _pickParameter,
                onCapture: ({required isHeel, required raw}) => setState(() {
                  if (isHeel) {
                    _captureHeel = raw;
                  } else {
                    _captureToe = raw;
                  }
                }),
                onLinkLost: _dropCaptures,
                onUseCalibration: _useCalibration,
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
        final pedals = _context == PedalSetupContext.pedals;
        // A While held note with a Hold beside it, wherever it is on the map:
        // the name of the first switch with one.
        final conflict = switch ((
          setup.heldPressConflict,
          setup.external.heldPressConflict,
        )) {
          (final key?, _) => pedalSwitchLabel(l10n, key.button, key.bank ?? 0),
          (_, final input?) => externalSwitchName(
            l10n,
            input.jack,
            setup.external.forJack(input.jack).type,
            PedalCtrlContact.values.indexOf(input.contact),
          ),
          _ => null,
        };
        // One message place, so the first thing to act on is the one said.
        // The held-press conflict leads: it turns Save off, and the others
        // all ask for a Save. Then a save whose result is not known, a save
        // that was refused or failed, and a saved setup that could not be read.
        final (warning, warningKey) = switch (control.state) {
          _ when conflict != null => (
            l10n.pedalHeldPressConflict(conflict),
            'pedal_setup_held_conflict',
          ),
          final state when state.pedalSetupPersistenceUncertain => (
            l10n.pedalSetupSaveUncertain,
            'pedal_setup_save_uncertain',
          ),
          _ when _saveError == _SaveError.overBudget => (
            l10n.fxBindOverBudget,
            'pedal_setup_over_budget',
          ),
          final state
              when _saveError == _SaveError.failed ||
                  state.pedalSetupRuntimeUnsaved =>
            (l10n.pedalSetupSaveFailed, 'pedal_setup_save_failed'),
          final state when state.pedalSetupUnavailable => (
            l10n.pedalSetupUnavailable,
            'pedal_setup_unavailable',
          ),
          _ => (null, null),
        };
        return PopScope(
          canPop: !_saving,
          child: AbsorbPointer(
            absorbing: _saving,
            child: ExcludeFocus(
              excluding: _saving,
              child: Scaffold(
                body: LoopSettingsFrame(
                  key: const Key('pedal_setup_page'),
                  tabs: _ContextTabs(selected: _context, onOpen: _openContext),
                  title: l10n.pedalSetupTitle,
                  onBack: () => Navigator.of(context).maybePop(),
                  onStage: _stage,
                  actions: _SetupActions(
                    setupContext: _context,
                    dirty: _draft != null,
                    saving: _saving,
                    saved: _saved,
                    pending: pending,
                    warning: warning,
                    warningKey: warningKey,
                    conflicting: conflict != null,
                    ledsEdited: !pedals && setup.leds.isEdited(_ledMode),
                    canRestore: _replaced != null,
                    onResetLeds: _resetLeds,
                    onClearCustom: () => unawaited(_confirmClear(setup)),
                    onRestoreCustom: _restoreReplaced,
                    onCancel: _cancel,
                    onSave: () => unawaited(_save(control, setup)),
                  ),
                  children: [
                    if (!pedals)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: _modeTabsTop,
                        height: _modeTabHeight,
                        child: _LedModeTabs(
                          selected: _ledMode,
                          onShow: _showLedMode,
                          height: _modeTabHeight,
                        ),
                      ),
                    // The pedal map, centred on the page as on the console.
                    Positioned(
                      left: 0,
                      right: 0,
                      top: pedals ? _pedalsMapTop : _mapTop,
                      child: Center(
                        child: PedalSetupMap(
                          frame: frame,
                          // LED colors previews the shown mode's draft
                          // colours; the Pedals tab shows what the pedal
                          // lights now.
                          preview: pedals ? null : _ledPreview(setup),
                          physicalLabels: !pedals,
                          compact: pedals,
                          selected: _selectedGroup,
                          editable: _editable,
                          onSelect: _select,
                          bank: _bank,
                          jacks: [
                            if (pedals)
                              for (final jack in PedalCtrlJack.values)
                                PedalJackTile(
                                  key: Key('pedal_setup_jack_${jack.name}'),
                                  jack: jack,
                                  type: setup.external.forJack(jack).type,
                                  selected: jack == _jack,
                                  onTap: () => _selectJack(jack),
                                ),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: pedals ? _pedalsEditorTop : _editorTop,
                      child: switch (_context) {
                        PedalSetupContext.pedals when _jack != null =>
                          PedalJackEditor(
                            jack: _jack!,
                            setup: _jackSetup,
                            button: _button,
                            controlsPage: _controlsPage,
                            onEditType: () => unawaited(_editType()),
                            onButton: (button) => setState(() {
                              _chosenButton = button;
                              _controlsPage = 0;
                            }),
                            onEditAction: (action) =>
                                unawaited(_editJackAction(action)),
                            onHardware: (hardware) => _editSwitch(
                              (setup) => setup.copyWith(hardware: hardware),
                            ),
                            onCalibrate: _openCalibrate,
                            onAddControl: () => setState(
                              () => _view = _PedalSetupView.destinations,
                            ),
                            onOpenControl: (control) =>
                                unawaited(_openControl(control)),
                            onControlsPage: (page) =>
                                setState(() => _controlsPage = page),
                          ),
                        PedalSetupContext.pedals => PedalBuiltInEditor(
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
                          onEditCustom: ({required hold}) =>
                              unawaited(_editCustom(setup, hold: hold)),
                          onEditColor: (state) =>
                              unawaited(_editCustomColor(state)),
                          controlsPage: _controlsPage,
                          onAddControl: () => setState(
                            () => _view = _PedalSetupView.destinations,
                          ),
                          onOpenControl: (control) =>
                              unawaited(_openControl(control)),
                          onControlsPage: (page) =>
                              setState(() => _controlsPage = page),
                        ),
                        PedalSetupContext.leds => PedalLedEditor(
                          title: pedalLedGroupLabel(
                            l10n,
                            PedalLedMap.groupOf(_selected),
                          ),
                          colors: {
                            for (final state in PedalLedMap.schema(
                              _ledMode,
                            )[PedalLedMap.groupOf(_selected)]!.keys)
                              state: setup.leds.colorFor(
                                _ledMode,
                                PedalLedMap.groupOf(_selected),
                                state,
                              ),
                          },
                          onEdit: (state) => unawaited(_editLedColor(state)),
                        ),
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The setup the page shows: the draft, or the live one until there is one.
  PedalSetup get _setup => _draft ?? _control.state.pedalSetup;

  /// The setup of the jack being edited.
  ExternalJackSetup get _jackSetup => _setup.external.forJack(_jack!);

  /// The built-in pedal whose FX mode controls are being edited, in the bank
  /// shown, or `null` when a jack, MODE or BANK is selected (SEG-197).
  PedalBindingKey? get _fxKey {
    if (_context != PedalSetupContext.pedals ||
        _jack != null ||
        PedalBindingKey.unbindable.contains(_selected)) {
      return null;
    }
    return PedalBindingKey(
      button: _selected,
      bank: PedalBindingKey.isBankKeyed(_selected) ? _bank : null,
    );
  }

  /// The controls of the switch, expression pedal or built-in pedal being
  /// edited, in the order they show.
  List<PedalControl> get _controls => switch (_fxKey) {
    final key? => PedalControl.ofControls(
      _setup.fxControlsFor(key.button, bank: key.bank ?? 0),
    ),
    null => PedalControl.of(_jackSetup, button: _button),
  };

  /// The switch being edited: the one chosen, or the first when what is in
  /// the jack has no such switch.
  int get _button =>
      _chosenButton < _jackSetup.type.switchCount ? _chosenButton : 0;

  void _stage() {
    widget.onStage?.call();
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _cancel() => setState(() {
    _draft = null;
    _replaced = null;
    _saved = false;
    _saveError = null;
  });

  Future<void> _save(ControlCubit control, PedalSetup setup) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await control.setPedalSetup(setup);
      if (!mounted) return;
      setState(() {
        _draft = null;
        _replaced = null;
        _saved = true;
      });
    } on FxReachOverBudget {
      // Refused, not failed (#1723): the draft stays, to take something off.
      if (mounted) setState(() => _saveError = _SaveError.overBudget);
    } on Object {
      if (mounted) setState(() => _saveError = _SaveError.failed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _restoreReplaced() => setState(() {
    _draft = _setup.copyWith(custom: _replaced!.custom);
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

  void _openContext(PedalSetupContext next) {
    if (next == _context) return;
    setState(() {
      _context = next;
      _jack = null;
      // Land on a pedal this tab can edit: LED colors dims the pedals the
      // shown mode does not colour.
      _selected = switch (next) {
        PedalSetupContext.pedals => PedalButton.track1,
        PedalSetupContext.leds => _firstLedButton(_ledMode),
      };
    });
  }

  /// Selects [button] on the map. On the Pedals tab a second tap on BANK
  /// shows the other bank, as a press of BANK does on the console.
  void _select(PedalButton button) => setState(() {
    if (_context == PedalSetupContext.pedals &&
        button == PedalButton.bank &&
        _jack == null &&
        _selected == PedalButton.bank) {
      _bank = 1 - _bank;
    }
    if (button != _selected || _jack != null) _controlsPage = 0;
    _selected = button;
    _jack = null;
  });

  /// Selects [jack] on the map, on its first switch.
  void _selectJack(PedalCtrlJack jack) {
    if (jack == _jack) return;
    setState(() {
      _jack = jack;
      _chosenButton = 0;
      _controlsPage = 0;
    });
  }

  /// The first pedal [mode] colours: Track 1 wherever the track pedals have a
  /// state, MODE in Custom, where only MODE and Bank are the mode's own.
  static PedalButton _firstLedButton(InteractionMode mode) =>
      PedalButton.values.firstWhere(
        (button) =>
            PedalLedMap.groupOf(button) == PedalLedMap.schema(mode).keys.first,
      );

  /// The pedals this tab can select.
  Set<PedalButton> get _editable => switch (_context) {
    // Every pedal has an editor on the Pedals tab, BANK's note included.
    PedalSetupContext.pedals => PedalButton.values.toSet(),
    // Colour is the performer's only where the function is: Record, Mute and
    // FX light in fixed state colours, so only the switches Custom mode can
    // assign take a colour.
    PedalSetupContext.leds => {
      for (final button in PedalButton.values)
        if (PedalLedMap.schema(_ledMode)
            .containsKey(PedalLedMap.groupOf(button)))
          button,
    },
  };

  /// The pedals drawn as selected.
  ///
  /// On LED colors the four track caps light together, because one colour
  /// map covers all four and marking only the tapped one would promise a
  /// colour per pedal that does not exist.
  Set<PedalButton> get _selectedGroup => switch (_context) {
    _ when _jack != null => const {},
    PedalSetupContext.leds when kTrackSwitches.contains(_selected) =>
      kTrackSwitches.toSet(),
    _ => {_selected},
  };

  // ---------------------------------------------------------------------------
  // The editor
  // ---------------------------------------------------------------------------

  /// Each pedal the shown mode colours, in its first state's draft colour.
  Map<PedalButton, PedalColor> _ledPreview(PedalSetup setup) {
    final schema = PedalLedMap.schema(_ledMode);
    return {
      for (final button in PedalButton.values)
        if (schema[PedalLedMap.groupOf(button)] case final states?)
          button: setup.leds.colorFor(
            _ledMode,
            PedalLedMap.groupOf(button),
            states.keys.first,
          ),
    };
  }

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
    if (chosen == null || !mounted || control.state.pedalSetup != liveAtOpen) {
      return;
    }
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

  Future<void> _editCustom(PedalSetup setup, {required bool hold}) async {
    final names = context.read<TracksCubit>().state.names;
    final pair = setup.customFor(_selected, bank: _bank);
    final chosen = await showControlActionPicker(
      context,
      title: _pickerTitle(_selectedName, hold: hold),
      current: hold ? pair.hold : pair.press,
      trackNames: names,
    );
    if (chosen == null || !mounted) return;
    setState(() {
      final next = hold
          ? pair.withHold(chosen.value)
          : pair.withPress(chosen.value);
      _draft = setup.withCustom(_selected, bank: _bank, pair: next);
    });
  }

  // ---------------------------------------------------------------------------
  // The CTRL jacks
  // ---------------------------------------------------------------------------

  /// Writes the jack being edited into the draft. An edit that changes
  /// nothing starts no draft.
  void _editJack(ExternalJackSetup Function(ExternalJackSetup jack) edit) {
    final next = edit(_jackSetup);
    if (next == _jackSetup) return;
    setState(() {
      _draft = _setup.copyWith(
        external: _setup.external.withJack(_jack!, next),
      );
      _saved = false;
      // It said what the jacks turned on before this edit. The next Save
      // checks again.
      if (_saveError == _SaveError.overBudget) _saveError = null;
    });
  }

  /// Writes the switch being edited into the draft.
  void _editSwitch(
    ExternalSwitchSetup Function(ExternalSwitchSetup setup) edit,
  ) => _editJack((jack) {
    final setup = jack.switchAt(_button);
    return setup == null ? jack : jack.withSwitch(_button, edit(setup));
  });

  Future<void> _editType() async {
    final l10n = context.l10n;
    final title = l10n.externalPedalTypeTitle(externalJackName(l10n, _jack!));
    final chosen = await showPedalChoicePicker<ExternalJackType>(
      context,
      title: title,
      current: _jackSetup.type,
      groups: [
        PedalChoiceGroup(
          label: title,
          id: 'type',
          choices: [
            for (final type in const [
              ExternalJackType.expression,
              ExternalJackType.singleSwitch,
              ExternalJackType.dualSwitch,
            ])
              PedalChoice(
                value: type,
                id: 'type_${type.name}',
                label: externalTypeLabel(l10n, type),
              ),
          ],
        ),
      ],
    );
    if (chosen == null || !mounted || chosen.value == _jackSetup.type) return;
    // Every type keeps its own assignments, so changing back brings them
    // back.
    _editJack((jack) => jack.copyWith(type: chosen.value));
    setState(() {
      _chosenButton = 0;
      _controlsPage = 0;
    });
  }

  Future<void> _editJackAction(PedalJackAction action) async {
    final l10n = context.l10n;
    final type = _jackSetup.type;
    final setup = _jackSetup.switchAt(_button);
    if (setup == null) return;
    final chosen = await showControlActionPicker(
      context,
      title: l10n.pedalSetupChooser(
        externalSwitchName(l10n, _jack!, type, _button),
        action.label(l10n),
      ),
      current: action.of(setup),
      trackNames: context.read<TracksCubit>().state.names,
    );
    if (chosen == null || !mounted) return;
    // Another page or client may have saved a different pedal meanwhile. The
    // action was chosen for the one that is gone.
    if (_jackSetup.type != type ||
        _jackSetup.switchAt(_button)?.hardware != setup.hardware) {
      return;
    }
    _editSwitch(
      (setup) => switch (action) {
        PedalJackAction.press => setup.copyWith(
          gestures: setup.gestures.withPress(chosen.value),
        ),
        PedalJackAction.hold => setup.copyWith(
          gestures: setup.gestures.withHold(chosen.value),
        ),
        PedalJackAction.change => setup.copyWith(
          change: chosen.value,
          clearChange: chosen.value == null,
        ),
      },
    );
  }

  /// Writes a change to the controls being edited into the draft: a jack
  /// switch's, or a built-in pedal's FX mode controls. [check] asks the
  /// console first whether what the draft could switch on still fits the
  /// effects budget, so a control that would not fit is refused as it is
  /// added (SEG-197). Returns whether the change was written.
  bool _editControls(
    ExternalControls Function(ExternalControls controls) edit, {
    bool check = false,
  }) {
    final key = _fxKey;
    if (key == null) {
      if (check) {
        final setup = _jackSetup.switchAt(_button);
        if (setup == null) return false;
        final next = _setup.copyWith(
          external: _setup.external.withJack(
            _jack!,
            _jackSetup.withSwitch(
              _button,
              setup.copyWith(controls: edit(setup.controls)),
            ),
          ),
        );
        if (!_fits(next)) return false;
      }
      _editSwitch((setup) => setup.copyWith(controls: edit(setup.controls)));
      return true;
    }
    final current = _setup.fxControlsFor(key.button, bank: key.bank ?? 0);
    final next = _setup.withFxControls(key, edit(current));
    if (next == _setup) return true;
    if (check && !_fits(next)) return false;
    setState(() {
      _draft = next;
      _saved = false;
      if (_saveError == _SaveError.overBudget) _saveError = null;
    });
    return true;
  }

  /// Whether what [draft] could switch on fits the effects budget. When it
  /// does not, the page says so in the title row and goes back to the map.
  bool _fits(PedalSetup draft) {
    try {
      _control.checkPedalSetupReach(draft);
      return true;
    } on FxReachOverBudget {
      setState(() {
        _saveError = _SaveError.overBudget;
        _view = _PedalSetupView.map;
        _replacing = null;
      });
      return false;
    }
  }

  Future<void> _openControl(PedalControl control) async {
    final request = await showPedalControlDialog(
      context,
      control: control,
      latching:
          _fxKey == null &&
          _jackSetup.switchAt(_button)?.hardware ==
              ExternalSwitchHardware.latching,
      onChanged: (next) {
        // A value being edited by keyboard is put back as the dialog closes,
        // which must not bring back a control that was just removed.
        if (!mounted || !_drives(next.target)) return;
        if (_fxKey != null) {
          _editControls(next.appliedTo);
        } else {
          _editJack((jack) => next.writtenTo(jack, button: _button));
        }
      },
    );
    if (!mounted) return;
    switch (request) {
      case PedalControlRequest.change:
        setState(() {
          _replacing = control;
          _view = _PedalSetupView.destinations;
        });
      case PedalControlRequest.remove:
        if (_fxKey != null) {
          _editControls(control.takenFrom);
        } else {
          _editJack((jack) => control.removedFrom(jack, button: _button));
        }
      case null:
    }
  }

  /// Whether the switch or pedal being edited has a control on [target].
  bool _drives(Object target) => _controlIndex(target) >= 0;

  int _controlIndex(Object target) =>
      _controls.indexWhere((control) => control.target == target);

  /// Steps out of a view that takes the whole page.
  void _back() {
    switch (_view) {
      case _PedalSetupView.map:
        break;
      case _PedalSetupView.calibrate:
        _leaveCalibrate();
      case _PedalSetupView.destinations:
        setState(() {
          _view = _PedalSetupView.map;
          _replacing = null;
        });
      case _PedalSetupView.controls:
        setState(() => _view = _PedalSetupView.destinations);
    }
  }

  // ---------------------------------------------------------------------------
  // Choosing a control
  // ---------------------------------------------------------------------------

  void _pickSweep(ControlValueTarget target) {
    if (!controlAvailability(context).canAssign(target)) return;
    final replacing = _replacing?.target;
    _editJack((jack) {
      final expression = jack.expression;
      return jack.copyWith(
        expression: replacing == null
            ? expression.withMapping(ExpressionMapping(target: target))
            : expression.copyWith(
                mappings: [
                  // The range stays: the performer chose how far this pedal
                  // travels, and another control does not change that.
                  for (final mapping in expression.mappings)
                    if (mapping.target == replacing)
                      ExpressionMapping(
                        target: target,
                        heel: mapping.heel,
                        toe: mapping.toe,
                      )
                    else
                      mapping,
                ],
              ),
      );
    });
    _showControl(target);
  }

  void _pickActivation(FxBindingTarget target) {
    if (!controlAvailability(context).canAssign(target)) return;
    final replacing = _replacing?.target;
    final written = _editControls(
      (controls) => replacing is FxBindingTarget
          ? controls.repointActivation(replacing, target)
          : controls.withActivation(ExternalActivation(target: target)),
      check: true,
    );
    if (written) _showControl(target);
  }

  void _pickParameter(ControlValueTarget target) {
    final availability = controlAvailability(context);
    final key = _fxKey;
    final controls = key != null
        ? _setup.fxControlsFor(key.button, bank: key.bank ?? 0)
        : _jackSetup.switchAt(_button)?.controls;
    if (controls == null || !availability.canAssign(target)) return;
    final replacing = _replacing?.target;
    _control.addExternalParameter(
      controls,
      target,
      owned: availability.owned,
      replacing: replacing is ControlValueTarget ? replacing : null,
      onAdded: (next) {
        if (!mounted) return;
        if (_editControls((_) => next, check: true)) _showControl(target);
      },
    );
  }

  /// Returns to the map, with the control on [target] among those showing.
  void _showControl(Object target) => setState(() {
    _view = _PedalSetupView.map;
    _replacing = null;
    _controlsPage = PedalControlsGrid.pageOf(
      _controlIndex(target),
      count: _controls.length,
    );
  });

  // ---------------------------------------------------------------------------
  // Calibrate
  // ---------------------------------------------------------------------------

  void _openCalibrate() {
    // Told before the view opens, not after: a sweep arriving between the two
    // would be dispatched by a pedal the performer is already teaching.
    final token = Object();
    _calibrationToken = token;
    _control.beginExternalCalibration(_jack!, owner: token);
    setState(() => _view = _PedalSetupView.calibrate);
  }

  void _useCalibration(ExpressionCalibration travel) {
    _leaveCalibrate();
    _editJack(
      (jack) => jack.copyWith(
        expression: jack.expression.copyWith(calibration: travel),
      ),
    );
  }

  void _leaveCalibrate() {
    _endCalibration();
    setState(() {
      _view = _PedalSetupView.map;
      _captureHeel = null;
      _captureToe = null;
    });
  }

  /// The link dropped with captures in hand: they were readings from a board
  /// that is no longer there, and the accepted design discards them rather
  /// than letting half of an old travel meet half of a new one.
  void _dropCaptures() {
    if (!mounted) return;
    setState(() {
      _captureHeel = null;
      _captureToe = null;
    });
  }

  void _endCalibration() {
    final token = _calibrationToken;
    _calibrationToken = null;
    if (token != null) _control.endExternalCalibration(token);
  }
}

/// The page while an expression pedal is calibrated or a control is chosen
/// for a jack or a built-in pedal: one step over the whole content box, with
/// no Save. Save and Cancel belong
/// to the draft, and saving in the middle of a choice would commit an
/// unfinished one.
class _JackSubview extends StatelessWidget {
  const new({
    required this.view,
    required this.jack,
    required this.setup,
    required this.controls,
    required this.replacing,
    required this.kind,
    required this.destination,
    required this.heel,
    required this.toe,
    required this.onBack,
    required this.onStage,
    required this.onKind,
    required this.onDestination,
    required this.onSweep,
    required this.onActivation,
    required this.onParameter,
    required this.onCapture,
    required this.onLinkLost,
    required this.onUseCalibration,
  });

  final _PedalSetupView view;

  /// The jack being edited, or `null` for a built-in pedal.
  final PedalCtrlJack? jack;

  /// The jack's setup in the draft, or `null` for a built-in pedal.
  final ExternalJackSetup? setup;

  /// The controls of the switch or pedal a control is chosen for.
  final List<PedalControl> controls;

  /// The target being replaced, or `null` when adding one.
  final Object? replacing;

  /// Which tab of the destinations is open.
  final ExpressionDestinationKind kind;

  /// The destination whose controls are listed.
  final ExpressionDestination? destination;

  /// The raw readings captured at each end so far.
  final int? heel;
  final int? toe;

  final VoidCallback onBack;
  final VoidCallback onStage;
  final ValueChanged<ExpressionDestinationKind> onKind;
  final ValueChanged<ExpressionDestination> onDestination;

  /// Chooses what an expression pedal sweeps.
  final ValueChanged<ControlValueTarget> onSweep;

  /// Chooses an effect for a switch to turn on and off.
  final ValueChanged<FxBindingTarget> onActivation;

  /// Chooses a parameter for a switch to set.
  final ValueChanged<ControlValueTarget> onParameter;

  /// Captures the reading `raw` as the heel or the toe.
  final void Function({required bool isHeel, required int? raw}) onCapture;

  /// Drops the captures, after the frame in which the link went away.
  final VoidCallback onLinkLost;
  final ValueChanged<ExpressionCalibration> onUseCalibration;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final setup = this.setup;
    final expression = setup?.type == ExternalJackType.expression;
    return LoopSettingsFrame(
      key: const Key('pedal_setup_subview'),
      crumb: l10n.pedalSetupCrumb,
      title: switch (view) {
        _PedalSetupView.calibrate => l10n.expressionCalibrateTitle,
        _PedalSetupView.destinations => l10n.expressionChooseDestination,
        _ => l10n.expressionChooseControl,
      },
      onBack: onBack,
      onStage: onStage,
      children: [
        if (view == _PedalSetupView.calibrate && jack != null && setup != null)
          Positioned(
            left: 0,
            top: _PedalSetupPageState._calibrateTop,
            child: _CalibrateWorkspace(
              jack: jack!,
              calibration: setup.expression.calibration,
              heel: heel,
              toe: toe,
              onLinkLost: onLinkLost,
              onCapture: onCapture,
              onCancel: onBack,
              onUse: onUseCalibration,
            ),
          )
        else
          Positioned(
            left: 0,
            right: 0,
            top: _PedalSetupPageState._pickerTop,
            height: _PedalSetupPageState._pickerHeight,
            child: switch (destination) {
              final destination? when view == _PedalSetupView.controls =>
                expression
                    ? ExpressionControlPicker(
                        destination: destination,
                        taken: {
                          for (final control in controls)
                            if (control case PedalSweep(:final target)
                                when target != replacing)
                              target,
                        },
                        onPick: onSweep,
                      )
                    : ExternalControlTargetList(
                        destination: destination,
                        replacing: replacing,
                        taken: {for (final control in controls) control.target},
                        onActivation: (activation) =>
                            onActivation(activation.target),
                        onParameter: (control) => onParameter(control.target),
                      ),
              _ => ExpressionDestinationPicker(
                destinations: expressionDestinations(
                  l10n,
                  context.watch<TracksCubit>().state.names,
                  controlAvailability(context, watch: true),
                  withActivations: !expression,
                ),
                kind: kind,
                onKind: onKind,
                onOpen: onDestination,
              ),
            },
          ),
      ],
    );
  }
}

/// Teaching an expression pedal its travel: where it is, beside the heel and
/// toe captures.
class _CalibrateWorkspace extends StatelessWidget {
  const new({
    required this.jack,
    required this.calibration,
    required this.heel,
    required this.toe,
    required this.onLinkLost,
    required this.onCapture,
    required this.onCancel,
    required this.onUse,
  });

  final PedalCtrlJack jack;

  /// The travel the pedal has now.
  final ExpressionCalibration? calibration;

  final int? heel;
  final int? toe;
  final VoidCallback onLinkLost;
  final void Function({required bool isHeel, required int? raw}) onCapture;
  final VoidCallback onCancel;
  final ValueChanged<ExpressionCalibration> onUse;

  static const double _width = 1720;
  static const double _height = 802;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: _width,
    height: _height,
    child: BlocSelector<PedalCubit, PedalState, int?>(
      selector: (state) => expressionReading(state, jack),
      builder: (context, raw) {
        if (raw == null && (heel != null || toe != null)) {
          WidgetsBinding.instance.addPostFrameCallback((_) => onLinkLost());
        }
        return Row(
          children: [
            ExpressionPositionPanel(
              raw: raw,
              calibration: calibration,
              height: _height,
            ),
            const SizedBox(width: 90),
            Expanded(
              child: SizedBox(
                height: _height,
                child: ExpressionCalibrationPanel(
                  heel: heel,
                  toe: toe,
                  connected: raw != null,
                  onCapture: ({required isHeel}) =>
                      onCapture(isHeel: isHeel, raw: raw),
                  onCancel: onCancel,
                  onUse: onUse,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// The title row, right of the title: the message place, the tab's own
/// buttons, and Cancel and Save for the draft.
class _SetupActions extends StatelessWidget {
  const new({
    required this.setupContext,
    required this.dirty,
    required this.saving,
    required this.saved,
    required this.pending,
    required this.warning,
    required this.warningKey,
    required this.ledsEdited,
    required this.conflicting,
    required this.canRestore,
    required this.onResetLeds,
    required this.onClearCustom,
    required this.onRestoreCustom,
    required this.onCancel,
    required this.onSave,
  });

  final PedalSetupContext setupContext;

  /// Whether the page holds an unsaved draft.
  final bool dirty;

  final bool saving;

  /// Whether the last Save went through.
  final bool saved;

  /// Whether the rig may not hold the setup shown: unavailable, uncertain or
  /// unsaved at runtime.
  final bool pending;

  /// What is wrong with the draft, the saved setup or the last Save, or
  /// `null`.
  final String? warning;

  /// The widget key [warning] is found by.
  final String? warningKey;

  /// Whether the shown mode's LED colours differ from the defaults.
  final bool ledsEdited;

  /// Whether a switch holds a pair that cannot be saved.
  final bool conflicting;

  /// Whether Clear custom assignments has something to restore.
  final bool canRestore;

  final VoidCallback onResetLeds;
  final VoidCallback onClearCustom;
  final VoidCallback onRestoreCustom;
  final VoidCallback onCancel;
  final VoidCallback onSave;

  /// The title's own share of the row, which the actions leave free.
  static const double _titleWidth = 200;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final canSave = (dirty || pending) && !conflicting && !saving;
    final restoreShown = canRestore && setupContext == PedalSetupContext.pedals;
    return SizedBox(
      width: LoopSettingsFrame.contentWidthOf(context) - _titleWidth,
      child: Row(
        children: [
          // The message place takes what the buttons leave.
          Expanded(
            child: switch (warning) {
              final warning? => _SetupMessage(
                warning,
                key: Key(warningKey!),
                color: surface.warning,
              ),
              _ when saved && !dirty && !pending => _SetupMessage(
                l10n.pedalSetupSaved,
                key: const Key('pedal_setup_saved'),
                color: surface.textSecondary,
              ),
              _ => const SizedBox.shrink(),
            },
          ),
          const SizedBox(width: 24),
          if (setupContext == PedalSetupContext.leds) ...[
            LoopOutlinedButton(
              key: const Key('pedal_led_reset'),
              width: 300,
              label: l10n.pedalLedReset,
              onTap: ledsEdited ? onResetLeds : null,
            ),
            const SizedBox(width: 24),
          ],
          if (setupContext == PedalSetupContext.pedals) ...[
            if (restoreShown) ...[
              LoopOutlinedButton(
                key: const Key('pedal_setup_restore_custom'),
                width: 300,
                label: l10n.pedalSetupRestoreCustom,
                onTap: onRestoreCustom,
              ),
              const SizedBox(width: 16),
            ],
            LoopOutlinedButton(
              key: const Key('pedal_setup_clear_custom'),
              width: 380,
              label: l10n.pedalSetupClearCustom,
              onTap: onClearCustom,
            ),
            const SizedBox(width: 24),
          ],
          Opacity(
            opacity: dirty && !saving ? 1 : surface.disabledOpacity,
            child: LoopOutlinedButton(
              key: const Key('pedal_setup_cancel'),
              width: 125,
              label: l10n.pedalSetupCancel,
              onTap: dirty && !saving ? onCancel : null,
            ),
          ),
          const SizedBox(width: 16),
          Opacity(
            opacity: canSave ? 1 : surface.disabledOpacity,
            child: LoopOutlinedButton(
              key: const Key('pedal_setup_save'),
              width: 125,
              tone: LoopButtonTone.accent,
              label: saving ? l10n.pedalSetupSaving : l10n.pedalSetupSave,
              onTap: canSave ? onSave : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// The title row's message: that the draft was saved, or what is wrong with
/// the draft, the saved setup or the last Save. Right-aligned against the
/// buttons.
class _SetupMessage extends StatelessWidget {
  const new(this.text, {required this.color, super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: AppText(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: TextStyle(color: color, fontSize: 24, height: 1.25),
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

/// The two tabs as the top bar's section tabs: peers, not a path, as the
/// Library draws Sessions and Audio.
///
/// While the setup loads they are drawn but not [enabled], so the top bar
/// does not change when the page arrives.
class _ContextTabs extends StatelessWidget {
  const new({
    required this.selected,
    required this.onOpen,
    this.enabled = true,
  });

  final PedalSetupContext selected;
  final ValueChanged<PedalSetupContext> onOpen;
  final bool enabled;

  /// Each tab's size: the label at its full 24 px with the button's
  /// padding, and the top bar's height less its margins.
  static const double _width = 216;
  static const double _height = 64;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, (value, label)) in [
          (PedalSetupContext.pedals, l10n.pedalSetupTitle),
          (PedalSetupContext.leds, l10n.pedalSetupContextLeds),
        ].indexed) ...[
          if (i > 0) SizedBox(width: context.spacing.md),
          LoopChoiceButton(
            key: Key('pedal_setup_context_${value.name}'),
            label: label,
            selected: selected == value,
            enabled: enabled,
            onTap: () => onOpen(value),
            width: _width,
            height: _height,
          ),
        ],
      ],
    );
  }
}

/// LED colors' modes, one tab each across the content box, every mode with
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
    final width = fillingCardWidth(
      width: LoopSettingsFrame.contentWidthOf(context),
      count: InteractionMode.values.length,
      gap: gap,
      minWidth: 0,
    );
    return Row(
      children: [
        for (final (i, mode) in InteractionMode.values.indexed) ...[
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
  }
}
