@Tags(['fuzz'])
library;

import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart' show EngineResult;
import 'package:path/path.dart' as p;
import 'package:performance_repository/performance_repository.dart'
    show PerformanceCaptureStatus;
import 'package:segno/companion/application/companion_bridge.dart';

import '../helpers/companion_rig.dart';

void main() {
  group(CompanionBridge, () {
    test('shows the rig in the language of the link', () async {
      final rig = await CompanionRig.boot(inputs: 2);
      await rig.runtime.inputs.rename(1, 'Kick mic');
      await rig.until(
        () => rig.input(1).name == 'Kick mic',
        what: 'name of the input',
      );

      expect(
        rig.shown<RigInfo>(StateKeys.rig),
        const RigInfo(
          running: true,
          starting: false,
          mode: LooperMode.multi,
          takeArmed: false,
          busy: false,
          trackCount: 8,
        ),
      );
      expect(rig.input(1).source, InputSource.drum);
      expect(rig.input(0).name, 'Input 1');
      expect(
        rig.shown<InputInfo>(StateKeys.input(0), language: 'es').name,
        'Entrada 1',
      );
      expect(
        rig
            .shown<RoutingInfo>(StateKeys.routing, language: 'es')
            .outputs
            .single
            .jacks,
        'Salidas 1–2',
      );
      Iterable<String> keys() =>
          rig.bridge.view(boards: const {}, language: 'en', shelf: false).keys;
      // The console reads these from its disk first.
      await rig.until(
        () => keys().toSet().containsAll([StateKeys.sessions, StateKeys.takes]),
        what: 'sessions and takes',
      );
      expect(keys(), {
        StateKeys.rig,
        StateKeys.transport,
        for (var channel = 0; channel < 8; channel++) StateKeys.track(channel),
        StateKeys.input(0),
        StateKeys.input(1),
        StateKeys.click,
        StateKeys.routing,
        StateKeys.listen,
        StateKeys.sharedBoards,
        StateKeys.output(0),
        StateKeys.backing,
        StateKeys.clickPan,
        StateKeys.fade,
        StateKeys.directions,
        StateKeys.trails,
        StateKeys.recording,
        StateKeys.playback,
        StateKeys.loopModes,
        StateKeys.footswitches,
        StateKeys.instruments,
        StateKeys.sessions,
        StateKeys.takes,
      });
    });

    test('speaks at most once in 33 ms, and after the last change', () async {
      final rig = await CompanionRig.boot();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      var said = 0;
      final listener = rig.bridge.changes.listen((_) => said++);
      addTearDown(listener.cancel);

      final spent = Stopwatch()..start();
      late int before;
      for (var i = 0; i < 100; i++) {
        before = said;
        rig.looper.setMonitorMute(input: 0, muted: i.isEven);
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(said, inInclusiveRange(2, spent.elapsedMilliseconds ~/ 33 + 1));
      expect(said, greaterThan(before));
      // And nothing while nothing changes.
      final settled = said;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(said, settled);
    });

    test("speaks when the app's lock ends", () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      expect(await rig.run(const Stop()), const CommandAnswer.ok());
      rig.locked = true;
      rig.looper.setMonitorMute(input: 0, muted: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(rig.transport.canPlay, isFalse);

      rig.locked = false;
      await rig.bridge.changes.first.timeout(const Duration(seconds: 5));
      expect(rig.transport.canPlay, isTrue);
    });

    test('says whether a take is recorded, first to each listener', () async {
      final rig = await CompanionRig.boot();
      final early = <bool>[];
      final listener = rig.bridge.takeArmed.listen(early.add);
      addTearDown(listener.cancel);

      expect(await rig.performance.arm(), EngineResult.ok);
      expect(await rig.bridge.takeArmed.first, isTrue);
      await rig.until(
        () => rig.shown<RigInfo>(StateKeys.rig).takeArmed,
        what: 'take in the rig',
      );
      await rig.performance.disarmAndFinalize();
      await rig.until(
        () => !rig.shown<RigInfo>(StateKeys.rig).takeArmed,
        what: 'end of the take',
      );
      expect(early, [false, true, false]);
    });

    test('says a take is recorded until a stopped one is written', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.performance.arm(), EngineResult.ok);

      final written = rig.performance.disarmAndFinalize();
      await rig.performance.captureStatus.firstWhere(
        (status) => status == PerformanceCaptureStatus.finalizing,
      );
      expect(await rig.bridge.takeArmed.first, isTrue);

      await written;
      expect(await rig.bridge.takeArmed.first, isFalse);
    });

    test('answers what breaks with failed, and logs it', () async {
      final rig = await CompanionRig.boot();
      rig.engine.broken = true;
      final answer = rig.run(const SetTrackMute(channel: 0, muted: true));
      rig.engine.broken = false;

      expect(await answer, const CommandAnswer.failed());
      expect(rig.log.lines, ['E companion command trackMute failed']);
    });

    test('refuses a command of a newer app', () async {
      final rig = await CompanionRig.boot();
      expect(
        await rig.run(const UnknownCommand('fly')),
        const CommandAnswer.refused(CommandReason.unsupported),
      );
    });

    test('runs nothing once it is closed', () async {
      final rig = await CompanionRig.boot();
      await rig.bridge.close();
      expect(
        await rig.run(const SetTrackLevel(channel: 0, gain: .5)),
        const CommandAnswer.refused(CommandReason.notReady),
      );
      expect(rig.track(0).gain, 1);
    });

    test('reaches no view', () {
      final seen = <String>{};
      final left = [
        for (final file in Directory('lib/companion/application').listSync())
          file.path,
      ];
      final links = RegExp(
        "^(?:import|export|part) '([^']+)'",
        multiLine: true,
      );
      while (left.isNotEmpty) {
        final path = left.removeLast();
        // The localizations are generated, and import none of the app.
        if (path.contains('/l10n/gen/') || !seen.add(path)) continue;
        for (final link in links.allMatches(File(path).readAsStringSync())) {
          final uri = link.group(1)!;
          if (uri.startsWith('package:segno/')) {
            left.add(uri.replaceFirst('package:segno/', 'lib/'));
          } else if (!uri.contains(':')) {
            left.add(p.normalize(p.join(p.dirname(path), uri)));
          }
        }
      }
      expect(seen.length, greaterThan(20));
      expect(seen.where((path) => path.contains('/view/')), isEmpty);
    });
  });
}
