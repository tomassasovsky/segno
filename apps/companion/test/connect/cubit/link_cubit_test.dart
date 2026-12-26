import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockConsole extends Mock implements ConsoleRepository;

const _known = KnownConsole(
  id: 'a',
  name: 'Segno',
  address: ConsoleAddress('192.168.1.20', 7346),
);

RigInfo _rig({required bool running, bool starting = false}) => RigInfo(
  running: running,
  starting: starting,
  mode: LooperMode.multi,
  takeArmed: false,
  busy: false,
  trackCount: 8,
);

void main() {
  group(LinkCubit, () {
    late _MockConsole console;
    late StreamController<ConsoleState> states;
    late StreamController<RigInfo?> rig;
    late StreamController<CommandReason> refusals;

    setUp(() {
      console = _MockConsole();
      states = StreamController();
      rig = StreamController();
      refusals = StreamController();
      when(() => console.state).thenReturn(const ConsoleState());
      when(() => console.states).thenAnswer((_) => states.stream);
      when(() => console.watchValue<RigInfo>(StateKeys.rig))
          .thenAnswer((_) => rig.stream);
      when(() => console.refusals).thenAnswer((_) => refusals.stream);
      when(console.load).thenAnswer((_) async {});
      when(console.resumed).thenAnswer((_) async {});
      when(() => console.connect(_known.address)).thenAnswer((_) async {});
      when(() => console.connect(ConsoleAddress.pretend))
          .thenAnswer((_) async {});
    });

    LinkCubit build() => LinkCubit(console: console);

    LinkFace faceOf(ConsoleLinkStatus link, {bool hasValues = false}) =>
        LinkState(
          isReady: true,
          console: ConsoleState(link: link),
          hasValues: hasValues,
        ).face;

    test('says that there is no console only once it was read', () {
      expect(const LinkState().face, LinkFace.starting);
      expect(faceOf(ConsoleLinkStatus.none), LinkFace.off);
    });

    test('shows old values while the link opens again, and none before the '
        'first', () {
      expect(faceOf(ConsoleLinkStatus.connecting), LinkFace.connecting);
      expect(
        faceOf(ConsoleLinkStatus.connecting, hasValues: true),
        LinkFace.waiting,
      );
      expect(faceOf(ConsoleLinkStatus.quiet), LinkFace.waiting);
      expect(faceOf(ConsoleLinkStatus.online), LinkFace.live);
      expect(faceOf(ConsoleLinkStatus.lost, hasValues: true), LinkFace.off);
    });

    blocTest<LinkCubit, LinkState>(
      'reads the consoles when the app starts',
      build: build,
      act: (link) => link.start(),
      expect: () => [const LinkState(isReady: true)],
      verify: (_) => verify(console.load).called(1),
    );

    blocTest<LinkCubit, LinkState>(
      'says that the sound is off, and not while it starts',
      build: build,
      act: (_) => rig
        ..add(_rig(running: false))
        ..add(_rig(running: false, starting: true))
        ..add(null),
      expect: () => const [
        LinkState(hasValues: true, isSilent: true),
        LinkState(hasValues: true),
        LinkState(),
      ],
    );

    blocTest<LinkCubit, LinkState>(
      'tells the same refusal twice as two',
      setUp: () =>
          when(() => console.state)
              .thenReturn(const ConsoleState(link: ConsoleLinkStatus.online)),
      build: build,
      act: (_) => refusals
        ..add(CommandReason.locked)
        ..add(CommandReason.locked),
      expect: () => [
        for (final number in [1, 2])
          isA<LinkState>().having(
            (state) => state.refusal,
            'refusal',
            LinkRefusal(
              number: number,
              reason: CommandReason.locked,
              wasOnline: true,
            ),
          ),
      ],
    );

    blocTest<LinkCubit, LinkState>(
      'tries the chosen console again',
      build: build,
      act: (link) async {
        states.add(
          const ConsoleState(
            link: ConsoleLinkStatus.refused,
            refusal: ConsoleRefusal.replaced,
            console: _known,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await link.tryAgain();
      },
      verify: (_) => verify(() => console.connect(_known.address)).called(1),
    );

    blocTest<LinkCubit, LinkState>(
      'links with the console that the app plays itself',
      build: build,
      act: (link) => link.tryPretend(),
      verify: (_) =>
          verify(() => console.connect(ConsoleAddress.pretend)).called(1),
    );

    blocTest<LinkCubit, LinkState>(
      'measures the link anew when the app is back',
      build: build,
      act: (link) => link.resumed(),
      verify: (_) => verify(console.resumed).called(1),
    );
  });
}
