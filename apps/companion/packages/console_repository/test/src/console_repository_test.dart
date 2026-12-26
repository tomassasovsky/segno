import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/testing.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_store_client/testing.dart';

const _address = ConsoleAddress('segno.local', kCompanionPort);

void main() {
  group(ConsoleState, () {
    test('is another one when a known console moved', () {
      ConsoleState state({required ConsoleAddress address}) => ConsoleState(
        link: ConsoleLinkStatus.searching,
        known: [KnownConsole(id: 'console-1', name: 'Segno', address: address)],
      );

      expect(state(address: _address), state(address: _address));
      expect(
        state(address: _address),
        isNot(state(address: const ConsoleAddress('10.0.0.5', 7346))),
      );
    });
  });

  group(ConsoleRepository, () {
    late FakeConsoleLinkClient link;
    late ConsoleRepository console;

    setUp(() {
      link = FakeConsoleLinkClient();
      console = ConsoleRepository(
        link: link,
        discovery: FakeDiscoveryClient(),
        tokens: FakeTokenStore(),
        documents: FakeDocumentStore(),
        version: '0.1.0',
        language: () => 'en',
      );
    });

    test('knows no console for now', () async {
      expect(console.state, const ConsoleState());
      expect(console.state.link, ConsoleLinkStatus.none);
      expect(console.access, isNull);
      expect(console.value<TransportInfo>(StateKeys.transport), isNull);
      expect(
        await console.watchValue<TransportInfo>(StateKeys.transport).first,
        isNull,
      );
      expect(await console.found.first, isEmpty);
      await expectLater(console.states, emitsDone);
      await expectLater(console.levels, emitsDone);
      await expectLater(console.refusals, emitsDone);
    });

    test('opens no link for now', () async {
      await console.connect(_address);
      await console.resumed();
      await console.forget('console-1');
      console.show(CompanionPage.mix);

      await expectLater(console.hello(_address), throwsA(isA<NoConsole>()));
      await expectLater(
        console.pair(_address, code: '123456', deviceName: 'Tablet'),
        throwsA(isA<NoConsole>()),
      );
      await console.close();
      expect(link.links, isEmpty);
    });

    test(
      'answers at once that a command without a link was not done',
      () async {
        const command = SetTempo(120);

        expect(await console.send(command), const CommandAnswer.failed());
        expect(
          await console.edit(command, back: command),
          const CommandAnswer.failed(),
        );
        await console.undo();
        expect(await console.undoDepth.first, 0);
      },
    );

    test('gives a finger a hold that has ended', () async {
      final hold = console.hold(back: const SetTempo(120))
        ..turn(const SetTempo(121));

      expect(hold.ended, isTrue);
      expect(await hold.release(), isNull);
    });

    test('has a clock without a loop', () async {
      final clock = console.clock;

      expect(clock.epoch, isNull);
      expect(clock.roundTrip, isNull);
      expect(clock.loop, isNull);
      expect(clock.track(0), isNull);
      expect(clock.picture(0), isNull);
      expect(clock.now, clock.now);
      await expectLater(clock.changes, emitsDone);
    });
  });
}
