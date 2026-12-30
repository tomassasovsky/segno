import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart'
    show LatencyState, kMaxClickGain;
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/view/apply_audio_sheet.dart';
import 'package:segno/audio_setup/view/audio_device_scan_scope.dart';
import 'package:segno/audio_setup/view/audio_interface_page.dart';
import 'package:segno/audio_setup/view/audio_interfaces.dart';
import 'package:segno/audio_setup/view/console/cable_test_dialog.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > Inputs and outputs, the SetupIO board: the audio interface, its
/// sample rate and buffer, the measured delay through the console, the
/// click's level, the longest loop, and the ways into Input setup, Routing
/// and Output setup.
///
/// Every audio setting is drafted (`AudioDraft`): a choice changes only the
/// page, and Apply in the band opens the device once with all of it, through
/// the guarded apply. Leaving the page drops the draft and cancels a cable
/// test in flight. What an apply turned out to be is said beside the setting
/// it is about (the AudioRefused board), not in a banner.
class DevicePage extends StatefulWidget {
  /// Creates a [DevicePage].
  const new({super.key});

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  late final AudioSetupCubit _cubit;

  /// The Buffer size choice, which takes the encoder when the interface
  /// opens at another buffer, so the ring is on it with the line that says
  /// so.
  final FocusNode _buffer = FocusNode(
    debugLabel: 'DeviceBuffer',
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    _cubit = context.read<AudioSetupCubit>();
  }

