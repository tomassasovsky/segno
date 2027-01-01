import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/app/view/use_in_loop_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/notices/notices.dart';

class _MockLoopCubit extends MockCubit<LibraryLoopState>
    implements LibraryLoopCubit;

void main() {
  group(UseInLoopNotices, () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    const loading = LibraryLoopLoading('a', track: 1, name: 'Groove idea');

    late NoticesCubit notices;

    setUp(() => notices = NoticesCubit());

    tearDown(() => notices.close());

    /// Ends a load in [end], with the route [over] on top of the stage.
    Future<NavigatorState> finish(
      WidgetTester tester,
      LibraryLoopState end, {
      String? over,
    }) async {
      final states = StreamController<LibraryLoopState>();
      addTearDown(states.close);
      final loop = _MockLoopCubit();
      whenListen(loop, states.stream, initialState: loading);
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<LibraryLoopCubit>.value(value: loop),
            BlocProvider<NoticesCubit>.value(value: notices),
          ],
          child: UseInLoopNotices(
            child: MaterialApp(
              navigatorKey: key,
              navigatorObservers: [segnoRouteStack],
              home: const SizedBox(),
            ),
          ),
        ),
      );
      final navigator = key.currentState!;
      if (over != null) {
        navigator.push(
          MaterialPageRoute<void>(
            settings: RouteSettings(name: over),
            builder: (_) => const SizedBox(),
          ),
        );
        await tester.pumpAndSettle();
      }
      states.add(end);
      await tester.pump();
      return navigator;
    }

    /// What the track says, which then goes, so that no timer is left.
    Notice? said() {
      final notice = notices.state.trackMessage(1)?.notice;
      if (notice != null) notices.clear(notice.id);
      return notice;
    }

    testWidgets('says on the track that the audio is there', (tester) async {
      await finish(tester, const LibraryLoopLoaded('a', track: 1));
      final notice = said();

      expect(notice?.overline?.call(l10n), l10n.useInLoop);
      expect(notice?.title(l10n), l10n.noticeAudioLoaded);
      expect(notice?.body?.call(l10n), l10n.noticeAudioLoadedBody);
    });

    testWidgets('says that the audio did not load', (tester) async {
      await finish(tester, const LibraryLoopFailed('a', track: 1));
      final notice = said();

      expect(notice?.title(l10n), l10n.noticeAudioNotLoaded);
      expect(notice?.body?.call(l10n), l10n.noticeAudioNotLoadedBody);
    });

    testWidgets('says that the track got other audio first', (tester) async {
      await finish(
        tester,
        const LibraryLoopFailed('a', track: 1, trackTaken: true),
      );
      final notice = said();

      expect(notice?.body?.call(l10n), l10n.noticeAudioNotLoadedTaken);
    });

    testWidgets('says nothing of a cancelled load', (tester) async {
      await finish(tester, const LibraryLoopIdle());

      expect(said(), isNull);
    });

    testWidgets('leaves it to the Library while that is open', (tester) async {
      final navigator = await finish(
        tester,
        const LibraryLoopLoaded('a', track: 1),
        over: segnoLibraryRouteName,
      );
      expect(said(), isNull);

      navigator.pop();
      await tester.pumpAndSettle();
      expect(said(), isNull);
    });

    testWidgets('waits behind a page with no message bar', (tester) async {
      final navigator = await finish(
        tester,
        const LibraryLoopLoaded('a', track: 1),
        over: segnoSettingsRouteName,
      );
      expect(said(), isNull);

      navigator.pop();
      await tester.pumpAndSettle();
      expect(said(), UseInLoopNotices.loaded);
    });
  });
}
