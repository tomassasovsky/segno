import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/audio_setup/view/alias_rename_problem.dart';
import 'package:segno/audio_setup/view/level_labels.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// What the page draws, read in one `select`.
typedef _OutputValues = ({
  int busCount,
  int outputChannels,
  String device,
  int mixGeneration,
});

/// Setup > Inputs and outputs > Output setup, the SetupOutputs board: one
/// block per output, two to a row, each with Stereo or Mono, its level and,
/// in Stereo, its balance. Everything routed to an output is heard through
/// these. The switch beside the name mutes it.
class OutputSetupPage extends StatelessWidget {
  /// Creates an [OutputSetupPage].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final values = context.select<LooperBloc, _OutputValues>((bloc) {
      final state = bloc.state;
      final status = state.status;
      return (
        busCount: status.isConnected && status.devicePresent
            ? state.outputBusCount
            : 0,
        outputChannels: status.outputChannels,
        device: status.deviceName,
        mixGeneration: state.mixGeneration,
      );
    });
    final named = context.watch<OutputsCubit>().state;
    final names = named.device == values.device
        ? named.names
        : const <int, String>{};
    final rows = (values.busCount + 1) ~/ 2;
    return SetupFrame(
      key: const Key('output_setup_page'),
      title: l10n.routingTabOutputSetup,
      body: values.busCount == 0
          ? Align(
              alignment: Alignment.topCenter,
              child: SetupBlock(
                title: l10n.routingTabOutputSetup,
                help: l10n.routingNoDestinationsYet,
              ),
            )
          : SingleChildScrollView(
              child: Column(
                children: [
                  for (var row = 0; row < rows; row++) ...[
                    if (row > 0) const SizedBox(height: 12),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final bus in [2 * row, 2 * row + 1]) ...[
                            if (bus.isOdd) const SizedBox(width: 12),
                            Expanded(
                              child: bus < values.busCount
                                  ? _OutputBlock(
                                      key: ValueKey((
                                        bus,
                                        values.device,
                                        values.outputChannels,
                                      )),
                                      bus: bus,
                                      name: l10n.outputName(
                                        names,
                                        bus,
                                        channels: values.outputChannels,
                                      ),
                                      given: names[bus] ?? '',
                                      jacks: l10n.outputBusLabel(
                                        bus,
                                        channels: values.outputChannels,
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}

/// A level as the board prints it: "0 dB", "-2 dB", or silence.
String outputLevelLabel(AppLocalizations l10n, double level) {
  if (level <= 0) return l10n.routingTrimDb(l10n.routingOutputSilent);
  final db = (20 * math.log(level) / math.ln10).round();
  return l10n.routingTrimDb('${db == 0 ? 0 : db}');
}

/// One output: its jacks, Stereo or Mono, its level, its balance in Stereo,
/// and its mute.
class _OutputBlock extends StatefulWidget {
  const new({
    required this.bus,
    required this.name,
    required this.given,
    required this.jacks,
    super.key,
  });

  final int bus;
  final String name;

  /// The name the player gave it, or empty while it has none.
  final String given;
  final String jacks;

  @override
  State<_OutputBlock> createState() => _OutputBlockState();
}

class _OutputBlockState extends State<_OutputBlock> {
  /// The value being dragged, so a slider previews without persisting a value
  /// per pointer move; null between touches.
  double? _dragLevel;
  double? _dragBalance;
  double? _levelBase;
  double? _balanceBase;

  /// Whether someone else moved the value under the finger: the rest of that
  /// touch writes nothing.
  bool _levelCancelled = false;
  bool _balanceCancelled = false;

  int get _bus => widget.bus;

  /// Whether the looper still describes the output this block drew, with
  /// [check] true of it.
  bool _valid(LooperState drawn, bool Function(OutputBus bus) check) {
    final current = context.read<LooperBloc>().state;
    return current.status.isConnected &&
        current.status.devicePresent &&
        current.status.deviceName == drawn.status.deviceName &&
        current.mixGeneration == drawn.mixGeneration &&
        current.status.outputChannels == drawn.status.outputChannels &&
        _bus < current.outputBusCount &&
        check(current.outputSetup.of(_bus));
  }

  Future<void> _rename() async {
    final l10n = context.l10n;
    final outputs = context.read<OutputsCubit>();
    final lifetime = outputs.state.lifetime;
    await showConsoleRenameSheet(
      context,
      title: l10n.routingRenameTitle,
      subtitle: widget.jacks,
      current: widget.given,
      fieldLabel: l10n.routingRenameField(widget.jacks),
      allowEmpty: true,
      onSave: (name) async {
        AliasRenameResult? result;
        await outputs.rename(
          _bus,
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
    final bloc = context.read<LooperBloc>();
    final state = context.select<LooperBloc, ({OutputBus bus, int gen})>(
      (bloc) =>
          (bus: bloc.state.outputSetup.of(_bus), gen: bloc.state.mixGeneration),
    );
    final bus = state.bus;
    final drawn = bloc.state;
    if (_dragLevel != null && _levelBase != bus.level) {
      _dragLevel = null;
      _levelBase = null;
      _levelCancelled = true;
    }
    if (_dragBalance != null && _balanceBase != bus.balance) {
      _dragBalance = null;
      _balanceBase = null;
      _balanceCancelled = true;
    }
    final level = _dragLevel ?? bus.level;
    final balance = _dragBalance ?? bus.balance;
    final label = TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w700,
      color: context.setupPalette.ink,
      height: 1.2,
    );
    return SetupBlock(
      key: Key('output_block_$_bus'),
      title: widget.name,
      gap: 10,
      // The mute has no place on the board; it sits beside the name without
      // making the title row taller than the board's 31 px.
      headRight: SizedBox(
        // Room for "Silenciar" and the switch.
        width: 220,
        height: 31,
        child: OverflowBox(
          minWidth: 0,
          maxHeight: 64,
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.setupOutputsMute,
                style: TextStyle(
                  fontSize: 20,
                  color: context.setupPalette.muted,
                  height: 1.2,
                ),
              ),
              const SizedBox(width: 12),
              SetupSwitch(
                key: Key('output_mute_$_bus'),
                on: bus.muted,
                semanticLabel: l10n.setupOutputsMute,
                onChanged: (muted) =>
                    bloc.add(LooperOutputMuteChanged(_bus, muted: muted)),
              ),
            ],
          ),
        ),
      ),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The name's row, as Input setup has it.
            SetupLinkRow(
              key: Key('output_rename_$_bus'),
              label: widget.name,
              sub: widget.jacks,
              last: true,
              onTap: () => unawaited(_rename()),
            ),
            const SizedBox(height: 12),
            SetupChoice<bool>(
              values: const [false, true],
              selected: bus.mono,
              label: (mono) =>
                  mono ? l10n.routingOutputMono : l10n.routingOutputStereo,
              keyOf: (mono) =>
                  Key('output_format_${_bus}_${mono ? 'mono' : 'stereo'}'),
              onChanged: (mono) {
                if (mono != bus.mono) {
                  bloc.add(LooperOutputMonoChanged(_bus, mono: mono));
                }
              },
            ),
            const SizedBox(height: 12),
            Text(
              bus.mono
                  ? l10n.routingOutputMonoNote
                  : l10n.setupOutputsStereoNote,
              key: Key('output_format_note_$_bus'),
              style: TextStyle(
                fontSize: 19,
                color: context.setupPalette.muted,
                height: 1.2,
              ),
            ),
            const SizedBox(height: 18),
            Text(l10n.routingOutputLevel, style: label),
            const SizedBox(height: 12),
            SizedBox(
              // The slider measures its width, which a row of equal-height
              // blocks cannot ask for; the board's track is 56 high.
              height: 56,
              child: SetupSlider(
                key: Key('output_level_slider_$_bus'),
                value: level.clamp(0.0, 1.0),
                label: outputLevelLabel(l10n, level),
                semanticLabel: l10n.routingOutputLevel,
                onChanged: (v) => setState(() {
                  if (_levelCancelled) return;
                  _levelBase ??= bus.level;
                  _dragLevel = v;
                }),
                onChangeEnd: (v) {
                  if (_levelCancelled) {
                    _levelCancelled = false;
                    return;
                  }
                  final base = _levelBase ?? bus.level;
                  setState(() {
                    _dragLevel = null;
                    _levelBase = null;
                  });
                  if (!_valid(drawn, (now) => now.level == base)) return;
                  bloc.add(LooperOutputLevelChanged(_bus, level: v));
                },
                // The slider may report it after this block closed.
                onChangeCancel: () {
                  if (!mounted) return;
                  setState(() {
                    _dragLevel = null;
                    _levelBase = null;
                    _levelCancelled = false;
                  });
                },
                onDoubleTap: () {
                  setState(() {
                    _dragLevel = null;
                    _levelBase = null;
                  });
                  if (!_valid(drawn, (_) => true)) return;
                  bloc.add(LooperOutputLevelChanged(_bus, level: 1));
                },
              ),
            ),
            if (!bus.mono) ...[
              const SizedBox(height: 12),
              Text(l10n.routingBalance, style: label),
              const SizedBox(height: 12),
              SizedBox(
                // The slider measures its width, which a row of equal-height
                // blocks cannot ask for; the board's track is 56 high.
                height: 56,
                child: SetupSlider(
                  key: Key('output_balance_slider_$_bus'),
                  value: (balance + 1) / 2,
                  label: routingPlacementLabel(l10n, balance),
                  semanticLabel: l10n.routingBalance,
                  onChanged: (v) => setState(() {
                    if (_balanceCancelled) return;
                    _balanceBase ??= bus.balance;
                    _dragBalance = v * 2 - 1;
                  }),
                  onChangeEnd: (v) {
                    if (_balanceCancelled) {
                      _balanceCancelled = false;
                      return;
                    }
                    final base = _balanceBase ?? bus.balance;
                    setState(() {
                      _dragBalance = null;
                      _balanceBase = null;
                    });
                    if (!_valid(
                      drawn,
                      (now) => !now.mono && now.balance == base,
                    )) {
                      return;
                    }
                    bloc.add(
                      LooperOutputBalanceChanged(_bus, balance: v * 2 - 1),
                    );
                  },
                  // The slider may report it after this block closed.
                  onChangeCancel: () {
                    if (!mounted) return;
                    setState(() {
                      _dragBalance = null;
                      _balanceBase = null;
                      _balanceCancelled = false;
                    });
                  },
                  onDoubleTap: () {
                    setState(() {
                      _dragBalance = null;
                      _balanceBase = null;
                    });
                    if (!_valid(drawn, (now) => !now.mono)) return;
                    bloc.add(LooperOutputBalanceChanged(_bus, balance: 0));
                  },
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