  @override
  void dispose() {
    // A draft is the page's: leaving it means not applying it. A pulse must
    // not keep playing behind a page that is gone.
    _cubit
      ..cancelMeasure()
      ..discardDraft();
    _buffer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final draft = context.select<AudioSetupCubit, bool>(
      (cubit) => cubit.state.draft != null,
    );
    return MultiBlocListener(
      listeners: [
        BlocListener<AudioSetupCubit, AudioSetupState>(
          listenWhen: (previous, current) =>
              previous.applyPhase != current.applyPhase &&
              current.applyPhase == ApplyPhase.confirming,
          listener: (context, _) => unawaited(_confirmApply(context)),
        ),
        BlocListener<AudioSetupCubit, AudioSetupState>(
          listenWhen: (previous, current) =>
              previous.measurePhase != current.measurePhase &&
              current.measurePhase == MeasurePhase.cable,
          listener: (context, _) => unawaited(showCableTestDialog(context)),
        ),
        BlocListener<AudioSetupCubit, AudioSetupState>(
          listenWhen: (previous, current) =>
              _bufferRefused(current) && !_bufferRefused(previous),
          listener: (_, _) => _buffer.requestFocus(),
        ),
      ],
      child: LeaveGuard(
        changed: draft,
        applies: true,
        // The page stays: it shows what became of the change.
        onSave: _cubit.applyDraft,
        child: AudioDeviceScanScope(
          child: SetupFrame(
            key: const Key('device_page'),
            title: l10n.setupIoTitle,
            trailing: AnimatedSwitcher(
              duration: SetupMorphButton.duration,
              reverseDuration: const Duration(milliseconds: 120),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeOut,
              transitionBuilder: (child, animation) =>
                  MediaQuery.disableAnimationsOf(context)
                  ? FadeTransition(opacity: animation, child: child)
                  : FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween(
                          begin: const Offset(0.04, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
              child: draft
                  ? const _ApplyBar(key: Key('device_apply_row'))
                  : const SizedBox.shrink(),
            ),
            // Scrolls only on a screen shorter than the console's. A window
            // narrower than the console's draws the console's grid scaled
            // down.
            body: LayoutBuilder(
              builder: (context, constraints) =>
                  constraints.maxWidth >= _bodyWidth
                  ? SingleChildScrollView(child: _Workspace(buffer: _buffer))
                  : SingleChildScrollView(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.topCenter,
                        child: SizedBox(
                          width: _bodyWidth,
                          child: _Workspace(buffer: _buffer),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  /// The body's width on the console: 1920 less the inset.
  static const double _bodyWidth = 1920 - 2 * 24;

  /// Whether the device opened at a buffer other than the one asked for.
  static bool _bufferRefused(AudioSetupState state) =>
      state.phase != ConfigPhase.settled &&
      state.requestedBuffer != state.actualBuffer;

  /// "Apply audio settings?" (AudioApply), asked when the apply would stop
  /// the music. Focus starts on the dismissive answer.
  Future<void> _confirmApply(BuildContext context) async {
    final confirmed = await showApplyAudioSheet(
      context,
      changes: audioSettingChanges(context.l10n, _cubit.state),
    );
    if (confirmed) {
      _cubit.confirmApply();
    } else {
      _cubit.cancelApply();
    }
  }
}

/// The board's grid: the interface across the top, then two columns whose
/// neighbouring blocks share their top and bottom edges.
class _Workspace extends StatelessWidget {
  const new({required this.buffer});

  final FocusNode buffer;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _InterfaceBlock(),
      const SizedBox(height: 12),
      const _Pair(left: _RateBlock(), right: _DelayBlock()),
      const SizedBox(height: 12),
      _Pair(
        left: _BufferBlock(focus: buffer),
        right: const _ClickBlock(),
      ),
      const SizedBox(height: 12),
      const _Pair(left: _LongestLoopBlock(), right: _SignalBlock()),
    ],
  );
}

/// Two blocks side by side, as tall as the taller.
class _Pair extends StatelessWidget {
  const new({required this.left, required this.right});

  final Widget left;
  final Widget right;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: left),
        const SizedBox(width: 12),
        Expanded(child: right),
      ],
    ),
  );
}

/// The interface: its picture, name and channel counts, whether it is there,
/// and Change interface. A device that could not be opened, an apply the
/// interface turned down, or a USB port it should not use, is said under the
/// title.
class _InterfaceBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<AudioSetupCubit>().state;
    final shown = state.shown;
    final devices = audioInterfacesOf(
      l10n,
      state,
      playbackId: shown.playbackDeviceId,
      captureId: shown.captureDeviceId,
    );
    final current = pinnedAudioInterface(
      devices,
      playbackId: shown.playbackDeviceId,
      captureId: shown.captureDeviceId,
    );
    final status = state.engineStatus;
    // The status speaks for the interface the block names: the running one,
    // or a drafted one, which is there when the host lists it.
    final drafted =
        shown.playbackDeviceId != state.playbackDeviceId ||
        shown.captureDeviceId != state.captureDeviceId;
    final present = drafted
        ? current != null && !current.absent
        : status.isConnected && status.devicePresent;
    final draftedId = shown.playbackDeviceId.isNotEmpty
        ? shown.playbackDeviceId
        : shown.captureDeviceId;
    final name =
        current?.name ??
        (drafted && draftedId.isNotEmpty
            ? draftedId
            : status.deviceName.isNotEmpty
            ? status.deviceName
            : l10n.systemDefault);
    final inputs = current?.inputChannels ?? status.inputChannels;
    final outputs = current?.outputChannels ?? status.outputChannels;
    final outcome =
        _outcome(context.setupPalette, l10n, state) ??
        (drafted || state.sharedPortDevice.isEmpty
            ? null
            : (
                text: l10n.sharedPortTitle(state.sharedPortDevice),
                color: context.setupPalette.amber,
              ));
    return SetupBlock(
      title: l10n.setupIoInterface,
      help: outcome?.text,
      helpColor: outcome?.color ?? context.setupPalette.muted,
      children: [
        Row(
          children: [
            CustomPaint(
              size: const Size(150, 64),
              painter: _InterfaceArt(
                lit: present,
                setupPalette: context.setupPalette,
              ),
            ),
            const SizedBox(width: 22),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    key: const Key('device_name'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      color: context.setupPalette.ink,
                      height: 1.2,
                    ),
                  ),
                  if (inputs > 0 && outputs > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      l10n.setupIoChannels(inputs, outputs),
                      style: TextStyle(
                        fontSize: 20,
                        color: context.setupPalette.muted,
                        height: 1.2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 22),
            SetupStatus(
              key: const Key('device_status'),
              label: present ? l10n.deviceConnected : l10n.deviceDisconnected,
              ok: present,
            ),
            const SizedBox(width: 22),
            SetupButton(
              key: const Key('device_change_interface'),
              label: l10n.deviceChangeInterface,
              onTap: () => unawaited(_chooseInterface(context)),
            ),
          ],
        ),
      ],
    );
  }

  /// What the last request did to the interface as a whole: an interface
  /// that would not open, settings it turned down, or an apply that waited
  /// on something else. A rate or buffer of its own is said in its block.
  static ({String text, Color color})? _outcome(
    SetupPalette setupPalette,
    AppLocalizations l10n,
    AudioSetupState state,
  ) {
    final refusal = state.refusal;
    if (refusal != null &&
        refusal.overBudgetRate == null &&
        refusal.overBudgetBuffer == null) {
      final device = refusal.refusedDevice;
      return (
        // The device stays as it was: a press that did nothing.
        text: device != null
            ? l10n.audioDeviceRefused(device)
            : refusal.settingsRefused
            ? l10n.audioSettingsRefused
            : l10n.operationBusy(refusal.busyKind ?? 'other'),
        color: setupPalette.amber,
      );
    }
    if (state.error case AudioSetupError.openDeviceFailed) {
      return (
        text: l10n.failedToOpenDevice(state.errorDetail ?? ''),
        color: setupPalette.red,
      );
    }
    if (state.phase != ConfigPhase.settled &&
        state.requestedRate == state.actualRate &&
        state.requestedBuffer == state.actualBuffer) {
      return (
        text: l10n.audioRefusedConfig(
          l10n.audioRateBufferValue(
            l10n.sampleRateKhzLabel(state.requestedRate),
            state.requestedBuffer,
          ),
          l10n.audioRateBufferValue(
            l10n.sampleRateKhzLabel(state.actualRate),
            state.actualBuffer,
          ),
        ),
        color: setupPalette.amber,
      );
    }
    return null;
  }

  /// The Audio interface page: a choice is drafted, not applied.
  Future<void> _chooseInterface(BuildContext context) async {
    final cubit = context.read<AudioSetupCubit>();
    final chosen = await chooseAudioInterface(context);
    if (chosen == null) return;
    cubit.editDevice(
      playbackDeviceId: chosen.playbackId,
      captureDeviceId: chosen.captureId,
    );
  }
}

/// The board's interface picture: a box with two jacks and a level of four
/// bars, three of them green while the interface is there.
class _InterfaceArt extends CustomPainter {
  const new({required this.lit, required this.setupPalette});

  final SetupPalette setupPalette;

  final bool lit;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = setupPalette.trackFill;
    final box = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2, 2, 146, 60),
      const Radius.circular(8),
    );
    canvas
      ..drawRRect(box, Paint()..color = setupPalette.track)
      ..drawRRect(box, edge);
    final jack = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = setupPalette.knobOff;
    canvas
      ..drawCircle(const Offset(28, 32), 13, jack)
      ..drawCircle(const Offset(62, 32), 13, jack);
    const bars = [(22.0, 14.0), (14.0, 22.0), (8.0, 28.0), (2.0, 34.0)];
    for (final (i, (top, height)) in bars.indexed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(88 + 10.0 * i, 14 + top, 6, height),
          const Radius.circular(2),
        ),
        Paint()
          ..color = lit && i < 3 ? setupPalette.green : setupPalette.trackFill,
      );
    }
  }

  @override
  bool shouldRepaint(_InterfaceArt oldDelegate) =>
      oldDelegate.lit != lit || oldDelegate.setupPalette != setupPalette;
}

