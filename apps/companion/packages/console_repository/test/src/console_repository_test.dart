import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart'
    show LinkEnd, LinkException, TooManyDevices, UnknownDevice;
import 'package:console_repository/console_repository.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:token_store_client/token_store_client.dart';

import '../helpers/scripted_console.dart';

class _MockTokenStore extends Mock implements TokenStore;

class _MockDocumentStore extends Mock implements DocumentStore;

const _elsewhere = ConsoleAddress('10.0.0.7', kCompanionPort);
const _track = 'track/0';

void main() {
  group(ConsoleState, () {
    test('is another one when a known console moved', () {
      ConsoleState state({required ConsoleAddress address}) => ConsoleState(
        link: ConsoleLinkStatus.searching,
        known: [KnownConsole(id: 'console-1', name: 'Segno', address: address)],
      );

      expect(state(address: home), state(address: home));
      expect(state(address: home), isNot(state(address: _elsewhere)));
    });
  });

  group(ConsoleRepository, () {
    group('load', () {
      test('links with the console used last', () {
        inFakeTime((rig) {
          rig.link();

          const console = KnownConsole(
            id: 'console-1',
            name: 'Segno',
            address: home,
          );
          expect(
            rig.app.state,
            const ConsoleState(
              link: ConsoleLinkStatus.online,
              console: console,
              known: [console],
            ),
          );
          expect(rig.statuses, [
            ConsoleLinkStatus.connecting,
            ConsoleLinkStatus.online,
          ]);
          expect(
            rig.app.access,
            const ConsoleAccess(
              address: home,
              consoleId: 'console-1',
              token: 'secret',
            ),
          );
          expect(
            rig.console.link.sent.first,
            const ClientHello(app: '0.1.0', language: 'es'),
          );
        });
      });

      test('stays without a console when it knows none', () {
        inFakeTime((rig) {
          rig.documents.documents.clear();

          unawaited(rig.app.load());
          rig.wait(1000);
          unawaited(rig.app.resumed());
          rig.wait(1000);

          expect(rig.app.state, const ConsoleState());
          expect(rig.app.access, isNull);
          expect(rig.network.asked, isEmpty);
        });
      });

      test('sets a list aside that it cannot read', () {
        inFakeTime((rig) {
          rig.documents.documents['consoles'] = '{"consol';

          unawaited(rig.app.load());
          rig.wait(10);

          expect(rig.app.state, const ConsoleState());
          expect(rig.documents.aside, {'consoles': '{"consol'});
        });
      });

      test('leaves out of the list what is no console', () {
        inFakeTime((rig) {
          rig.documents.documents['consoles'] =
              '{"consoles": [7, {"id": "console-2"}]}';

          unawaited(rig.app.load());
          rig.wait(10);

          expect(rig.app.state, const ConsoleState());
        });
      });

      test('asks for a code again when there is no token', () {
        inFakeTime((rig) {
          rig.tokens.tokens.clear();

          unawaited(rig.app.load());
          rig.wait(5000);

          expect(rig.app.state.link, ConsoleLinkStatus.refused);
          expect(rig.app.state.refusal, ConsoleRefusal.forgotten);
          expect(rig.app.state.console?.name, 'Segno');
          expect(rig.app.state.known, isEmpty);
          expect(rig.app.access, isNull);
          expect(rig.network.accesses, isEmpty);
          expect(rig.network.asked, hasLength(1));
        });
      });
    });

    test('keeps the pairing when the token cannot be read for a while', () {
      inFakeTime((rig) {
        final tokens = _MockTokenStore();
        when(() => tokens.read(any())).thenThrow(const TokenStoreException());
        unawaited(rig.app.close());
        final app = rig.app = ConsoleRepository(
          link: rig.network,
          discovery: rig.discovery,
          tokens: tokens,
          documents: rig.documents,
          version: '0.1.0',
          language: () => 'en',
          now: () => rig.now,
        );

        unawaited(app.load());
        rig.wait(5000);
        expect(app.state.link, ConsoleLinkStatus.connecting);
        expect(app.state.known, hasLength(1));
        verifyNever(() => tokens.delete(any()));

        when(() => tokens.read(any())).thenAnswer((_) async => 'secret');
        rig.wait(2400);
        expect(app.state.link, ConsoleLinkStatus.online);
      });
    });

    test('asks to pair again when the token can never be read, and still '
        'links by itself if it can', () {
      inFakeTime((rig) {
        final tokens = _MockTokenStore();
        when(() => tokens.read(any())).thenThrow(const TokenStoreException());
        unawaited(rig.app.close());
        final app = rig.app = ConsoleRepository(
          link: rig.network,
          discovery: rig.discovery,
          tokens: tokens,
          documents: rig.documents,
          version: '0.1.0',
          language: () => 'en',
          now: () => rig.now,
        );

        unawaited(app.load());
        rig.wait(10000);
        expect(app.state.link, ConsoleLinkStatus.refused);
        expect(app.state.refusal, ConsoleRefusal.unreadable);
        expect(app.state.console?.name, 'Segno');
        expect(app.state.known, hasLength(1));

        // The next tries change nothing of that.
        rig.wait(30000);
        expect(app.state.refusal, ConsoleRefusal.unreadable);
        verifyNever(() => tokens.delete(any()));

        when(() => tokens.read(any())).thenAnswer((_) async => 'secret');
        rig.wait(10400);
        expect(app.state.link, ConsoleLinkStatus.online);
        expect(app.state.refusal, isNull);
      });
    });

    group('when the console is not where it was', () {
      test('searches, and links where it is seen', () {
        inFakeTime((rig) {
          rig.network.consoles.clear();
          unawaited(rig.app.load());
          rig.wait(3000);
          expect(rig.app.state.link, ConsoleLinkStatus.searching);
          expect(rig.discovery.searching, isTrue);

          rig.network.consoles[_elsewhere] = rig.console;
          rig.discovery.there = const [
            FoundConsole(name: 'segno-2', host: '10.0.0.7', port: 7346),
          ];
          rig.wait(400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.known.single.address, _elsewhere);
          expect(rig.documents.documents['consoles'], contains('10.0.0.7'));
          expect(rig.discovery.searching, isFalse);
        });
      });

      test('tells its token to no other console', () {
        inFakeTime((rig) {
          final other = ScriptedConsole(rig, id: 'console-2');
          rig.network.consoles[home] = other;
          rig.network.consoles[_elsewhere] = other;
          rig.discovery.there = const [
            FoundConsole(name: 'segno', host: '10.0.0.7', port: 7346),
          ];

          unawaited(rig.app.load());
          rig.wait(600);
          final asked = rig.network.asked.length;
          rig.wait(4000);

          expect(rig.app.state.link, ConsoleLinkStatus.searching);
          expect(rig.network.accesses, isEmpty);
          // The one that was seen is not asked again, the old address is.
          expect(rig.network.asked, hasLength(asked + 2));
        });
      });

      test('keeps asking one that was seen and does not answer yet', () {
        inFakeTime((rig) {
          rig.network.consoles.clear();
          rig.discovery.there = const [
            FoundConsole(name: 'segno-2', host: '10.0.0.7', port: 7346),
          ];
          unawaited(rig.app.load());
          rig.wait(20000);

          rig.network.consoles[_elsewhere] = rig.console;
          rig.wait(2400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
        });
      });
    });

    group('connect', () {
      test('says that a console it is not paired with needs a code', () {
        inFakeTime((rig) {
          rig.network.consoles[_elsewhere] = ScriptedConsole(
            rig,
            id: 'console-2',
            name: 'Rehearsal',
          );

          unawaited(rig.app.connect(_elsewhere));
          rig.wait(5000);

          expect(rig.app.state.refusal, ConsoleRefusal.forgotten);
          expect(rig.app.state.console?.name, 'Rehearsal');
          expect(rig.app.state.known.single.id, 'console-1');
        });
      });

      test('takes the known console that answers there now', () {
        inFakeTime((rig) {
          rig.link();
          rig.tokens.tokens['console-2'] = 'other secret';
          rig.documents.documents['consoles'] = '''
{"consoles": [
  {"id": "console-1", "name": "Segno", "host": "segno.local", "port": 7346},
  {"id": "console-2", "name": "Two", "host": "10.0.0.9", "port": 7346}
]}''';
          unawaited(rig.app.close());
          rig
            ..app = rig.newApp()
            ..network.consoles[home] = (ScriptedConsole(
              rig,
              id: 'console-2',
              name: 'Two',
            )..token = 'other secret');

          unawaited(rig.app.connect(home));
          rig.wait(400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.console?.name, 'Two');
          expect(
            [for (final known in rig.app.state.known) known.id],
            ['console-2', 'console-1'],
          );
        });
      });

      test('needs no pairing for the pretend console, and keeps none', () {
        inFakeTime((rig) {
          rig.documents.documents.clear();
          rig.network.consoles[ConsoleAddress.pretend] = ScriptedConsole(
            rig,
            id: 'pretend',
            name: 'Not a real Segno',
          )..token = '';

          unawaited(rig.app.connect(ConsoleAddress.pretend));
          rig.wait(400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.console?.address, ConsoleAddress.pretend);
          expect(rig.app.state.known, isEmpty);
          expect(rig.app.access?.address, ConsoleAddress.pretend);
          expect(rig.documents.documents, isEmpty);
        });
      });

      test('shows nothing of the console before it', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.link.say(Wave(channel: 0, peaks: pictureOf(200)));
          final old = rig.console.link;

          unawaited(rig.app.connect(_elsewhere));
          rig.wait(10);

          expect(old.ended, isTrue);
          expect(rig.app.state.link, ConsoleLinkStatus.searching);
          expect(rig.app.value<TrackInfo>(_track), isNull);
          expect(rig.app.clock.picture(0), isNull);
          expect(rig.app.clock.epoch, isNull);
          expect(rig.app.access, isNull);
        });
      });

      test('ends an older try that still waits', () {
        inFakeTime((rig) {
          final stall = rig.network.stall = Completer();
          unawaited(rig.app.load());
          rig.wait(100);
          unawaited(rig.app.connect(home));
          rig.wait(400);
          expect(rig.app.state.link, ConsoleLinkStatus.online);

          stall.complete();
          rig.wait(400);

          expect(rig.console.links, hasLength(1));
        });
      });

      test('ends an older try whose console is not there after all', () {
        inFakeTime((rig) {
          final stall = rig.network.stall = Completer();
          rig.network.consoles.clear();
          unawaited(rig.app.connect(home));
          rig.wait(100);
          rig.network.consoles[_elsewhere] = rig.console;
          unawaited(rig.app.connect(_elsewhere));
          rig.wait(400);

          stall.complete();
          rig.wait(400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
        });
      });

      test('hangs up a link that comes too late', () {
        inFakeTime((rig) {
          final stall = rig.network.stallOpen = Completer();
          unawaited(rig.app.load());
          rig.wait(100);

          unawaited(rig.app.connect(home));
          rig.wait(400);
          stall.complete();
          rig.wait(10);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.console.links, hasLength(2));
          expect(rig.console.links.last.ended, isTrue);
          expect(rig.console.links.first.ended, isFalse);
        });
      });

      for (final (protocol, refusal) in [
        (kCompanionProtocolVersion + 1, ConsoleRefusal.appTooOld),
        (kCompanionProtocolVersion - 1, ConsoleRefusal.consoleTooOld),
      ]) {
        test('stops at a console of version $protocol: ${refusal.name}', () {
          inFakeTime((rig) {
            rig.console.protocol = protocol;

            unawaited(rig.app.load());
            rig.wait(10000);

            expect(rig.app.state.refusal, refusal);
            expect(rig.app.state.known, hasLength(1));
            expect(rig.network.asked, hasLength(1));
            expect(rig.network.accesses, isEmpty);
          });
        });
      }
    });

    group('find', () {
      final link = PairingLink(
        consoleId: 'console-1',
        code: '123456',
        addresses: [
          (host: _elsewhere.host, port: _elsewhere.port),
          (host: home.host, port: home.port),
        ],
      );

      test('answers with the address at which the console is', () {
        inFakeTime((rig) {
          ConsoleAddress? found;
          unawaited(rig.app.find(link).then((met) => found = met.address));
          rig.async.flushMicrotasks();
          expect(found, home);
        });
      });

      test('goes past another console that answers first', () {
        inFakeTime((rig) {
          rig.network.consoles[_elsewhere] = ScriptedConsole(
            rig,
            id: 'console-2',
          );
          ConsoleAddress? found;
          unawaited(rig.app.find(link).then((met) => found = met.address));
          rig.async.flushMicrotasks();
          expect(found, home);
        });
      });

      test('does not wait for the addresses that say nothing', () {
        inFakeTime((rig) {
          // The first one it asks.
          final late = rig.network.stall = Completer();
          ConsoleAddress? found;
          unawaited(rig.app.find(link).then((met) => found = met.address));
          rig.async.flushMicrotasks();
          expect(found, home);
          late.complete();
        });
      });

      test('throws $NoConsole when nobody answers', () {
        inFakeTime((rig) {
          rig.network.consoles.clear();
          expect(rig.app.find(link), throwsA(isA<NoConsole>()));
          rig.async.flushMicrotasks();
        });
      });

      test('throws $AnotherConsole when only others answer', () {
        inFakeTime((rig) {
          rig.network.consoles[home] = ScriptedConsole(rig, id: 'console-2');
          expect(
            rig.app.find(link),
            throwsA(
              isA<AnotherConsole>().having(
                (exception) => '$exception',
                'text',
                'AnotherConsole',
              ),
            ),
          );
          rig.async.flushMicrotasks();
        });
      });
    });

    group('pair', () {
      test('keeps the console and links with it', () {
        inFakeTime((rig) {
          rig.documents.documents.clear();
          rig.tokens.tokens.clear();

          unawaited(rig.app.pair(home, code: '123456', deviceName: 'Tablet'));
          rig.wait(400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.known.single.name, 'Segno');
          expect(rig.console.deviceName, 'Tablet');
          expect(rig.tokens.tokens, {'console-1': 'token of install-1'});

          // And after the next start.
          unawaited(rig.app.close());
          rig
            ..app = rig.newApp()
            ..link();
        });
      });

      test('stays with a console that was chosen meanwhile', () {
        inFakeTime((rig) {
          final late = rig.network.stallPair = Completer();
          rig.network.consoles[_elsewhere] = ScriptedConsole(
            rig,
            id: 'console-2',
            name: 'Rehearsal',
          );
          unawaited(
            rig.app.pair(_elsewhere, code: '123456', deviceName: 'Tablet'),
          );
          rig
            ..wait(400)
            ..link();

          late.complete();
          rig.wait(400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.console?.id, 'console-1');
          expect(rig.app.state.known.map((console) => console.id), [
            'console-1',
            'console-2',
          ]);
          expect(rig.tokens.tokens['console-2'], 'token of install-1');
        });
      });

      test('says who did not take the code', () {
        inFakeTime((rig) {
          expect(
            rig.app.pair(home, code: '000000', deviceName: 'Tablet'),
            throwsA(isA<WrongCode>()),
          );
          rig.async.flushMicrotasks();
          expect(rig.app.state, const ConsoleState());
        });
      });

      test('shortens the name of the device to what a console takes', () {
        inFakeTime((rig) {
          unawaited(
            rig.app.pair(
              home,
              code: '123456',
              deviceName: '${'a' * (kMaxDeviceNameLength - 1)}🎸 and more',
            ),
          );
          rig.wait(400);

          expect(rig.console.deviceName, 'a' * (kMaxDeviceNameLength - 1));
        });
      });

      test('links until the app ends on a device that can never read its '
          'secrets again', () {
        inFakeTime((rig) {
          final tokens = _MockTokenStore();
          when(() => tokens.read(any())).thenThrow(const TokenStoreException());
          when(tokens.installId).thenThrow(const TokenStoreException());
          // It takes a secret, and does not give it back.
          when(() => tokens.write(any(), any())).thenAnswer((_) async {});
          unawaited(rig.app.close());
          final app = rig.app = ConsoleRepository(
            link: rig.network,
            discovery: rig.discovery,
            tokens: tokens,
            documents: rig.documents,
            version: '0.1.0',
            language: () => 'en',
            now: () => rig.now,
          );
          unawaited(app.load());
          rig.wait(400);
          // It can be over soon, so the id of this device is not given up yet.
          expect(
            app.pair(home, code: '123456', deviceName: 'Tablet'),
            throwsA(isA<TokenStoreException>()),
          );
          rig.wait(10000);
          expect(app.state.refusal, ConsoleRefusal.unreadable);

          unawaited(app.pair(home, code: '123456', deviceName: 'Tablet'));
          rig.wait(400);
          expect(app.state.link, ConsoleLinkStatus.online);
          expect(app.state.refusal, isNull);

          // Once more, as the same device.
          unawaited(app.pair(home, code: '123456', deviceName: 'Tablet'));
          rig.wait(400);
          expect(app.state.link, ConsoleLinkStatus.online);
          verify(tokens.installId).called(2);
        });
      });

      test('links until the app ends when the system keeps no token', () {
        inFakeTime((rig) {
          final tokens = _MockTokenStore();
          when(() => tokens.read(any())).thenAnswer((_) async => null);
          when(tokens.installId).thenAnswer((_) async => 'install-1');
          when(() => tokens.write(any(), any())).thenAnswer((_) async {});
          unawaited(rig.app.close());
          final app = rig.app = ConsoleRepository(
            link: rig.network,
            discovery: rig.discovery,
            tokens: tokens,
            documents: rig.documents,
            version: '0.1.0',
            language: () => 'en',
            now: () => rig.now,
          );
          unawaited(app.pair(home, code: '123456', deviceName: 'Tablet'));
          rig.wait(400);
          expect(app.state.link, ConsoleLinkStatus.online);
        });
      });

      test('links until the app ends when nothing can be kept', () {
        inFakeTime((rig) {
          final tokens = _MockTokenStore();
          final documents = _MockDocumentStore();
          when(tokens.installId).thenAnswer((_) async => 'install-1');
          when(() => tokens.write(any(), any()))
              .thenThrow(const TokenStoreException());
          when(() => tokens.delete(any()))
              .thenThrow(const TokenStoreException());
          when(() => documents.read(any())).thenAnswer((_) async => null);
          when(() => documents.write(any(), any()))
              .thenThrow(const DocumentStoreException('consoles'));
          unawaited(rig.app.close());
          final app = rig.app = ConsoleRepository(
            link: rig.network,
            discovery: rig.discovery,
            tokens: tokens,
            documents: documents,
            version: '0.1.0',
            language: () => 'en',
            now: () => rig.now,
          );

          unawaited(app.pair(home, code: '123456', deviceName: 'Tablet'));
          rig.wait(400);
          expect(app.state.link, ConsoleLinkStatus.online);
          rig.console.link.end();
          rig.wait(700);
          expect(app.state.link, ConsoleLinkStatus.online);

          unawaited(app.forget('console-1'));
          rig.wait(10);
          expect(app.state, const ConsoleState());
        });
      });
    });

    group('forget', () {
      test('ends the link with that console, and all it said', () {
        inFakeTime((rig) {
          rig.link();

          unawaited(rig.app.forget('console-1'));
          rig.wait(5000);

          expect(rig.app.state, const ConsoleState());
          expect(rig.app.access, isNull);
          expect(rig.app.value<TrackInfo>(_track), isNull);
          expect(rig.console.link.sent.last, const ClientBye());
          expect(rig.tokens.tokens, isEmpty);
          expect(rig.documents.documents['consoles'], '{"consoles":[]}');
        });
      });

      test('leaves the link with another one', () {
        inFakeTime((rig) {
          rig.documents.documents['consoles'] = '''
{"consoles": [
  {"id": "console-1", "name": "Segno", "host": "segno.local", "port": 7346},
  {"id": "console-2", "name": "Two", "host": "10.0.0.9", "port": 7346}
]}''';
          rig.link();
          expect(rig.app.state.known, hasLength(2));

          unawaited(rig.app.forget('console-2'));
          rig.wait(10);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.known.single.id, 'console-1');
        });
      });
    });

    group('during silence', () {
      test('is quiet after 2.5 s, and sends nothing', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.answersClock = false;
          rig.wait(1000);
          rig.console.patch({_track: trackOf(gain: 0.5)});

          rig.wait(2499);
          expect(rig.app.state.link, ConsoleLinkStatus.online);
          rig.wait(1);
          expect(rig.app.state.link, ConsoleLinkStatus.quiet);

          final answer = rig.resultOf(rig.app.send(const Stop()));
          expect(answer, const CommandAnswer.failed());
          expect(rig.console.commands, isEmpty);
          expect(rig.refusals, [CommandReason.failed]);
        });
      });

      test('is online again at the next word', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.answersClock = false;
          rig.wait(3600);
          expect(rig.app.state.link, ConsoleLinkStatus.quiet);

          rig.console.answersClock = true;
          rig.wait(1100);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.console.links, hasLength(1));
          expect(rig.resultOf(rig.app.send(const Stop())), isNull);
          expect(rig.console.commands, hasLength(1));
        });
      });

      test('gives the link up after 6 s', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.answersClock = false;
          rig.wait(10);
          rig.console.patch({_track: trackOf(gain: 0.5)});

          rig.wait(5999);
          expect(rig.console.links.first.ended, isFalse);
          rig.wait(1);
          expect(rig.console.links.first.ended, isTrue);
          expect(rig.app.state.link, ConsoleLinkStatus.connecting);

          rig.console.answersClock = true;
          rig.wait(400);
          expect(rig.app.state.link, ConsoleLinkStatus.online);
        });
      });

      test('gives up a console that never says welcome', () {
        inFakeTime((rig) {
          rig.console.greets = false;
          unawaited(rig.app.load());
          rig.wait(5999);
          expect(rig.app.state.link, ConsoleLinkStatus.connecting);

          rig.wait(1);

          expect(rig.console.links.single.ended, isTrue);
          expect(rig.app.state.link, ConsoleLinkStatus.searching);
        });
      });
    });

    group('when the link ends', () {
      for (final reason in [null, ByeReason.shuttingDown]) {
        test('tries after 0.25, 0.5, 1 and then every 2 s: $reason', () {
          inFakeTime((rig) {
            rig.link();
            rig.network.consoles.clear();
            rig.network.asked.clear();
            final start = rig.now ~/ 1000;

            rig.console.link.end(LinkEnd(reason: reason));
            rig.wait(8000);

            expect(
              [for (final time in rig.network.asked) time - start],
              [250, 750, 1750, 3750, 5750, 7750],
            );
          });
        });
      }

      test('is lost after 5 s, with the last values still there', () {
        inFakeTime((rig) {
          rig.link();
          rig.network.consoles.clear();

          rig.console.link.end();
          rig.wait(4999);
          expect(rig.app.state.link, ConsoleLinkStatus.connecting);
          rig.wait(1);

          expect(rig.app.state.link, ConsoleLinkStatus.lost);
          expect(rig.app.value<TrackInfo>(_track), trackOf());
          expect(rig.app.access, isNotNull);

          rig.network.consoles[home] = rig.console;
          rig.console.state[_track] = trackOf(gain: 0.25);
          rig.wait(2400);
          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.value<TrackInfo>(_track), trackOf(gain: 0.25));
          expect(rig.statuses, [
            ConsoleLinkStatus.connecting,
            ConsoleLinkStatus.online,
            ConsoleLinkStatus.connecting,
            ConsoleLinkStatus.lost,
            ConsoleLinkStatus.online,
          ]);
        });
      });

      test('is not lost when it is back in time', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.link.end();
          rig.wait(10000);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.statuses, isNot(contains(ConsoleLinkStatus.lost)));
        });
      });

      test('tries at once when the app is on the screen again', () {
        inFakeTime((rig) {
          rig.link();
          rig.network.consoles.clear();
          rig.console.link.end();
          rig.wait(8000);
          rig.network.asked.clear();

          unawaited(rig.app.resumed());
          rig.wait(250);

          expect(rig.network.asked, hasLength(2));
        });
      });

      test('tries at once when a console is seen again', () {
        inFakeTime((rig) {
          rig.link();
          rig.network.consoles.clear();
          rig.console.link.end();
          rig.wait(7800);

          rig.network.consoles[home] = rig.console;
          rig.discovery.there = const [
            FoundConsole(name: 'segno', host: 'segno.local', port: 7346),
          ];
          rig.wait(20);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
        });
      });

      test('says that it was turned off until it is on again', () {
        inFakeTime((rig) {
          rig.link();
          rig.network.consoles.clear();
          rig.console.link
            ..say(const ServerBye(ByeReason.turnedOff))
            ..end(const LinkEnd(reason: ByeReason.turnedOff));
          rig.wait(8000);
          expect(rig.app.state.link, ConsoleLinkStatus.refused);
          expect(rig.app.state.refusal, ConsoleRefusal.turnedOff);

          rig.network.consoles[home] = rig.console;
          rig.wait(2400);

          expect(rig.app.state.link, ConsoleLinkStatus.online);
          expect(rig.app.state.refusal, isNull);
        });
      });

      for (final (end, refusal) in [
        (const LinkEnd(reason: ByeReason.replaced), ConsoleRefusal.replaced),
        (
          const LinkEnd(
            reason: ByeReason.wrongVersion,
            protocol: kCompanionProtocolVersion + 1,
          ),
          ConsoleRefusal.appTooOld,
        ),
        (
          const LinkEnd(reason: ByeReason.wrongVersion, protocol: 0),
          ConsoleRefusal.consoleTooOld,
        ),
      ]) {
        test('stops until the player connects: ${refusal.name}', () {
          inFakeTime((rig) {
            rig.link();
            rig.console.link.end(end);
            rig.wait(20000);
            unawaited(rig.app.resumed());
            rig.wait(1000);

            expect(rig.app.state.link, ConsoleLinkStatus.refused);
            expect(rig.app.state.refusal, refusal);
            expect(rig.console.links, hasLength(1));

            unawaited(rig.app.connect(rig.app.state.console!.address));
            rig.wait(400);
            expect(rig.app.state.link, ConsoleLinkStatus.online);
          });
        });
      }

      test('stops and forgets the pairing when the console did', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.link.end(const LinkEnd(reason: ByeReason.forgotten));
          rig.wait(20000);

          expect(rig.app.state.refusal, ConsoleRefusal.forgotten);
          expect(rig.app.state.console?.name, 'Segno');
          expect(rig.app.state.known, isEmpty);
          expect(rig.app.access, isNull);
          expect(rig.tokens.tokens, isEmpty);
          expect(rig.console.links, hasLength(1));
        });
      });

      test('stops when the console does not know the token', () {
        inFakeTime((rig) {
          rig.console.refusal = const UnknownDevice();
          unawaited(rig.app.load());
          rig.wait(20000);

          expect(rig.app.state.refusal, ConsoleRefusal.forgotten);
          expect(rig.network.accesses, hasLength(1));
        });
      });

      test('tries every 10 s while too many devices are connected', () {
        inFakeTime((rig) {
          rig.console.refusal = const TooManyDevices();
          unawaited(rig.app.load());
          rig.wait(9900);
          expect(rig.app.state.refusal, ConsoleRefusal.tooManyDevices);
          expect(rig.network.accesses, hasLength(1));
          rig.wait(10100);
          expect(rig.network.accesses, hasLength(3));

          // Then it is switched off.
          rig.network.consoles.clear();
          rig.wait(10000);
          expect(rig.app.state.link, ConsoleLinkStatus.searching);
        });
      });

      test('is lost when it is gone after it was full', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.refusal = const TooManyDevices();
          rig.console.link.end();
          rig.wait(1000);
          expect(rig.app.state.refusal, ConsoleRefusal.tooManyDevices);

          rig.network.consoles.clear();
          rig.wait(10000);

          expect(rig.app.state.link, ConsoleLinkStatus.lost);
        });
      });

      test('gives up after five more tries that made no sense either', () {
        inFakeTime((rig) {
          rig.console.refusal = const BadReply();
          unawaited(rig.app.load());
          rig.wait(9900);
          expect(rig.network.accesses, hasLength(5));
          expect(rig.app.state.link, ConsoleLinkStatus.connecting);

          rig.wait(20000);

          expect(rig.network.accesses, hasLength(6));
          expect(rig.app.state.link, ConsoleLinkStatus.refused);
          expect(rig.app.state.refusal, ConsoleRefusal.misunderstood);
        });
      });

      test('forgives bad messages between long links', () {
        inFakeTime((rig) {
          rig.link();
          for (var time = 0; time < 8; time++) {
            rig.wait(10000);
            rig.console.link.end(const LinkEnd(reason: ByeReason.badMessage));
            rig.wait(2400);
            expect(rig.app.state.link, ConsoleLinkStatus.online);
          }
        });
      });

      test('drops a link whose console talks before it said welcome', () {
        for (final early in const [
          Snapshot(revision: 1, state: {}),
          Patch(revision: 1, state: {}),
        ]) {
          inFakeTime((rig) {
            rig.console.greets = false;
            unawaited(rig.app.load());
            rig.wait(10);
            rig.console.link.say(early);
            expect(rig.console.link.ended, isTrue);

            rig.console.greets = true;
            rig.wait(2400);
            expect(rig.app.state.link, ConsoleLinkStatus.online);
          });
        }
      });

      test('drops a link whose console sends changes before the state', () {
        inFakeTime((rig) {
          rig.console.greets = false;
          unawaited(rig.app.load());
          rig.wait(10);
          rig.console.link.say(const Welcome(consoleName: '', boot: 'b'));

          rig.console.link.say(const Patch(revision: 1, state: {}));

          expect(rig.console.link.ended, isTrue);
        });
      });
    });

    group('values', () {
      test('are the ones of the newest message, for each who watches', () {
        inFakeTime((rig) {
          final heard = <double?>[];
          final sub = rig.app
              .watchValue<TrackInfo>(_track)
              .listen((track) => heard.add(track?.gain));
          rig.link();

          rig.console
            ..patch({_track: trackOf(gain: 0.5)})
            ..patch({StateKeys.transport: transportOf(bpm: 90)})
            ..patch({_track: trackOf(gain: 0.5)})
            ..patch({_track: null});
          rig.wait(0);

          expect(heard, [null, 1, 0.5, null]);
          expect(rig.app.value<TrackInfo>(_track), isNull);
          expect(rig.app.value<TransportInfo>(StateKeys.transport)?.bpm, 90);
          unawaited(sub.cancel());
        });
      });

      test('are gone when a new link does not have them', () {
        inFakeTime((rig) {
          rig.link();
          rig.console.state.remove(_track);
          rig.console.link.end();
          rig.wait(700);

          expect(rig.app.value<TrackInfo>(_track), isNull);
        });
      });

      test('has the inputs in order, and says when one comes or goes', () {
        inFakeTime((rig) {
          rig.console.state[StateKeys.input(32)] = inputOf();
          rig.console.state[StateKeys.input(1)] = inputOf();
          final heard = <List<int>>[];
          final sub = rig.app.inputs.listen(heard.add);
          rig.link();

          rig.console
            ..patch({StateKeys.input(1): inputOf(gain: 0.5)})
            ..patch({StateKeys.input(0): inputOf()})
            ..patch({StateKeys.input(32): null});
          rig.wait(0);

          expect(heard, [
            <int>[],
            [1, 32],
            [0, 1, 32],
            [0, 1],
          ]);
          unawaited(sub.cancel());
        });
      });

      test('passes the levels on', () {
        inFakeTime((rig) {
          final heard = <LiveLevels>[];
          rig.app.levels.listen(heard.add);
          rig.link();
          const levels = LiveLevels(tracks: [9], inputs: {0: 200});

          rig.console.link.say(const Meters(levels));
          rig.wait(0);

          expect(heard, [levels]);
        });
      });
    });

    group('show', () {
      test('tells each link what the player looks at', () {
        inFakeTime((rig) {
          rig.app
            ..show(CompanionPage.sounds)
            ..showBoard('track:0');
          rig.link();
          rig.app
            ..showBoard('track:0')
            ..show(CompanionPage.mix);
          List<Watch> watched() => [
            ...rig.console.link.sent.whereType<Watch>(),
          ];
          expect(watched(), const [
            Watch(CompanionPage.sounds, board: 'track:0'),
            Watch(CompanionPage.mix),
          ]);

          rig.console.link.end();
          rig.wait(700);

          expect(watched(), const [Watch(CompanionPage.mix)]);
        });
      });

      test(
        'keeps the chosen board for Sounds, and asks for none beside it',
        () {
          inFakeTime((rig) {
            rig.link();
            rig.app
              ..show(CompanionPage.mix)
              ..showBoard('input:1')
              ..show(CompanionPage.sounds);

            expect(rig.console.link.sent.whereType<Watch>(), const [
              Watch(CompanionPage.mix),
              Watch(CompanionPage.sounds, board: 'input:1'),
            ]);
          });
        },
      );
    });

    group('found', () {
      test('has the consoles on the network, only while someone looks', () {
        inFakeTime((rig) {
          const console = FoundConsole(name: 'a', host: '10.0.0.1', port: 1);
          rig.discovery.there = const [console];
          final heard = <List<FoundConsole>>[];

          final sub = rig.app.found.listen(heard.add);
          rig.wait(0);
          expect(heard, [
            [console],
          ]);
          unawaited(sub.cancel());

          expect(rig.discovery.searching, isFalse);
        });
      });
    });

    group('hello', () {
      test('asks without a link, and says when nobody is there', () {
        inFakeTime((rig) {
          expect(rig.resultOf(rig.app.hello(home))?.consoleId, 'console-1');
          expect(rig.app.hello(_elsewhere), throwsA(isA<LinkException>()));
          rig.wait(0);
          expect(rig.app.state, const ConsoleState());
        });
      });
    });
  });
}
