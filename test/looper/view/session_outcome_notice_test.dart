import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/tracks_commands.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';

import '../../helpers/helpers.dart';

class _MockStorageCubit extends MockCubit<StorageState> implements StorageCubit;

class _Looper extends Mock implements LooperRepository;

/// What the top bar says when a session action settles (#1562).
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  ({String title, String? body, NoticeTone tone})? said(SessionState state) {
    final notice = sessionOutcomeNotice(state);
    if (notice == null) return null;
    return (
      title: notice.title(l10n),
      body: notice.body?.call(l10n),
      tone: notice.tone,
    );
  }

  test('a Save says that a Bounce cannot be undone from it', () {
    const saved = SessionState(
      status: SessionStatus.success,
      outcome: SessionOutcome.saved,
    );
    expect(said(saved)!.body, isNull);
    final notice = sessionOutcomeNotice(saved, holdsBounce: true)!;
    expect(notice.title(l10n), 'Session saved');
    expect(notice.body!(l10n), 'Bounce Undo and Redo are not saved');
  });

  test('a quick Save that named the session says which name', () {
    expect(
      said(
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.savedAs,
          currentSessionId: 's-1',
          currentSessionName: 'New session 2',
        ),
      ),
      (
        title: l10n.sessionSavedAs('New session 2'),
        body: null,
        tone: NoticeTone.success,
      ),
    );
  });

  group("a Save that dropped the open session's audio (SEG-110)", () {
    const undoable = SessionState(
      status: SessionStatus.success,
      outcome: SessionOutcome.saved,
      droppedAudio: DroppedAudio.undoable,
    );

    test('says so and offers Undo while the takes can come back', () {
      var undone = 0;
      final notice = sessionOutcomeNotice(
        undoable,
        undoDroppedAudio: () => undone++,
      )!;
      expect(notice.id, AppNoticeId.sessionAudioDropped);
      expect(notice.tone, NoticeTone.warning);
      expect(notice.title(l10n), 'Session saved without its audio');
      final action = notice.action!;
      expect(action.id, AppNoticeId.sessionAudioDroppedUndo);
      expect(action.label(l10n), 'Undo');
      action.onPressed();
      expect(undone, 1);
    });

    test('an Undo that brought nothing back says the session was not '
        'saved again', () {
      expect(
        said(
          const SessionState(
            status: SessionStatus.failure,
            error: SessionError.audioNotRestored,
          ),
        ),
        (
          title: l10n.sessionAudioNotRestored,
          body: null,
          tone: NoticeTone.warning,
        ),
      );
    });

    test('offers no Undo when nothing can come back', () {
      final notice = sessionOutcomeNotice(
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.saved,
          droppedAudio: DroppedAudio.gone,
        ),
        undoDroppedAudio: () {},
      )!;
      expect(notice.title(l10n), 'Session saved without its audio');
      expect(notice.action, isNull);
    });
  });

  test('missing audio names the session and points to the Library', () {
    expect(
      said(
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.audioDamaged,
          audioToRepair: repairRecordings,
          failedSessionId: 's-a',
          sessions: [SessionSummary(id: 's-a', name: 'Evening loop')],
        ),
      ),
      (
        title: 'Could not open Evening loop',
        body: l10n.sessionLoadAudioDamaged,
        tone: NoticeTone.warning,
      ),
    );
  });

  group('a rig saved apart from the session it left (SEG-138)', () {
    const apart = (session: 'Evening loop', changes: 'New session 5');
    const words =
        'Evening loop kept as it was. Your changes are in New session 5.';

    for (final (name, state, first) in [
      (
        'an Open',
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.loaded,
          currentSessionName: 'Verse',
          savedApart: apart,
        ),
        'Verse opened',
      ),
      (
        'an Open of a session converted from an older version',
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.loaded,
          conversion: SessionConversionNotice(fromVersion: 7, written: true),
          savedApart: apart,
        ),
        l10n.sessionLoadedConverted,
      ),
      (
        'an Open that then failed',
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.modeMismatch,
          savedApart: apart,
        ),
        l10n.sessionLoadFailed,
      ),
      (
        'a power-off that did not go through',
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.savedAs,
          currentSessionName: 'New session 5',
          savedApart: apart,
        ),
        l10n.sessionSavedAs('New session 5'),
      ),
      (
        'a New session, by foot too',
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.newLoop,
          currentSessionName: 'New session 6',
          keptSessionName: 'Evening loop',
          savedApart: apart,
        ),
        null,
      ),
    ]) {
      testWidgets('$name says its own outcome, then names both sessions', (
        tester,
      ) async {
        final looper = _Looper();
        when(() => looper.holdsBounce).thenReturn(false);
        final notices = NoticesCubit();
        addTearDown(notices.close);
        await tester.pumpApp(
          RepositoryProvider<LooperRepository>.value(
            value: looper,
            child: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showSessionOutcome(context, state),
                  child: const Text('show'),
                ),
              ),
            ),
          ),
          notices: notices,
        );
        String? showing() => notices.state.message?.notice.title(l10n);

        await tester.tap(find.text('show'));
        if (first != null) {
          expect(showing(), first);
          await tester.pump(notices.state.message!.notice.onScreen);
        }
        expect(showing(), words);
        await tester.pump(notices.state.message!.notice.onScreen);
        expect(showing(), isNull);
      });
    }
  });

  test('an opened session is a confirmation that names it (#1910)', () {
    expect(
      said(
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.loaded,
          currentSessionName: 'Evening loop',
        ),
      )?.title,
      'Evening loop opened',
    );
  });

  test('a converted session says so, and what the conversion changed', () {
    final notice = said(
      const SessionState(
        status: SessionStatus.success,
        outcome: SessionOutcome.loaded,
        conversion: SessionConversionNotice(
          fromVersion: 7,
          written: true,
          changes: {
            SessionConversionChange.masterEffectsMoved,
            SessionConversionChange.monitorLevelLowered,
            SessionConversionChange.tempoFromLoop,
          },
        ),
      ),
    );
    expect(notice?.title, l10n.sessionLoadedConverted);
    expect(
      notice?.body,
      '${l10n.sessionConvertedKept} ${l10n.sessionConvertedMasterMoved} '
      '${l10n.sessionConvertedMonitorLowered} '
      '${l10n.sessionConvertedTempoFromLoop}',
    );
  });

  test('does not claim a backup the write-back did not make', () {
    final notice = said(
      const SessionState(
        status: SessionStatus.success,
        outcome: SessionOutcome.loaded,
        conversion: SessionConversionNotice(fromVersion: 7, written: false),
      ),
    );
    expect(notice?.title, l10n.sessionLoadedConvertedUnsaved);
    expect(notice?.body, l10n.sessionConvertedNotWritten);
  });

  group('a session that did not load is a warning that says why', () {
    for (final (error, body) in [
      (SessionError.sampleRateMismatch, l10n.sessionLoadSampleRate),
      (SessionError.unsupportedVersion, l10n.sessionLoadNewer),
      (SessionError.unconvertible, l10n.sessionLoadUnconvertible),
      (SessionError.modeMismatch, l10n.sessionLoadModeMismatch),
    ]) {
      test(error.name, () {
        expect(
          said(SessionState(status: SessionStatus.failure, error: error)),
          (title: l10n.sessionLoadFailed, body: body, tone: NoticeTone.warning),
        );
      });
    }

    test('an Open that fails names the session it could not open (#1910)', () {
      expect(
        said(
          const SessionState(
            status: SessionStatus.failure,
            error: SessionError.unsupportedVersion,
            failedSessionId: 'x',
            sessions: [SessionSummary(id: 'x', name: 'Evening loop')],
          ),
        ),
        (
          title: 'Could not open Evening loop',
          body: l10n.sessionLoadNewer,
          tone: NoticeTone.warning,
        ),
      );
    });

    test('a sample-rate mismatch offers Open setup', () {
      final notice = sessionOutcomeNotice(
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.sampleRateMismatch,
        ),
      );
      expect(notice?.action?.label(l10n), l10n.deviceLostBannerAction);
    });
  });

  test('the Library and boot refusals say their own words', () {
    for (final (state, title) in [
      (
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.folderNotEmpty,
        ),
        l10n.libraryFolderNotEmpty,
      ),
      (
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.saveFailed,
        ),
        l10n.librarySaveFailed,
      ),
      (
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.newLoopNotSaved,
          currentSessionName: 'New session 2',
        ),
        l10n.sessionNewLoopNotSaved('New session 2'),
      ),
      (
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.captureInProgress,
        ),
        l10n.libraryTakeStillRunning,
      ),
      (
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.templateDoesNotFit,
        ),
        l10n.sessionTemplateDoesNotFit,
      ),
      (
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.newLoop,
          currentSessionName: 'New session 2',
          trackNamesNotSaved: true,
        ),
        l10n.sessionTrackNamesNotSaved,
      ),
    ]) {
      expect(said(state)?.title, title);
    }
  });

  test('a refused session action is real copy, not a developer string', () {
    final notice = said(
      const SessionState(
        status: SessionStatus.failure,
        error: SessionError.busy,
        errorMessage: 'GuardRefused(GuardKind.sessionApply, blocked by [])',
        refusedBy: GuardKind.restart,
      ),
    );
    expect(notice?.title, 'The console is shutting down.');
  });

  test('a new session asked by foot says which session it kept (#1910)', () {
    expect(
      said(
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.newLoop,
          currentSessionName: 'New session 2',
          keptSessionName: 'Evening loop',
        ),
      ),
      (
        title: 'Evening loop stays in your Library.',
        body: null,
        tone: NoticeTone.neutral,
      ),
    );
  });

  test('a new session asked by foot that could not be saved still says which '
      'session it kept (#1910)', () {
    expect(
      said(
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.newLoopNotSaved,
          currentSessionName: 'New session 2',
          keptSessionName: 'Evening loop',
        ),
      ),
      (
        title: l10n.sessionNewLoopNotSaved('New session 2'),
        body: 'Evening loop stays in your Library.',
        tone: NoticeTone.warning,
      ),
    );
  });

  test('a new session, a boot recovery and the Library catalog say nothing '
      'here', () {
    expect(
      said(
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.newLoop,
          currentSessionName: 'New session 2',
        ),
      ),
      isNull,
    );
    expect(
      said(
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.bootPersistence,
        ),
      ),
      isNull,
    );
    for (final outcome in [
      SessionOutcome.renamed,
      SessionOutcome.deleted,
      SessionOutcome.duplicated,
      SessionOutcome.moved,
      SessionOutcome.folderCreated,
      SessionOutcome.folderRenamed,
      SessionOutcome.folderDeleted,
      SessionOutcome.faceListChanged,
    ]) {
      expect(
        said(SessionState(status: SessionStatus.success, outcome: outcome)),
        isNull,
        reason: outcome.name,
      );
    }
  });

  group('a failed save reads the space on Internal (SEG-174)', () {
    late Completer<void> reading;
    late _MockStorageCubit storage;
    late NoticesCubit notices;

    Notice? said() => notices.state.message?.notice;

    /// Shows the failed save; the space is read once [finish] says so.
    Future<void> fail(WidgetTester tester, {SavedApart? apart}) async {
      reading = Completer<void>();
      storage = _MockStorageCubit();
      when(() => storage.state).thenReturn(const StorageState());
      when(() => storage.refresh()).thenAnswer((_) => reading.future);
      notices = NoticesCubit();
      addTearDown(notices.close);
      await tester.pumpApp(
        BlocProvider<StorageCubit>.value(
          value: storage,
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSessionOutcome(
                context,
                SessionState(
                  status: SessionStatus.failure,
                  error: SessionError.saveFailed,
                  savedApart: apart,
                ),
              ),
              child: const Text('show'),
            ),
          ),
        ),
        notices: notices,
      );
      await tester.tap(find.text('show'));
      await tester.pump();
      // Said at once, before the reading is back.
      expect(said()?.title(l10n), l10n.librarySaveFailed);
      expect(said()?.body, isNull);
    }

    Future<void> finish(WidgetTester tester, {required bool low}) async {
      when(() => storage.state).thenReturn(StorageState(lowInternalSpace: low));
      reading.complete();
      await tester.pump();
    }

    testWidgets('nearly full: says so after the failure', (tester) async {
      await fail(tester);
      await finish(tester, low: true);
      expect(said()?.title(l10n), l10n.sessionSaveFailedLowSpace);
      expect(said()?.body, isNull);
      await tester.pump(const Duration(seconds: 12));
    });

    testWidgets('room left: the failure alone', (tester) async {
      await fail(tester);
      await finish(tester, low: false);
      expect(said()?.title(l10n), l10n.librarySaveFailed);
      expect(said()?.body, isNull);
      await tester.pump(const Duration(seconds: 12));
    });

    testWidgets('then names the sessions of a rig saved apart (SEG-138)', (
      tester,
    ) async {
      await fail(
        tester,
        apart: (session: 'Evening loop', changes: 'New session 5'),
      );
      await finish(tester, low: true);
      expect(said()?.title(l10n), l10n.sessionSaveFailedLowSpace);
      await tester.pump(said()!.onScreen);
      expect(
        said()?.title(l10n),
        'Evening loop kept as it was. Your changes are in New session 5.',
      );
      await tester.pump(const Duration(seconds: 12));
    });

    testWidgets('a message that came since stays', (tester) async {
      await fail(tester);
      notices.show(Notice(id: 'other', title: (l10n) => 'Other'));
      await finish(tester, low: true);
      expect(said()?.id, 'other');
      await tester.pump(const Duration(seconds: 12));
    });
  });

  testWidgets('showSessionOutcome says it in the top bar', (tester) async {
    final looper = _Looper();
    when(() => looper.holdsBounce).thenReturn(true);
    final notices = NoticesCubit();
    addTearDown(notices.close);
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: looper,
        child: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSessionOutcome(
                context,
                const SessionState(
                  status: SessionStatus.success,
                  outcome: SessionOutcome.saved,
                ),
              ),
              child: const Text('show'),
            ),
          ),
        ),
      ),
      notices: notices,
    );
    await tester.tap(find.text('show'));
    expect(notices.state.message?.notice.id, 'session');
    expect(notices.state.message?.notice.body, isNotNull);
    await tester.pump(const Duration(seconds: 4));
  });
}