/// Sample rate: three choices, locked while a track holds material.
class _RateBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<AudioSetupCubit>();
    final state = context.watch<AudioSetupCubit>().state;
    final locked = state.hasContent;
    final overBudget = state.refusal?.overBudgetRate;
    final refused =
        state.phase != ConfigPhase.settled &&
        state.requestedRate != state.actualRate;
    final (help, color) = overBudget != null
        ? (
            l10n.audioEffectsOverBudgetRate(
              l10n.sampleRateKhzLabel(overBudget),
            ),
            context.setupPalette.amber,
          )
        : refused
        ? (
            l10n.setupIoRefusedRate(
              state.engineStatus.deviceName,
              l10n.sampleRateKhzLabel(state.requestedRate),
              l10n.sampleRateKhzLabel(state.actualRate),
            ),
            context.setupPalette.amber,
          )
        : locked
        ? (l10n.audioRateLocked, context.setupPalette.muted)
        : (l10n.setupIoRateHelp, context.setupPalette.muted);
    return SetupBlock(
      title: l10n.deviceSampleRate,
      explain: l10n.explainSampleRate,
      help: help,
      helpColor: color,
      children: [
        Expanded(
          // The block's gap, which an Expanded child does not get.
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: SetupChoice<int>(
              values: AudioSetupState.sampleRates,
              selected: state.shown.sampleRate,
              label: l10n.sampleRateKhzLabel,
              keyOf: (rate) => Key('device_rate_$rate'),
              onChanged: locked ? null : cubit.editRate,
            ),
          ),
        ),
      ],
    );
  }
}

