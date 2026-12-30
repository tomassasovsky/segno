import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/interface_inputs_cubit.dart';
import 'package:segno/audio_setup/view/input_detail.dart';
import 'package:segno/audio_setup/view/input_meter.dart';
import 'package:segno/audio_setup/view/phantom_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > Inputs and outputs > Input setup, the SetupInputs board: one row
/// per input jack with its name, its live level against the gain band, its
/// 48 V switch and its stereo pair. A row opens the input: its name, mono or
/// stereo, the interface's own switches, its pan and its recording trim.
///
/// The interface's switches are read twice a second while the page is open,
/// so a change made on the interface itself shows here. 48 V asks first
/// (the SetupPhantom sheet) and turns off without asking.
class InputSetupPage extends StatelessWidget {
  /// Creates an [InputSetupPage].
  const new({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        InterfaceInputsCubit(repository: context.read<LooperRepository>())
          ..startWatching(),
    child: const _InputSetupView(),
  );
}

class _InputSetupView extends StatefulWidget {
  const new();

  @override
  State<_InputSetupView> createState() => _InputSetupViewState();
}

class _InputSetupViewState extends State<_InputSetupView> {
  /// The input open over the list, or null for the list.
  int? _open;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final open = _open;
    final names = inputNamesOf(context);
    return BlocListener<InterfaceInputsCubit, InterfaceInputsState>(
      listenWhen: (previous, current) => current.failures > previous.failures,
      listener: (context, _) => context.read<NoticesCubit>().show(
        Notice(
          id: AppNoticeId.interfaceSwitchRefused,
          tone: NoticeTone.warning,
          title: (l10n) => l10n.routingInterfaceRefused,
        ),
      ),
      child: SetupFrame(
        key: const Key('input_setup_page'),
        title: open == null
            ? l10n.routingTabInputSetup
            : l10n.inputName(names, open),
        onLeading: open == null ? null : () => setState(() => _open = null),
        body: AnimatedSwitcher(
          duration: SetupMorphButton.duration,
          reverseDuration: const Duration(milliseconds: 120),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeOut,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [...previous, ?current],
          ),
          child: open == null
              ? _InputList(onOpen: (input) => setState(() => _open = input))
              : InputDetail(
                  key: ValueKey(open),
                  input: open,
                  onGone: () => setState(() => _open = null),
                ),
        ),
      ),
    );
  }
}

/// What the player calls each input of the open device; none while the
/// names on file belong to another device.
Map<int, String> inputNamesOf(BuildContext context) {
  final named = context.watch<InputsCubit>().state;
  final status = context.select<LooperBloc, EngineStatus>(
    (bloc) => bloc.state.status,
  );
  return status.isConnected &&
          status.devicePresent &&
          named.device == status.deviceName
      ? named.names
      : const {};
}

/// Whether any track that records [input] is armed or capturing.
bool inputBusy(LooperState state, int input) {
  for (final track in state.tracks) {
    if (!track.pending && !track.isCapturing) continue;
    for (final lane in track.lanes) {
      if (lane.inputChannel == input) return true;
    }
  }
  return false;
}

/// Whether a track fed by [input] is armed or capturing, or holds it for a
/// recording: what freezes a jack's settings.
bool inputLocked(LooperState state, int input) =>
    inputBusy(state, input) ||
    state.recordingInputLocks.any((channel) {
      final track = state.tracks.where((t) => t.channel == channel);
      return track.any(
        (t) => t.lanes.any((lane) => lane.inputChannel == input),
      );
    });

/// Whether [input]'s 48 V switch is frozen: a recording holds any input the
/// switch powers, since a shared switch changes them all.
bool phantomLocked(LooperState state, int input, InterfaceInputs interface) {
  final phantom = interface.phantomFor(input);
  final first = phantom?.firstInput ?? input;
  final last = phantom?.lastInput ?? input;
  for (var jack = first; jack <= last; jack++) {
    if (inputLocked(state, jack)) return true;
  }
  return false;
}

/// The input jacks the open device has, or none with no device open.
int inputCountOf(LooperState state) =>
    state.status.isConnected && state.status.devicePresent
    ? state.status.inputChannels
    : 0;

/// What the list draws, read in one `select` so a meter tick does not
/// rebuild it unless a value it draws moved.
typedef _ListValues = ({
  int count,
  InputSetup setup,
  int clipMask,
  int lockMask,
  String device,
  int mixGeneration,
});

