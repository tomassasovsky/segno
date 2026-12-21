import 'dart:async';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/audio_setup/cubit/midi_setup_cubit.dart';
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
import 'package:segno/control/view/control_availability_view.dart';
import 'package:segno/control/view/midi_controls/midi_choice_grid.dart';
import 'package:segno/control/view/midi_controls/midi_control_cards.dart';
import 'package:segno/control/view/midi_controls/midi_device_cards.dart';
import 'package:segno/control/view/midi_controls/midi_mapping_rows.dart';
import 'package:segno/control/view/midi_controls/midi_source_panel.dart';
import 'package:segno/control/view/pedal_setup/expression_target_picker.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/l10n/l10n.dart';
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

  /// The cubit, remembered so [dispose] can reach it after the element is
  /// detached.
  ControlCubit? _control;
  Object? _editOwner;
  Object? _learnToken;
  MidiMapping? _expected;
  bool _saving = false;
  int _editGeneration = 0;

  /// The editor's gap between its two columns, and the pickers' height.
  static const double _editorGap = 60;
  static const double _pickerHeight = 808;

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
    // The picker views draw one full-width chooser under the title.
    final picker = draft == null
        ? null
        : switch (_view) {
            _MidiView.list || _MidiView.editor => null,
            _MidiView.destinations => ExpressionDestinationPicker(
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
            _MidiView.parameters => switch (_destination) {
              null => null,
              final destination => ExternalControlTargetList(
                destination: destination,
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
            },
            _MidiView.channel => MidiChoiceGrid<int?>(
              keyPrefix: 'midi_channel',
              selected: draft.source?.channel,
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
              onPick: (channel) => setState(() {
                _draft = draft.withChannel(channel);
                _view = _MidiView.editor;
              }),
            ),
            _MidiView.format => MidiChoiceGrid<MidiProtocol>(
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
              onPick: (protocol) => _pickFormat(control, draft, protocol),
            ),
          };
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
                _MidiView.editor => l10n.midiMappingTitle,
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
              body: _view == _MidiView.list
                  ? _ListBody(
                      state: control.state,
                      connection: connection,
                      rows: [
                        for (final mapping
                            in control.state.midiMappings.mappings)
                          if (mapping.source.device == connection.selectedId)
                            _row(
                              context,
                              mapping,
                              connection.status ==
                                  MidiConnectionStatus.connected,
                            ),
                      ],
                      notice: _notice,
                      listenNotice: _listenNotice,
                      onSelect: (id) => unawaited(_selectDevice(id)),
                      onRetryDevice: () =>
                          unawaited(_selectDevice(connection.selectedId)),
                      onListen: ({required enabled}) => unawaited(
                        _setControlEnabled(control, enabled: enabled),
                      ),
                      onReset: () => unawaited(_resetConfiguration(control)),
                      onAdd: () => _add(control, connection),
                      onEdit: (mapping) => _edit(control, mapping),
                      onEnabled: (mapping, {required enabled}) => unawaited(
                        _setMappingEnabled(control, mapping, enabled: enabled),
                      ),
                    )
                  : _EditorCanvas(
                      children: [
                        if (draft != null && _view == _MidiView.editor) ...[
                          Positioned(
                            left: 0,
                            top: 0,
                            child: MidiSourcePanel(
                              deviceName: _deviceName(connection, draft.device),
                              draft: draft,
                              protocol: _protocol,
                              learn: control.state.midiEdit?.learn,
                              connected:
                                  connection.statusOf(draft.device) ==
                                  MidiConnectionStatus.connected,
                              conflicting:
                                  draft.conflictIn(
                                    control.state.midiMappings,
                                  ) !=
                                  null,
                              notice: _notice,
                              onFormat: () =>
                                  _openPicker(control, _MidiView.format),
                              onChannel: () =>
                                  _openPicker(control, _MidiView.channel),
                              onLearn: () => _learn(control, draft, _protocol),
                              onCancelLearn: () {
                                if (_editOwner case final owner?) {
                                  control.cancelMidiLearn(owner);
                                }
                              },
                              onEditExisting: () =>
                                  _editExisting(control, draft),
                              onBehavior: _behavior,
                            ),
                          ),
                          Positioned(
                            left: MidiSourcePanel.penSize.width + _editorGap,
                            top: 0,
                            child: MidiControlCards(
                              cards: [
                                for (final control in draft.controls)
                                  MidiControlCard(
                                    control: control,
                                    label: _controlLabel(context, control),
                                    activation:
                                        control is MidiParameterControl &&
                                        _parameterTarget(control.key)
                                            is FxBindingTarget,
                                    available: switch (control) {
                                      MidiActionControl(:final key) =>
                                        _actionResolves(availability, key),
                                      MidiParameterControl(:final key) =>
                                        availability.resolvesKey(key),
                                    },
                                    conflict: draft.heldConflict(control)
                                        ? l10n.midiHeldActionConflict
                                        : null,
                                    disabledReason:
                                        control is MidiParameterControl
                                        ? controlEditBlockLabel(
                                            l10n,
                                            availability.blockedBy(
                                              ControlValueTarget.tryParse(
                                                control.key,
                                              ),
                                            ),
                                          )
                                        : null,
                                  ),
                              ],
                              behavior: draft.behavior,
                              program: draft.isProgram,
                              onAdd: () =>
                                  _openPicker(control, _MidiView.destinations),
                              onChange: (key) => _changeControl(control, key),
                              onRemove: (key) => _write(draft.without(key)),
                              onRange: (key, {low, high}) => _write(
                                draft.withRange(key, low: low, high: high),
                              ),
                              onTrigger: (key, trigger) =>
                                  _write(draft.withTrigger(key, trigger)),
                            ),
                          ),
                        ] else if (picker != null)
                          Positioned(
                            left: 0,
                            top: 0,
                            right: 0,
                            height: _pickerHeight,
                            child: picker,
                          ),
                      ],
                    ),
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
    return MidiMappingRow(
      mapping: mapping,
      name: midiSourceLabel(l10n, mapping.source),
      targets: [
        for (final control in mapping.controls) _controlLabel(context, control),
      ].join(' · '),
      warning: missing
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

  /// Add mapping: a new draft on the controller in use, listening at once.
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
      _view = _MidiView.format;
    });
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
      _view = _MidiView.editor;
      _notice = null;
    });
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

  void _pickFormat(
    ControlCubit control,
    MidiMappingDraft draft,
    MidiProtocol protocol,
  ) => _learn(control, draft, protocol);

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
        _view = _MidiView.editor;
      });
      return;
    }
    setState(() {
      _protocol = protocol;
      _notice = null;
      _view = _MidiView.editor;
    });
    final owner = _editOwner;
    if (owner == null) return;
    control.startMidiLearn(
      protocol,
      owner: owner,
      channel: draft.source?.channel,
    );
    _learnToken = control.state.midiEdit?.learn?.token;
  }

  /// Opens a picker. A Learn still listening stops first, as it does in the
  /// accepted design: a control moved while the performer is choosing
  /// something else must not become the mapping's source out of sight. A
  /// Learn that already heard its control keeps what it received on show.
  void _openPicker(ControlCubit control, _MidiView view, {String? replacing}) {
    if (_saving) return;
    if (control.state.midiEdit?.learn?.isListening ?? false) {
      if (_editOwner case final owner?) control.cancelMidiLearn(owner);
    }
    setState(() {
      _editGeneration++;
      _replacing = replacing;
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
      _openPicker(control, _MidiView.destinations, replacing: key);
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
        if (control != null && await _mayDrop()) _leaveEditor(control);
      case _MidiView.destinations:
        setState(() {
          _replacing = null;
          _view = _MidiView.editor;
        });
      case _MidiView.parameters:
        setState(() => _view = _MidiView.destinations);
      case _MidiView.channel:
      case _MidiView.format:
        if (_view == _MidiView.format && _draft?.source == null) {
          if (control != null && await _mayDrop()) _leaveEditor(control);
        } else {
          setState(() => _view = _MidiView.editor);
        }
    }
  }

  /// Whether the open draft may be dropped: at once when nothing changed,
  /// else when the Leave sheet is answered Leave without saving while the
  /// same editor is still open.
  Future<bool> _mayDrop() async {
    final draft = _draft;
    if (draft == null || draft == _baseline) return true;
    final owner = _editOwner;
    final view = _view;
    final leave = await showSetupSheet<bool>(
      context,
      builder: (_) => const _LeaveSheet(),
    );
    return (leave ?? false) &&
        mounted &&
        !_saving &&
        identical(owner, _editOwner) &&
        view == _view;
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

/// The list, as the SetupMidi board draws it: Controllers and Listen to MIDI
/// on the left, the selected controller's Mappings on the right.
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
                      ? const Center(
                          child: CircularProgressIndicator(
                            key: Key('midi_loading'),
                            color: SetupPalette.ink,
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
                              style: SetupText.rowLabel.copyWith(
                                color: SetupPalette.amber,
                              ),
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
                            style: SetupText.rowValue,
                          ),
                        )
                      : MidiMappingRows(
                          rows: rows,
                          levels: state.midiLevels,
                          onEdit: onEdit,
                          onEnabled: onEnabled,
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

/// The editor and its pickers, laid out at the console's body size and
/// scaled down whole on a smaller window.
class _EditorCanvas extends StatelessWidget {
  const new({required this.children});

  final List<Widget> children;

  /// The body under the band at 1920 x 1080, less the page inset.
  static const Size _size = Size(1872, 936);

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.topLeft,
    child: SizedBox.fromSize(
      size: _size,
      child: Stack(children: children),
    ),
  );
}

/// The editor's actions in the band: Delete for a saved mapping, Cancel and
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
          const SizedBox(width: 14),
        ],
        SetupButton(
          key: const Key('midi_cancel'),
          label: l10n.pedalSetupCancel,
          onTap: saving ? null : onCancel,
        ),
        const SizedBox(width: 14),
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
      style: SetupText.help.copyWith(color: SetupPalette.amber),
    ),
  );
}

/// "Leave this mapping?": asked before Back drops a draft with changes.
/// Pops true for Leave without saving, false for Keep editing, where the
/// encoder starts.
class _LeaveSheet extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupSheet(
      key: const Key('midi_leave_sheet'),
      title: l10n.setupMidiLeaveTitle,
      actions: [
        SetupButton(
          key: const Key('midi_keep_editing'),
          label: l10n.setupMidiKeepEditing,
          autofocus: true,
          onTap: () => Navigator.of(context).pop(false),
        ),
        SetupButton(
          key: const Key('midi_leave'),
          label: l10n.setupMidiLeave,
          primary: true,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
      children: [
        Text(
          l10n.setupMidiLeaveBody,
          style: const TextStyle(
            fontSize: 28,
            color: SetupPalette.ink,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}
