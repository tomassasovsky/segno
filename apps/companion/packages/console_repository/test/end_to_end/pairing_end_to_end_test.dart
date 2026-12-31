import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/both_ends.dart';
import 'helpers/machine_in_between.dart';

void main() {
  group('$ConsoleRepository pairs', () {
    late BothEnds ends;
    late Device tablet;

    setUp(() async {
      ends = await BothEnds.start();
      tablet = ends.device('tablet');
      ends.repository.openPairing();
    });

    /// Pairs through a machine that reads the connections of [takes]: the first
    /// is the start, the others are the end and its repeats.
    Future<(MachineInBetween, Object?)> pairThrough({
      required Set<int> takes,
    }) async {
      final machine = await MachineInBetween.before(
        ends.server.port!,
        takes: takes,
      );
      addTearDown(machine.close);
      Object? refusal;
      try {
        await tablet.app.pair(
          ConsoleAddress('127.0.0.1', machine.port),
          code: ends.repository.state.code!,
          deviceName: 'A device',
        );
      } on LinkException catch (exception) {
        refusal = exception;
      }
      return (machine, refusal);
    }

    void expectNothingGiven() {
      expect(ends.repository.state.devices, isEmpty);
      expect(tablet.tokens.tokens, isEmpty);
      expect(tablet.app.access, isNull);
    }

    test('through a machine that only passes on what it cannot read', () async {
      final (machine, refusal) = await pairThrough(takes: {});

      expect(refusal, isNull);
      expect(machine.read, isEmpty);
      expect(ends.repository.state.devices, hasLength(1));
    });

    test('not through one that reads the start', () async {
      final (machine, refusal) = await pairThrough(takes: {1});

      expect(machine.read, contains('/pair/start'));
      expect(machine.read, isNot(contains(ends.repository.state.code)));
      // The app goes on only with the certificate that it saw first.
      expect(refusal, isA<NoConsole>());
      expectNothingGiven();
    });

    test('not through one that reads only the end', () async {
      final (machine, refusal) = await pairThrough(takes: {2, 3, 4});

      expect(refusal, isA<NoConsole>());
      expect(machine.connections, 4);
      expect(machine.read, isEmpty);
      expectNothingGiven();
    });

    test('not through one that reads everything', () async {
      final (machine, refusal) = await pairThrough(takes: {1, 2, 3, 4});

      expect(refusal, isA<WrongCode>());
      expect(machine.read, contains('/pair/finish'));
      expect(machine.read, isNot(contains(ends.repository.state.code)));
      expect(machine.read, isNot(contains('token')));
      expectNothingGiven();
    });
  });
}
