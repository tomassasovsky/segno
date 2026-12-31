import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_link_client/testing.dart';
import 'package:test/test.dart';

const _segno = ConsoleAddress('segno.local', kCompanionPort);
const _hello = ClientHello(app: '0.1.0', language: 'en');
const _file = TakeFileInfo(name: 'master-001.wav', bytes: 8, etag: '"1"');

/// Asks [client] for everything at [address].
List<Future<Object?> Function()> _calls(
  ConsoleLinkClient client,
  ConsoleAddress address,
) {
  final access = ConsoleAccess(
    address: address,
    consoleId: 'console-1',
    token: 'secret-token',
  );
  return [
    () => client.hello(address),
    () => client.pair(
      address,
      code: '123456',
      deviceName: 'Phone',
      installId: 'install-1',
    ),
    () => client.open(access, hello: _hello),
    () => client.takeFiles(access, 'take-1'),
    () => client.takePeaks(access, 'take-1'),
    () => client
        .download(access, takeId: 'take-1', file: _file, to: '/tmp/x')
        .last,
    () => client.takePedals(access, 'take-1', language: 'en'),
    () => client.setTakePedals(
      access,
      'take-1',
      track: 'track:0',
      ask: const PedalsAsk({}),
      language: 'en',
    ),
    () => client.remade(access, 'take-1', track: 'track:0', name: 'a'),
    () => client
        .remadePiece(access, 'take-1', track: 'track:0', name: 'a', piece: 0)
        .last,
  ];
}

void main() {
  group(ConsoleAccess, () {
    test('is another one for another token or another console', () {
      const access = ConsoleAccess(
        address: _segno,
        consoleId: 'console-1',
        token: 'secret-token',
      );
      final again = ConsoleAccess(
        address: ConsoleAddress(_segno.host, _segno.port),
        consoleId: 'console-1',
        token: 'secret-token',
      );

      expect(again, access);
      expect(
        const ConsoleAccess(
          address: _segno,
          consoleId: 'console-1',
          token: 'other-token',
        ),
        isNot(access),
      );
      expect(
        const ConsoleAccess(
          address: _segno,
          consoleId: 'console-2',
          token: 'secret-token',
        ),
        isNot(access),
      );
    });

    test('never prints its token', () {
      const access = ConsoleAccess(
        address: _segno,
        consoleId: 'console-1',
        token: 'secret-token',
      );

      expect('$access', contains('segno.local'));
      expect('$access', isNot(contains('secret-token')));
    });
  });

  group(LinkException, () {
    test('prints its own name', () {
      for (final create in <LinkException Function()>[
        NoConsole.new,
        UnknownDevice.new,
        WrongCode.new,
        PairingClosed.new,
        SlowDown.new,
        TooManyDevices.new,
        NotFound.new,
        TakeRunning.new,
        StillPlaying.new,
        NoSpace.new,
        BadReply.new,
      ]) {
        final exception = create();
        expect('$exception', '${exception.runtimeType}');
      }
    });
  });

  group(RoutingConsoleLinkClient, () {
    test('sends every call to the client of its address', () async {
      final socket = FakeConsoleLinkClient(name: 'socket')
        ..pedals = const TakePedalsReply({
          'track:0': TakeBoard(
            board: BoardInfo(sound: BoardSound(changed: false), runs: []),
            knobs: KnobsInfo({}),
          ),
        });
      final pretend = FakeConsoleLinkClient(name: 'pretend');
      final client = RoutingConsoleLinkClient(socket: socket, pretend: pretend);

      expect((await client.hello(_segno)).consoleId, 'socket');
      expect((await client.hello(ConsoleAddress.pretend)).consoleId, 'pretend');

      pretend.refusal = const NotFound();
      for (final call in _calls(client, _segno)) {
        await expectLater(call(), completes);
      }
      for (final call in _calls(client, ConsoleAddress.pretend)) {
        await expectLater(call(), throwsA(isA<NotFound>()));
      }
      expect(socket.links, hasLength(1));
      expect(pretend.links, isEmpty);
    });
  });

  group(FakeConsoleLinkClient, () {
    test('gives the test each link it opens', () async {
      final client = FakeConsoleLinkClient();
      final paired = await client.pair(
        _segno,
        code: '123456',
        deviceName: 'Phone',
        installId: 'install-1',
      );
      final link = await client.open(
        ConsoleAccess(
          address: _segno,
          consoleId: paired.consoleId,
          token: paired.reply.token,
        ),
        hello: _hello,
      );

      expect(client.links, [link]);
      expect(client.links.single.sent, [_hello]);
    });
  });

  group(FakeConsoleLink, () {
    test('carries both ways until it ends', () async {
      final link = FakeConsoleLink();
      final heard = <ServerMessage>[];
      link.messages.listen(heard.add);

      link
        ..send(_hello)
        ..say(const ServerBye(ByeReason.turnedOff))
        ..end(const LinkEnd(reason: ByeReason.turnedOff))
        ..send(const ClientBye());
      await link.close();

      expect(link.sent, [_hello]);
      expect(heard, [const ServerBye(ByeReason.turnedOff)]);
      expect(link.ended, isTrue);
      expect(await link.done, const LinkEnd(reason: ByeReason.turnedOff));
    });

    test('says goodbye when the app closes it', () async {
      final link = FakeConsoleLink();
      await link.close();

      expect(link.sent, [const ClientBye()]);
      expect(await link.done, const LinkEnd(reason: ByeReason.closing));
      expect(await link.done, isNot(const LinkEnd()));
    });
  });
}
