import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/view/library_audio_tab.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/theme/theme.dart';

import '../../helpers/helpers.dart';

class _MockLoop extends MockCubit<LibraryLoopState> implements LibraryLoopCubit;

class _MockBacking extends MockCubit<LibraryBackingState>
    implements LibraryBackingCubit;

class _MockTracks extends MockCubit<TracksState> implements TracksCubit;

void main() {
  group(LibraryDriveGoneNotice, () {
    late AppLocalizations l10n;

    setUpAll(() async {
      l10n = await AppLocalizations.delegate.load(const Locale('en'));
    });

    Future<String> noticeOn(
      WidgetTester tester, {
      required String gone,
      LibraryLoopState loop = const LibraryLoopIdle(),
      LibraryBackingState backing = const LibraryBackingIdle(),
    }) async {
      final loops = _MockLoop();
      final backings = _MockBacking();
      final tracks = _MockTracks();
      whenListen(
        loops,
        const Stream<LibraryLoopState>.empty(),
        initialState: loop,
      );
      whenListen(
        backings,
        const Stream<LibraryBackingState>.empty(),
        initialState: backing,
      );
      whenListen(
        tracks,
        const Stream<TracksState>.empty(),
        initialState: const TracksState(names: ['GUITAR', 'BOOM']),
      );
      await tester.pumpApp(
        MultiBlocProvider(
          providers: [
            BlocProvider<LibraryLoopCubit>.value(value: loops),
            BlocProvider<LibraryBackingCubit>.value(value: backings),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: LibraryDriveGoneNotice(
            gone: LibraryDriveGone(gone, files: const {'b.wav'}),
          ),
        ),
      );
      return tester
          .widget<AppText>(find.byKey(const Key('library_audio_no_selection')))
          .data!;
    }

    const loop = LibraryLoopFailed('a.wav', track: 1, lostDrive: 'A');
    const backing = LibraryBackingFailed(
      'a.wav',
      BackingFailureReason.missing,
      lostDrive: 'A',
    );

    testWidgets('says how the load of its own file ended', (tester) async {
      expect(
        await noticeOn(tester, gone: 'A', loop: loop),
        equals(
          '${l10n.libraryDriveAudioGone('A')}\n${l10n.useInLoopFailed('BOOM')}',
        ),
      );
    });

    testWidgets("leaves out a load that another drive's pull ended", (
      tester,
    ) async {
      expect(
        await noticeOn(tester, gone: 'B', loop: loop),
        equals(l10n.libraryDriveAudioGone('B')),
      );
    });

    testWidgets("leaves out a backing copy that another drive's pull ended", (
      tester,
    ) async {
      expect(
        await noticeOn(tester, gone: 'B', backing: backing),
        equals(l10n.libraryDriveAudioGone('B')),
      );
    });
  });
}
