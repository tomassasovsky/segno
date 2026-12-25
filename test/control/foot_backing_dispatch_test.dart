import 'dart:async';
import 'dart:io';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' as native;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/backing_fixture.dart' show BackingFixture;
import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

class _Rig {
  new() {
    looper = LooperRepository(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    settings = SettingsRepository(store: store);
    mix = testMixSettings(looper, settings: settings);
    persistence = FxChainPersistence(looper: looper);
    pedal = PedalRepository(link);
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: native.NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    control = ControlCubit(
      log: silentLog,
      looper: looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: mix,
      fxPersistence: persistence,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      takeLocked: () => locked,
      tunerSettings: TunerSettings(settings: settings),
      sessions: SessionControls(),
      backing: backing.player,
      backingSettings: backing.settings,
    );
    link.hello();
  }

  final backing = BackingFixture();
  final engine = FakeAudioEngine();
  final store = FakeKeyValueStore();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final ControlCubit control;

  /// Takes are locked: the power dialog is up.
  bool locked = false;

  /// Presses and releases [button]. The board says hello first, as a real one
  /// does every second: after three seconds of silence it reads as unplugged
  /// and its presses are dropped.
  Future<void> stomp(
    PedalButton button, {
    Duration hold = Duration.zero,
  }) async {
    link
      ..hello()
      ..press(button, down: true);
    await _pump(const Duration(milliseconds: 30) + hold);
    link.press(button, down: false);
    await _pump(const Duration(milliseconds: 30));
  }

  /// A Hold: longer than the long-press threshold (800 ms by default).
  Future<void> hold(PedalButton button) =>
      stomp(button, hold: const Duration(milliseconds: 900));

  bool lit(PedalButton button) =>
      link.lastFrame!.onMask & (1 << button.index) != 0;

  BackingState get state => backing.player.state;

  String? get selected => state.selectedItem?.name;

  Duration get at => state.player.positionTime;

  /// What the player's file is, and whether it plays.
  (String?, BackingTransport) get inPlayer =>
      (state.loaded?.name, state.player.transport);

  Future<void> close() async {
    await control.close();
    await fade.close();
    await persistence.close();
    await mix.close();
    await pedal.dispose();
    performance.dispose();
    await looper.dispose();
    await ticks.close();
    await backing.dispose();
  }
}

Future<void> _pump([Duration duration = Duration.zero]) =>
    Future<void>.delayed(duration);

const _six = ['a', 'b', 'c', 'd', 'e', 'f'];
const _second = 48000;

/// The Backing face by foot (SEG-60): the pedal over its link, the real
/// player over a mock engine.
void main() {
  late _Rig rig;

  /// A rig with [names] prepared, each a minute long, the first selected.
  Future<void> prepare({
    List<String> names = _six,
    InteractionMode? mode = InteractionMode.backing,
  }) async {
    rig = _Rig();
    addTearDown(() => rig.close());
    await rig.backing.start();
    await rig.control.load();
    for (final name in names) {
      await rig.backing.player.addToPrepared(
        await rig.backing.asset(name, frames: 60 * _second),
        select: false,
      );
    }
    if (names.isNotEmpty) {
      rig.backing.player.select(rig.state.prepared.first.digest);
    }
    if (mode != null) rig.control.setMode(mode);
    await _pump();
  }

  test('Rec/Play plays the selected file, pauses it and goes on', () async {
    await prepare();
    expect(rig.lit(PedalButton.recPlay), isFalse);
    expect(rig.lit(PedalButton.track1), isTrue);
    expect(rig.lit(PedalButton.mode), isTrue);
    await rig.stomp(PedalButton.recPlay);
    expect(rig.inPlayer, ('a', BackingTransport.playing));
    expect(rig.lit(PedalButton.recPlay), isTrue);
    await rig.backing.advance(5 * _second);
    await rig.stomp(PedalButton.recPlay);
    expect(rig.inPlayer, ('a', BackingTransport.paused));
    expect(rig.lit(PedalButton.recPlay), isFalse);
    await rig.stomp(PedalButton.recPlay);
    expect(rig.inPlayer, ('a', BackingTransport.playing));
    expect(rig.at, const Duration(seconds: 5));
  });

  test('a track pedal selects without interrupting the file that plays, and '
      'Rec/Play then changes to it', () async {
    await prepare();
    await rig.stomp(PedalButton.recPlay);
    await rig.backing.advance(3 * _second);
    await rig.stomp(PedalButton.track3);
    expect(rig.selected, 'c');
    expect(rig.inPlayer, ('a', BackingTransport.playing));
    expect(rig.at, const Duration(seconds: 3));
    expect(rig.lit(PedalButton.track1), isTrue);
    expect(rig.lit(PedalButton.track3), isTrue);
    await rig.stomp(PedalButton.recPlay);
    expect(rig.inPlayer, ('c', BackingTransport.playing));
    expect(rig.lit(PedalButton.track1), isFalse);
  });

  test('Stop goes back to the start', () async {
    await prepare();
    await rig.stomp(PedalButton.recPlay);
    await rig.backing.advance(3 * _second);
    await rig.stomp(PedalButton.stop);
    expect(rig.inPlayer, ('a', BackingTransport.stopped));
    expect(rig.at, Duration.zero);
  });

  test('Clear and Undo select the next and previous file, across pages, and '
      'stop at the ends', () async {
    await prepare();
    await rig.stomp(PedalButton.undo);
    expect(rig.selected, 'a');
    for (final (name, page) in [('b', 0), ('c', 0), ('d', 0), ('e', 1)]) {
      await rig.stomp(PedalButton.clear);
      expect((rig.selected, rig.control.state.footBackingPage), (name, page));
    }
    await rig.stomp(PedalButton.clear);
    await rig.stomp(PedalButton.clear);
    expect(rig.selected, 'f');
    await rig.stomp(PedalButton.undo);
    await rig.stomp(PedalButton.undo);
    expect((rig.selected, rig.control.state.footBackingPage), ('d', 0));
  });

  test('a held Undo or Clear moves ten seconds, playing or paused, and '
      'selects nothing', () async {
    await prepare();
    await rig.stomp(PedalButton.track2);
    await rig.stomp(PedalButton.recPlay);
    await rig.backing.advance(4 * _second);
    await rig.hold(PedalButton.clear);
    expect(rig.at, const Duration(seconds: 14));
    expect(rig.inPlayer, ('b', BackingTransport.playing));
    await rig.stomp(PedalButton.recPlay);
    await rig.hold(PedalButton.undo);
    expect(rig.at, const Duration(seconds: 4));
    await rig.hold(PedalButton.undo);
    expect(rig.at, Duration.zero);
    expect(rig.inPlayer, ('b', BackingTransport.paused));
    expect(rig.selected, 'b');
  });

  test('a jump past the end stays inside the file', () async {
    await prepare();
    await rig.stomp(PedalButton.recPlay);
    await rig.backing.advance(55 * _second);
    await rig.stomp(PedalButton.recPlay);
    await rig.hold(PedalButton.clear);
    expect(rig.state.player.position, 60 * _second - 1);
  });

  test('Bank turns the page and leaves the selection and the track '
      'bank', () async {
    await prepare();
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.footBackingPage, 1);
    expect(rig.control.state.activeBank, 0);
    expect(rig.selected, 'a');
    expect(rig.lit(PedalButton.bank), isTrue);
    await rig.stomp(PedalButton.track4);
    expect(rig.selected, 'a', reason: 'no file under this pedal');
    await rig.stomp(PedalButton.track2);
    expect(rig.selected, 'f');
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.footBackingPage, 0);
  });

  test('a held Bank changes what happens at the end', () async {
    await prepare(names: ['a']);
    BackingEnd end() => rig.backing.settings.mixOwner.live.end;
    expect(end(), BackingEnd.stop);
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.footBackingPage, 0);
    for (final next in [BackingEnd.repeat, BackingEnd.next, BackingEnd.stop]) {
      await rig.hold(PedalButton.bank);
      expect(end(), next);
    }
  });

  test('Exit leaves the backing playing, and entering shows the page of the '
      'selected file', () async {
    await prepare();
    await rig.stomp(PedalButton.bank);
    await rig.stomp(PedalButton.track1);
    await rig.stomp(PedalButton.recPlay);
    await rig.stomp(PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.record);
    expect(rig.inPlayer, ('e', BackingTransport.playing));
    rig.control.setMode(InteractionMode.backing);
    expect(rig.control.state.footBackingPage, 1);
  });

  test('a file that is gone cannot be selected, and one that goes before Play '
      'says so', () async {
    await prepare(names: ['a', 'b', 'c']);
    Directory('${rig.backing.temp.path}/exports').deleteSync(recursive: true);
    await rig.stomp(PedalButton.recPlay);
    expect(rig.control.state.footBackingFailures, 1);
    expect(rig.control.state.footBackingFailure?.name, 'a');
    expect(
      rig.control.state.footBackingFailure?.reason,
      BackingFailureReason.missing,
    );
    // The player looks again when a file is added.
    await rig.backing.player.addToPrepared(
      await rig.backing.asset('d'),
      select: false,
    );
    await rig.stomp(PedalButton.track2);
    expect(rig.selected, 'a');
    await rig.stomp(PedalButton.clear);
    expect(rig.selected, 'd', reason: 'Next passes over the missing ones');
  });

  test('with no files only Exit does anything', () async {
    await prepare(names: []);
    for (final button in PedalButton.values) {
      if (button != PedalButton.mode) await rig.stomp(button);
    }
    expect(rig.state.player.loaded, isNull);
    expect(rig.control.state.mode, InteractionMode.backing);
    await rig.stomp(PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.record);
  });

  test('the assigned commands work from another mode, and a refused one is '
      'told', () async {
    await prepare(mode: null);
    Future<void> run(ControlCommand command) async {
      await rig.control.setPedalSetup(
        rig.control.state.pedalSetup.withCustom(
          PedalButton.clear,
          bank: 0,
          pair: ControlGesturePair(press: CommandAction(command)),
        ),
      );
      rig.control.setMode(InteractionMode.custom);
      await rig.stomp(PedalButton.clear);
    }

    await run(ControlCommand.backingForward);
    expect(rig.control.state.assignedActionFailure, 1);
    await run(ControlCommand.backingNext);
    expect(rig.selected, 'b');
    await run(ControlCommand.backingPlay);
    expect(rig.inPlayer, ('b', BackingTransport.playing));
    await run(ControlCommand.backingForward);
    expect(rig.at, const Duration(seconds: 10));
    await run(ControlCommand.backingRewind);
    expect(rig.at, Duration.zero);
    await run(ControlCommand.backingEnd);
    expect(rig.backing.settings.mixOwner.live.end, BackingEnd.repeat);
    await run(ControlCommand.backingPrevious);
    expect(rig.selected, 'a');
    await run(ControlCommand.backingStop);
    expect(rig.inPlayer, ('b', BackingTransport.stopped));
    expect(rig.control.state.assignedActionFailure, 1);
    expect(rig.control.state.mode, InteractionMode.custom);
  });

  test('while a session opens no pedal or assigned command touches the '
      'player', () async {
    await prepare();
    await rig.stomp(PedalButton.recPlay);
    rig.persistence.reserveSessionLoad();
    await rig.stomp(PedalButton.stop);
    await rig.stomp(PedalButton.track2);
    expect(rig.inPlayer, ('a', BackingTransport.playing));
    expect(rig.selected, 'a');
  });

  test('Play pressed while the file is read again after an interface change '
      'plays it', () async {
    await prepare();
    await rig.stomp(PedalButton.recPlay);
    await rig.stomp(PedalButton.stop);
    final read = Completer<void>();
    rig.backing.decoder.beforeDecode = () => read.future;
    rig.backing.engine
      ..stop()
      ..start(const native.EngineConfig(sampleRate: 44100, outputChannels: 2));
    rig.backing.repository.refresh();
    await _pump();
    expect(rig.state.player.loading, isNotNull);
    await rig.stomp(PedalButton.recPlay);
    read.complete();
    await _pump(const Duration(milliseconds: 50));
    expect(rig.inPlayer, ('a', BackingTransport.playing));
  });

  test('the page in view follows a list that gets shorter', () async {
    await prepare();
    await rig.stomp(PedalButton.bank);
    for (final item in [...rig.state.prepared.skip(2)]) {
      await rig.backing.player.remove(item.digest);
    }
    await _pump();
    expect(rig.control.state.footBackingPage, 0);
  });

  test('a failed Play is told before the file after it is read', () async {
    await prepare(names: ['a', 'b', 'c']);
    await rig.backing.settings.setEnd(BackingEnd.next);
    await rig.stomp(PedalButton.recPlay);
    await rig.stomp(PedalButton.track3);
    final id = BackingAsset.idOf(rig.state.selectedItem!.digest);
    for (final file in Directory(
      '${rig.backing.temp.path}/exports',
    ).listSync(recursive: true).whereType<File>()) {
      if (file.path.contains(id)) file.deleteSync();
    }
    final read = Completer<void>();
    rig.backing.decoder.beforeDecode = () => read.future;
    await rig.stomp(PedalButton.recPlay);
    expect(rig.control.state.footBackingFailures, 1);
    read.complete();
    await _pump(const Duration(milliseconds: 50));
    expect(rig.control.state.footBackingFailures, 1);
  });

  test('a Play that waits for a file read again says when it cannot be '
      'read', () async {
    await prepare();
    await rig.stomp(PedalButton.recPlay);
    await rig.stomp(PedalButton.stop);
    final read = Completer<void>();
    rig.backing.decoder.beforeDecode = () => read.future;
    rig.backing.engine
      ..stop()
      ..start(const native.EngineConfig(sampleRate: 44100, outputChannels: 2));
    rig.backing.repository.refresh();
    await _pump();
    await rig.stomp(PedalButton.recPlay);
    expect(rig.control.state.footBackingFailures, 0);
    read.completeError(const BackingFailure(BackingFailureReason.damaged));
    await _pump(const Duration(milliseconds: 50));
    expect(rig.control.state.footBackingFailures, 1);
  });

  test('the page follows the file that Next moves on to', () async {
    await prepare();
    await rig.backing.settings.setEnd(BackingEnd.next);
    await rig.stomp(PedalButton.track4);
    await rig.stomp(PedalButton.recPlay);
    await _pump(const Duration(milliseconds: 50));
    await rig.backing.advance(61 * _second);
    expect(rig.inPlayer, ('e', BackingTransport.playing));
    expect(rig.control.state.footBackingPage, 1);
  });

  test('two quick presses of Backing at the end take two steps', () async {
    await prepare();
    unawaited(rig.backing.settings.cycleEnd());
    await rig.backing.settings.cycleEnd();
    expect(rig.backing.settings.mixOwner.live.end, BackingEnd.next);
    await rig.backing.settings.cycleEnd();
    expect(rig.backing.settings.mixOwner.live.end, BackingEnd.stop);
  });
}
