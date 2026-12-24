import 'dart:async';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/midi_setup_cubit.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_availability.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/midi_edit.dart';
import 'package:segno/control/binding/midi_labels.dart';
import 'package:segno/control/binding/midi_mapping_draft.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/cubit/midi_sync_cubit.dart';
import 'package:segno/control/view/control_availability_view.dart';
import 'package:segno/control/view/midi_controls/midi_changes_panel.dart';
import 'package:segno/control/view/midi_controls/midi_choice_grid.dart';
import 'package:segno/control/view/midi_controls/midi_destination.dart';
import 'package:segno/control/view/midi_controls/midi_destination_view.dart';
import 'package:segno/control/view/midi_controls/midi_device_cards.dart';
import 'package:segno/control/view/midi_controls/midi_incoming_panel.dart';
import 'package:segno/control/view/midi_controls/midi_mapping_rows.dart';
import 'package:segno/control/view/midi_controls/midi_source_panel.dart';
import 'package:segno/control/view/pedal_setup/expression_target_picker.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > MIDI, the SetupMidi board: the controllers, Listen to MIDI, and
/// the selected controller's mappings, with the editor that maps one.
///
/// The editor keeps its draft on this page, the way the Pedals pages do, and
/// the control interpreter keeps what the editor needs from the rig: the
/// device paused while it is open, and the Learn in progress. Leaving a
/// draft with changes asks first (SEG-140); Cancel drops it at once.
class MidiControlsPage extends StatefulWidget {
  /// Creates a [MidiControlsPage].
  const new({super.key});

  @override
  State<MidiControlsPage> createState() => _MidiControlsPageState();
}

/// Which body the page is showing.
///
/// The pickers are whole views, as the accepted design draws them, so Back
/// steps through them rather than leaving, which is what keeps one draft.
enum _MidiView {
  /// The controllers and their mappings.
  list,

  /// One mapping.
  editor,

  /// One thing the mapping changes: what it is and its range.
  destination,

  /// Where a new control lives.
  destinations,

  /// The controls of one destination.
  parameters,

  /// The channel the mapping receives on.
  channel,

  /// The format the next Learn reads in.
  format,
}

class _MidiControlsPageState extends State<MidiControlsPage> {
  _MidiView _view = _MidiView.list;

  /// The mapping being edited, or `null` on the list.
  MidiMappingDraft? _draft;

  /// The format the next Learn reads in.
  MidiProtocol _protocol = MidiProtocol.standard;

  /// The only kind of message the next Learn hears, or `null` for any.
  ControllerSourceKind? _kindHeard;

  /// The channel the next Learn hears before there is a control to read it
  /// from, or `null` for all.
  int? _learnChannel;

  /// The channel the channel option names: the last one learned or chosen.
  int _namedChannel = 0;

  /// Whether Learn was listening when the channel or format picker opened,
  /// so it goes on when the picker closes.
  bool _resumesLearn = false;

  /// The control whose range is open.
  String? _openKey;

  /// What just happened, or what is in the way, or `null`.
  String? _notice;

  /// Why Listen to MIDI did not change, or `null`.
  String? _listenNotice;

  /// The draft as the editor opened it, to tell whether leaving drops
  /// anything.
  MidiMappingDraft? _baseline;

  /// Which tab of the destination picker is open, kept across visits.
  ExpressionDestinationKind _kind = ExpressionDestinationKind.liveInput;

  /// The destination whose controls are open.
  ExpressionDestination? _destination;

  /// The parameter being repointed, so choosing a control replaces it in
  /// place instead of adding another.
  String? _replacing;

  /// Where Back leads from the destination picker: the view it was opened
  /// from.
  _MidiView _pickerFrom = _MidiView.editor;

  /// The cubit, remembered so [dispose] can reach it after the element is
  /// detached.
  ControlCubit? _control;
  Object? _editOwner;
  Object? _learnToken;
  MidiMapping? _expected;
  bool _saving = false;
  int _editGeneration = 0;

