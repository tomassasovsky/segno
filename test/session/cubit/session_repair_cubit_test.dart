import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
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

  SessionRepairCubit build() => SessionRepairCubit(
    sessions: sessions,
    storage: drive,
    id: 's-a',
    recordings: repairRecordings,
  );

  Future<void> chooseBoth(SessionRepairCubit cubit) async {
    await cubit.find(missing);
    cubit.choose(internalCopy);
    await cubit.find(damaged);
    cubit.choose(usbCopy);
  }

  blocTest<SessionRepairCubit, SessionRepairState>(
    'finds copies on Internal and on the drive, and takes the one chosen',
    build: build,
    act: (cubit) async {
      await cubit.find(missing);
      cubit.choose(internalCopy);
    },
    expect: () => [
      SessionRepairState(recordings: repairRecordings, finding: missing),
      SessionRepairState(
        recordings: repairRecordings,
        finding: missing,
        copies: const [internalCopy, usbCopy],
      ),
      SessionRepairState(
        recordings: repairRecordings,
        chosen: {missing: internalCopy},
      ),
    ],
    verify: (cubit) {
      expect(cubit.state.toFind, 1);
      verify(
        () => sessions.findCopies(
          missing,
          backups: ['/usb/Segno/Sessions'],
          stopped: any(named: 'stopped'),
        ),
      ).called(1);
      verifyNever(
        () =>
            sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
      );
    },
  );

  blocTest<SessionRepairCubit, SessionRepairState>(
    'a search that fails found nothing',
    setUp: () => when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenThrow(const FileSystemException('gone')),
    build: build,
    act: (cubit) => cubit.find(missing),
    verify: (cubit) => expect(cubit.state.copies, isEmpty),
  );

  test('a search left with Back shows nothing when it ends', () async {
    final found = Completer<List<AudioCopy>>();
    when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenAnswer((_) => found.future);
    final cubit = build();
    addTearDown(cubit.close);
    final search = cubit.find(missing);
    cubit
      ..back()
      ..choose(internalCopy);
    found.complete(const [internalCopy]);
    await search;
    expect(cubit.state, const SessionRepairState(recordings: repairRecordings));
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
    expect(cubit.state.repaired, isTrue);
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
      expect(cubit.state.repaired, isFalse);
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
    final cubit = build();
    addTearDown(cubit.close);
    final search = cubit.find(damaged);
    expect(drive.reads.single.purpose, ReadPurpose.audioCopy);
    expect(stopped!(), isFalse);
    drive.reads.single.requestStop();
    expect(stopped!(), isTrue);
    found.complete(const []);
    await search;
    expect(drive.reads, isEmpty);

    // Leaving the search stops it too.
    found = Completer();
    final again = cubit.find(damaged);
    expect(stopped!(), isFalse);
    cubit.back();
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
