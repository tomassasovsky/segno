import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/backing_fixture.dart';
import '../../helpers/fake_storage_io.dart';

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockSessions extends Mock implements SessionRepository;

void main() {
  group(LibraryAudioCubit, () {
    late BackingFixture backing;
    late FakeDrive drive;
    late _MockPerformance performance;
    late _MockSessions sessions;

    setUp(() {
      backing = BackingFixture();
      drive = FakeDrive(
        '${backing.temp.path}/usb',
        storageIo: FakeStorageIo(),
        label: 'SEGNO USB',
      );
      performance = _MockPerformance();
      sessions = _MockSessions();
      for (final (name, text) in [
        ('Clave.wav', 'frames=480'),
        ('Loops/Groove.MP3', 'frames=240'),
        ('Long.wav', 'frames=${48000 * 901}'),
        ('Verse.m4a', ''),
        ('Notes.txt', ''),
      ]) {
        File('${drive.mount}/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
      }
    });

    tearDown(() async {
      await drive.close();
      await backing.dispose();
    });

    LibraryAudioCubit build() => LibraryAudioCubit(
      performance: performance,
      sessions: sessions,
      storage: drive,
      files: backing.store,
      guards: GuardRegistry(),
    );

    LibraryDriveAudio named(LibraryAudioCubit cubit, String name) =>
        cubit.state.driveAudio.singleWhere((i) => i.name == name);

    Future<void> open(LibraryAudioCubit cubit) async {
      cubit.openFolder(LibraryAudioFolder.drive);
      await pumpEventQueue();
    }

    group('openFolder', () {
      blocTest<LibraryAudioCubit, LibraryAudioState>(
        "lists a drive's audio from every folder, and says which files are "
        'of another kind',
        build: build,
        act: open,
        verify: (cubit) {
          expect(
            [for (final i in cubit.state.driveAudio) (i.name, i.problem)],
            equals([
              ('Clave.wav', null),
              ('Groove.MP3', null),
              ('Long.wav', null),
              ('Verse.m4a', LibraryFileProblem.format),
            ]),
          );
          expect(named(cubit, 'Groove.MP3').format, equals('MP3'));
          expect(cubit.state.readingDrives, isFalse);
        },
      );
    });

    group('measure', () {
      blocTest<LibraryAudioCubit, LibraryAudioState>(
        'reads the lengths, and refuses a file that is too long',
        build: build,
        act: (cubit) async {
          await open(cubit);
          for (final item in cubit.state.driveAudio) {
            await cubit.measure(item);
          }
        },
        verify: (cubit) {
          expect(
            named(cubit, 'Clave.wav').duration,
            equals(const Duration(milliseconds: 10)),
          );
          expect(
            named(cubit, 'Long.wav').problem,
            equals(LibraryFileProblem.tooLong),
          );
          expect(drive.reads, isEmpty);
        },
      );

      blocTest<LibraryAudioCubit, LibraryAudioState>(
        'leaves the length unread when an eject stops it',
        build: build,
        act: (cubit) async {
          await open(cubit);
          backing.decoder.beforeDecode = () async =>
              drive.reads.single.requestStop();
          await cubit.measure(named(cubit, 'Clave.wav'));
        },
        verify: (cubit) {
          expect(named(cubit, 'Clave.wav').unmeasured, isTrue);
          expect(drive.reads, isEmpty);
        },
      );
    });

    blocTest<LibraryAudioCubit, LibraryAudioState>(
      'measure stops Listen on a file that turns out to be too long',
      setUp: () {
        when(
          () => performance.auditionSavedAudio(
            any(),
            stillWanted: any(named: 'stillWanted'),
          ),
        ).thenAnswer(
          (_) async => const AuditionStart(
            result: EngineResult.ok,
            frames: 48000,
            rate: 48000,
          ),
        );
        when(sessions.stopAudition).thenReturn(EngineResult.ok);
      },
      build: build,
      act: (cubit) async {
        await open(cubit);
        final reading = Completer<void>();
        backing.decoder.beforeDecode = () => reading.future;
        await cubit.select(named(cubit, 'Long.wav'));
        await cubit.preview();
        expect(cubit.state.preview, isNotNull);
        reading.complete();
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(cubit.state.selectedKey, isNull);
        expect(cubit.state.preview, isNull);
        verify(sessions.stopAudition).called(1);
      },
    );

    blocTest<LibraryAudioCubit, LibraryAudioState>(
      'measure leaves the file of a drive that was put in again during the '
      'read as it is',
      build: build,
      act: (cubit) async {
        await open(cubit);
        final reading = Completer<void>();
        backing.decoder.beforeDecode = () => reading.future;
        unawaited(cubit.measure(named(cubit, 'Clave.wav')));
        await pumpEventQueue();
        drive
          ..generation += 1
          ..announce();
        await pumpEventQueue();
        reading.complete();
        await pumpEventQueue();
      },
      verify: (cubit) {
        final clave = named(cubit, 'Clave.wav');
        expect(clave.generation, equals(drive.generation));
        expect(clave.unmeasured, isTrue);
      },
    );

    blocTest<LibraryAudioCubit, LibraryAudioState>(
      'select reads the waveform off the drive',
      build: build,
      act: (cubit) async {
        await open(cubit);
        await cubit.select(named(cubit, 'Clave.wav'));
      },
      verify: (cubit) {
        expect(cubit.state.peaks, hasLength(LibraryAudioCubit.peakCount));
        expect(drive.reads, isEmpty);
      },
    );

    blocTest<LibraryAudioCubit, LibraryAudioState>(
      'goes back to Performances, saying why, when the drive is pulled',
      build: build,
      act: (cubit) async {
        await open(cubit);
        await cubit.select(named(cubit, 'Clave.wav'));
        drive
          ..present = false
          ..announce();
        await pumpEventQueue();
      },
      verify: (cubit) {
        final state = cubit.state;
        expect(state.folder, equals(LibraryAudioFolder.performances));
        expect(state.drives, isEmpty);
        expect(state.driveAudio, isEmpty);
        expect(state.selectedKey, isNull);
        expect(state.unlisted, equals(const LibraryDriveGone('SEGNO USB')));
      },
    );

    blocTest<LibraryAudioCubit, LibraryAudioState>(
      'keeps nothing of a drive that was pulled while it was looked through',
      build: build,
      act: (cubit) async {
        cubit.openFolder(LibraryAudioFolder.drive);
        drive
          ..present = false
          ..announce();
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(cubit.state.driveAudio, isEmpty);
        expect(cubit.state.readingDrives, isFalse);
      },
    );

    blocTest<LibraryAudioCubit, LibraryAudioState>(
      'offers the drives once one is put in',
      setUp: () => drive.present = false,
      build: build,
      act: (_) async {
        drive
          ..present = true
          ..announce();
        await pumpEventQueue();
      },
      expect: () => [
        LibraryAudioState(
          drives: [LibraryAudioDrive(drive.generation, 'SEGNO USB')],
        ),
      ],
    );
  });
}