  @override
  void dispose() {
    final owner = _editOwner;
    if (owner != null) _control?.endMidiEdit(owner);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.watch<ControlCubit>();
    _control = control;
    final connection = context.select<MidiSetupCubit, MidiConnection>(
      (cubit) => cubit.state.connection,
    );
    final draft = _draft;
    // Read only by the views that show what can be mapped, so the page
    // depends on it only while one of them is open.
    late final availability = controlAvailability(context, watch: true);
    // Learn needs the controller there to hear.
    final connected =
        draft != null &&
        connection.statusOf(draft.device) == MidiConnectionStatus.connected;
    MidiDestination destinationOf(MidiMappingDraft draft, MidiControl control) {
      final key = control.key;
      final parameter = control is MidiParameterControl;
      final removedFrom = _removedFrom(context, control);
      return MidiDestination(
        control: control,
        label: removedFrom ?? _controlLabel(context, control),
        effectRemoved: removedFrom != null,
        activation: parameter && _parameterTarget(key) is FxBindingTarget,
        available: parameter
            ? availability.resolvesKey(key)
            : _actionResolves(availability, key),
        conflict: draft.heldConflict(control)
            ? l10n.midiHeldActionConflict
            : null,
        disabledReason: parameter
            ? controlEditBlockLabel(
                l10n,
                availability.blockedBy(ControlValueTarget.tryParse(key)),
              )
            : null,
      );
    }

    final open = draft?.controls
        .where((control) => control.key == _openKey)
        .firstOrNull;
    return PopScope(
      canPop: !_saving && _view == _MidiView.list,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) unawaited(_back());
      },
      child: AbsorbPointer(
        absorbing: _saving,
        child: ExcludeFocus(
          excluding: _saving,
          child: MultiBlocListener(
            listeners: [
              BlocListener<ControlCubit, ControlState>(
                listenWhen: (previous, current) =>
                    previous.midiEdit?.learn?.reading !=
                        current.midiEdit?.learn?.reading ||
                    previous.midiEdit?.learnTimedOut !=
                        current.midiEdit?.learnTimedOut,
                listener: _onLearn,
              ),
              BlocListener<MidiSetupCubit, MidiSetupState>(
                listenWhen: (previous, current) =>
                    previous.connection.selectedId !=
                    current.connection.selectedId,
                listener: (context, state) =>
                    _selectedDeviceChanged(state.connection.selectedId),
              ),
            ],
            child: SetupFrame(
              key: const Key('midi_controls_page'),
              title: switch (_view) {
                _MidiView.list => l10n.settingsMidiTitle,
                _MidiView.editor ||
                _MidiView.destination => l10n.midiMappingTitle,
                _MidiView.destinations => l10n.expressionChooseDestination,
                _MidiView.parameters =>
                  _destination?.label ?? l10n.expressionChooseControl,
                _MidiView.channel => l10n.midiReceiveChannelTitle,
                _MidiView.format => l10n.midiMessageFormat,
              },
              onLeading: () => unawaited(_back()),
              trailing: switch (_view) {
                _MidiView.editor when draft != null => _EditorActions(
                  state: control.state,
                  draft: draft,
                  saving: _saving,
                  onDelete: () => unawaited(_delete(control, draft)),
                  onCancel: () => _leaveEditor(control),
                  onSave: () => unawaited(_save(control, draft)),
                ),
                _MidiView.destinations
                    when _replacing == null && draft != null =>
                  _DestinationActions(
                    carries: MidiMappingDraft.carriesActions(
                      draft.source?.protocol ?? _protocol,
                    ),
                    onPick: () => unawaited(_pickAction(context)),
                  ),
                _ => null,
              },
              body: switch (_view) {
                _MidiView.editor when draft != null => _EditorBody(
                  source: MidiSourcePanel(
                    deviceName: _deviceName(connection, draft.device),
                    draft: draft,
                    protocol: _protocol,
                    kind: _kindHeard,
                    channel: _channelOf(draft),
                    namedChannel: _namedChannel,
                    learn: control.state.midiEdit?.learn,
                    connected: connected,
                    conflicting:
                        draft.conflictIn(control.state.midiMappings) != null,
                    notice: _notice,
                    onFormat: () => _openPicker(control, _MidiView.format),
                    onKind: (kind) => _setKind(control, draft, kind),
                    onChooseChannel: () =>
                        _openPicker(control, _MidiView.channel),
                    onAllChannels: () => _setChannel(control, draft, null),
                    onLearn: () => _learn(control, draft, _protocol),
                    onCancelLearn: () {
                      if (_editOwner case final owner?) {
                        control.cancelMidiLearn(owner);
                      }
                    },
                    onEditExisting: () => _editExisting(control, draft),
                  ),
                  incoming: MidiIncomingPanel(
                    messages: control.state.midiEdit?.incoming ?? const [],
                    clockBpm: context.select<LooperBloc, int?>((bloc) {
                      final transport = bloc.state.transport;
                      return transport.tempoSource == TempoSource.external
                          ? transport.tempoBpm.round()
                          : null;
                    }),
                  ),
                  changes: MidiChangesPanel(
                    destinations: [
                      for (final control in draft.controls)
                        destinationOf(draft, control),
                    ],
                    draft: draft,
                    position: _position(control.state, draft),
                    onOpen: (key) => _openDestination(control, key),
                    onChooseAnother: (key) => _changeControl(control, key),
                    onAdd: () => _openPicker(control, _MidiView.destinations),
                    onBehavior: _behavior,
                  ),
                ),
                _MidiView.destination when draft != null && open != null =>
                  MidiDestinationView(
                    destination: destinationOf(draft, open),
                    behavior: draft.behavior,
                    program: draft.isProgram,
                    onChange: () => _changeControl(control, open.key),
                    onRemove: () => _removeControl(draft, open.key),
                    onRange: ({low, high}) =>
                        _write(draft.withRange(open.key, low: low, high: high)),
                    onTrigger: (edge) =>
                        _write(draft.withTrigger(open.key, edge)),
                  ),
                _MidiView.destinations when draft != null => _PickerCanvas(
                  child: ExpressionDestinationPicker(
                    destinations: expressionDestinations(
                      l10n,
                      context.watch<TracksCubit>().state.names,
                      availability,
                      withActivations: true,
                    ),
                    kind: _kind,
                    onKind: (kind) => setState(() => _kind = kind),
                    onOpen: (destination) => setState(() {
                      _destination = destination;
                      _view = _MidiView.parameters;
                    }),
                  ),
                ),
                _MidiView.parameters
                    when draft != null && _destination != null =>
                  _PickerCanvas(
                    child: ExternalControlTargetList(
                      destination: _destination!,
                      taken: {
                        for (final control in draft.controls)
                          if (control is MidiParameterControl &&
                              control.key != _replacing)
                            ?_parameterTarget(control.key),
                      },
                      replacing: _replacing == null
                          ? null
                          : _parameterTarget(_replacing!),
                      onParameter: (control) =>
                          _pickTarget(context, draft, control.target),
                      onActivation: (activation) =>
                          _pickTarget(context, draft, activation.target),
                    ),
                  ),
                _MidiView.channel when draft != null => MidiChoiceGrid<int?>(
                  keyPrefix: 'midi_channel',
                  selected: _channelOf(draft),
                  choices: [
                    MidiChoice(
                      value: null,
                      id: 'omni',
                      label: l10n.midiOmniAllChannels,
                    ),
                    for (var channel = 0; channel < 16; channel++)
                      MidiChoice(
                        value: channel,
                        id: '$channel',
                        label: l10n.midiChannel(channel + 1),
                      ),
                  ],
                  onPick: (channel) => _setChannel(control, draft, channel),
                ),
                _MidiView.format when draft != null =>
                  MidiChoiceGrid<MidiProtocol>(
                    keyPrefix: 'midi_format',
                    selected: _protocol,
                    choices: [
                      for (final protocol in MidiProtocol.values)
                        MidiChoice(
                          value: protocol,
                          id: protocol.name,
                          label: midiFormatLabel(l10n, protocol),
                          detail: midiFormatDetail(l10n, protocol),
                        ),
                    ],
                    onPick: (protocol) => _learn(control, draft, protocol),
                  ),
                _ => _ListBody(
                  state: control.state,
                  connection: connection,
                  rows: [
                    for (final mapping in control.state.midiMappings.mappings)
                      if (mapping.source.device == connection.selectedId)
                        _row(
                          context,
                          mapping,
                          connection.status == MidiConnectionStatus.connected,
                        ),
                  ],
                  notice: _notice,
                  listenNotice: _listenNotice,
                  onSelect: (id) => unawaited(_selectDevice(id)),
                  onRetryDevice: () =>
                      unawaited(_selectDevice(connection.selectedId)),
                  onListen: ({required enabled}) =>
                      unawaited(_setControlEnabled(control, enabled: enabled)),
                  onReset: () => unawaited(_resetConfiguration(control)),
                  onAdd: () => _add(control, connection),
                  onEdit: (mapping) => _edit(control, mapping),
                  onEnabled: (mapping, {required enabled}) => unawaited(
                    _setMappingEnabled(control, mapping, enabled: enabled),
                  ),
                  onChooseAnother: (mapping, key) =>
                      _chooseAnother(control, mapping, key),
                ),
              },
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // The list
  // ---------------------------------------------------------------------------

  Future<void> _selectDevice(String id) async {
    if (_saving) return;
    final midi = context.read<MidiSetupCubit>();
    final control = context.read<ControlCubit>();
    _closeEditor(control);
    setState(() => _notice = null);
    try {
      await midi.select(id);
    } on Object {
      // The repository publishes an enduring, typed persistence failure.
      // The page may have closed or another notice may be showing meanwhile.
    }
  }

  MidiMappingRow _row(
    BuildContext context,
    MidiMapping mapping,
    bool connected,
  ) {
    final l10n = context.l10n;
    final availability = controlAvailability(context, watch: true);
    final missing = mapping.controls.any(
      (control) => switch (control) {
        MidiParameterControl(:final key) => !availability.resolvesKey(key),
        MidiActionControl(:final key) => !_actionResolves(availability, key),
      },
    );
    final removed = {
      for (final control in mapping.controls)
        control.key: ?_removedFrom(context, control),
    };
    final works = mapping.controls.length > removed.length;
    return MidiMappingRow(
      mapping: mapping,
      name: midiSourceLabel(l10n, mapping.source),
      // Beside what still works, the warning says where the lost effect was.
      targets: [
        for (final control in mapping.controls)
          if (!removed.containsKey(control.key))
            _controlLabel(context, control)
          else if (!works)
            removed[control.key]!,
      ].join(' · '),
      removedKey: removed.keys.firstOrNull,
      works: works,
      warning: removed.isNotEmpty
          ? works
                ? l10n.bindingEffectRemovedFrom(removed.values.first)
                : l10n.bindingEffectRemoved
          : missing
          ? l10n.midiMissingControl
          : connected
          ? null
          : l10n.midiDeviceDisconnected,
    );
  }

  Future<void> _setControlEnabled(
    ControlCubit control, {
    required bool enabled,
  }) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _listenNotice = null;
    });
    final result = await control.setMidiControlEnabled(enabled: enabled);
    if (mounted) setState(() => _saving = false);
    // Said on the list it was asked from, or not at all: an editor opened
    // while the write was pending is not where this belongs. The choice
    // itself shows a change that landed.
    if (!mounted || _view != _MidiView.list || result.saved) return;
    setState(() => _listenNotice = context.l10n.midiControlSettingFailed);
  }

  Future<void> _resetConfiguration(ControlCubit control) async {
    if (_saving || !control.state.midiUnavailable) return;
    setState(() => _saving = true);
    final result = await control.resetMidiConfiguration();
    if (!mounted) return;
    setState(() {
      _saving = false;
      _notice = result.saved
          ? context.l10n.pedalSetupSaved
          : context.l10n.midiSaveFailed;
    });
  }

  Future<void> _setMappingEnabled(
    ControlCubit control,
    MidiMapping mapping, {
    required bool enabled,
  }) async {
    setState(() => _notice = null);
    if (_saving) return;
    setState(() => _saving = true);
    final result = await control.setMidiMappingEnabled(
      mapping.id,
      enabled: enabled,
    );
    if (mounted) setState(() => _saving = false);
    if (!mounted || _view != _MidiView.list) return;
    if (result.saved) {
      return;
    }
    setState(
      () => _notice = result.error == MidiSaveResult.overBudgetError
          ? context.l10n.fxBindOverBudget
          : context.l10n.midiSaveFailed,
    );
  }

  /// Learn a control: a new draft on the controller in use, listening at
  /// once.
  void _add(ControlCubit control, MidiConnection connection) {
    final device = connection.selectedId;
    _closeEditor(control);
    final owner = Object();
    _editOwner = owner;
    _expected = null;
    _editGeneration++;
    control.beginMidiEdit(device: device, owner: owner);
    final draft = MidiMappingDraft(device: device);
    setState(() {
      _draft = _baseline = draft;
      _kindHeard = _learnChannel = null;
      _namedChannel = 0;
    });
    _learn(control, draft, MidiProtocol.standard);
  }

  void _edit(ControlCubit control, MidiMapping mapping) {
    _closeEditor(control);
    final owner = Object();
    _editOwner = owner;
    _expected = mapping;
    _editGeneration++;
    control.beginMidiEdit(device: mapping.source.device, owner: owner);
    setState(() {
      _draft = _baseline = MidiMappingDraft.of(mapping);
      _protocol = mapping.source.protocol;
      _kindHeard = _learnChannel = null;
      _namedChannel = mapping.source.channel ?? 0;
      _view = _MidiView.editor;
      _notice = null;
    });
  }

  /// Opens the destination picker for [key] of [mapping], whose effect was
  /// removed. What is chosen shows in the editor, where Save keeps it.
  void _chooseAnother(ControlCubit control, MidiMapping mapping, String key) {
    if (_saving) return;
    _edit(control, mapping);
    _openPicker(
      control,
      _MidiView.destinations,
      replacing: key,
      from: _MidiView.list,
    );
  }

  // ---------------------------------------------------------------------------
  // The editor and its pickers
  // ---------------------------------------------------------------------------

  /// Applies what Learn heard, and says when it heard nothing.
  void _onLearn(BuildContext context, ControlState state) {
    final edit = state.midiEdit;
    final draft = _draft;
    if (edit == null ||
        draft == null ||
        edit.device != draft.device ||
        !identical(edit.owner, _editOwner)) {
      return;
    }
    if (edit.learn != null && !identical(edit.learn!.token, _learnToken)) {
      return;
    }
    final reading = edit.learn?.reading;
    if (reading != null) {
      setState(() {
        _draft = draft.learned(reading.source);
        _namedChannel = reading.source.channel ?? _namedChannel;
        _editGeneration++;
      });
      return;
    }
    if (edit.learnTimedOut) {
      final l10n = context.l10n;
      final connection = context.read<MidiSetupCubit>().state.connection;
      final connected =
          connection.statusOf(draft.device) == MidiConnectionStatus.connected;
      setState(
        () => _notice = connected
            ? l10n.midiLearnTimedOut
            : l10n.midiLearnReconnect,
      );
    }
  }

  void _write(MidiMappingDraft next) {
    if (_saving) return;
    setState(() {
      _draft = next;
      _editGeneration++;
      _notice = null;
    });
  }

  void _behavior(MidiBehavior behavior) {
    final draft = _draft;
    if (draft == null) return;
    if (behavior == MidiBehavior.continuous && draft.drivesActions) {
      setState(() => _notice = context.l10n.midiActionsNeedButton);
      return;
    }
    _write(draft.withBehavior(behavior));
  }

  /// The channel the mapping reads, or that Learn hears before there is a
  /// control.
  int? _channelOf(MidiMappingDraft draft) {
    final source = draft.source;
    return source == null ? _learnChannel : source.channel;
  }

  /// Chooses what Learn listens for; one already listening starts again.
  void _setKind(
    ControlCubit control,
    MidiMappingDraft draft,
    ControllerSourceKind? kind,
  ) {
    if (_saving) return;
    setState(() => _kindHeard = kind);
    if (control.state.midiEdit?.learn?.isListening ?? false) {
      _learn(control, draft, _protocol);
    }
  }

  /// Reads [channel], or all of them, back on the editor. A Learn that was
  /// listening goes on, on the new channel.
  void _setChannel(ControlCubit control, MidiMappingDraft draft, int? channel) {
    if (_saving) return;
    final listening =
        _resumesLearn || (control.state.midiEdit?.learn?.isListening ?? false);
    final next = draft.withChannel(channel);
    setState(() {
      _learnChannel = channel;
      _namedChannel = channel ?? _namedChannel;
      _draft = next;
      _editGeneration++;
      _resumesLearn = false;
      _view = _MidiView.editor;
    });
    if (listening) _learn(control, next, _protocol);
  }

  /// Leaves the channel or format picker without choosing.
  void _closePicker(ControlCubit? control) {
    final draft = _draft;
    final resumes = _resumesLearn;
    setState(() {
      _resumesLearn = false;
      _view = _MidiView.editor;
    });
    if (resumes && control != null && draft != null) {
      _learn(control, draft, _protocol);
    }
  }

  /// Where the learned control is, `0..1`, from the last message it sent.
  double? _position(ControlState state, MidiMappingDraft draft) {
    final source = draft.source;
    if (source == null) return null;
    final event =
        state.midiEdit?.incoming
            .where((event) => event.source.sameAs(source))
            .firstOrNull ??
        state.midiLevels[source] ??
        state.midiEdit?.learn?.reading;
    return event == null || event.delta != null
        ? null
        : event.value / event.maximum;
  }

  /// Opens what one destination is and its range. A Learn still listening
  /// stops, as it does for a picker.
  void _openDestination(ControlCubit control, String key) {
    _openPicker(control, _MidiView.destination);
    setState(() => _openKey = key);
  }

  void _removeControl(MidiMappingDraft draft, String key) {
    _write(draft.without(key));
    setState(() {
      _openKey = null;
      _view = _MidiView.editor;
    });
  }

  /// Starts Learn in [protocol], back on the editor — unless the draft drives
  /// actions and [protocol] carries no press to run them on, which every
  /// Learn start refuses, so no path can learn a control the draft's actions
  /// could never run from.
  void _learn(
    ControlCubit control,
    MidiMappingDraft draft,
    MidiProtocol protocol,
  ) {
    if (!MidiMappingDraft.carriesActions(protocol) && draft.drivesActions) {
      setState(() {
        _notice = context.l10n.midiRemoveActionsFirst;
        _resumesLearn = false;
        _view = _MidiView.editor;
      });
      return;
    }
    setState(() {
      _protocol = protocol;
      _notice = null;
      _resumesLearn = false;
      _view = _MidiView.editor;
    });
    final owner = _editOwner;
    if (owner == null) return;
    control.startMidiLearn(
      protocol,
      owner: owner,
      channel: _channelOf(draft),
      kind: protocol == MidiProtocol.standard ? _kindHeard : null,
    );
    _learnToken = control.state.midiEdit?.learn?.token;
  }

  /// Opens a picker. A Learn still listening stops first, as it does in the
  /// accepted design: a control moved while the performer is choosing
  /// something else must not become the mapping's source out of sight. A
  /// Learn that already heard its control keeps what it received on show.
  void _openPicker(
    ControlCubit control,
    _MidiView view, {
    String? replacing,
    _MidiView from = _MidiView.editor,
  }) {
    if (_saving) return;
    final listening = control.state.midiEdit?.learn?.isListening ?? false;
    if (listening) {
      if (_editOwner case final owner?) control.cancelMidiLearn(owner);
    }
    setState(() {
      _editGeneration++;
      _resumesLearn =
          listening && (view == _MidiView.channel || view == _MidiView.format);
      _replacing = replacing;
      _pickerFrom = from;
      _view = view;
    });
  }

  void _changeControl(ControlCubit control, String key) {
    final draft = _draft;
    if (draft == null || _saving) return;
    final existing = draft.controls.where((row) => row.key == key).firstOrNull;
    if (existing is MidiActionControl) {
      setState(() {
        _replacing = key;
        _editGeneration++;
      });
      unawaited(_pickAction(context));
    } else {
      _openPicker(control, _MidiView.destinations, replacing: key, from: _view);
    }
  }

  Future<void> _pickAction(BuildContext context) async {
    final owner = _editOwner;
    final generation = _editGeneration;
    final startingDraft = _draft;
    final replacing = _replacing;
    final l10n = context.l10n;
    final chosen = await showControlActionPicker(
      context,
      title: l10n.midiPerformanceActions,
      current: null,
      trackNames: context.read<TracksCubit>().state.names,
    );
    final draft = _draft;
    if (draft == null ||
        !mounted ||
        _saving ||
        !identical(owner, _editOwner) ||
        !identical(
          this.context.read<ControlCubit>().state.midiEdit?.owner,
          owner,
        ) ||
        !identical(startingDraft, draft) ||
        generation != _editGeneration) {
      return;
    }
    if (chosen == null) {
      setState(() {
        _replacing = null;
        _editGeneration++;
      });
      return;
    }
    // None adds nothing, and like any choice it ends the choosing.
    final action = chosen.value;
    setState(() {
      if (action != null) {
        _draft = replacing == null
            ? draft.withControl(MidiActionControl(key: action.key))
            : draft.repointingAction(replacing, action.key);
      }
      _view = _MidiView.editor;
      _replacing = null;
      _editGeneration++;
    });
  }

  void _pickTarget(
    BuildContext context,
    MidiMappingDraft draft,
    Object target,
  ) {
    if (_saving ||
        !identical(draft, _draft) ||
        !identical(
          context.read<ControlCubit>().state.midiEdit?.owner,
          _editOwner,
        )) {
      return;
    }
    final available = controlAvailability(context);
    if (!available.canAssign(target)) return;
    final key = switch (target) {
      ControlValueTarget() => target.canonicalString(),
      FxBindingTarget() => target.canonicalString(),
      _ => throw ArgumentError.value(target, 'target'),
    };
    final replacing = _replacing;
    // A repair is only kept by Save; the editor says so, since a card that
    // looks whole again reads as already done.
    final repaired = replacing != null && !available.resolvesKey(replacing);
    final l10n = context.l10n;
    setState(() {
      _draft = replacing == null
          ? draft.withControl(
              MidiParameterControl(
                key: key,
                low: 0,
                high: switch (target) {
                  final ControlValueTarget value => value.mappingTop,
                  _ => 1,
                },
              ),
            )
          : draft.repointing(replacing, key);
      _notice = repaired ? l10n.midiRepairReady : null;
      _replacing = null;
      _destination = null;
      _view = _MidiView.editor;
      _editGeneration++;
    });
  }

  void _editExisting(ControlCubit control, MidiMappingDraft draft) {
    if (_saving) return;
    final existing = draft.conflictIn(control.state.midiMappings);
    if (existing == null) return;
    _edit(control, existing);
  }

  void _leaveEditor(ControlCubit control, {String? notice}) {
    _closeEditor(control);
    setState(() {
      _draft = _baseline = null;
      _replacing = null;
      _destination = null;
      _view = _MidiView.list;
      _notice = notice;
    });
  }

  void _closeEditor(ControlCubit control) {
    final owner = _editOwner;
    if (owner != null) control.endMidiEdit(owner);
    _editOwner = null;
    _learnToken = null;
    _expected = null;
    _editGeneration++;
  }

  void _selectedDeviceChanged(String device) {
    final draft = _draft;
    if (draft == null || draft.device == device || _saving) return;
    final control = _control;
    if (control != null) _closeEditor(control);
    setState(() {
      _draft = _baseline = null;
      _view = _MidiView.list;
      _replacing = null;
      _destination = null;
      _notice = null;
    });
  }

  Future<void> _save(ControlCubit control, MidiMappingDraft draft) async {
    if (_saving) return;
    final l10n = context.l10n;
    // Save is only offered for a draft that can be saved, and nothing else
    // edits the mappings while the editor is open.
    final owner = _editOwner;
    if (owner == null || !draft.canSaveIn(control.state.midiMappings)) return;
    final mapping = draft.toMapping('draft');
    if (mapping == null) return;
    setState(() => _saving = true);
    final result = await control.saveMidiMapping(
      mapping,
      owner: owner,
      create: draft.id == null,
      expected: _expected,
    );
    if (mounted) setState(() => _saving = false);
    // An editor left, or replaced by another, while the write was pending is
    // not this save's to close.
    if (!mounted ||
        !identical(_draft, draft) ||
        !identical(owner, _editOwner)) {
      return;
    }
    // A save that did not land leaves the set as it was: the draft stays open
    // with everything the performer did to it. Whether the mapping is enabled
    // is the power button's, so it is not part of the comparison.
    if (result.saved) {
      _leaveEditor(control, notice: l10n.pedalSetupSaved);
    } else {
      setState(
        () => _notice = result.error == MidiSaveResult.overBudgetError
            ? l10n.fxBindOverBudget
            : l10n.midiSaveFailed,
      );
    }
  }

  Future<void> _delete(ControlCubit control, MidiMappingDraft draft) async {
    if (_saving) return;
    final id = draft.id;
    if (id == null) return;
    final owner = _editOwner;
    if (owner == null) return;
    final l10n = context.l10n;
    setState(() => _saving = true);
    final result = await control.deleteMidiMapping(
      id,
      owner: owner,
      expected: _expected,
    );
    if (mounted) setState(() => _saving = false);
    if (!mounted ||
        !identical(_draft, draft) ||
        !identical(owner, _editOwner)) {
      return;
    }
    if (result.saved) {
      _leaveEditor(control, notice: l10n.midiMappingRemoved);
    } else {
      setState(() => _notice = l10n.midiSaveFailed);
    }
  }

  /// Back steps out of a picker, then out of the editor, before it leaves.
  /// Leaving the editor with changes asks first.
  Future<void> _back() async {
    if (_saving) return;
    final control = _control;
    switch (_view) {
      case _MidiView.list:
        await Navigator.of(context).maybePop();
      case _MidiView.editor:
        if (control != null) await _askToLeave(control);
      case _MidiView.destination:
        setState(() => _view = _MidiView.editor);
      case _MidiView.destinations:
        // Opened from the list, nothing was changed yet.
        if (_pickerFrom == _MidiView.list && control != null) {
          return _leaveEditor(control);
        }
        setState(() {
          _view = _pickerFrom;
          _replacing = null;
        });
      case _MidiView.parameters:
        setState(() => _view = _MidiView.destinations);
      case _MidiView.channel:
      case _MidiView.format:
        _closePicker(control);
    }
  }

  /// Leaves the editor: at once when nothing changed, else as the leave sheet
  /// is answered while the same editor is still open.
  Future<void> _askToLeave(ControlCubit control) async {
    final draft = _draft;
    if (draft == null || draft == _baseline) return _leaveEditor(control);
    final owner = _editOwner;
    final view = _view;
    final listening = control.state.midiEdit?.learn?.isListening ?? false;
    final choice = await showLeaveSheet(
      context,
      canSave: !listening && draft.canSaveIn(control.state.midiMappings),
    );
    if (!mounted || _saving || !identical(owner, _editOwner) || view != _view) {
      return;
    }
    switch (choice) {
      case LeaveChoice.save:
        // Learn may have heard a control while the question was open.
        await _save(control, _draft!);
      case LeaveChoice.discard:
        _leaveEditor(control);
      case null:
    }
  }

  // ---------------------------------------------------------------------------
  // Names
  // ---------------------------------------------------------------------------

  String _controlLabel(BuildContext context, MidiControl control) {
    final l10n = context.l10n;
    final names = context.watch<TracksCubit>().state.names;
    switch (control) {
      case MidiActionControl(:final key):
        final action = ControlAction.tryParse(key);
        return action == null
            ? l10n.midiUnavailableAction
            : controlActionLabel(
                l10n,
                names,
                action,
                instruments: context
                    .read<ControlCubit>()
                    .state
                    .rig
                    .instrumentNames,
              );
      case MidiParameterControl(:final key):
        final rig = context.read<ControlCubit>().state.rig;
        final target = ControlValueTarget.tryParse(key);
        if (target != null) {
          final name = expressionTargetName(l10n, names, rig, target);
          return '${name.destination} · '
              '${expressionRowName(l10n, names, rig, target)}';
        }
        final activation = FxBindingTarget.tryParse(key);
        if (activation != null) {
          return '${fxStageLabel(l10n, names, activation.address)} · '
              '${expressionActivationName(l10n, rig, activation)}';
        }
        return l10n.midiMissingControl;
    }
  }

  /// Where the effect [control] drove was, or `null` when it was not removed.
  String? _removedFrom(BuildContext context, MidiControl control) {
    if (control is! MidiParameterControl) return null;
    final target = _parameterTarget(control.key);
    final rig = controlAvailability(context, watch: true).rig;
    if (!controlEffectRemoved(rig, target)) return null;
    final names = context.watch<TracksCubit>().state.names;
    return switch (target) {
      FxParamTarget(:final address) || FxBindingTarget(:final address) =>
        fxStageLabel(context.l10n, names, address),
      _ => null,
    };
  }

  /// Whether the action [key] can run: this build reads it, and the rig has
  /// the instrument it plays.
  static bool _actionResolves(ControlAvailability availability, String key) {
    final action = ControlAction.tryParse(key);
    return action != null && availability.rig.actionResolves(action);
  }

  static Object? _parameterTarget(String key) =>
      ControlValueTarget.tryParse(key) ?? FxBindingTarget.tryParse(key);

  static String _deviceName(MidiConnection connection, String device) {
    for (final card in midiDeviceCards(connection)) {
      if (card.id == device) return card.name;
    }
    return device;
  }
}

/// The list, as the SetupMidi board draws it: Controllers, Listen to MIDI and
/// the MIDI clock on the left, the selected controller's Mappings on the right.
class _ListBody extends StatelessWidget {
  const new({
    required this.state,
    required this.connection,
    required this.rows,
    required this.notice,
    required this.listenNotice,
    required this.onSelect,
    required this.onRetryDevice,
    required this.onListen,
    required this.onReset,
    required this.onAdd,
    required this.onEdit,
    required this.onEnabled,
    required this.onChooseAnother,
  });

