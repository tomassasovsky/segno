import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';

class _MockSessionRepository extends Mock implements SessionRepository;

void main() {
  final [missing, damaged] = repairRecordings;
  const usbCopy = AudioCopy(
    path: '/usb/Segno/Sessions/s-a/audio/b.wav',
    sessionName: 'Evening loop',
    onDrive: true,
  );
  late SessionRepository sessions;
  late FakeDrive drive;

  setUpAll(() => registerFallbackValue(missing));

  setUp(() {
    sessions = _MockSessionRepository();
    when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenAnswer((_) async => const [internalCopy, usbCopy]);
    when(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    ).thenAnswer((_) async {});
    drive = FakeDrive('/usb', storageIo: FakeStorageIo());
  });

  tearDown(() => drive.close());

  SessionRepairCubit build([
    List<AudioToRepair> recordings = repairRecordings,
  ]) => SessionRepairCubit(
    sessions: sessions,
    storage: drive,
    id: 's-a',
    recordings: recordings,
    liveSettings: () async => const SessionSettings(loopBars: 3),
  );

  Future<void> chooseBoth(SessionRepairCubit cubit) async {
    await cubit.find(missing);
    cubit.choose(internalCopy);
    await cubit.find(damaged);
    cubit.choose(usbCopy);
  }

  /// Answers every search with the copies [of] gives.
  void searchFinds(FutureOr<List<AudioCopy>> Function(AudioToRepair) of) =>
      when(
        () => sessions.findCopies(
          any(),
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer(
        (call) async =>
            await of(call.positionalArguments.first as AudioToRepair),
      );

  test('looks for every recording at once, on Internal and on the drive, and '
      'takes the one chosen', () async {
    final cubit = build();
    addTearDown(cubit.close);
    expect(cubit.state.searching, isTrue);
    await pumpEventQueue();
    expect(cubit.state.searching, isFalse);
    expect(cubit.state.found, {
      missing: const [internalCopy, usbCopy],
      damaged: const [internalCopy, usbCopy],
    });
    for (final recording in repairRecordings) {
      verify(
        () => sessions.findCopies(
          recording,
          backups: ['/usb/Segno/Sessions'],
          stopped: any(named: 'stopped'),
        ),
      ).called(1);
    }

    await cubit.find(missing);
    expect(cubit.state.copies, const [internalCopy, usbCopy]);
    cubit.choose(internalCopy);
    expect(cubit.state.finding, isNull);
    expect(cubit.state.toFind, 1);
    expect(cubit.state.offered, isNull);
    verifyNever(() => sessions.withoutAudio(any(), any()));
    verifyNever(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    );
  });

  test('a search that fails is not one that found nothing: nothing is '
      'offered, and it can be asked for again', () async {
    searchFinds((_) => throw const FileSystemException('gone'));
    final cubit = build();
    addTearDown(cubit.close);
    await pumpEventQueue();
    expect(cubit.state.searching, isFalse);
    expect(repairRecordings.where(cubit.state.isLost), isEmpty);
    expect(cubit.state.offered, isNull);
    verifyNever(() => sessions.withoutAudio(any(), any()));

    searchFinds((_) => const [internalCopy]);
    await cubit.find(missing);
    expect(cubit.state.copies, const [internalCopy]);
  });

  test('the recording shown is looked for first, and Back leaves nothing '
      'chosen', () async {
    final searches = <AudioToRepair, Completer<List<AudioCopy>>>{};
    searchFinds((r) => (searches[r] = Completer()).future);
    final cubit = build();
    addTearDown(cubit.close);
    await pumpEventQueue();
    expect(searches.keys, [missing]);
    final first = searches[missing]!;
    unawaited(cubit.find(damaged));
    await pumpEventQueue();
    expect(searches.keys, [missing, damaged]);
    cubit
      ..back()
      ..choose(internalCopy);
    expect(cubit.state.chosen, isEmpty);

    // The one left behind does not count: it was stopped part way.
    first.complete(const []);
    searches[damaged]!.complete(const [usbCopy]);
    await pumpEventQueue();
    expect(cubit.state.found.keys, [damaged]);
    searches[missing]!.complete(const [internalCopy]);
    await pumpEventQueue();
    expect(cubit.state.found, {
      damaged: const [usbCopy],
      missing: const [internalCopy],
    });
  });

  group('opening without the lost recordings', () {
    const without = SessionWithoutAudio(empty: [1], less: [2]);
    const SessionCopy copy = (id: 's-new', conversion: null);

    setUp(() {
      searchFinds((r) => r == missing ? const [usbCopy] : const []);
      when(() => sessions.withoutAudio(any(), any()))
          .thenAnswer((_) async => without);
      when(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async => copy);
      when(() => sessions.deleteSession(any())).thenAnswer((_) async {});
    });

    Future<void> chooseTheOther(SessionRepairCubit cubit) async {
      await pumpEventQueue();
      await cubit.find(missing);
      cubit.choose(usbCopy);
    }

    test('is offered once every search ended and the copies there are were '
        'chosen, and uses them', () async {
      final last = Completer<List<AudioCopy>>();
      searchFinds((r) => r == missing ? const [usbCopy] : last.future);
      final cubit = build([...repairRecordings, unverifiedRecording]);
      addTearDown(cubit.close);
      await chooseTheOther(cubit);
      expect(cubit.state.searching, isTrue);
      expect(cubit.state.offered, isNull);
      await cubit.openWithout();

      last.complete(const []);
      await pumpEventQueue();
      expect(cubit.state.offered, without);
      verify(() => sessions.withoutAudio('s-a', [damaged, unverifiedRecording]))
          .called(1);

      await cubit.openWithout();
      expect(cubit.state.toOpen, copy);
      final live =
          verify(
                () => sessions.copyWithoutAudio(
                  's-a',
                  recordings: [...repairRecordings, unverifiedRecording],
                  copies: {missing: usbCopy},
                  liveSettings: captureAny(named: 'liveSettings'),
                  stopped: any(named: 'stopped'),
                ),
              ).captured.single
              as Future<SessionSettings> Function();
      expect((await live()).loopBars, 3);
      verifyNever(
        () =>
            sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
      );
    });

    test('is not offered while a copy that was found is not chosen', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await pumpEventQueue();
      expect(cubit.state.isLost(damaged), isTrue);
      expect(cubit.state.offered, isNull);
    });

    test('is not offered when nothing is left to play, or that cannot be '
        'told', () async {
      for (final answer in <Future<SessionWithoutAudio?> Function()>[
        () async => null,
        () async => throw const FileSystemException('gone'),
      ]) {
        when(() => sessions.withoutAudio(any(), any()))
            .thenAnswer((_) => answer());
        final cubit = build();
        addTearDown(cubit.close);
        await chooseTheOther(cubit);
        expect(cubit.state.searching, isFalse);
        expect(cubit.state.offered, isNull);
        await cubit.openWithout();
        expect(cubit.state.toOpen, isNull);
      }
    });

    test('a drive that comes withdraws the offer until it was searched, and '
        'one being ejected does not end a search', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await chooseTheOther(cubit);
      expect(cubit.state.offered, without);

      final asked = Completer<List<AudioCopy>>();
      bool Function()? stopped;
      when(
        () => sessions.findCopies(
          any(),
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((call) {
        stopped = call.namedArguments[#stopped] as bool Function();
        return asked.future;
      });
      drive
        ..status = RemovableVolumeStatus.readOnly
        ..announce();
      await pumpEventQueue();
      expect(cubit.state.chosen, {missing: usbCopy});
      expect(cubit.state.offered, isNull);

      drive.reads.single.requestStop();
      expect(stopped!(), isTrue);
      asked.complete(const []);
      await pumpEventQueue();
      expect(cubit.state.searching, isTrue);
      expect(cubit.state.offered, isNull);

      // The eject was refused: the drive is as it was before.
      searchFinds((_) => const []);
      drive
        ..status = RemovableVolumeStatus.mounted
        ..announce();
      await pumpEventQueue();
      expect(cubit.state.offered, without);
    });

    test('a failure is said, keeps the offer and can be tried again', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await chooseTheOther(cubit);
      when(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      ).thenThrow(const FileSystemException('full'));
      await cubit.openWithout();
      expect(cubit.state.failure, SessionRepairFailure.failed);
      expect(cubit.state.toOpen, isNull);
      expect(cubit.state.offered, without);
    });

    test('a chosen copy that leaves and is nowhere else is said to be lost, '
        'with the offer', () async {
      searchFinds((_) => drive.present ? const [usbCopy] : const []);
      final cubit = build([missing]);
      addTearDown(cubit.close);
      await chooseTheOther(cubit);
      drive
        ..present = false
        ..announce();
      await pumpEventQueue();
      expect(cubit.state.chosen, isEmpty);
      expect(cubit.state.offered, without);
      expect(cubit.state.failure, isNull);
    });

    test('one made that the sheet did not hand over is deleted as it '
        'goes', () async {
      for (final handedOver in [true, false]) {
        final cubit = build();
        await chooseTheOther(cubit);
        await cubit.openWithout();
        verifyNever(() => sessions.deleteSession(any()));
        if (handedOver) cubit.handOver();
        await cubit.close();
        if (handedOver) verifyNever(() => sessions.deleteSession(any()));
      }
      verify(() => sessions.deleteSession('s-new')).called(1);
    });

    test('a search tried again withdraws what was worked out without '
        'it', () async {
      searchFinds(
        (r) => r == missing
            ? throw const FileSystemException('gone')
            : const <AudioCopy>[],
      );
      final cubit = build();
      addTearDown(cubit.close);
      await pumpEventQueue();
      expect(cubit.state.without, without);
      expect(cubit.state.offered, isNull);

      final both = Completer<SessionWithoutAudio?>();
      when(() => sessions.withoutAudio(any(), any()))
          .thenAnswer((_) => both.future);
      searchFinds((_) => const []);
      final again = cubit.find(missing);
      await pumpEventQueue();
      expect(cubit.state.isLost(missing), isTrue);
      expect(cubit.state.offered, isNull);
      both.complete(const SessionWithoutAudio(empty: [1, 2], less: []));
      await again;
      expect(cubit.state.offered?.empty, [1, 2]);
    });

    test('one made after the sheet went is deleted', () async {
      final made = Completer<SessionCopy>();
      when(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) => made.future);
      final cubit = build();
      await chooseTheOther(cubit);
      final open = cubit.openWithout();
      await cubit.close();
      made.complete(copy);
      await open;
      verify(() => sessions.deleteSession('s-new')).called(1);
    });
  });

  test('never looks for a recording no copy can be checked against', () async {
    final cubit = build();
    addTearDown(cubit.close);
    await cubit.find(unverifiedRecording);
    expect(cubit.state.finding, isNull);
  });

  test('puts nothing in place until every recording has a copy', () async {
    final cubit = build();
    addTearDown(cubit.close);
    await cubit.find(missing);
    cubit.choose(internalCopy);
    await cubit.repair();
    verifyNever(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    );
  });

  test('puts all the copies in place at once', () async {
    final cubit = build();
    addTearDown(cubit.close);
    await chooseBoth(cubit);
    await cubit.repair();
    expect(cubit.state.toOpen?.id, 's-a');
    verify(
      () => sessions.repairAudio('s-a', {
        missing: internalCopy,
        damaged: usbCopy,
      }, stopped: any(named: 'stopped')),
    ).called(1);
  });

  for (final (error, failure, chosen) in [
    (
      SessionCopyLost(damaged),
      SessionRepairFailure.copyGone,
      {missing: internalCopy},
    ),
    (
      const GuardRefused(wants: GuardKind.sessionWrite, blockers: []),
      SessionRepairFailure.busy,
      {missing: internalCopy, damaged: usbCopy},
    ),
    (
      const FileSystemException('full'),
      SessionRepairFailure.failed,
      {missing: internalCopy, damaged: usbCopy},
    ),
  ]) {
    test('says $failure and keeps the other choices', () async {
      when(
        () =>
            sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
      ).thenThrow(error);
      final cubit = build();
      addTearDown(cubit.close);
      await chooseBoth(cubit);
      await cubit.repair();
      expect(cubit.state.failure, failure);
      expect(cubit.state.chosen, chosen);
      expect(cubit.state.toOpen, isNull);
    });
  }

  test('a search holds the drive for its eject to stop, and lets go when it '
      'ends', () async {
    bool Function()? stopped;
    var found = Completer<List<AudioCopy>>();
    when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenAnswer((call) {
      stopped = call.namedArguments[#stopped] as bool Function();
      return found.future;
    });
    final cubit = build([damaged]);
    addTearDown(cubit.close);
    expect(drive.reads.single.purpose, ReadPurpose.audioCopy);
    expect(stopped!(), isFalse);
    drive.reads.single.requestStop();
    expect(stopped!(), isTrue);
    found.complete(const []);
    await pumpEventQueue();
    expect(drive.reads, isEmpty);

    // Closing the sheet stops it too.
    found = Completer();
    final again = cubit.find(damaged);
    expect(stopped!(), isFalse);
    await cubit.close();
    expect(stopped!(), isTrue);
    found.complete(const []);
    await again;
    expect(drive.reads, isEmpty);
  });

  test('a repair holds only the drives it copies from, and a drive lost '
      'during it takes all its copies', () async {
    const other = AudioCopy(
      path: '/usb/Segno/Sessions/s-c/audio/a.wav',
      sessionName: null,
      onDrive: true,
    );
    bool Function(AudioCopy)? stopped;
    var written = Completer<void>();
    when(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    ).thenAnswer((call) {
      stopped = call.namedArguments[#stopped] as bool Function(AudioCopy);
      return written.future;
    });
    final cubit = build();
    addTearDown(cubit.close);
    await cubit.find(missing);
    cubit.choose(internalCopy);
    await cubit.find(damaged);
    cubit.choose(internalCopy);
    final internal = cubit.repair();
    expect(drive.reads, isEmpty);
    expect(stopped!(internalCopy), isFalse);
    written.completeError(const FileSystemException('full'));
    await internal;

    await cubit.find(missing);
    cubit.choose(other);
    await cubit.find(damaged);
    cubit.choose(usbCopy);
    written = Completer();
    final fromDrive = cubit.repair();
    expect(stopped!(usbCopy), isFalse);
    drive.reads.single.requestStop();
    expect(stopped!(usbCopy), isTrue);
    drive
      ..present = false
      ..announce();
    await pumpEventQueue();
    written.completeError(SessionCopyLost(missing));
    await fromDrive;
    expect(cubit.state.chosen, isEmpty);
    expect(cubit.state.failure, SessionRepairFailure.copyGone);
  });

  test('a drive that leaves takes its chosen copies with it, and one that '
      'comes is searched', () async {
    final cubit = build();
    addTearDown(cubit.close);
    await chooseBoth(cubit);
    await cubit.find(damaged);
    clearInteractions(sessions);
    final states = <SessionRepairState>[];
    final sub = cubit.stream.listen(states.add);
    addTearDown(sub.cancel);

    drive
      ..present = false
      ..announce();
    await pumpEventQueue();
    expect(
      states.where((s) => s.finding != null && s.copies == null),
      isNotEmpty,
    );
    expect(cubit.state.chosen, {missing: internalCopy});
    verify(() => sessions.findCopies(damaged, stopped: any(named: 'stopped')))
        .called(1);

    drive
      ..present = true
      ..announce();
    await pumpEventQueue();
    verify(
      () => sessions.findCopies(
        damaged,
        backups: ['/usb/Segno/Sessions'],
        stopped: any(named: 'stopped'),
      ),
    ).called(1);
  });
}