class _InputList extends StatelessWidget {
  const new({required this.onOpen});

  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final interface = context.watch<InterfaceInputsCubit>().state.inputs;
    final values = context.select<LooperBloc, _ListValues>((bloc) {
      final state = bloc.state;
      final count = inputCountOf(state);
      var locks = 0;
      for (var input = 0; input < count && input < 63; input++) {
        if (phantomLocked(state, input, interface)) locks |= 1 << input;
      }
      return (
        count: count,
        setup: state.inputSetup,
        clipMask: state.status.inputClipMask,
        lockMask: locks,
        device: state.status.deviceName,
        mixGeneration: state.mixGeneration,
      );
    });
    final names = inputNamesOf(context);
    if (values.count == 0) {
      return Align(
        alignment: Alignment.topCenter,
        child: SetupBlock(
          title: l10n.routingTabInputSetup,
          help: l10n.routingNoPortsYet,
        ),
      );
    }
    return SingleChildScrollView(
      child: SetupBlock(
        key: const Key('input_list'),
        title: l10n.setupInputsHead(values.device, values.count),
        help: l10n.setupInputsHelp,
        gap: 4,
        children: [
          Column(
            children: [
              for (var input = 0; input < values.count; input++)
                _InputRow(
                  key: Key('input_row_$input'),
                  input: input,
                  name: l10n.inputName(names, input),
                  pair: values.setup.pairOf(input),
                  clipping: (values.clipMask & (1 << input)) != 0,
                  phantom: interface.phantomFor(input),
                  phantomSwitch: interface.inputAt(input).phantomSwitch,
                  locked: (values.lockMask & (1 << input)) != 0,
                  last: input == values.count - 1,
                  canChange: () {
                    final current = context.read<LooperBloc>().state;
                    return current.status.isConnected &&
                        current.status.devicePresent &&
                        current.status.deviceName == values.device &&
                        current.mixGeneration == values.mixGeneration &&
                        !phantomLocked(
                          current,
                          input,
                          context.read<InterfaceInputsCubit>().state.inputs,
                        );
                  },
                  onOpen: () => onOpen(input),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One input: In N, its name, its live level, 48 V, its pair and the
/// chevron, 96 high with a rule under it.
class _InputRow extends StatelessWidget {
  const new({
    required this.input,
    required this.name,
    required this.pair,
    required this.clipping,
    required this.phantom,
    required this.phantomSwitch,
    required this.locked,
    required this.last,
    required this.canChange,
    required this.onOpen,
    super.key,
  });

  final int input;
  final String name;

  /// The pair's lower input when this input is half of a stereo pair.
  final int? pair;
  final bool clipping;
  final PhantomSwitch? phantom;
  final int? phantomSwitch;
  final bool locked;
  final bool last;
  final bool Function() canChange;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final pair = this.pair;
    final phantom = this.phantom;
    final phantomSwitch = this.phantomSwitch;
    return Semantics(
      button: true,
      label: '${l10n.setupInputsIn(input + 1)}, $name',
      child: SetupFocusable(
        ringGap: SetupFocusable.rowGap,
        onActivate: onOpen,
        child: Container(
          height: last ? 96 : 98,
          decoration: last
              ? null
              : BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: context.setupPalette.rule,
                      width: 2,
                    ),
                  ),
                ),
          padding: EdgeInsets.only(bottom: last ? 0 : 2),
          child: Row(
            children: [
              SizedBox(
                width: 90,
                child: Text(
                  l10n.setupInputsIn(input + 1),
                  style: TextStyle(
                    fontSize: 22,
                    color: context.setupPalette.muted,
                    height: 1.2,
                  ),
                ),
              ),
              const SizedBox(width: 20),
              SizedBox(
                width: 260,
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    color: context.setupPalette.ink,
                    height: 1.2,
                  ),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: LiveInputMeter(
                  key: Key('input_meter_$input'),
                  input: input,
                  clipping: clipping,
                ),
              ),
              const SizedBox(width: 20),
              SizedBox(
                width: 160,
                child: phantom == null || phantomSwitch == null
                    ? null
                    : Row(
                        children: [
                          SetupSwitch(
                            key: Key('input_phantom_$input'),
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
                          const SizedBox(width: 12),
                          Flexible(
                            child: Text(
                              l10n.routingInterfacePhantom,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.clip,
                              style: TextStyle(
                                fontSize: 20,
                                color: context.setupPalette.muted,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              const SizedBox(width: 20),
              SizedBox(
                width: 150,
                child: pair == null
                    ? null
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: SetupChip(
                          label: l10n.setupInputsStereo(pair + 1, pair + 2),
                        ),
                      ),
              ),
              const SizedBox(width: 20),
              SizedBox(
                width: 40,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SetupGlyphIcon(
                    SetupGlyph.chevron,
                    size: 26,
                    stroke: 2.6,
                    color: context.setupPalette.dim,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