/// The round trip: the measured figure, Measure, and what it does to new
/// recordings, with the dropouts since the engine started.
class _DelayBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<AudioSetupCubit>();
    final state = context.watch<AudioSetupCubit>().state;
    final status = state.engineStatus;
    final present = status.isConnected && status.devicePresent;
    final running = state.measurePhase == MeasurePhase.running;
    final measuring =
        running || state.loopbackMeasure == LoopbackMeasure.measuring;
    final measured =
        status.latencyState == LatencyState.done &&
        status.recordOffsetFrames > 0;
    final canMeasure =
        present && !status.starting && state.draft == null && !measuring;
    final stops = canMeasure && state.hasLoopback && state.playbackRunning;
    final note = !present
        ? l10n.audioMeasureUnavailable
        : status.starting
        ? l10n.audioStartingBanner
        : state.draft != null
        ? l10n.deviceApplyBeforeMeasuring
        : stops
        ? l10n.deviceMeasureStops
        : measured
        ? l10n.setupIoDelayNote
        : state.loopbackMeasure == LoopbackMeasure.failed
        ? l10n.deviceLoopbackFailed
        : l10n.deviceMeasureNote;
    return SetupBlock(
      title: l10n.setupIoDelay,
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 64,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: _DelayFigure(
                    key: const Key('device_latency_value'),
                    measuring: measuring,
                    milliseconds: measured ? status.measuredLatencyMs : null,
                  ),
                ),
              ),
            ),
            if (state.hasLoopback) ...[
              const SizedBox(width: 20),
              SetupButton(
                key: const Key('audio_measure_cable'),
                label: l10n.deviceMeasureCable,
                onTap: canMeasure ? cubit.openCableTest : null,
              ),
            ],
            const SizedBox(width: 20),
            SetupMorphButton(
              key: const Key('audio_measure'),
              anchor: SetupMorphAnchor.end,
              label: running
                  ? l10n.cancel
                  : measuring
                  ? l10n.measuringEllipsis
                  : measured
                  ? l10n.setupIoMeasureAgain
                  : l10n.audioMeasure,
              onTap: running
                  ? cubit.cancelMeasure
                  : canMeasure
                  ? cubit.measure
                  : null,
            ),
          ],
        ),
        Text(
          '$note ${l10n.setupIoDropouts(status.xrunCount)}',
          key: const Key('device_latency_note'),
          style: SetupText.help(context),
        ),
      ],
    );
  }
}

