import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/notices/notices.dart';

/// Says on a track's column how a file's load into it ended (SEG-225,
/// `NoticeLoaded`, `NoticeLoadFailed`), when the Library that started it has
/// closed. An open Library says it in the file's own foot. Behind a page with
/// no message bar it waits for the stage.
class UseInLoopNotices extends StatefulWidget {
  /// Creates a [UseInLoopNotices] over [child].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  /// The audio is on the track.
  static final Notice loaded = Notice(
    id: AppNoticeId.useInLoop,
    icon: NoticeIcon.check,
    overline: (l10n) => l10n.useInLoop,
    title: (l10n) => l10n.noticeAudioLoaded,
    body: (l10n) => l10n.noticeAudioLoadedBody,
  );

  /// The audio did not reach the track, which is empty, or has other audio
  /// when [trackTaken].
  static Notice failed({required bool trackTaken}) => Notice(
    id: AppNoticeId.useInLoop,
    tone: NoticeTone.warning,
    overline: (l10n) => l10n.useInLoop,
    title: (l10n) => l10n.noticeAudioNotLoaded,
    body: (l10n) => trackTaken
        ? l10n.noticeAudioNotLoadedTaken
        : l10n.noticeAudioNotLoadedBody,
  );

  @override
  State<UseInLoopNotices> createState() => _UseInLoopNoticesState();
}

class _UseInLoopNoticesState extends State<UseInLoopNotices> {
  /// The message that waits for the stage, and its track.
  ({int track, Notice notice})? _waiting;

  @override
  void initState() {
    super.initState();
    segnoRouteStack.addListener(_say);
  }

  @override
  void dispose() {
    segnoRouteStack.removeListener(_say);
    super.dispose();
  }

  void _say() {
    if (segnoRouteStack.hasLibrary) _waiting = null;
    final waiting = _waiting;
    if (waiting == null || segnoRouteStack.coversMessageBar) return;
    _waiting = null;
    context.read<NoticesCubit>().showOnTrack(waiting.track, waiting.notice);
  }

  @override
  Widget build(BuildContext context) =>
      BlocListener<LibraryLoopCubit, LibraryLoopState>(
        listenWhen: (previous, current) => previous is LibraryLoopLoading,
        listener: (context, state) {
          _waiting = switch (state) {
            LibraryLoopLoaded(:final track) => (
              track: track,
              notice: UseInLoopNotices.loaded,
            ),
            LibraryLoopFailed(:final track, :final trackTaken) => (
              track: track,
              notice: UseInLoopNotices.failed(trackTaken: trackTaken),
            ),
            LibraryLoopIdle() || LibraryLoopLoading() => null,
          };
          _say();
        },
        child: widget.child,
      );
}