  final ControlState state;
  final MidiConnection connection;

  /// The selected controller's mappings.
  final List<MidiMappingRow> rows;

  /// What just happened to the mappings, or what is in the way, or `null`.
  final String? notice;

  /// Why Listen to MIDI did not change, or `null`.
  final String? listenNotice;

  /// Lists a controller's mappings.
  final ValueChanged<String> onSelect;

  /// Saves the selected controller again.
  final VoidCallback onRetryDevice;

  /// Turns MIDI control on or off.
  final void Function({required bool enabled}) onListen;

  /// Resets an unreadable configuration.
  final VoidCallback onReset;

  /// Starts a new mapping on the selected controller.
  final VoidCallback onAdd;

  final ValueChanged<MidiMapping> onEdit;
  final void Function(MidiMapping mapping, {required bool enabled}) onEnabled;
  final void Function(MidiMapping mapping, String key) onChooseAnother;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final on = state.midiControlEnabled;
    final loaded = state.midiLoaded;
    final unavailable = state.midiUnavailable;
    // A refused Off leaves the remote paused but saved On: neither choice
    // is true, and either one tried again is the way out.
    final paused = state.midiRemotePaused && on;
    final listenNotice = this.listenNotice;
    final notice = this.notice;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 4,
          // Scrolls only when more controllers than fit are plugged in.
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SetupBlock(
                  title: l10n.setupMidiControllers,
                  headRight: connection.pinUncertain && connection.hasSelection
                      ? SetupButton(
                          key: const Key('midi_retry_device'),
                          label: l10n.midiRetryDevice,
                          onTap: onRetryDevice,
                        )
                      : null,
                  children: [
                    MidiDeviceCards(
                      cards: midiDeviceCards(
                        connection,
                        mapped: [
                          for (final mapping in state.midiMappings.mappings)
                            mapping.source.device,
                        ],
                      ),
                      onSelect: onSelect,
                    ),
                    if (connection.pinUncertain)
                      _Notice(
                        l10n.midiDeviceSettingFailed,
                        key: const Key('midi_device_save_failed'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                SetupBlock(
                  title: l10n.setupMidiListen,
                  help: l10n.setupMidiListenHelp,
                  children: [
                    SetupChoice<bool>(
                      values: const [true, false],
                      selected: paused ? null : on,
                      label: (on) => on ? l10n.toggleOn : l10n.toggleOff,
                      keyOf: (on) =>
                          Key(on ? 'midi_listen_on' : 'midi_listen_off'),
                      onChanged: loaded && !unavailable
                          ? (enabled) {
                              if (paused || enabled != on) {
                                onListen(enabled: enabled);
                              }
                            }
                          : null,
                    ),
                    if (listenNotice != null)
                      _Notice(
                        listenNotice,
                        key: const Key('midi_listen_notice'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                SetupBlock(
                  title: l10n.setupMidiClock,
                  help: l10n.setupMidiClockHelp,
                  gap: 6,
                  children: [
                    SetupLinkRow(
                      key: const Key('midi_open_sync'),
                      label: l10n.midiSyncTitle,
                      sub: context.select<MidiSyncCubit, String>(
                        (cubit) => switch (cubit.state.settings.source) {
                          null => l10n.midiSyncInternalTitle,
                          (id: _, :final name) => l10n.midiSyncExternalTitle(
                            name,
                          ),
                        },
                      ),
                      last: true,
                      onTap: () => unawaited(openMidiSync()),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 5,
          child: SetupBlock(
            title: l10n.setupMidiMappings,
            help: l10n.setupMidiMappingsHelp,
            headRight: SetupButton(
              key: const Key('midi_add_mapping'),
              label: l10n.setupMidiLearnControl,
              primary: true,
              onTap: loaded && !unavailable && connection.hasSelection
                  ? onAdd
                  : null,
            ),
            children: [
              Expanded(
                child: Padding(
                  // The rows start 14 under the head, as the block's gap.
                  padding: const EdgeInsets.only(top: 14),
                  child: !loaded
                      ? Center(
                          child: CircularProgressIndicator(
                            key: const Key('midi_loading'),
                            color: context.setupPalette.ink,
                          ),
                        )
                      : unavailable
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              l10n.midiConfigurationUnavailable,
                              key: const Key('midi_configuration_unavailable'),
                              textAlign: TextAlign.center,
                              style: SetupText.rowLabel(context)
                                  .copyWith(color: context.setupPalette.amber),
                            ),
                            const SizedBox(height: 18),
                            SetupButton(
                              key: const Key('midi_reset_configuration'),
                              label: l10n.midiResetConfiguration,
                              onTap: onReset,
                            ),
                          ],
                        )
                      : rows.isEmpty
                      ? Center(
                          child: Text(
                            l10n.midiNoMappings,
                            key: const Key('midi_no_mappings'),
                            style: SetupText.rowValue(context),
                          ),
                        )
                      : MidiMappingRows(
                          rows: rows,
                          levels: state.midiLevels,
                          onEdit: onEdit,
                          onEnabled: onEnabled,
                          onChooseAnother: onChooseAnother,
                        ),
                ),
              ),
              if (notice != null)
                _Notice(notice, key: const Key('midi_notice')),
              if (notice == null &&
                  !unavailable &&
                  (state.midiPersistenceUncertain || paused))
                _Notice(
                  l10n.midiSaveFailed,
                  key: const Key('midi_storage_notice'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The editor, as the ExternalMidiLearn board lays it out: Control on the
/// left, Coming in over Changes on the right.
class _EditorBody extends StatelessWidget {
  const new({
    required this.source,
    required this.incoming,
    required this.changes,
  });

  final Widget source;
  final Widget incoming;
  final Widget changes;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: source),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            incoming,
            const SizedBox(height: 12),
            Expanded(child: changes),
          ],
        ),
      ),
    ],
  );
}

/// A destination picker, laid out at the console's body size and scaled down
/// whole on a smaller window.
class _PickerCanvas extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  /// The body's width at 1920 x 1080 less the inset, by the pickers' height.
  static const Size _size = Size(1872, 808);

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.topLeft,
    child: SizedBox.fromSize(size: _size, child: child),
  );
}

/// The editor's actions in the band: Remove for a saved mapping, Cancel and
/// Save.
class _EditorActions extends StatelessWidget {
  const new({
    required this.state,
    required this.draft,
    required this.saving,
    required this.onDelete,
    required this.onCancel,
    required this.onSave,
  });

  final ControlState state;
  final MidiMappingDraft draft;

  /// Whether a write is in flight, which holds every action.
  final bool saving;

  final VoidCallback onDelete;
  final VoidCallback onCancel;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final listening = state.midiEdit?.learn?.isListening ?? false;
    final canSave =
        !listening && !saving && draft.canSaveIn(state.midiMappings);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (draft.id != null) ...[
          SetupButton(
            key: const Key('midi_delete'),
            label: l10n.midiDelete,
            onTap: saving ? null : onDelete,
          ),
          const SizedBox(width: 12),
        ],
        SetupButton(
          key: const Key('midi_cancel'),
          label: l10n.pedalSetupCancel,
          onTap: saving ? null : onCancel,
        ),
        const SizedBox(width: 12),
        SetupButton(
          key: const Key('midi_save'),
          label: l10n.pedalSetupSave,
          primary: true,
          onTap: canSave ? onSave : null,
        ),
      ],
    );
  }
}

/// The destination picker's way to the performance actions, which only a
/// format that carries a press can run.
class _DestinationActions extends StatelessWidget {
  const new({required this.carries, required this.onPick});

  /// Whether the mapping's format carries a press to run an action on.
  final bool carries;

  /// Opens the performance action picker.
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupButton(
      key: const Key('midi_performance_actions'),
      label: carries
          ? l10n.midiPerformanceActions
          : l10n.midiPerformanceActionsNeedButton,
      onTap: carries ? onPick : null,
    );
  }
}

/// One line of a block's notices: what just happened, or what is in the
/// way, in amber, announced when it changes.
class _Notice extends StatelessWidget {
  const new(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      style: SetupText.help(context)
          .copyWith(color: context.setupPalette.amber),
    ),
  );
}
