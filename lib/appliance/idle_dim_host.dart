import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/appliance/cubit/idle_dim_hardware_cubit.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/looper/bloc/looper_bloc.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno_engine/segno_engine.dart' show BackingTransport;

/// Whether the music keeps both panels awake: a track playing or recording,
/// a count-in, the backing track playing, or a performance recording
/// running.
///
/// Not `TransportState.deviceRunning`: that is the audio device being open,
/// which on the appliance is always, so it held the panels awake forever
/// (#1354).
bool idleKeepsAwake(
  LooperState looper,
  PerformanceRecorderState performance,
  BackingCubitState backing,
) =>
    looper.transport.countingIn ||
    looper.isPlaying ||
    backing.backing.player.transport == BackingTransport.playing ||
    performance is PerformanceRecorderArmed;

/// [idleKeepsAwake] for the app-wide owners above [context].
bool musicKeepsAwake(BuildContext context) => idleKeepsAwake(
  context.read<LooperBloc>().state,
  context.read<PerformanceRecorderCubit>().state,
  context.read<BackingCubit>().state,
);

/// Feeds the [IdleDimCubit] and carries its dim to the panels and the
/// console's LEDs.
///
/// Activity comes from every way a player acts on the console: touch and
/// keys (here), the encoder and the pedals (the console board's events) and
/// MIDI input. The music's state comes from the looper and the performance
/// recorder. The dim goes to [DisplayBrightnessCubit], which owns what each
/// panel shows, and to the console's ring and pills.
class IdleDimHost extends StatelessWidget {
  /// Creates an [IdleDimHost] around [child].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => IdleDimHardwareCubit(
      pedal: context.read<PedalRepository>(),
      midi: context.read<MidiDeviceRepository>(),
    ),
    child: _IdleDimHost(child: child),
  );
}

class _IdleDimHost extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_IdleDimHost> createState() => _IdleDimHostState();
}

class _IdleDimHostState extends State<_IdleDimHost> {
  StreamSubscription<void>? _activity;

  @override
  void initState() {
    super.initState();
    _activity = context.read<IdleDimHardwareCubit>().activities.listen(
      (_) => _wake(),
    );
    HardwareKeyboard.instance.addHandler(_onKey);
    _syncBusy();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    unawaited(_activity?.cancel());
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent) _wake();
    return false;
  }

  void _wake() {
    if (mounted) context.read<IdleDimCubit>().activity();
  }

  void _syncBusy() =>
      context.read<IdleDimCubit>().setBusy(busy: musicKeepsAwake(context));

  @override
  Widget build(BuildContext context) => MultiBlocListener(
    listeners: [
      BlocListener<LooperBloc, LooperState>(listener: (_, _) => _syncBusy()),
      BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
        listener: (_, _) => _syncBusy(),
      ),
      BlocListener<BackingCubit, BackingCubitState>(
        listenWhen: (previous, current) =>
            previous.backing.player.transport !=
            current.backing.player.transport,
        listener: (_, _) => _syncBusy(),
      ),
      BlocListener<IdleDimCubit, IdleDimState>(
        listenWhen: (previous, current) => previous.dimmed != current.dimmed,
        listener: (context, idle) {
          context.read<DisplayBrightnessCubit>().setDimmed(dimmed: idle.dimmed);
          // The console's ring and pills dim with the screens (#1349).
          context.read<IdleDimHardwareCubit>().setDimmed(dimmed: idle.dimmed);
        },
      ),
    ],
    child: IdleDimBarrier(child: widget.child),
  );
}

/// Reports every touch on [child] as activity, and while the panels are
/// dimmed lays a barrier over it: the touch that wakes the console lands on
/// the barrier, so it never presses the control under the finger.
class IdleDimBarrier extends StatelessWidget {
  /// Creates an [IdleDimBarrier] around [child].
  const new({required this.child, super.key});

  /// What the barrier covers.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dimmed = context.select<IdleDimCubit, bool>(
      (cubit) => cubit.state.dimmed,
    );
    void wake(PointerDownEvent _) => context.read<IdleDimCubit>().activity();
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: wake,
          child: child,
        ),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !dimmed,
            child: ExcludeSemantics(
              child: Listener(
                key: const Key('idle_dim_wake'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: wake,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
