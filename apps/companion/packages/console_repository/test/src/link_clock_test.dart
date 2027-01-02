import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/testing.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_store_client/testing.dart';

import '../helpers/scripted_console.dart';

void main() {
  group(ConsoleClock, () {
    List<int> asked(Rig rig) => [
      for (final ask in rig.console.link.sent.whereType<ClockAsk>())
        ask.t1 ~/ 1000,
    ];

    Anchors anchors(Rig rig, {double position = 0.5}) => Anchors(
      at: rig.now + ahead,
      loop: LoopAnchor(
        at: rig.now + ahead,
        position: position,
        lapMicros: 2000000,
      ),
      tracks: {
        0: LoopAnchor(
          at: rig.now + ahead,
          position: position,
          lapMicros: 4000000,
          reversed: true,
        ),
      },
    );

    test('has the time of this device by itself', () {
      final app = ConsoleRepository(
        link: FakeConsoleLinkClient(),
        discovery: FakeDiscoveryClient(),
        tokens: FakeTokenStore(),
        documents: FakeDocumentStore(),
        version: '0.1.0',
        language: () => 'en',
      );
      addTearDown(app.close);
      final now = app.clock.now;

      expect(now, isPositive);
      expect(app.clock.now, greaterThanOrEqualTo(now));
      expect(app.clock.epoch, isNull);
      expect(app.clock.delay, isNull);
      expect(app.clock.loop, isNull);
      expect(app.clock.track(0), isNull);
    });

    test('asks 8 times in a row at each link, then every second', () {
      inFakeTime((rig) {
        unawaited(rig.app.load());
        rig.wait(2400);

        expect(asked(rig), [
          for (var time = 0; time < 8; time++) time * 50,
          1350,
          2350,
        ]);
        expect(rig.app.clock.delay, (usual: 10000, slowest: 10000));
      });
    });

    test('asks 8 times again when the app is on the screen again', () {
      inFakeTime((rig) {
        rig.link();
        final before = asked(rig).length;

        unawaited(rig.app.resumed());
        rig.wait(400);

        expect(asked(rig), hasLength(before + 8));
      });
    });

    test('has the usual delay and the slowest of the last half minute', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.delay = 90;
        rig.wait(1000);
        rig.console.delay = 10;
        rig.wait(20000);
        expect(rig.app.clock.delay, (usual: 10000, slowest: 90000));

        rig.wait(12000);
        expect(rig.app.clock.delay, (usual: 10000, slowest: 10000));
      });
    });

    test('counts a question that waits for its answer', () {
      inFakeTime((rig) {
        rig
          ..link()
          ..wait(1500);
        rig.console.delay = 60000;
        rig.wait(2000);
        final (:usual, :slowest) = rig.app.clock.delay!;
        expect(usual, 10000);
        expect(slowest, inInclusiveRange(1000000, 2000000));
      });
    });

    test('has no delay without a link, and a new one starts over', () {
      inFakeTime((rig) {
        rig.console.delay = 90;
        rig.link();
        expect(rig.app.clock.delay?.slowest, 90000);
        rig.network.consoles.clear();
        rig.console.link.end();
        rig.wait(100);
        expect(rig.app.clock.delay, isNull);

        rig.console.delay = 10;
        rig.network.consoles[home] = rig.console;
        rig.wait(20000);
        expect(rig.app.clock.delay, (usual: 10000, slowest: 10000));
      });
    });

    test('keeps the slow answer that made a command too late', () {
      inFakeTime((rig) {
        rig
          ..link()
          ..wait(1500);
        rig.console.delay = 90;
        rig.wait(1000);
        rig.console.delay = 10;
        unawaited(rig.app.send(const Stop()));
        final before = asked(rig).length;
        rig.console.answer(const CommandAnswer.refused(CommandReason.tooLate));
        rig.wait(400);

        expect(asked(rig), hasLength(before + 8));
        expect(rig.app.clock.delay, (usual: 10000, slowest: 90000));
      });
    });

    test('does not count the time that the app was away', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.delay = 2000;
        rig.wait(1500);
        rig.console.delay = 10;
        unawaited(rig.app.resumed());
        rig.wait(400);
        expect(rig.app.clock.delay, (usual: 10000, slowest: 10000));
      });
    });

    test('has every loop on the time of this device', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.link.say(anchors(rig));
        final at = rig.now;
        rig.wait(500);

        final clock = rig.app.clock;
        expect(clock.loop?.at, at);
        expect(clock.loop?.positionAt(clock.now), 0.75);
        expect(clock.track(0)?.positionAt(clock.now), 0.375);
        expect(clock.track(1), isNull);
      });
    });

    test('waits with the loops until the time is known', () {
      inFakeTime((rig) {
        rig.console.delay = 100;
        unawaited(rig.app.load());
        rig.wait(20);
        rig.console.link.say(anchors(rig));
        final at = rig.now;
        expect(rig.app.clock.loop, isNull);

        rig.wait(100);

        expect(rig.app.clock.loop?.at, at);
      });
    });

    test('runs on while the link is down', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.link
          ..say(anchors(rig))
          ..say(Wave(channel: 0, peaks: pictureOf(200)));
        rig.network.consoles.clear();
        rig.console.link.end();
        rig.wait(10500);

        expect(rig.app.clock.loop?.positionAt(rig.now), 0.75);
        expect(rig.app.clock.picture(0), pictureOf(200));

        rig.network.consoles[home] = rig.console;
        rig.wait(2400);
        expect(rig.app.state.link, ConsoleLinkStatus.online);
        expect(rig.app.clock.loop, isNotNull);
        expect(rig.app.clock.picture(0), isNotNull);
      });
    });

    test('forgets the loops of a console that started again', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.link
          ..say(anchors(rig))
          ..say(Wave(channel: 0, peaks: pictureOf(200)));
        expect(rig.app.clock.epoch, (boot: 'boot-1', revision: 1));

        rig.console.boot = 'boot-2';
        rig.console.link.end();
        rig.wait(700);

        expect(rig.app.clock.epoch, (boot: 'boot-2', revision: 1));
        expect(rig.app.clock.loop, isNull);
        expect(rig.app.clock.track(0), isNull);
        expect(rig.app.clock.picture(0), isNull);
      });
    });

    test('has no picture of a track that lost it', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.link
          ..say(Wave(channel: 0, peaks: pictureOf(200)))
          ..say(Wave(channel: 0, peaks: pictureOf(0).sublist(0, 0)));

        expect(rig.app.clock.picture(0), isNull);
      });
    });

    test('says when a loop, a picture or the session is another one', () {
      inFakeTime((rig) {
        rig.link();
        var changes = 0;
        rig.app.clock.changes.listen((_) => changes++);

        rig.console.link.say(anchors(rig));
        rig.wait(0);
        expect(changes, 1);
        rig.console.link.say(Wave(channel: 0, peaks: pictureOf(1)));
        rig.wait(0);
        expect(changes, 2);
        rig.console.patch(const {}, revision: 2);
        rig.wait(0);
        expect(changes, 3);
        expect(rig.app.clock.epoch, (boot: 'boot-1', revision: 2));

        // Nor when it only measures the time again.
        rig.console.patch(const {}, revision: 2);
        rig.wait(3000);
        expect(changes, 3);
      });
    });
  });
}
