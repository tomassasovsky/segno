@Tags(['fuzz'])
library;

import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';

import '../helpers/companion_rig.dart';

extension on CompanionRig {
  OutputMixInfo output(int id) => shown(StateKeys.output(id));

  BackingInfo get backing => shown(StateKeys.backing);

  double get clickPan => shown<ClickPanInfo>(StateKeys.clickPan).pan;
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

const _done = CommandAnswer.ok();

void main() {
  group('the sound of the outputs, over the native engine', () {
    test('is shown for each output that is there', () async {
      final rig = await CompanionRig.boot(outputs: 3);

      const untouched = OutputMixInfo(
        gain: 1,
        pan: 0,
        muted: false,
        mono: false,
      );
      expect(rig.output(0), untouched);
      expect(rig.output(1), untouched);
      expect(
        rig.bridge.view(boards: const {}, language: 'en', shelf: false).keys,
        isNot(contains(StateKeys.output(2))),
      );
    });

    test('is set, and is the same after a restart', () async {
      final rig = await CompanionRig.boot(outputs: 4);

      for (final command in const <Command>[
        SetOutputLevel(output: 1, gain: .25),
        SetOutputPan(output: 1, pan: -.5),
        SetOutputMute(output: 1, muted: true),
        SetOutputMono(output: 1, mono: true),
        SetBackingLevel(1.5),
        SetBackingPan(-.5),
        SetClickPan(-1),
      ]) {
        expect(await rig.run(command), _done, reason: command.kind);
      }

      void expectAll(CompanionRig rig) {
        expect(
          rig.output(1),
          const OutputMixInfo(gain: .25, pan: -.5, muted: true, mono: true),
        );
        expect(rig.output(0).gain, 1);
        expect(rig.backing, const BackingInfo(gain: 1.5, pan: -.5));
        expect(rig.clickPan, -1);
      }

      expectAll(rig);
      expect(rig.notices, isEmpty);
      await rig.close();
      expectAll(await CompanionRig.boot(store: rig.store, folder: rig.folder));
    });

    for (final (command, reason) in const <(Command, CommandReason)>[
      (SetOutputLevel(output: 0, gain: 1.01), .invalid),
      (SetOutputLevel(output: 0, gain: double.nan), .invalid),
      (SetOutputPan(output: 0, pan: -1.01), .invalid),
      (SetBackingLevel(2.01), .invalid),
      (SetBackingLevel(-.01), .invalid),
      (SetBackingPan(1.01), .invalid),
      (SetClickPan(double.nan), .invalid),
      (SetOutputLevel(output: 2, gain: 1), .notFound),
      (SetOutputPan(output: -1, pan: 0), .notFound),
      (SetOutputMute(output: 15, muted: true), .notFound),
      (SetOutputMono(output: 2, mono: true), .notFound),
    ]) {
      test('refuses ${command.toJson()} as ${reason.name}', () async {
        final rig = await CompanionRig.boot(outputs: 4);
        final before = (rig.output(0), rig.backing, rig.clickPan);

        expect(await rig.run(command), _refused(reason));

        expect((rig.output(0), rig.backing, rig.clickPan), before);
        expect(rig.notices, isEmpty);
      });
    }

    test('is not changed while a session loads', () async {
      final rig = await CompanionRig.boot();
      final before = (rig.output(0), rig.backing, rig.clickPan);
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      for (final command in const <Command>[
        SetOutputLevel(output: 0, gain: .5),
        SetBackingLevel(.5),
        SetBackingPan(.5),
        SetClickPan(.5),
      ]) {
        expect(
          await rig.run(command),
          _refused(CommandReason.sessionBusy),
          reason: command.kind,
        );
      }
      expect((rig.output(0), rig.backing, rig.clickPan), before);
    });

    test('is not changed for an interface without a name, under which it '
        'could not be kept', () async {
      final rig = await CompanionRig.boot();
      rig.engine.name = '';
      await rig.until(
        () => rig.looper.lastState.status.deviceName.isEmpty,
        what: 'nameless interface',
      );

      expect(
        await rig.run(const SetOutputLevel(output: 0, gain: .5)),
        _refused(CommandReason.notReady),
      );
      expect(rig.notices, isEmpty);
    });

    test('leaves a backing mix alone that the console cannot read', () async {
      final rig = await CompanionRig.boot(
        store: FakeKeyValueStore()..values['backing.mix'] = 1,
      );

      expect(
        await rig.run(const SetBackingLevel(.5)),
        _refused(CommandReason.notReady),
      );
      expect(rig.store.values['backing.mix'], 1);
    });

    test('waits for a controller, and takes the last value then', () async {
      final rig = await CompanionRig.boot();
      final work = Completer<void>();
      unawaited(rig.runtime.mix.runExclusive(() => work.future));

      final first = rig.run(const SetOutputLevel(output: 0, gain: .2));
      final last = rig.run(const SetOutputLevel(output: 0, gain: .6));
      expect(await first, _refused(CommandReason.replaced));
      work.complete();

      expect(await last, _done);
      expect(rig.output(0).gain, .6);
      expect(rig.notices, isEmpty);
    });

    test('is told to the app when the console changes it', () async {
      final rig = await CompanionRig.boot();
      Future<void> tells(Future<Object?> Function() change) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final told = rig.bridge.changes.first;
        await change();
        await told.timeout(const Duration(seconds: 2));
      }

      await tells(() => rig.runtime.mix.setOutputMute(bus: 0, muted: true));
      expect(rig.output(0).muted, isTrue);
      await tells(() => rig.runtime.backingSettings.setLevel(.5));
      expect(rig.backing.gain, .5);
      await tells(() => rig.runtime.backingSettings.setClickPan(.5));
      expect(rig.clickPan, .5);
    });
  });
}
