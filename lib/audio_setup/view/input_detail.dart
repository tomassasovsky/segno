import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/interface_inputs_cubit.dart';
import 'package:segno/audio_setup/view/alias_rename_problem.dart';
import 'package:segno/audio_setup/view/input_meter.dart';
import 'package:segno/audio_setup/view/input_setup_page.dart';
import 'package:segno/audio_setup/view/level_labels.dart';
import 'package:segno/audio_setup/view/phantom_sheet.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// What the input page draws, read in one `select` so a meter tick does not
/// rebuild it unless a value it draws moved.
typedef _DetailValues = ({
  int count,
  InputSetup setup,
  bool clipping,
  bool locked,
  bool interfaceLocked,
  String device,
  int mixGeneration,
});

/// One input, opened from Input setup's list (the board's "Tap a row to
/// rename it or pair it with the next"): its name, whether it records alone
/// or as half of a stereo pair, the interface's own switches for it, where
/// it sits (Pan, or Balance for a pair) and the trim it records at, with its
/// live level against the gain band.
///
/// A recording on the input (or on its pair, or on an input its 48 V switch
/// powers) freezes what it would change, and the block says why.
class InputDetail extends StatefulWidget {
  /// Creates an [InputDetail] for [input].
  const new({required this.input, required this.onGone, super.key});

  /// The hardware input, 0-based.
  final int input;

  /// Called when the device no longer has the input.
  final VoidCallback onGone;

  @override
  State<InputDetail> createState() => _InputDetailState();
}

class _InputDetailState extends State<InputDetail> {
  /// The placement being dragged, so the slider previews without persisting
  /// a value per pointer move; null between touches.
  double? _dragPlacement;
  double? _placementBase;

  /// The trim being dragged, in dB.
  double? _dragTrim;
  double? _trimBase;

  /// Whether someone else moved the value under the finger: the rest of
  /// that touch writes nothing.
  bool _placementCancelled = false;
  bool _trimCancelled = false;

  int get _input => widget.input;

  _DetailValues _values(LooperState state, InterfaceInputs interface) {
    final setup = state.inputSetup;
    final lower = setup.pairOf(_input) ?? (_input.isEven ? _input : _input - 1);
    return (
      count: inputCountOf(state),
      setup: setup,
      clipping: (state.status.inputClipMask & (1 << _input)) != 0,
      // Pairing cannot change while a track fed by EITHER member of the pair
      // is armed or capturing: the rule the repository enforces.
      locked: inputLocked(state, lower) || inputLocked(state, lower + 1),
      interfaceLocked:
          interface.inputAt(_input).hasSwitches &&
          phantomLocked(state, _input, interface),
      device: state.status.deviceName,
      mixGeneration: state.mixGeneration,
    );
  }

  /// Whether the looper still describes what this page drew.
  bool _same(_DetailValues values) {
    final current = context.read<LooperBloc>().state;
    return current.status.isConnected &&
        current.status.devicePresent &&
        current.status.deviceName == values.device &&
        current.mixGeneration == values.mixGeneration &&
        _input < current.status.inputChannels;
  }

