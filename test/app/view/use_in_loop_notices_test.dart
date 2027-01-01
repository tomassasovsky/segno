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

    /// Ends a load in [end], with the Library on top when [library].
    Future<Notice?> say(
      WidgetTester tester,
      LibraryLoopState end, {
      bool library = false,
    }) async {
      final states = StreamController<LibraryLoopState>();
      addTearDown(states.close);
      final loop = _MockLoopCubit();
      whenListen(loop, states.stream, initialState: loading);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<LibraryLoopCubit>.value(value: loop),
            BlocProvider<NoticesCubit>.value(value: notices),
          ],
          child: UseInLoopNotices(
            child: MaterialApp(
              navigatorKey: navigator,
              navigatorObservers: [segnoRouteStack],
              home: const SizedBox(),
            ),
          ),
        ),
      );
      if (library) {
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: segnoLibraryRouteName),
            builder: (_) => const SizedBox(),
          ),
        );
        await tester.pumpAndSettle();
      }
      states.add(end);
      await tester.pump();
      final shown = notices.state.trackMessage(1)?.notice;
      notices.clear(shown?.id ?? '');
      return shown;
    }

    testWidgets('says on the track that the audio is there', (tester) async {
      final notice = await say(tester, const LibraryLoopLoaded('a', track: 1));

      expect(notice?.overline?.call(l10n), l10n.useInLoop);
      expect(notice?.title(l10n), l10n.noticeAudioLoaded);
      expect(notice?.body?.call(l10n), l10n.noticeAudioLoadedBody);
    });

    testWidgets('says that the audio did not load', (tester) async {
      final notice = await say(tester, const LibraryLoopFailed('a', track: 1));

      expect(notice?.title(l10n), l10n.noticeAudioNotLoaded);
      expect(notice?.body?.call(l10n), l10n.noticeAudioNotLoadedBody);
    });

    testWidgets('says that the track got other audio first', (tester) async {
      final notice = await say(
        tester,
        const LibraryLoopFailed('a', track: 1, trackTaken: true),
      );

      expect(notice?.body?.call(l10n), l10n.noticeAudioNotLoadedTaken);
    });

    testWidgets('says nothing of a cancelled load', (tester) async {
      expect(await say(tester, const LibraryLoopIdle()), isNull);
    });

    testWidgets('leaves it to the Library while that is open', (tester) async {
      final notice = await say(
        tester,
        const LibraryLoopLoaded('a', track: 1),
        library: true,
      );

      expect(notice, isNull);
    });
  });
}