/// The measured round trip, 64 px over its unit, or what stands in for it.
class _DelayFigure extends StatelessWidget {
  const new({required this.measuring, required this.milliseconds, super.key});

  final bool measuring;
  final double? milliseconds;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final milliseconds = this.milliseconds;
    if (measuring || milliseconds == null) {
      return Text(
        measuring ? l10n.measuringEllipsis : l10n.notMeasured,
        style: TextStyle(
          fontSize: 30,
          fontWeight: FontWeight.w700,
          color: context.setupPalette.ink,
          height: 1.2,
        ),
      );
    }
    // One paragraph, so the unit sits on the figure's baseline; a
    // baseline row cannot tell the pair around it its height.
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: milliseconds.toStringAsFixed(1),
            style: TextStyle(
              fontSize: 64,
              fontWeight: FontWeight.w700,
              color: context.setupPalette.ink,
              height: 1,
            ),
          ),
          const WidgetSpan(child: SizedBox(width: 8)),
          TextSpan(
            text: l10n.setupIoDelayUnit,
            style: TextStyle(
              fontSize: 22,
              color: context.setupPalette.muted,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Buffer size: five choices, each with the block length it makes at the
/// shown rate. An interface that opened at another buffer says so here.
class _BufferBlock extends StatelessWidget {
  const new({required this.focus});

  /// Takes the encoder when the interface opens at another buffer.
  final FocusNode focus;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<AudioSetupCubit>();
    final state = context.watch<AudioSetupCubit>().state;
    final shown = state.shown;
    final overBudget = state.refusal?.overBudgetBuffer;
    final refused =
        state.phase != ConfigPhase.settled &&
        state.requestedBuffer != state.actualBuffer;
    final (help, color) = overBudget != null
        ? (
            l10n.audioEffectsOverBudgetBuffer(overBudget),
            context.setupPalette.amber,
          )
        : refused
        ? (
            l10n.setupIoRefusedBuffer(
              state.engineStatus.deviceName,
              state.requestedBuffer,
              state.actualBuffer,
            ),
            context.setupPalette.amber,
          )
        : (l10n.setupIoBufferHelp, context.setupPalette.muted);
    return SetupBlock(
      title: l10n.deviceBufferSize,
      help: help,
      helpColor: color,
      children: [
        Expanded(
          // The block's gap, which an Expanded child does not get.
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Focus(
              focusNode: focus,
              child: FocusRing(
                radius: 14,
                child: SetupChoice<int>(
                  values: AudioSetupState.bufferSizes,
                  selected: shown.bufferFrames,
                  label: (frames) => '$frames',
                  sub: (frames) => shown.sampleRate <= 0
                      ? null
                      : l10n.setupIoBufferMs(
                          (frames * 1000 / shown.sampleRate).toStringAsFixed(1),
                        ),
                  keyOf: (frames) => Key('device_buffer_$frames'),
                  onChanged: cubit.editBuffer,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// How loud the click is. The bar's travel maps onto the engine's whole
/// range, up to [kMaxClickGain]; the readout is percent of unity.
class _ClickBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.watch<TempoCubit>();
    final volume = cubit.state.clickVolume.clamp(0.0, kMaxClickGain);
    return SetupBlock(
      title: l10n.setupIoClickLevel,
      children: [
        // As tall as its track: the pair around it asks for its height,
        // which a slider's own layout cannot answer.
        SizedBox(
          height: 56,
          child: SetupSlider(
            key: const Key('audio_click_volume'),
            value: volume / kMaxClickGain,
            label: l10n.loopClickVolumeReadout((volume * 100).round()),
            semanticLabel: l10n.clickVolumeLabel,
            onChanged: (value) =>
                unawaited(cubit.setClickVolume(value * kMaxClickGain)),
            onDoubleTap: () => unawaited(cubit.setClickVolume(1)),
          ),
        ),
      ],
    );
  }
}

/// How long one track's loop may grow: memory the engine reserves per track
/// when the device opens, so it is drafted and applied with the rest. Locked
/// while a track holds material.
class _LongestLoopBlock extends StatelessWidget {
  const new();

  /// The caps offered. The stored default (0) is the engine's one minute.
  static const List<int> _caps = [1, 2, 5, 10];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<AudioSetupCubit>();
    final state = context.watch<AudioSetupCubit>().state;
    final cap = state.shown.maxLoopMinutes;
    final locked = state.hasContent;
    return SetupBlock(
      title: l10n.setupIoLongestLoop,
      help: locked ? l10n.audioMaxLoopLocked : l10n.setupIoLongestLoopHelp,
      children: [
        SetupChoice<int>(
          values: _caps,
          selected: cap <= 0 ? 1 : cap,
          label: l10n.maxLoopMinutes,
          keyOf: (minutes) => Key('audio_max_loop_$minutes'),
          // One minute is the default the running device may already hold
          // as 0: choosing it then is no change.
          onChanged: locked
              ? null
              : (minutes) => cubit.editMaxLoop(
                  minutes == 1 && state.maxLoopMinutes <= 0 ? 0 : minutes,
                ),
        ),
      ],
    );
  }
}

/// The ways into Input setup, Routing and Output setup. With every output
/// turned off it says so here, in red: nothing will be heard.
class _SignalBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Read from the looper's own gate over the outputs the rig HAS: the raw
    // mask is default-on across all 32 bits.
    final silent = context.select<LooperBloc, bool>((bloc) {
      final looper = bloc.state;
      final outputs = looper.status.outputChannels;
      return outputs > 0 &&
          List.generate(outputs, looper.isOutputEnabled).every((on) => !on);
    });
    // Sound needs the factory effects; pressing its row reads them again.
    final effectsFailed = context.select<FxCatalogueCubit, bool>(
      (cubit) => cubit.state.status == FxCatalogueStatus.failed,
    );
    return SetupBlock(
      title: l10n.setupIoSignal,
      help: silent ? l10n.audioNoOutputsBanner : null,
      helpColor: context.setupPalette.red,
      gap: 0,
      children: [
        SetupLinkRow(
          key: const Key('io_input_setup'),
          label: l10n.routingTabInputSetup,
          sub: l10n.setupIoInputSetupSub,
          onTap: () => unawaited(openInputSetup()),
        ),
        SetupLinkRow(
          key: const Key('audio_routing_row'),
          label: l10n.setupIoRouting,
          sub: effectsFailed
              ? l10n.fxCatalogueFailedRow
              : l10n.setupIoRoutingSub,
          onTap: () => unawaited(openSound()),
        ),
        SetupLinkRow(
          key: const Key('io_output_setup'),
          label: l10n.routingTabOutputSetup,
          sub: l10n.setupIoOutputSetupSub,
          last: true,
          onTap: () => unawaited(openOutputSetup()),
        ),
      ],
    );
  }
}

/// In the band while a draft differs from what runs: the changes apply
/// together, or are dropped.
class _ApplyBar extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<AudioSetupCubit>();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            l10n.setupIoApplyNote,
            maxLines: 2,
            style: SetupText.help(context)
                .copyWith(color: context.setupPalette.amber),
          ),
        ),
        const SizedBox(width: 20),
        SetupButton(
          key: const Key('device_apply_cancel'),
          label: l10n.cancel,
          onTap: cubit.discardDraft,
        ),
        const SizedBox(width: 14),
        SetupButton(
          key: const Key('device_apply'),
          label: l10n.deviceApply,
          primary: true,
          onTap: cubit.applyDraft,
        ),
      ],
    );
  }
}
