import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/library/view/library_list.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';
import '../../helpers/save_audio_rig.dart';
import '../../helpers/use_in_loop_rig.dart';

void main() {
  group(LibraryDriveRow, () {
    late AppLocalizations l10n;
    late Directory temp;
    late FakeDrive drive;

    setUpAll(() async {
      await loadScreenshotFonts();
      l10n = await AppLocalizations.delegate.load(const Locale('en'));
    });

    setUp(() {
      temp = Directory.systemTemp.createTempSync('segno_usb_audio');
      drive = FakeDrive(
        '${temp.path}/usb',
        storageIo: FakeStorageIo(),
        label: 'SEGNO USB',
      );
    });

    tearDown(() async {
      await drive.close();
      temp.deleteSync(recursive: true);
    });

    /// Made inside the test, whose clock its import then runs on.
    UseInLoopRig loop() => UseInLoopRig(taken: {0}, bars: 4, bpm: 84);

    LibraryListRow row(WidgetTester tester, String name) =>
        tester.widget<LibraryListRow>(
          find.descendant(
            of: find.byKey(Key('library_audio_row_${drive.mount}/$name')),
            matching: find.byType(LibraryListRow),
          ),
        );

    String text(WidgetTester tester, String key) =>
        tester.widget<AppText>(find.byKey(Key(key))).data!;

    testWidgets('shows a length and a type, or why the file cannot be '
        'used', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);

      expect(row(tester, 'Groove idea.mp3').value, equals('0:08, MP3'));
      final old = row(tester, 'Old take.wav');
      expect(old.refusal, equals(l10n.libraryDriveAudioUnreadable));
      expect(old.onTap, isNull);
      expect(
        row(tester, 'Verse chords.m4a').refusal,
        equals(l10n.libraryDriveAudioFormat),
      );
    });

    testWidgets('a file is copied and then loaded, each with its '
        'progress', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      drive
        ..hold = Completer<void>()
        ..heldAt = 38;
      await rig.loadFromUsb(tester, drive);

      LibraryCopyProgress progress() =>
          tester.widget<LibraryCopyProgress>(find.byType(LibraryCopyProgress));
      expect(
        progress().text,
        equals(l10n.libraryDriveAudioCopying('SEGNO USB')),
      );
      expect(progress().fraction, equals(0.38));

      drive.hold!.complete();
      await tester.pumpAndSettle();
      expect(progress().text, equals(l10n.useInLoopLoading('BOOM')));

      rig.import.complete(const TrackImportLanded());
      await tester.pumpAndSettle();
      expect(find.text(l10n.useInLoopLoaded('BOOM')), findsOneWidget);
    });

    testWidgets('large text leaves every list within reach', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await loop().pumpOnUsb(tester, drive: drive);

      expect(tester.takeException(), isNull);
      expect(find.text(l10n.libraryAudioColumnType), findsOneWidget);
      await tester.drag(
        find.byKey(const Key('library_audio_folder_drive')),
        const Offset(400, 0),
      );
      await tester.pumpAndSettle();
      await pressKey(tester, 'library_audio_folder_performances');
      expect(find.text(l10n.libraryAudioColumnRecorded), findsOneWidget);
    });

    testWidgets('a file that was used is in Imported, also once the drive is '
        'out', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      await rig.loadFromUsb(tester, drive);
      rig.import.complete(const TrackImportLanded());
      await tester.pumpAndSettle();
      drive
        ..present = false
        ..announce();
      await tester.pumpAndSettle();

      await pressKey(tester, 'library_audio_folder_imported');
      final kept = (await rig.files.list()).single;
      await pressKey(tester, 'library_audio_row_${kept.path}');

      expect(find.text(l10n.libraryImportedKept), findsOneWidget);
      expect(
        find.byKey(const Key('library_audio_use_as_backing')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('library_audio_delete')), findsNothing);
      await pressKey(tester, 'library_audio_main');
      expect(find.byKey(const Key('use_in_loop_sheet')), findsOneWidget);
    });

    testWidgets('a drive pulled during the copy says so, and that the track '
        'is still empty', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      drive.hold = Completer<void>();
      await rig.loadFromUsb(tester, drive);

      drive
        ..present = false
        ..announce()
        ..hold!.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('library_audio_folder_drive')), findsNothing);
      expect(
        tester
            .widget<AppText>(
              find.byKey(const Key('library_audio_no_selection')),
            )
            .data,
        equals(
          '${l10n.libraryDriveAudioGone('SEGNO USB')}\n'
          '${l10n.useInLoopFailed('BOOM')}',
        ),
      );
    });

    testWidgets('a drive pulled during the copy says so beside another list '
        'with nothing selected, until a take is', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      drive.hold = Completer<void>();
      await rig.loadFromUsb(tester, drive);
      await pressKey(tester, 'library_audio_folder_performances');

      drive
        ..present = false
        ..announce()
        ..hold!.complete();
      await tester.pumpAndSettle();

      final gone = l10n.libraryDriveAudioGone('SEGNO USB');
      final failed = l10n.useInLoopFailed('BOOM');
      expect(
        text(tester, 'library_audio_no_selection'),
        equals('$gone\n$failed'),
      );

      await pressKey(tester, 'library_audio_row_${rig.take.path}');
      expect(find.byKey(const Key('library_loop_line')), findsNothing);
    });

    testWidgets('a drive pulled during the copy says so on the take that is '
        'selected', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      drive.hold = Completer<void>();
      await rig.loadFromUsb(tester, drive);
      await pressKey(tester, 'library_audio_folder_performances');
      await pressKey(tester, 'library_audio_row_${rig.take.path}');

      drive
        ..present = false
        ..announce()
        ..hold!.complete();
      await tester.pumpAndSettle();

      expect(
        tester.widget<AppText>(find.byKey(const Key('library_loop_line'))).data,
        equals(
          '${l10n.libraryDriveAudioGone('SEGNO USB')} '
          '${l10n.useInLoopFailed('BOOM')}',
        ),
      );
    });

    testWidgets('a drive that is in again is not said to be gone', (
      tester,
    ) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      drive.hold = Completer<void>();
      await rig.loadFromUsb(tester, drive);
      await pressKey(tester, 'library_audio_folder_performances');
      drive
        ..present = false
        ..announce()
        ..hold!.complete();
      await tester.pumpAndSettle();

      drive
        ..present = true
        ..announce();
      await tester.pumpAndSettle();

      expect(
        text(tester, 'library_audio_no_selection'),
        equals(l10n.libraryAudioNoSelection),
      );
    });

    testWidgets("a pulled drive does not report another file's load", (
      tester,
    ) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      await pressKey(tester, 'library_audio_folder_performances');
      await pressKey(tester, 'library_audio_row_${rig.take.path}');
      await pressKey(tester, 'library_audio_use_in_loop');
      await pressKey(tester, 'use_in_loop_track_1');
      await pressKey(tester, 'use_in_loop_load');
      await pressKey(tester, 'library_audio_folder_drive');
      await rig.selectOnUsb(tester, drive, 'Clave 96.wav');
      rig.import.complete(const TrackImportLanded());
      await tester.pumpAndSettle();

      drive
        ..present = false
        ..announce();
      await tester.pumpAndSettle();

      expect(
        text(tester, 'library_audio_no_selection'),
        equals(l10n.libraryDriveAudioGone('SEGNO USB')),
      );
    });

    testWidgets('a full console says so', (tester) async {
      final rig = loop();
      await rig.pumpOnUsb(tester, drive: drive);
      drive.leaseRefusal = const StorageFailure.full();

      await rig.loadFromUsb(tester, drive);

      expect(
        text(tester, 'library_loop_line'),
        equals(l10n.libraryAudioNotEnoughSpace),
      );
    });

    testWidgets('a file is not used before its length is read', (tester) async {
      final rig = loop();
      final reading = Completer<void>();
      rig.decoder.beforeDecode = () => reading.future;
      await rig.pumpOnUsb(tester, drive: drive);
      await rig.selectOnUsb(tester, drive, 'Clave 96.wav');

      VoidCallback? backing() => tester
          .widget<SetupButton>(
            find.byKey(const Key('library_audio_use_as_backing')),
          )
          .onTap;
      VoidCallback? inLoop() => tester
          .widget<SetupMorphButton>(find.byKey(const Key('library_audio_main')))
          .onTap;
      expect(backing(), isNull);
      expect(inLoop(), isNull);

      reading.complete();
      await tester.pumpAndSettle();
      expect(backing(), isNotNull);
      expect(inLoop(), isNotNull);
    });

    group('Use as backing', () {
      Future<void> copy(WidgetTester tester, UseInLoopRig rig) async {
        await rig.pumpOnUsb(tester, drive: drive);
        drive.hold = Completer<void>();
        await rig.selectOnUsb(tester, drive, 'Groove idea.mp3');
        await pressKey(tester, 'library_audio_use_as_backing');
      }

      Future<void> pull(WidgetTester tester) async {
        drive
          ..present = false
          ..announce()
          ..hold!.complete();
        await tester.pumpAndSettle();
      }

      testWidgets('says that the file was not copied when the drive is '
          'pulled', (tester) async {
        await copy(tester, loop());
        expect(
          text(tester, 'library_backing_line'),
          equals(l10n.libraryBackingAdding('Groove idea.mp3')),
        );

        await pull(tester);

        expect(
          text(tester, 'library_audio_no_selection'),
          equals(
            '${l10n.libraryDriveAudioGone('SEGNO USB')}\n'
            '${l10n.libraryBackingNotCopied}',
          ),
        );
      });

      testWidgets('puts the file in Imported', (tester) async {
        final rig = loop();
        await copy(tester, rig);
        drive.hold!.complete();
        await tester.pumpAndSettle();

        await pressKey(tester, 'library_audio_folder_imported');

        final kept = (await rig.files.list()).single;
        expect(
          find.byKey(Key('library_audio_row_${kept.path}')),
          findsOneWidget,
        );
      });

      testWidgets('says so on the take that is selected', (tester) async {
        final rig = loop();
        await copy(tester, rig);
        await pressKey(tester, 'library_audio_folder_performances');
        await pressKey(tester, 'library_audio_row_${rig.take.path}');

        await pull(tester);

        expect(
          text(tester, 'library_backing_line'),
          equals(
            '${l10n.libraryDriveAudioGone('SEGNO USB')} '
            '${l10n.libraryBackingNotCopied}',
          ),
        );
      });
    });
  });
}
