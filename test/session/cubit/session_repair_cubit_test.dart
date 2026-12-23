import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';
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
    when(() => sessions.findCopies(any(), backups: any(named: 'backups')))
        .thenAnswer((_) async => const [internalCopy, usbCopy]);
    when(() => sessions.repairAudio(any(), any())).thenAnswer((_) async {});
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
        () => sessions.findCopies(missing, backups: ['/usb/Segno/Sessions']),
      ).called(1);
      verifyNever(() => sessions.repairAudio(any(), any()));
    },
  );

  blocTest<SessionRepairCubit, SessionRepairState>(
    'a search that fails found nothing',
    setUp: () =>
        when(() => sessions.findCopies(any(), backups: any(named: 'backups')))
            .thenThrow(const FileSystemException('gone')),
    build: build,
    act: (cubit) => cubit.find(missing),
    verify: (cubit) => expect(cubit.state.copies, isEmpty),
  );

  test('a search left with Back shows nothing when it ends', () async {
    final found = Completer<List<AudioCopy>>();
    when(() => sessions.findCopies(any(), backups: any(named: 'backups')))
        .thenAnswer((_) => found.future);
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
    verifyNever(() => sessions.repairAudio(any(), any()));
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
      }),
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
      when(() => sessions.repairAudio(any(), any())).thenThrow(error);
      final cubit = build();
      addTearDown(cubit.close);
      await chooseBoth(cubit);
      await cubit.repair();
      expect(cubit.state.failure, failure);
      expect(cubit.state.chosen, chosen);
      expect(cubit.state.repaired, isFalse);
    });
  }

  test('a drive that leaves takes its chosen copies with it, and one that '
      'comes is searched', () async {
    final cubit = build();
    addTearDown(cubit.close);
    await chooseBoth(cubit);
    await cubit.find(damaged);
    clearInteractions(sessions);

    drive
      ..present = false
      ..announce();
    await pumpEventQueue();
    expect(cubit.state.chosen, {missing: internalCopy});
    verify(() => sessions.findCopies(damaged)).called(1);

    drive
      ..present = true
      ..announce();
    await pumpEventQueue();
    verify(() => sessions.findCopies(damaged, backups: ['/usb/Segno/Sessions']))
        .called(1);
  });
}
