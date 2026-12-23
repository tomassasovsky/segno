import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/still_picture.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

/// Lays the Sound page out unseen over [child] once, soon after the app
/// starts, so its pictures are taken before anyone opens it (SEG-251): on the
/// console they held up the first opening for a fifth of a second. At the
/// end it takes one picture of the whole page, as the page's way in does: the
/// first one costs the console's GPU driver more than a frame.
///
/// It waits until [child] is what is on screen and no track records or plays.
class SoundWarmUp extends StatefulWidget {
  /// Creates a [SoundWarmUp].
  const new({required this.child, super.key});

  /// The stage.
  final Widget child;

  @override
  State<SoundWarmUp> createState() => _SoundWarmUpState();
}

class _SoundWarmUpState extends State<SoundWarmUp> {
  /// Between two looks at whether the app is idle.
  static const _wait = Duration(seconds: 2);

  /// How long the page stays: a frame for each of its pictures, and room.
  static const _stay = Duration(milliseconds: 1500);

  late Timer _timer;
  bool _warming = false;
  final _page = SnapshotController();

  @override
  void initState() {
    super.initState();
    _timer = Timer(_wait, _start);
  }

  bool get _idle =>
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      context.read<LooperBloc>().state.tracks.every(
        (track) =>
            track.state == TrackState.empty ||
            track.state == TrackState.stopped,
      );

  void _start() {
    if (!_idle) {
      _timer = Timer(_wait, _start);
      return;
    }
    context.read<FxCatalogueCubit>().load();
    setState(() => _warming = true);
    _timer = Timer(_stay, _finish);
  }

  void _finish() {
    _page.allowSnapshotting = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _warming = false);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      if (_warming)
        IgnorePointer(
          child: ExcludeSemantics(
            child: ExcludeFocus(
              child: ClipRect(
                clipper: const _Nothing(),
                child: SnapshotWidget(
                  controller: _page,
                  mode: SnapshotMode.permissive,
                  child: const StillPicturesInTurn(child: SoundPage()),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

/// Shows nothing of what it clips, which is painted all the same.
class _Nothing extends CustomClipper<Rect> {
  const new();

  @override
  Rect getClip(Size size) => Rect.zero;

  @override
  bool shouldReclip(_Nothing oldClipper) => false;
}
