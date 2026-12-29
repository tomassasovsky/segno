import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import '../helpers/pedal_lights.dart';
import '../instruments/helpers/instruments_control.dart';
import '../instruments/helpers/instruments_rig.dart';

/// What a press or a hold is assigned to, and what its light would show alone:
/// whether it is on, or null with nothing to switch.
enum _Drives {
  on(reads: true),
  off(reads: false),
  nothing,
  empty,
  removed;

  new({this.reads});

  final bool? reads;
}

/// A pedal lights for the first of its Press and Hold with something to
/// switch: full when that is on, dim when it is off, dark with neither. In
/// Custom a Press that acts once is full whatever the Hold is.
void main() {
  late InstrumentsRig rig;
  late InstrumentsControl control;

  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 10));

  Future<void> tick() async {
    rig.looperTicks.add(null);
    await pump();
  }

  le.TrackSnapshot track({
    bool muted = false,
    le.TrackState state = le.TrackState.playing,
  }) => le.TrackSnapshot(
    state: state,
    volume: 1,
    muted: muted,
    lengthFrames: 48000,
    undoDepth: 0,
    rms: 0,
    peak: 0,
  );

  Future<void> tracks(List<le.TrackSnapshot> tracks) async {
    rig.looperEngine.nextSnapshot = rig.looperEngine.nextSnapshot.copyWith(
      isRunning: true,
      devicePresent: true,
      inputChannels: 6,
      tracks: [
        ...tracks,
        for (var i = tracks.length; i < 8; i++) const le.TrackSnapshot.empty(),
      ],
    );
    await tick();
  }

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    control = InstrumentsControl(rig);
    await control.load();
    await tracks(const []);
  });

  tearDown(() async {
    await control.close();
    await rig.dispose();
  });

  void expectLight(PedalButton button, bool? on, String reason) {
    final frame = control.link.lastFrame!;
    expect(frame.isOn(button), on ?? false, reason: '$reason: on');
    expect(frame.isDim(button), on == false, reason: '$reason: dim');
  }

  /// Every Press by every Hold on [buttons], assigned by [assign].
  Future<void> table(
    String mode,
    List<PedalButton> buttons,
    Future<void> Function(PedalButton button, _Drives press, _Drives hold)
    assign, {
    bool Function(PedalButton button, _Drives press)? canHold,
    bool? once,
  }) async {
    for (final button in buttons) {
      for (final press in _Drives.values) {
        final both = canHold?.call(button, press) ?? true;
        for (final hold in both ? _Drives.values : [_Drives.nothing]) {
          await assign(button, press, hold);
          await pump();
          expectLight(
            button,
            press == _Drives.nothing && once != null
                ? once
                : press.reads ?? hold.reads,
            '$mode ${button.name}, Press ${press.name}, Hold ${hold.name}',
          );
        }
      }
    }
  }

  test('in FX mode', () async {
    for (final input in [0, 1]) {
      rig.looper.setMonitorEffects(
        input: input,
        effects: [
          BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive-$input'),
        ],
      );
    }
    await rig.looper.settleFxRecipes();
    rig.looper.setMonitorChainEnabled(input: 1, enabled: false);
    control.cubit.setMode(InteractionMode.fx);

    FxAddress input(int index) => FxAddress(stage: FxStage.input, index: index);
    // Only a track pedal has a Hold in FX, and not beside a Press that is on
    // while held.
    bool canHold(PedalButton button, _Drives press) =>
        button != PedalButton.clear && press != _Drives.nothing;
    Future<void> fx(String view, FxAddress empty) => table(
      view,
      [PedalButton.track3, PedalButton.clear],
      (button, press, hold) {
        // One that turns on only while held has nothing to do over effects
        // that are on already.
        String target(_Drives drives) => FxChainTarget(switch (drives) {
          _Drives.on || _Drives.nothing => input(0),
          _Drives.off => input(1),
          _Drives.empty => empty,
          _Drives.removed => const FxAddress(stage: FxStage.output, index: 9),
        }).canonicalString();
        BindingBehavior behavior(_Drives drives) => drives == _Drives.nothing
            ? BindingBehavior.momentary
            : BindingBehavior.toggle;
        return control.cubit.setGlobalBindings(
          PedalBindingSet([
            PedalBinding(
              key: PedalBindingKey(
                button: button,
                bank: button == PedalButton.clear ? null : 0,
              ),
              target: target(press),
              behavior: behavior(press),
              holdTarget: canHold(button, press) ? target(hold) : null,
              holdBehavior: canHold(button, press)
                  ? behavior(hold)
                  : BindingBehavior.toggle,
            ),
          ]),
        );
      },
      canHold: canHold,
    );

    await fx('Tracks', const FxAddress(stage: FxStage.track, index: 2));
    control.cubit.switchFootFxDomain();
    expect(control.cubit.state.footFx.domain, FootMixerDomain.inputs);
    await fx('Inputs', input(2));
  });

  test(
    'in FX mode an effect that is on in a chain that is off is off',
    () async {
      rig.looper
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive'),
          ],
        )
        ..setMonitorChainEnabled(input: 0, enabled: false);
      control.cubit.setMode(InteractionMode.fx);
      await control.cubit.setGlobalBindings(
        PedalBindingSet([
          PedalBinding(
            key: const PedalBindingKey(button: PedalButton.clear),
            target: const FxSlotTarget(
              address: FxAddress(stage: FxStage.input),
              slotId: 'drive',
            ).canonicalString(),
          ),
        ]),
      );
      await pump();
      expectLight(PedalButton.clear, false, 'an effect');
    },
  );

  test('in Custom mode', () async {
    await tracks([track(muted: true), track()]);
    control.cubit.setMode(InteractionMode.custom);
    ControlAction mute(int track) => TrackOperationAction(
      operation: TrackOperation.mute,
      scope: FixedTrackScope(track),
    );
    ControlAction action(_Drives drives) => switch (drives) {
      _Drives.on => mute(0),
      _Drives.off => mute(1),
      _Drives.nothing => const CommandAction(ControlCommand.stop),
      _Drives.empty => mute(2),
      _Drives.removed => const InstrumentSustainAction(
        instrument: 'gone',
        hold: InstrumentHold.latch,
      ),
    };
    await table(
      'Custom',
      [PedalButton.track3, PedalButton.clear],
      (button, press, hold) => control.cubit.setPedalSetup(
        const PedalSetup().withCustom(
          button,
          bank: 0,
          pair: ControlGesturePair(press: action(press), hold: action(hold)),
        ),
      ),
      once: true,
    );
  });

  test("a Custom pedal has nothing to switch during its track's first take, "
      'and leaves the light to its Hold', () async {
    await tracks([track(state: le.TrackState.recording), track(muted: true)]);
    control.cubit.setMode(InteractionMode.custom);
    for (final operation in [
      TrackOperation.mute,
      TrackOperation.solo,
      TrackOperation.fade,
      TrackOperation.reverse,
    ]) {
      for (final (hold, on) in [
        (null, null),
        (
          const TrackOperationAction(
            operation: TrackOperation.mute,
            scope: FixedTrackScope(1),
          ),
          true,
        ),
      ]) {
        await control.cubit.setPedalSetup(
          const PedalSetup().withCustom(
            PedalButton.clear,
            bank: 0,
            pair: ControlGesturePair(
              press: TrackOperationAction(
                operation: operation,
                scope: const FixedTrackScope(0),
              ),
              hold: hold,
            ),
          ),
        );
        await pump();
        expectLight(PedalButton.clear, on, '${operation.name}, hold $hold');
      }
    }
  });
}
