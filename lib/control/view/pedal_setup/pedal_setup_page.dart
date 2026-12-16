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
import 'package:segno/control/view/pedal_setup/pedal_built_in_editor.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/control/view/pedal_setup/pedal_color_dialog.dart';
import 'package:segno/control/view/pedal_setup/pedal_led_editor.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_map.dart';
import 'package:segno/control/view/pedal_setup/touch_test_page.dart';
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
  /// mode, the holds Record and Mute leave open, and MODE's two modes.
  pedals,

  /// The LED colour map: per mode, a colour for every state each pedal group
  /// can show. The four track pedals are one group.
  leds,
}

/// Settings > Pedals: the pedal map stays on screen, and the pedal selected
/// on it is edited under it (SEG-197).
///
/// One draft for assignments and colors, one Save. Every edit stays local and
/// nothing reaches the rig until Save, which is what lets Clear custom
/// assignments offer Restore and lets Cancel mean something. An unfinished
/// draft cannot ride out on someone else's save either: it lives here, not in
/// the cubit.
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
    final control = context.read<ControlCubit>();
    _initialLoad = control.load();
    _ledMode = control.state.mode;
  }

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

  /// The bank the Pedals tab shows the track pedals in.
  int _bank = 0;

  /// The mode whose colours LED colors is showing: the console's mode when
  /// the page opened, so the map shown is the one the pedals are lit from.
  late InteractionMode _ledMode;

  bool _saved = false;
  bool _saving = false;
  bool _saveFailed = false;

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
        final setup = _draft ?? control.state.pedalSetup;
        // The rig may not hold the setup shown, so it can be saved again with
        // nothing edited.
        final pending =
            control.state.pedalSetupPersistenceUncertain ||
            control.state.pedalSetupUnavailable ||
            control.state.pedalSetupRuntimeUnsaved;
        final pedals = _context == PedalSetupContext.pedals;
        // A While held note with a Hold beside it, wherever it is on the map.
        final conflict = setup.heldPressConflict;
        // One message place, so the first thing to act on is the one said.
        // The held-press conflict leads: it turns Save off, and the others
        // all ask for a Save. Then a save whose result is not known, a save
        // that failed, and a saved setup that could not be read.
        final (warning, warningKey) = switch (control.state) {
          _ when conflict != null => (
            l10n.pedalHeldPressConflict(
              pedalSwitchLabel(l10n, conflict.button, conflict.bank ?? 0),
            ),
            'pedal_setup_held_conflict',
          ),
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
                    onExternal: () => unawaited(openExternalPedals()),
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
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: pedals ? _pedalsEditorTop : _editorTop,
                      child: switch (_context) {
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

  void _stage() {
    widget.onStage?.call();
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _cancel() => setState(() {
    _draft = null;
    _replaced = null;
    _saved = false;
    _saveFailed = false;
  });

  Future<void> _save(ControlCubit control, PedalSetup setup) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      // External has its own draft and may have been saved while this page
      // remained underneath it. Commit only the fields edited here.
      await control.setPedalSetup(
        setup.copyWith(external: control.state.pedalSetup.external),
      );
      if (!mounted) return;
      setState(() {
        _draft = null;
        _replaced = null;
        _saved = true;
      });
    } on Object {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _restoreReplaced() => setState(() {
    _draft = (_draft ?? context.read<ControlCubit>().state.pedalSetup).copyWith(
      custom: _replaced!.custom,
    );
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
        _selected == PedalButton.bank) {
      _bank = 1 - _bank;
    }
    _selected = button;
  });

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
  Set<PedalButton> get _selectedGroup =>
      _context == PedalSetupContext.leds && kTrackSwitches.contains(_selected)
      ? kTrackSwitches.toSet()
      : {_selected};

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
    final latest = _draft ?? context.read<ControlCubit>().state.pedalSetup;
    _draft = latest.copyWith(leds: latest.leds.resetMode(_ledMode));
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
}

/// The title row, right of the title: the message place, the tab's own
/// buttons, External pedals, and Cancel and Save for the draft.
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
    required this.onExternal,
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
  final VoidCallback onExternal;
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
                narrow: restoreShown,
              ),
              _ when saved && !dirty && !pending => _SetupMessage(
                l10n.pedalSetupSaved,
                key: const Key('pedal_setup_saved'),
                color: surface.textSecondary,
                narrow: restoreShown,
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
            const SizedBox(width: 16),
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
            const SizedBox(width: 16),
          ],
          LoopOutlinedButton(
            key: const Key('pedal_setup_external'),
            width: 268,
            label: l10n.externalPedalsTitle,
            onTap: onExternal,
          ),
          const SizedBox(width: 24),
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
  const new(this.text, {required this.color, required this.narrow, super.key});

  final String text;
  final Color color;

  /// Whether Restore assignments is in the row too. The message place is
  /// then about half as wide, and the longest message needs three smaller
  /// lines to fit the row's height.
  final bool narrow;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: AppText(
      text,
      maxLines: narrow ? 3 : 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: TextStyle(
        color: color,
        fontSize: narrow ? 20 : 24,
        height: narrow ? 1.05 : 1.25,
      ),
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
        // THROWAWAY (test/pedals-touch-sizes): the SEG-197 size check.
        SizedBox(width: context.spacing.md),
        LoopOutlinedButton(
          key: const Key('pedal_setup_touch_test'),
          width: _width,
          label: 'Touch test',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const TouchTestPage()),
          ),
        ),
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