  Future<void> _rename(String current) async {
    final l10n = context.l10n;
    final label = l10n.routingInputOrdinal(_input + 1);
    final inputs = context.read<InputsCubit>();
    final lifetime = inputs.state.lifetime;
    await showConsoleRenameSheet(
      context,
      title: l10n.routingRenameTitle,
      subtitle: label,
      current: current,
      fieldLabel: l10n.routingRenameField(label),
      allowEmpty: true,
      onSave: (name) async {
        AliasRenameResult? result;
        await inputs.rename(
          _input,
          name,
          expectedLifetime: lifetime,
          onResult: (value) => result = value,
        );
        return l10n.aliasRenameProblem(
          result ?? AliasRenameResult.storageFailed,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final interface = context.watch<InterfaceInputsCubit>().state;
    final values = context.select<LooperBloc, _DetailValues>(
      (bloc) => _values(bloc.state, interface.inputs),
    );
    if (_input >= values.count) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onGone();
      });
      return const SizedBox.shrink();
    }
    final names = inputNamesOf(context);
    final setup = values.setup;
    final paired = setup.pairOf(_input) != null;
    final lower = setup.pairOf(_input) ?? (_input.isEven ? _input : _input - 1);
    final confirmedPlacement = paired
        ? setup.balanceOf(lower)
        : setup.panOf(_input);
    // A value moved under the finger by someone else ends the drag.
    if (_dragPlacement != null && _placementBase != confirmedPlacement) {
      _dragPlacement = null;
      _placementBase = null;
      _placementCancelled = true;
    }
    if (_dragTrim != null && _trimBase != setup.trimDbOf(_input)) {
      _dragTrim = null;
      _trimBase = null;
      _trimCancelled = true;
    }
    final placement = _dragPlacement ?? confirmedPlacement;
    final trimDb = _dragTrim ?? setup.trimDbOf(_input);
    final given = names[_input] ?? '';
    final bloc = context.read<LooperBloc>();

    return SingleChildScrollView(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SetupBlock(
                  title: l10n.setupInputName,
                  gap: 0,
                  children: [
                    SetupLinkRow(
                      key: const Key('input_rename'),
                      label: l10n.inputName(names, _input),
                      sub: paired
                          ? l10n.routingInputOrdinalSide(
                              _input + 1,
                              setup.isPairLeft(_input)
                                  ? l10n.routingPairLeft
                                  : l10n.routingPairRight,
                            )
                          : l10n.routingInputOrdinal(_input + 1),
                      last: true,
                      onTap: () => unawaited(_rename(given)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SetupBlock(
                  title: l10n.routingRecordAs,
                  help: values.locked
                      ? l10n.routingLockedFormat
                      : paired
                      ? '${l10n.inputName(names, lower)} '
                            '${l10n.routingPairLeft} · '
                            '${l10n.inputName(names, lower + 1)} '
                            '${l10n.routingPairRight}'
                      : l10n.routingFormatMonoNote,
                  children: [
                    SetupChoice<bool>(
                      values: const [false, true],
                      selected: paired,
                      label: (stereo) => stereo
                          ? l10n.routingFormatStereo
                          : l10n.routingFormatMono,
                      keyOf: (stereo) =>
                          Key('routing_format_${stereo ? 'stereo' : 'mono'}'),
                      onChanged:
                          values.locked || !(paired || lower + 1 < values.count)
                          ? null
                          : (stereo) => bloc.add(
                              LooperInputPairChanged(lower, paired: stereo),
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _InterfaceBlock(
                  input: _input,
                  state: interface,
                  locked: values.interfaceLocked,
                  canChange: () =>
                      _same(values) &&
                      !_values(
                        context.read<LooperBloc>().state,
                        context.read<InterfaceInputsCubit>().state.inputs,
                      ).interfaceLocked,
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SetupBlock(
                  title: paired ? l10n.routingBalance : l10n.routingPan,
                  children: [
                    SetupSlider(
                      key: const Key('routing_placement_slider'),
                      value: (placement + 1) / 2,
                      label: routingPlacementLabel(l10n, placement),
                      low: l10n.routingPanLeft,
                      high: l10n.routingPanRight,
                      semanticLabel: paired
                          ? l10n.routingBalance
                          : l10n.routingPan,
                      onChanged: (v) => setState(() {
                        if (_placementCancelled) return;
                        _placementBase ??= confirmedPlacement;
                        _dragPlacement = v * 2 - 1;
                      }),
                      onDoubleTap: () {
                        setState(() {
                          _dragPlacement = null;
                          _placementBase = null;
                        });
                        if (!_same(values)) return;
                        bloc.add(
                          paired
                              ? LooperInputBalanceChanged(lower, balance: 0)
                              : LooperInputPanChanged(_input, pan: 0),
                        );
                      },
                      // A drag that never ended drops its preview and lets
                      // the next touch write again.
                      // The slider may report it after this page closed.
                      onChangeCancel: () {
                        if (!mounted) return;
                        setState(() {
                          _dragPlacement = null;
                          _placementBase = null;
                          _placementCancelled = false;
                        });
                      },
                      onChangeEnd: (v) {
                        if (_placementCancelled) {
                          _placementCancelled = false;
                          return;
                        }
                        final base = _placementBase ?? confirmedPlacement;
                        setState(() {
                          _dragPlacement = null;
                          _placementBase = null;
                        });
                        final current = bloc.state.inputSetup;
                        final now = paired
                            ? current.balanceOf(lower)
                            : current.panOf(_input);
                        if (!_same(values) ||
                            (current.pairOf(_input) != null) != paired ||
                            now != base) {
                          return;
                        }
                        bloc.add(
                          paired
                              ? LooperInputBalanceChanged(
                                  lower,
                                  balance: v * 2 - 1,
                                )
                              : LooperInputPanChanged(_input, pan: v * 2 - 1),
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _TrimBlock(
                  input: _input,
                  side: paired
                      ? (_input == lower
                            ? l10n.routingPairLeft
                            : l10n.routingPairRight)
                      : null,
                  trimDb: trimDb,
                  clipping: values.clipping,
                  onChanged: (db) => setState(() {
                    if (_trimCancelled) return;
                    _trimBase ??= setup.trimDbOf(_input);
                    _dragTrim = db;
                  }),
                  onCancel: () {
                    if (!mounted) return;
                    setState(() {
                      _dragTrim = null;
                      _trimBase = null;
                      _trimCancelled = false;
                    });
                  },
                  onCommit: (db) {
                    if (_trimCancelled) {
                      _trimCancelled = false;
                      return;
                    }
                    final base = _trimBase ?? setup.trimDbOf(_input);
                    setState(() {
                      _dragTrim = null;
                      _trimBase = null;
                    });
                    if (!_same(values) ||
                        bloc.state.inputSetup.trimDbOf(_input) != base) {
                      return;
                    }
                    bloc.add(LooperInputTrimChanged(_input, db: db));
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The recording trim: its slider in half-decibel steps, the live level it
/// is set against, and what it does.
class _TrimBlock extends StatelessWidget {
  const new({
    required this.input,
    required this.side,
    required this.trimDb,
    required this.clipping,
    required this.onChanged,
    required this.onCommit,
    required this.onCancel,
  });

  final int input;

  /// Which half of a pair this input is, or null for a mono input.
  final String? side;
  final double trimDb;
  final bool clipping;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onCommit;

  /// Told when a drag stops without ending.
  final VoidCallback onCancel;

  static double _fraction(double db) =>
      (db - kMinInputTrimDb) / (kMaxInputTrimDb - kMinInputTrimDb);

  /// The trim at [fraction], on the half-decibel step the readout shows.
  static double _dbOf(double fraction) {
    final raw =
        kMinInputTrimDb + fraction * (kMaxInputTrimDb - kMinInputTrimDb);
    return (raw / kInputTrimStepDb).roundToDouble() * kInputTrimStepDb;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final side = this.side;
    return SetupBlock(
      title: side == null ? l10n.routingTrim : l10n.routingTrimSide(side),
      help: l10n.routingTrimNote,
      children: [
        SetupSlider(
          key: const Key('routing_trim_slider'),
          value: _fraction(trimDb).clamp(0.0, 1.0),
          label: l10n.routingTrimDb(trimDb.toStringAsFixed(1)),
          semanticLabel: l10n.routingTrim,
          step: kInputTrimStepDb / (kMaxInputTrimDb - kMinInputTrimDb),
          onChanged: (v) => onChanged(_dbOf(v)),
          onChangeEnd: (v) => onCommit(_dbOf(v)),
          onChangeCancel: onCancel,
          onDoubleTap: () => onCommit(0),
        ),
        // The meter reads the input before the trim, so it is where the
        // interface's gain knob is set: to the band.
        LiveMeter<double>(
          key: ValueKey(input),
          select: (levels) => meterPeak(levels.inputPeak(input)),
          builder: (context, peak) => Row(
            children: [
              Expanded(
                child: InputMeter(
                  key: const Key('routing_input_meter'),
                  level: peak,
                  clipping: clipping,
                ),
              ),
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 70),
                child: Text(
                  clipping ? l10n.routingClip : routingDbfsLabel(l10n, peak),
                  key: const Key('routing_input_meter_readout'),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 20,
                    color: clipping
                        ? context.setupPalette.red
                        : context.setupPalette.muted,
                    height: 1.2,
                  ),
                ),
              ),
            ],
          ),
        ),
        Text(
          clipping ? l10n.routingClipNote : l10n.routingGainNote,
          key: const Key('routing_gain_note'),
          style: SetupText.help(context).copyWith(
            color: clipping
                ? context.setupPalette.red
                : context.setupPalette.muted,
          ),
        ),
      ],
    );
  }
}

/// The interface's own switches for the input (Inst or Line, Pad, Air and
/// 48 V), drawn only where the interface reports them and written straight
/// to it; or why there are none.
class _InterfaceBlock extends StatelessWidget {
  const new({
    required this.input,
    required this.state,
    required this.locked,
    required this.canChange,
  });

  final int input;
  final InterfaceInputsState state;
  final bool locked;
  final bool Function() canChange;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<InterfaceInputsCubit>();
    final inputs = state.inputs;
    final switches = inputs.inputAt(input);
    final (String? note, Key? noteKey) = !state.loaded
        ? (null, null)
        : switch (inputs.status) {
            InterfaceInputsStatus.noControls => (
              l10n.routingInterfaceNone,
              const Key('routing_interface_none'),
            ),
            InterfaceInputsStatus.setupMode => (
              l10n.routingInterfaceSetupMode,
              const Key('routing_interface_setup_mode'),
            ),
            InterfaceInputsStatus.setupModeRestart => (
              l10n.routingInterfaceRestart,
              const Key('routing_interface_restart'),
            ),
            InterfaceInputsStatus.controls when !switches.hasSwitches => (
              l10n.routingInterfaceNoSwitches,
              const Key('routing_interface_no_switches'),
            ),
            InterfaceInputsStatus.controls => (null, null),
          };
    final controls =
        state.loaded &&
        inputs.status == InterfaceInputsStatus.controls &&
        switches.hasSwitches;
    final level = switches.level;
    final pad = switches.pad;
    final air = switches.air;
    final phantom = inputs.phantomFor(input);
    final phantomSwitch = switches.phantomSwitch;
    return SetupBlock(
      title: l10n.routingInterface,
      explain: controls && (level != null || pad != null || air != null)
          ? [
              if (level != null) l10n.explainInst,
              if (pad != null) l10n.explainPad,
              if (air != null) l10n.explainAir,
            ].join(' ')
          : null,
      help: locked && controls ? l10n.routingLockedInterface : null,
      children: [
        if (note != null)
          Text(note, key: noteKey, style: SetupText.help(context)),
        if (state.loaded && inputs.status == InterfaceInputsStatus.setupMode)
          Align(
            alignment: Alignment.centerLeft,
            child: SetupButton(
              key: const Key('routing_interface_setup_mode_off'),
              label: l10n.routingInterfaceSetupModeOff,
              onTap: cubit.turnOffSetupMode,
            ),
          ),
        if (controls && level != null)
          SetupChoice<InputLevel>(
            key: const Key('routing_interface_level'),
            values: InputLevel.values,
            selected: level,
            label: (v) => switch (v) {
              InputLevel.line => l10n.routingInterfaceLine,
              InputLevel.inst => l10n.routingInterfaceInst,
            },
            keyOf: (v) => Key('routing_interface_level_${v.name}'),
            onChanged: locked
                ? null
                : (v) {
                    if (v != level) cubit.setLevel(input, v);
                  },
          ),
        if (controls && pad != null)
          _SwitchRow(
            label: l10n.routingInterfacePad,
            child: SetupSwitch(
              key: const Key('routing_interface_pad'),
              on: pad,
              semanticLabel: l10n.routingInterfacePad,
              onChanged: locked ? null : (on) => cubit.setPad(input, on: on),
            ),
          ),
        if (controls && air != null && !switches.airThreeWay)
          _SwitchRow(
            label: l10n.routingInterfaceAir,
            child: SetupSwitch(
              key: const Key('routing_interface_air'),
              on: air != InputAir.off,
              semanticLabel: l10n.routingInterfaceAir,
              onChanged: locked
                  ? null
                  : (on) => cubit.setAir(
                      input,
                      on ? InputAir.presence : InputAir.off,
                    ),
            ),
          ),
        if (controls && air != null && switches.airThreeWay)
          SetupChoice<InputAir>(
            key: const Key('routing_interface_air_choice'),
            values: InputAir.values,
            selected: air,
            label: (v) => switch (v) {
              InputAir.off =>
                '${l10n.routingInterfaceAir} ${l10n.routingInterfaceAirOff}',
              InputAir.presence => l10n.routingInterfaceAirPresence,
              InputAir.presenceDrive => l10n.routingInterfaceAirDrive,
            },
            size: 21,
            keyOf: (v) => Key('routing_interface_air_${v.name}'),
            onChanged: locked
                ? null
                : (v) {
                    if (v != air) cubit.setAir(input, v);
                  },
          ),
        if (controls && phantom != null && phantomSwitch != null)
          _SwitchRow(
            label: phantom.firstInput == phantom.lastInput
                ? l10n.routingInterfacePhantom
                : l10n.routingInterfacePhantomInputs(
                    phantom.firstInput + 1,
                    phantom.lastInput + 1,
                  ),
            child: SetupSwitch(
              key: const Key('routing_interface_phantom'),
              on: phantom.on,
              semanticLabel: l10n.routingInterfacePhantom,
              onChanged: locked
                  ? null
                  : (on) => unawaited(
                      setPhantomPower(
                        context,
                        input: input,
                        phantomSwitch: phantomSwitch,
                        phantom: phantom,
                        on: on,
                        canChange: canChange,
                      ),
                    ),
            ),
          ),
      ],
    );
  }
}

/// A switch with its name, the name at the start and the switch at the end.
class _SwitchRow extends StatelessWidget {
  const new({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(label, style: SetupText.rowLabel(context))),
      child,
    ],
  );
}
