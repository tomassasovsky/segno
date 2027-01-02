import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';
import '../../helpers/mock_backing_player.dart';
import '../../helpers/mock_tracks_cubit.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockLooper extends Mock implements LooperRepository;

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

void main() {
  late AppLocalizations l10n;
  late Directory temp;
  late SessionCubit session;
  late SessionRepository sessions;
  late PerformanceRepository performance;
  late PedalRepository pedal;
  late StreamController<PedalEvent> pedalEvents;
  late FakeDrive drive;
  late CaptureSummary recovered;
  late CaptureSummary single;

  setUpAll(() async {
    // The foot's buttons fit in the console's face, not the test one.
    await loadScreenshotFonts();
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
    registerFallbackValue(
      const CaptureSummary(
        path: '',
        name: '',
        durationFrames: 0,
        sampleRate: 0,
        parts: [],
      ),
    );
  });

  CaptureSummary take(String name, {int parts = 1, bool recovered = false}) {
    final dir = '${temp.path}/exports/$name';
    return CaptureSummary(
      path: dir,
      name: name,
      durationFrames: 48000 * 83 * parts,
      sampleRate: 48000,
      recovered: recovered,
      parts: [
        for (var i = 1; i <= parts; i++)
          CapturePart(
            stream: 0,
            index: i,
            file: 'master-00$i.wav',
            frames: 48000 * 83,
            bytes:
                (File('$dir/master-00$i.wav')
                      ..createSync(recursive: true)
                      ..writeAsBytesSync([i]))
                    .lengthSync(),
          ),
      ],
    );
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('segno_audio_tab');
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb', storageIo: FakeStorageIo());
    recovered = take('Night set', parts: 3, recovered: true);
    single = take('Evening loop');
    session = _MockSessionCubit();
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: const SessionState(),
    );
    when(session.refreshSessions).thenAnswer((_) async {});
    sessions = _MockSessionRepository();
    when(() => sessions.listSessions()).thenAnswer(
      (_) async => const [
        SessionSummary(id: 's-gig', name: 'Gig'),
        SessionSummary(id: 's-empty', name: 'Empty'),
      ],
    );
    when(() => sessions.mixdownOf('s-gig')).thenAnswer(
      (_) async =>
          const SessionMixdown(frames: 48000 * 61, sampleRate: 48000, bytes: 4),
    );
    when(() => sessions.mixdownOf('s-empty')).thenAnswer((_) async => null);
    when(() => sessions.readMixdownPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer((_) async => null);
    when(() => sessions.stopAudition()).thenReturn(EngineResult.ok);
    when(() => sessions.auditionState())
        .thenReturn(const AuditionState(frames: 480000, position: 96000));
    // A mixdown export's scratch directory stays real, so the export stub
    // below has somewhere to write.
    when(() => sessions.createExportScratch())
        .thenAnswer((_) => temp.createTempSync('scratch').path);
    when(() => sessions.deleteExportScratch(any())).thenAnswer(
      (call) =>
          Directory(call.positionalArguments.single as String)
              .deleteSync(recursive: true),
    );
    performance = _MockPerformance();
    when(() => performance.listeningParts(any())).thenAnswer(
      (call) => (call.positionalArguments.single as CaptureSummary).masterParts,
    );
    when(() => performance.rendering).thenReturn(false);
    when(() => performance.listSavedAudio()).thenAnswer((_) async => []);
    when(() => performance.listCaptures())
        .thenAnswer((_) async => [single, recovered]);
    when(() => performance.readPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer((_) async => Float32List.fromList([0.2, 0.9, 0.4]));
    pedalEvents = StreamController<PedalEvent>.broadcast();
    pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => pedalEvents.stream);
  });

  tearDown(() async {
    await pedalEvents.close();
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  Future<void> press(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  /// Pumps the Library at the pen's 1920 x 1080 and shows its Audio
  /// section, or opens it on [recording].
  Future<void> openAudio(
    WidgetTester tester, {
    StorageRepository? volumes,
    Stream<LooperState> looperStates = const Stream.empty(),
    GuardRegistry? guards,
    StorageCubit? storageCubit,
    BackingPlayer? backing,
    ValueNotifier<String?>? recording,
    // Over an empty stage, for openLibrary to push the page on.
    bool stage = false,
  }) async {
    final looper = _MockLooperBloc();
    whenListen(looper, looperStates, initialState: const LooperState());
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<PerformanceRepository>.value(value: performance),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<GuardRegistry>.value(
            value: guards ?? GuardRegistry(),
          ),
          RepositoryProvider<BackingRepository>(
            create: (_) => testBackingRepository(),
          ),
          RepositoryProvider<StorageRepository>.value(value: volumes ?? drive),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider(
              create: (context) => LibraryBackingCubit(
                player: backing ?? mockBackingPlayer(),
                performance: context.read<PerformanceRepository>(),
                sessions: context.read<SessionRepository>(),
                storage: context.read<StorageRepository>(),
                files: context.read<BackingRepository>().store,
                guards: context.read<GuardRegistry>(),
              ),
            ),
            BlocProvider<TracksCubit>.value(value: mockTracksCubit()),
            BlocProvider(
              create: (context) => LibraryLoopCubit(
                looper: _MockLooper(),
                performance: context.read<PerformanceRepository>(),
                sessions: context.read<SessionRepository>(),
                storage: context.read<StorageRepository>(),
                files: context.read<BackingRepository>().store,
                guards: context.read<GuardRegistry>(),
              ),
            ),
            BlocProvider<StorageCubit>.value(
              value: storageCubit ?? mockStorageCubit(),
            ),
          ],
          child: stage
              ? Navigator(
                  key: segnoNavigatorKey,
                  onGenerateRoute: (_) =>
                      MaterialPageRoute<void>(builder: (_) => const SizedBox()),
                )
              : LibraryPage(recording: recording),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (recording == null && !stage) await press(tester, 'library_tab_audio');
  }

  Finder row(String key) => find.byKey(Key('library_audio_row_$key'));

  Finder inCard(Finder finder) => find.descendant(
    of: find.byKey(const Key('library_audio_side')),
    matching: finder,
  );

  bool listenPlays(WidgetTester tester) => tester
      .widget<LibraryListenButton>(
        find.byKey(const Key('library_audio_preview')),
      )
      .playing;

  /// Selects [take] and copies it alone, up to where the copy first waits.
  Future<void> copy(WidgetTester tester, CaptureSummary take) async {
    await tester.tap(row(take.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');
    await press(tester, 'library_copy_start');
  }

  testWidgets('Audio lists the performances, the recovered one marked, and '
      'describes the selection; Sessions goes back', (tester) async {
    await openAudio(tester);

    expect(find.byKey(const Key('library_audio_search')), findsOneWidget);
    expect(find.text(l10n.libraryAudioNoSelection), findsOneWidget);
    expect(
      find.descendant(of: row(single.path), matching: find.text('1:23')),
      findsOneWidget,
    );
    final tag = find.text(l10n.libraryAudioRecovered);
    expect(
      find.descendant(of: row(recovered.path), matching: tag),
      findsOneWidget,
    );
    expect(tag, findsOneWidget);

    await tester.tap(row(recovered.path));
    await tester.pumpAndSettle();
    expect(inCard(find.text('Night set')), findsOneWidget);
    expect(
      inCard(find.text(l10n.libraryAudioLong('4:09'), findRichText: true)),
      findsOneWidget,
    );
    expect(
      inCard(
        find.text(l10n.libraryAudioWavFiles('WAV', 3), findRichText: true),
      ),
      findsOneWidget,
    );
    expect(inCard(find.byKey(const Key('library_audio_peaks'))), findsOne);

    await press(tester, 'library_tab_sessions');
    expect(find.byKey(const Key('library_audio_side')), findsNothing);
  });

  testWidgets('Listen plays the selection and shows how far it has played', (
    tester,
  ) async {
    when(
      () => performance.startAudition(
        any(),
        stillWanted: any(named: 'stillWanted'),
      ),
    ).thenAnswer(
      (_) async => const AuditionStart(
        result: EngineResult.ok,
        frames: 480000,
        rate: 48000,
        sourceRate: 48000,
      ),
    );
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('library_audio_preview')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    verify(
      () => performance.startAudition(
        single,
        stillWanted: any(named: 'stillWanted'),
      ),
    ).called(1);
    expect(listenPlays(tester), isTrue);
    expect(find.text('0:02 / 0:10'), findsOneWidget);

    await tester.tap(find.byKey(const Key('library_audio_preview')));
    await tester.pump();
    expect(listenPlays(tester), isFalse);
  });

  testWidgets('Copy to USB asks what to copy, copies, and says where it is '
      'until Done', (tester) async {
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');
    expect(find.byKey(const Key('library_copy_sheet')), findsOneWidget);
    expect(find.text(l10n.libraryAudioChooseRecording), findsOneWidget);
    expect(find.text(l10n.libraryAudioChooseDaw), findsOneWidget);

    await press(tester, 'library_copy_cancel');
    expect(drive.copies, isEmpty);

    await press(tester, 'library_audio_main');
    await press(tester, 'library_copy_start');
    expect(drive.files, ['Segno/Performances/Evening loop.wav']);
    expect(
      find.text(l10n.libraryAudioCopied('USB', 'Performances')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('library_audio_delete')), findsNothing);

    await tester.tap(find.text(l10n.libraryAudioDone));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryAudioExportUsb), findsOneWidget);
    expect(find.byKey(const Key('library_audio_delete')), findsOneWidget);
  });

  testWidgets('Eject on the result: Ejecting with Cancel, then Safe to remove '
      'once the drive is out, and a failed eject says so', (tester) async {
    final states = StreamController<StorageState>.broadcast();
    addTearDown(states.close);
    final storage = mockStorageCubit(
      state: StorageState(volumes: [drive.volume]),
      states: states.stream,
    );
    await openAudio(tester, storageCubit: storage);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');
    await press(tester, 'library_copy_start');
    verify(() => storage.forgetEjectFailure(drive.generation)).called(1);
    expect(
      find.text(l10n.libraryAudioCopied('USB', 'Performances')),
      findsOneWidget,
    );

    final eject = find.byKey(const Key('library_eject'));
    await tester.tap(eject);
    await tester.pumpAndSettle();
    verify(() => storage.eject(drive.generation)).called(1);
    // The tap alone does not say it is safe.
    expect(find.text(l10n.storageUsbSafeToRemove), findsNothing);

    states.add(
      StorageState(volumes: [drive.volume], ejectFailed: drive.generation),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageEjectFailed), findsOneWidget);
    // Coming back to the result keeps the word of it.
    await tester.tap(find.byKey(const Key('library_tab_sessions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_tab_audio')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageEjectFailed), findsOneWidget);
    verifyNever(() => storage.forgetEjectFailure(any()));
    expect(find.text(l10n.storageUsbSafeToRemove), findsNothing);
    expect(
      find.descendant(of: eject, matching: find.text(l10n.storageEject)),
      findsOneWidget,
    );

    drive.status = RemovableVolumeStatus.ejecting;
    states.add(StorageState(volumes: [drive.volume]));
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageUsbEjecting), findsOneWidget);
    expect(find.text(l10n.storageUsbSafeToRemove), findsNothing);
    await tester.tap(eject);
    await tester.pumpAndSettle();
    verify(storage.cancelEject).called(1);

    drive.status = RemovableVolumeStatus.ejected;
    states.add(StorageState(volumes: [drive.volume]));
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageUsbSafeToRemove), findsOneWidget);
    expect(eject, findsNothing);
  });

  testWidgets('Eject waits while another drive ejects', (tester) async {
    final other = FakeDrive(
      '${temp.path}/usb2',
      storageIo: FakeStorageIo(),
      generation: 4,
      status: RemovableVolumeStatus.ejecting,
    );
    addTearDown(other.close);
    final storage = mockStorageCubit(
      state: StorageState(volumes: [drive.volume, other.volume]),
    );
    await openAudio(tester, storageCubit: storage);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');
    await press(tester, 'library_copy_start');
    await tester.tap(find.byKey(const Key('library_eject')));
    await tester.pumpAndSettle();
    verifyNever(() => storage.eject(any()));
  });

  testWidgets('Eject waits while something else is written to the '
      'drive', (tester) async {
    final storage = mockStorageCubit(
      state: StorageState(
        volumes: [drive.volume],
        holders: {
          drive.generation: const {WritePurpose.recording},
        },
      ),
    );
    await openAudio(tester, storageCubit: storage);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');
    await press(tester, 'library_copy_start');
    await tester.tap(find.byKey(const Key('library_eject')));
    await tester.pumpAndSettle();
    verifyNever(() => storage.eject(any()));
  });

  testWidgets('a running copy leaves the list usable, is there on return, '
      'and Cancel leaves nothing', (tester) async {
    final hold = Completer<void>();
    drive.hold = hold;
    await openAudio(tester);
    await copy(tester, recovered);
    final progress = find.byKey(const Key('library_export_progress'));
    expect(progress, findsOneWidget);

    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
    expect(
      find.text(l10n.libraryAudioOtherCopying('Night set')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<SetupMorphButton>(find.byKey(const Key('library_audio_main')))
          .onTap,
      isNull,
    );

    await tester.tap(row(recovered.path));
    await tester.pumpAndSettle();
    expect(progress, findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    hold.complete();
    await tester.pumpAndSettle();

    expect(drive.files, isEmpty);
    expect(find.text(l10n.libraryAudioExportUsb), findsOneWidget);
  });

  testWidgets('a name already on the drive asks first; Keep both writes '
      'beside it', (tester) async {
    File('${drive.mount}/Segno/Performances/Evening loop.wav')
      ..createSync(recursive: true)
      ..writeAsBytesSync([9]);
    await openAudio(tester);
    await copy(tester, single);

    expect(find.text(l10n.libraryAudioConflictTitle), findsOneWidget);
    expect(drive.copies, isEmpty);

    await press(tester, 'library_export_keep_both');
    expect(drive.files, contains('Segno/Performances/Evening loop (2).wav'));
    expect(find.byKey(const Key('library_export_done')), findsOneWidget);
  });

  testWidgets('a question that comes up while Sessions shows is asked when '
      'Audio shows again', (tester) async {
    File('${drive.mount}/Segno/Performances/Evening loop.wav')
      ..createSync(recursive: true)
      ..writeAsBytesSync([9]);
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    final cubit = tester
        .element(find.byKey(const Key('library_audio_side')))
        .read<LibraryAudioCubit>();
    await press(tester, 'library_tab_sessions');
    await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryAudioConflictTitle), findsNothing);

    await press(tester, 'library_tab_audio');
    expect(find.text(l10n.libraryAudioConflictTitle), findsOneWidget);
  });

  group('with two drives', () {
    late FakeDrive other;
    late StreamController<StorageState> states;

    setUp(() {
      Directory('${temp.path}/usb2').createSync();
      other = FakeDrive(
        '${temp.path}/usb2',
        storageIo: FakeStorageIo(),
        generation: 4,
        label: 'STUDIO',
      );
      states = StreamController<StorageState>.broadcast();
    });

    tearDown(() async {
      await other.close();
      await states.close();
    });

    StorageState of(List<FakeDrive> drives) =>
        StorageState(volumes: [for (final d in drives) d.volume]);

    Future<void> ask(WidgetTester tester) async {
      await openAudio(
        tester,
        volumes: FakeDrives([drive, other]),
        storageCubit: mockStorageCubit(
          state: of([drive, other]),
          states: states.stream,
        ),
      );
      await tester.tap(row(single.path));
      await tester.pumpAndSettle();
      await press(tester, 'library_audio_main');
      expect(find.text(l10n.libraryDriveTitle), findsOneWidget);
    }

    bool canContinue(WidgetTester tester) =>
        tester
            .widget<SetupButton>(
              find.byKey(const Key('library_drive_continue')),
            )
            .onTap !=
        null;

    testWidgets('Copy to USB asks which one, then what to copy to it', (
      tester,
    ) async {
      await ask(tester);
      await press(tester, 'library_drive_4');
      await press(tester, 'library_drive_continue');

      expect(find.text(l10n.libraryAudioCopyTitle('STUDIO')), findsOneWidget);
      await press(tester, 'library_copy_start');
      expect(other.files, hasLength(1));
      expect(drive.files, isEmpty);
    });

    testWidgets('Cancel copies nothing, and Copy to USB asks again', (
      tester,
    ) async {
      await ask(tester);
      await press(tester, 'library_drive_cancel');
      expect(find.byKey(const Key('library_drive_sheet')), findsNothing);
      await press(tester, 'library_audio_main');
      expect(find.byKey(const Key('library_drive_sheet')), findsOneWidget);
    });

    testWidgets('pulling the chosen drive leaves nothing chosen, and the '
        'sheet keeps its size', (tester) async {
      await ask(tester);
      final sheet = find.byKey(const Key('library_drive_sheet'));
      final size = tester.getSize(sheet);
      await press(tester, 'library_drive_4');

      states.add(of([drive]));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_drive_4')), findsNothing);
      expect(canContinue(tester), isFalse);
      expect(tester.getSize(sheet), size);

      await press(tester, 'library_drive_3');
      expect(canContinue(tester), isTrue);

      states.add(of([]));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_drive_none')), findsOneWidget);
      expect(canContinue(tester), isFalse);
      expect(tester.getSize(sheet), size);
    });
  });

  testWidgets('without a drive it asks for one, Try again asks again, and '
      'Cancel closes it', (tester) async {
    await openAudio(tester, volumes: NoDrive());
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');

    expect(find.text(l10n.libraryAudioConnectBody), findsOneWidget);
    await press(tester, 'library_export_try_again');
    expect(find.text(l10n.libraryAudioConnectBody), findsOneWidget);

    await press(tester, 'library_export_dialog_cancel');
    expect(find.text(l10n.libraryAudioConnectBody), findsNothing);
  });

  testWidgets('a listing that fails says so, and Try again reads it again', (
    tester,
  ) async {
    when(() => performance.listCaptures())
        .thenThrow(const FileSystemException());
    await openAudio(tester);
    expect(find.text(l10n.libraryAudioLoadFailed), findsOneWidget);
    expect(find.text(l10n.libraryAudioEmpty), findsNothing);

    when(() => performance.listCaptures()).thenAnswer((_) async => [single]);
    await press(tester, 'library_audio_load_again');
    expect(find.text(l10n.libraryAudioLoadFailed), findsNothing);
    expect(row(single.path), findsOneWidget);
  });

  testWidgets('Make DAW project shows the stems rendering, with Cancel', (
    tester,
  ) async {
    final render = Completer<bool>();
    when(() => performance.stemsRendered(any())).thenReturn(false);
    when(
      () => performance.renderStems(
        any(),
        cancelled: any(named: 'cancelled'),
        onProgress: any(named: 'onProgress'),
      ),
    ).thenAnswer((call) {
      (call.namedArguments[#onProgress] as void Function(double))(0.38);
      return render.future;
    });
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_daw_project');

    expect(inCard(find.text(l10n.libraryAudioRenderingStems)), findsOneWidget);
    expect(inCard(find.text('38%')), findsOneWidget);

    // Another recording waits for it.
    await tester.tap(row(recovered.path));
    await tester.pumpAndSettle();
    expect(
      inCard(find.text(l10n.libraryAudioOtherRendering('Evening loop'))),
      findsOneWidget,
    );

    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_main');
    render.complete(false);
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryAudioRenderingStems), findsNothing);
    expect(find.text(l10n.libraryAudioDawProjectFailed), findsNothing);
    verifyNever(() => performance.writeDawProject(any()));
  });

  testWidgets('a full drive is reported over the actions', (tester) async {
    drive.spaceAnswer = const (totalBytes: 10, freeBytes: 0);
    await openAudio(tester);
    await copy(tester, single);

    expect(inCard(find.text(l10n.libraryAudioNotEnoughSpace)), findsOneWidget);
    expect(drive.copies, isEmpty);
  });

  testWidgets('Rename keeps the sheet open on a taken name, then renames the '
      'recording', (tester) async {
    when(() => performance.renameCapture(any(), any()))
        .thenThrow(const PerformanceNameCollision(slug: 'Evening loopx'));
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_rename');
    final sheet = find.byKey(const Key('console_rename_sheet'));
    expect(sheet, findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(
      find.text(l10n.libraryAudioNameTaken('Evening loopx')),
      findsOneWidget,
    );

    final renamed = take('Evening loopx');
    when(() => performance.renameCapture(any(), any()))
        .thenAnswer((_) async => renamed);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    verify(() => performance.renameCapture(single, 'Evening loopx')).called(2);
    expect(inCard(find.text('Evening loopx')), findsOneWidget);
  });

  testWidgets('Use as backing hands the file to the backing player and says '
      'it is loaded', (tester) async {
    final player = mockBackingPlayer();
    await openAudio(tester, backing: player);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_use_as_backing');

    verify(
      () => player.importFile(
        '${single.path}/${single.masterParts.single.file}',
        name: 'Evening loop.wav',
      ),
    ).called(1);
    expect(find.text(l10n.libraryBackingLoaded), findsOneWidget);

    // The line belongs to that file.
    await tester.tap(row(recovered.path));
    await tester.pumpAndSettle();
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryBackingLoaded), findsNothing);
  });

  testWidgets('how Use as backing ended waits for its file to be selected '
      'again', (tester) async {
    final copy = Completer<BackingAsset>();
    await openAudio(
      tester,
      backing: mockBackingPlayer(import: () => copy.future),
    );
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_use_as_backing');
    await tester.tap(row(recovered.path));
    await tester.pumpAndSettle();
    copy.completeError(const BackingFailure(BackingFailureReason.storage));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryBackingNotCopied), findsNothing);

    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryBackingNotCopied), findsOneWidget);
  });

  testWidgets('Use as backing asks before it stops a playing file', (
    tester,
  ) async {
    final player = mockBackingPlayer(
      state: const BackingState(
        loaded: BackingItem(digest: 'x', name: 'Click.wav'),
        player: BackingPlayerState(transport: BackingTransport.playing),
      ),
    );
    await openAudio(tester, backing: player);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_use_as_backing');
    expect(find.text(l10n.libraryBackingReplaceTitle), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    verifyNever(() => player.importFile(any(), name: any(named: 'name')));

    await press(tester, 'library_audio_use_as_backing');
    await tester.tap(find.text(l10n.libraryBackingReplace));
    await tester.pumpAndSettle();
    verify(() => player.useAsBacking(any(), replacing: 'x')).called(1);
  });

  testWidgets('a file being added dims what would move or delete it', (
    tester,
  ) async {
    final player = mockBackingPlayer(
      import: () => Completer<BackingAsset>().future,
    );
    await openAudio(tester, backing: player);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await press(tester, 'library_audio_use_as_backing');

    expect(
      find.text(l10n.libraryBackingAdding('Evening loop')),
      findsOneWidget,
    );
    for (final key in ['use_as_backing', 'rename', 'daw_project', 'delete']) {
      expect(
        tester.widget<SetupButton>(find.byKey(Key('library_audio_$key'))).onTap,
        isNull,
        reason: key,
      );
    }
  });

  for (final (reason, line) in [
    (
      BackingFailureReason.storage,
      (AppLocalizations l) => l.libraryBackingNotCopied,
    ),
    (
      BackingFailureReason.damaged,
      (AppLocalizations l) => l.libraryBackingFailed,
    ),
  ]) {
    testWidgets('Use as backing says why it failed: ${reason.name}', (
      tester,
    ) async {
      final player = mockBackingPlayer(
        import: () => Future.error(BackingFailure(reason)),
      );
      await openAudio(tester, backing: player);
      await tester.tap(row(single.path));
      await tester.pumpAndSettle();
      await press(tester, 'library_audio_use_as_backing');
      expect(find.text(line(l10n)), findsOneWidget);
    });
  }

  testWidgets('a session export has no Rename: its session is renamed in '
      'Sessions', (tester) async {
    await openAudio(tester);
    await press(tester, 'library_audio_folder_sessions');
    await tester.tap(row('session:s-gig'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library_audio_rename')), findsNothing);
  });

  testWidgets('Delete asks first, then deletes the recording', (tester) async {
    when(() => performance.deleteCapture(any())).thenAnswer((_) async {});
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('library_audio_delete')));
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.libraryAudioDeleteTitle('Evening loop')),
      findsOneWidget,
    );
    await press(tester, 'console_confirm_confirm');

    verify(() => performance.deleteCapture(single)).called(1);
  });

  testWidgets("Sessions lists each session's mixdown with its exports", (
    tester,
  ) async {
    when(() => sessions.exportMixdown('s-gig', any())).thenAnswer((call) async {
      File(call.positionalArguments[1] as String).writeAsBytesSync([5]);
    });
    await openAudio(tester);
    await tester.tap(find.byKey(const Key('library_audio_folder_sessions')));
    await tester.pumpAndSettle();

    expect(row('session:s-empty'), findsNothing);
    await tester.tap(row('session:s-gig'));
    await tester.pumpAndSettle();
    expect(
      inCard(find.text(l10n.libraryAudioLong('1:01'), findRichText: true)),
      findsOneWidget,
    );
    expect(find.text(l10n.libraryAudioSessionKept), findsOneWidget);
    expect(inCard(find.text(l10n.libraryAudioExportStems)), findsOneWidget);
    expect(find.byKey(const Key('library_audio_delete')), findsNothing);

    await press(tester, 'library_audio_main');

    expect(drive.files, ['Segno/Sessions/Gig.wav']);
    expect(
      find.text(l10n.libraryAudioCopied('USB', 'Sessions')),
      findsOneWidget,
    );
  });

  testWidgets('a track that starts recording ends Listen', (tester) async {
    when(
      () => performance.startAudition(
        any(),
        stillWanted: any(named: 'stillWanted'),
      ),
    ).thenAnswer(
      (_) async => const AuditionStart(
        result: EngineResult.ok,
        frames: 480000,
        rate: 48000,
        sourceRate: 48000,
      ),
    );
    final looperStates = StreamController<LooperState>();
    addTearDown(looperStates.close);
    await openAudio(tester, looperStates: looperStates.stream);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_audio_preview')));
    await tester.pump();
    expect(listenPlays(tester), isTrue);

    looperStates.add(
      const LooperState(tracks: [Track(state: TrackState.recording)]),
    );
    await tester.pump();
    await tester.pump();

    verify(() => sessions.stopAudition()).called(1);
    expect(listenPlays(tester), isFalse);
  });

  testWidgets('going back to Sessions ends Listen', (tester) async {
    when(
      () => performance.startAudition(
        any(),
        stillWanted: any(named: 'stillWanted'),
      ),
    ).thenAnswer(
      (_) async => const AuditionStart(
        result: EngineResult.ok,
        frames: 480000,
        rate: 48000,
        sourceRate: 48000,
      ),
    );
    await openAudio(tester);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_audio_preview')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('library_tab_sessions')));
    await tester.pumpAndSettle();

    verify(() => sessions.stopAudition()).called(1);
  });

  testWidgets('while an export holds the take, Delete is off and the card '
      'says what it waits for', (tester) async {
    final guards = GuardRegistry();
    final held = guards.enter(
      GuardKind.transfer,
      GuardScope.internal(item: single.path),
      purpose: 'Exporting Evening loop',
    );
    addTearDown(held.release);
    await openAudio(tester, guards: guards);
    await tester.tap(row(single.path));
    await tester.pumpAndSettle();

    final delete = tester.widget<SetupButton>(
      find.byKey(const Key('library_audio_delete')),
    );
    expect(delete.onTap, isNull);
    expect(
      inCard(find.text(l10n.libraryAudioDeleteWaits('Exporting Evening loop'))),
      findsOneWidget,
    );
  });

  group('opened from a saved take’s notice (SEG-142)', () {
    late ValueNotifier<String?> recording;

    setUp(() => recording = ValueNotifier(null));
    tearDown(() => recording.dispose());

    testWidgets('shows Audio with the take selected, Rename beside it', (
      tester,
    ) async {
      recording.value = single.path;
      await openAudio(tester, recording: recording);

      expect(inCard(find.text('Evening loop')), findsOneWidget);
      expect(find.byKey(const Key('library_audio_rename')), findsOneWidget);
    });

    testWidgets('an open Library goes to the take and scrolls to it, whatever '
        'it showed', (tester) async {
      final takes = [for (var i = 0; i < 30; i++) take('Take $i')];
      when(() => performance.listCaptures()).thenAnswer((_) async => takes);
      await openAudio(tester, recording: recording);
      expect(find.byKey(const Key('library_audio_side')), findsNothing);

      recording.value = takes[25].path;
      await tester.pumpAndSettle();
      expect(inCard(find.text('Take 25')), findsOneWidget);
      expect(row(takes[25].path).hitTestable(), findsOneWidget);

      await press(tester, 'library_audio_folder_saved');
      recording.value = takes[1].path;
      await tester.pumpAndSettle();
      expect(inCard(find.text('Take 1')), findsOneWidget);

      await tester.drag(
        find.byKey(const Key('library_audio_rows_performances')),
        const Offset(0, -2000),
      );
      await tester.pumpAndSettle();
      expect(row(takes[1].path).hitTestable(), findsNothing);
      recording.value = takes[1].path;
      await tester.pumpAndSettle();
      expect(row(takes[1].path).hitTestable(), findsOneWidget);
    });

    const manifest = PerformanceManifest(
      slug: 'take',
      finalized: true,
      native: {},
    );

    for (final (why, folder, found, text) in [
      (
        'is on the connected drive',
        'usb/Segno/Performances',
        manifest,
        (AppLocalizations l) => l.libraryRecordingOnDrive('USB'),
      ),
      (
        'is on a drive that is gone',
        'gone/Segno/Performances',
        null,
        (AppLocalizations l) => l.libraryRecordingDriveGone,
      ),
      (
        'was renamed or deleted',
        'exports',
        null,
        (AppLocalizations l) => l.libraryRecordingGone,
      ),
    ]) {
      testWidgets('a take that $why is not in the list, and Audio says so '
          'until another is selected', (tester) async {
        when(performance.exportsRoot)
            .thenAnswer((_) async => '${temp.path}/exports');
        when(() => performance.readManifest(any())).thenReturn(found);
        recording.value = '${temp.path}/$folder/take';
        await openAudio(tester, recording: recording);
        expect(inCard(find.text(text(l10n))), findsOneWidget);

        await tester.tap(row(single.path));
        await tester.pumpAndSettle();
        expect(inCard(find.text('Evening loop')), findsOneWidget);
        expect(find.text(text(l10n)), findsNothing);
      });
    }

    testWidgets('the page opened while the last one closes takes the take', (
      tester,
    ) async {
      addTearDown(resetSegnoNavigatorForTest);
      await openAudio(tester, stage: true);
      unawaited(openLibrary());
      await tester.pumpAndSettle();
      segnoNavigatorKey.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(LibraryPage), findsOneWidget);

      unawaited(openLibrary(recording: single.path));
      await tester.pumpAndSettle();
      expect(inCard(find.text('Evening loop')), findsOneWidget);
    });
  });
}
