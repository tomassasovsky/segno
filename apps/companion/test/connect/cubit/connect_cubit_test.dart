import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockConsole extends Mock implements ConsoleRepository;

class _MockClock extends Mock implements ConsoleClock;

const _address = ConsoleAddress('192.168.1.20', 7346);
const _known = KnownConsole(id: 'a', name: 'Segno', address: _address);
const _found = FoundConsole(name: 'segno', host: '192.168.1.20', port: 7346);
final _link = PairingLink(
  consoleId: 'a1' * 32,
  code: '123456',
  addresses: [(host: _address.host, port: _address.port)],
);
const _online = ConsoleState(
  link: ConsoleLinkStatus.online,
  console: _known,
  known: [_known],
);

void main() {
  group(ConnectCubit, () {
    late _MockConsole console;
    late _MockClock clock;
    late StreamController<ConsoleState> states;
    late StreamController<List<FoundConsole>> found;

    setUpAll(() {
      registerFallbackValue(_address);
      registerFallbackValue(_link);
    });

    setUp(() {
      console = _MockConsole();
      clock = _MockClock();
      when(() => console.clock).thenReturn(clock);
      states = StreamController();
      found = StreamController();
      when(() => console.state).thenReturn(const ConsoleState());
      when(() => console.states).thenAnswer((_) => states.stream);
      when(() => console.found).thenAnswer((_) => found.stream);
      when(() => console.connect(any())).thenAnswer((_) async {});
      when(() => console.forget(any())).thenAnswer((_) async {});
    });

    ConnectCubit build() => ConnectCubit(console: console);

    void answers({String id = 'a', int protocol = kCompanionProtocolVersion}) =>
        when(() => console.hello(any())).thenAnswer(
          (_) async => (
            consoleId: id,
            reply: HelloReply(
              consoleName: 'Segno',
              pairing: true,
              protocol: protocol,
            ),
          ),
        );

    void pairs(Future<void> Function() answer) => when(
      () => console.pair(
        any(),
        code: any(named: 'code'),
        deviceName: any(named: 'deviceName'),
      ),
    ).thenAnswer((_) => answer());

    Matcher at({
      ConsoleAddress? pairing,
      ConnectTrouble? trouble,
      bool isScanning = false,
    }) => isA<ConnectState>()
        .having((state) => state.isBusy, 'isBusy', isFalse)
        .having((state) => state.isScanning, 'isScanning', isScanning)
        .having((state) => state.pairing, 'pairing', pairing)
        .having((state) => state.trouble, 'trouble', trouble);

    final busy = isA<ConnectState>().having(
      (state) => state.isBusy,
      'isBusy',
      isTrue,
    );

    blocTest<ConnectCubit, ConnectState>(
      'asks a new console for its code',
      setUp: answers,
      build: build,
      act: (connect) => connect.choose(_address),
      expect: () => [busy, at(pairing: _address)],
      verify: (_) => verifyNever(() => console.connect(any())),
    );

    blocTest<ConnectCubit, ConnectState>(
      'needs no code for a console it knows, and is done once that is online',
      setUp: () {
        answers();
        when(() => console.state).thenReturn(
          const ConsoleState(link: ConsoleLinkStatus.lost, known: [_known]),
        );
      },
      build: build,
      act: (connect) async {
        await connect.choose(_address);
        states.add(_online);
      },
      expect: () => [
        busy,
        at(),
        const ConnectState(console: _online, isDone: true),
      ],
      verify: (_) => verify(() => console.connect(_address)).called(1),
    );

    blocTest<ConnectCubit, ConnectState>(
      'is not done by a link that nobody asked for here',
      build: build,
      act: (_) => states.add(_online),
      expect: () => [const ConnectState(console: _online)],
    );

    for (final (protocol, trouble) in const [
      (kCompanionProtocolVersion + 1, ConnectTrouble.appTooOld),
      (kCompanionProtocolVersion - 1, ConnectTrouble.consoleTooOld),
    ]) {
      blocTest<ConnectCubit, ConnectState>(
        'says which side to update for version $protocol',
        setUp: () => answers(protocol: protocol),
        build: build,
        act: (connect) => connect.choose(_address),
        expect: () => [busy, at(trouble: trouble)],
      );
    }

    for (final (exception, announces, trouble) in const [
      (NoConsole(), false, ConnectTrouble.noAnswer),
      (NoConsole(), true, ConnectTrouble.turnedOff),
      (BadReply(), false, ConnectTrouble.notSegno),
    ]) {
      blocTest<ConnectCubit, ConnectState>(
        'says $trouble for $exception, announced: $announces',
        setUp: () => when(() => console.hello(any())).thenThrow(exception),
        seed: () => ConnectState(found: [if (announces) _found]),
        build: build,
        act: (connect) => connect.choose(_address),
        expect: () => [busy, at(trouble: trouble)],
      );
    }

    blocTest<ConnectCubit, ConnectState>(
      'asks nobody for what is no address',
      build: build,
      act: (connect) => connect.chooseTyped('my segno'),
      expect: () => [at(trouble: ConnectTrouble.badAddress)],
      verify: (_) => verifyNever(() => console.hello(any())),
    );

    blocTest<ConnectCubit, ConnectState>(
      'drops the answer of a console that is not wanted any more',
      setUp: () => when(() => console.hello(any())).thenAnswer(
        (_) => Future.delayed(
          const Duration(milliseconds: 5),
          () => throw const NoConsole(),
        ),
      ),
      build: build,
      act: (connect) async {
        final asked = connect.choose(_address);
        await connect.tryPretend();
        await asked;
      },
      expect: () => [busy, at()],
      verify: (_) =>
          verify(() => console.connect(ConsoleAddress.pretend)).called(1),
    );

    blocTest<ConnectCubit, ConnectState>(
      'pairs with the code, as this device',
      setUp: () => pairs(() async {}),
      seed: () => const ConnectState(pairing: _address),
      build: build,
      act: (connect) async {
        await connect.pair(code: '123456', deviceName: 'iPad');
        states.add(_online);
      },
      expect: () => [
        busy,
        at(),
        const ConnectState(console: _online, isDone: true),
      ],
      verify: (_) => verify(
        () => console.pair(_address, code: '123456', deviceName: 'iPad'),
      ).called(1),
    );

    for (final (exception, trouble) in const <(Exception, ConnectTrouble)>[
      (WrongCode(), ConnectTrouble.wrongCode),
      (PairingClosed(), ConnectTrouble.noCodeShown),
      (SlowDown(), ConnectTrouble.tooFast),
      (NoConsole(), ConnectTrouble.noAnswer),
      (BadReply(), ConnectTrouble.notSegno),
      (TokenStoreException(), ConnectTrouble.notKept),
    ]) {
      blocTest<ConnectCubit, ConnectState>(
        'stays at the code and says $trouble for $exception',
        setUp: () => pairs(() async => throw exception),
        seed: () => const ConnectState(pairing: _address),
        build: build,
        act: (connect) => connect.pair(code: '123456', deviceName: 'iPad'),
        expect: () => [busy, at(pairing: _address, trouble: trouble)],
      );
    }

    group('scanning', () {
      const scanning = ConnectState(isScanning: true);

      Future<void> scan(ConnectCubit connect, [String? text]) =>
          connect.scanned(text ?? _link.text, deviceName: 'iPad');

      void finds({int protocol = kCompanionProtocolVersion}) =>
          when(() => console.find(any())).thenAnswer(
            (_) async => (
              address: _address,
              reply: HelloReply(
                consoleName: 'Segno',
                pairing: true,
                protocol: protocol,
              ),
            ),
          );

      blocTest<ConnectCubit, ConnectState>(
        'starts and ends when the player says so',
        build: build,
        act: (connect) => connect
          ..scan()
          ..back(),
        expect: () => [at(isScanning: true), at()],
      );

      blocTest<ConnectCubit, ConnectState>(
        'pairs with the console whose code it read, as this device',
        setUp: () {
          finds();
          pairs(() async {});
        },
        seed: () => scanning,
        build: build,
        act: (connect) async {
          await scan(connect);
          states.add(_online);
        },
        expect: () => [
          busy.having((state) => state.isScanning, 'isScanning', isTrue),
          at(),
          const ConnectState(console: _online, isDone: true),
        ],
        verify: (_) => verifyInOrder([
          () => console.find(_link),
          () => console.pair(_address, code: '123456', deviceName: 'iPad'),
        ]),
      );

      blocTest<ConnectCubit, ConnectState>(
        'takes no notice of any other code',
        seed: () => scanning,
        build: build,
        act: (connect) => scan(connect, 'https://example.com'),
        expect: () => <ConnectState>[],
        verify: (_) => verifyNever(() => console.find(any())),
      );

      blocTest<ConnectCubit, ConnectState>(
        'takes no code that comes after the player left',
        build: build,
        act: scan,
        expect: () => <ConnectState>[],
        verify: (_) => verifyNever(() => console.find(any())),
      );

      blocTest<ConnectCubit, ConnectState>(
        'says to update the app for the code of a newer console',
        seed: () => scanning,
        build: build,
        act: (connect) => scan(connect, 'segno:pair?v=2'),
        expect: () => [at(isScanning: true, trouble: ConnectTrouble.appTooOld)],
      );

      blocTest<ConnectCubit, ConnectState>(
        'says to update the console that is older',
        setUp: () => finds(protocol: kCompanionProtocolVersion - 1),
        seed: () => scanning,
        build: build,
        act: scan,
        expect: () => [
          busy,
          at(isScanning: true, trouble: ConnectTrouble.consoleTooOld),
        ],
      );

      for (final (exception, trouble) in const <(Exception, ConnectTrouble)>[
        (NoConsole(), ConnectTrouble.noAnswer),
        (AnotherConsole(), ConnectTrouble.anotherConsole),
      ]) {
        blocTest<ConnectCubit, ConnectState>(
          'goes on and says $trouble for $exception',
          setUp: () => when(() => console.find(any())).thenThrow(exception),
          seed: () => scanning,
          build: build,
          act: scan,
          expect: () => [busy, at(isScanning: true, trouble: trouble)],
        );
      }

      for (final (exception, trouble) in const <(Exception, ConnectTrouble)>[
        (WrongCode(), ConnectTrouble.oldCode),
        (PairingClosed(), ConnectTrouble.oldCode),
        (SlowDown(), ConnectTrouble.tooFast),
      ]) {
        blocTest<ConnectCubit, ConnectState>(
          'goes on and says $trouble when pairing ends with $exception',
          setUp: () {
            finds();
            pairs(() async => throw exception);
          },
          seed: () => scanning,
          build: build,
          act: scan,
          expect: () => [busy, at(isScanning: true, trouble: trouble)],
        );
      }

      blocTest<ConnectCubit, ConnectState>(
        'goes on with the code that the console showed meanwhile',
        setUp: () {
          finds();
          pairs(() async {});
          when(() => console.pair(any(), code: '123456', deviceName: 'iPad'))
              .thenThrow(const WrongCode());
        },
        seed: () => scanning,
        build: build,
        act: (connect) async {
          final scanned = scan(connect);
          await scan(
            connect,
            _link.text.replaceFirst('code=123456', 'code=654321'),
          );
          await scanned;
        },
        expect: () => [
          busy,
          at(isScanning: true, trouble: ConnectTrouble.oldCode),
          busy,
          at(),
        ],
        verify: (_) => verify(
          () => console.pair(_address, code: '654321', deviceName: 'iPad'),
        ).called(1),
      );

      blocTest<ConnectCubit, ConnectState>(
        'tries a code once, also when the camera reads it again meanwhile',
        setUp: () {
          finds();
          pairs(() async => throw const WrongCode());
        },
        seed: () => scanning,
        build: build,
        act: (connect) => Future.wait([scan(connect), scan(connect)]),
        expect: () => [
          busy,
          at(isScanning: true, trouble: ConnectTrouble.oldCode),
        ],
      );

      test('pairs with nobody once the page is closed', () async {
        finds();
        final connect = build()..scan();
        final scanned = scan(connect);
        await connect.close();
        await scanned;
        verifyNever(
          () => console.pair(
            any(),
            code: any(named: 'code'),
            deviceName: any(named: 'deviceName'),
          ),
        );
      });

      blocTest<ConnectCubit, ConnectState>(
        'pairs with nobody once the player went back',
        setUp: finds,
        seed: () => scanning,
        build: build,
        act: (connect) async {
          final scanned = scan(connect);
          connect.back();
          await scanned;
        },
        expect: () => [busy, at()],
        verify: (_) => verifyNever(
          () => console.pair(
            any(),
            code: any(named: 'code'),
            deviceName: any(named: 'deviceName'),
          ),
        ),
      );

      blocTest<ConnectCubit, ConnectState>(
        'asks for the digits of the one console on the network instead',
        setUp: answers,
        seed: () => const ConnectState(isScanning: true, found: [_found]),
        build: build,
        act: (connect) => connect.typeInstead(),
        expect: () => [busy, at(pairing: _address)],
      );

      blocTest<ConnectCubit, ConnectState>(
        'goes back to the consoles instead when there is not just one',
        seed: () => scanning,
        build: build,
        act: (connect) => connect.typeInstead(),
        expect: () => [at()],
      );
    });

    test('starts at the code of a console that forgot this device', () async {
      when(() => console.state).thenReturn(
        const ConsoleState(
          link: ConsoleLinkStatus.refused,
          refusal: ConsoleRefusal.forgotten,
          console: _known,
        ),
      );
      final connect = build();
      expect(connect.state.pairing, _address);

      connect.back();
      expect(connect.state.pairing, isNull);
      connect.pairAgain();
      expect(connect.state.pairing, _address);
      await connect.close();
    });

    test('lists a console once that is known and on the network', () {
      const other = FoundConsole(name: 'segno-2', host: '10.0.0.2', port: 7346);
      const state = ConnectState(
        console: ConsoleState(known: [_known]),
        found: [_found, other],
      );
      expect(state.strangers, [other]);
    });

    testWidgets('has looked long after ten seconds', (tester) async {
      final connect = build();
      await tester.pump(const Duration(seconds: 9));
      expect(connect.state.lookedLong, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(connect.state.lookedLong, isTrue);
      await connect.close();
    });

    testWidgets('says every second how long the link takes, and no longer '
        'when nobody knows', (tester) async {
      when(() => clock.delay).thenReturn((usual: 9000, slowest: 12000));
      final connect = build();
      expect(connect.state.delay, (usual: 9000, slowest: 12000));

      when(() => clock.delay).thenReturn((usual: 9000, slowest: 80000));
      await tester.pump(const Duration(seconds: 1));
      expect(connect.state.delay, (usual: 9000, slowest: 80000));

      when(() => clock.delay).thenReturn(null);
      states.add(const ConsoleState(link: ConsoleLinkStatus.lost));
      await tester.pump();
      expect(connect.state.delay, isNull);
      await connect.close();
    });
  });
}
