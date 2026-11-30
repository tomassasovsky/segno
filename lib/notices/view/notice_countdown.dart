import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:segno/notices/cubit/notices_cubit.dart';
import 'package:segno/notices/model/notice.dart';

/// The shrinking share of a notice's countdown, from 1 to 0.
///
/// Reads [ShownNotice.left] once when the countdown starts, so a bar built
/// while the message is already going by picks the line up where it is. A
/// brief confirmation holds at 1 until [Notice.settle] has passed. Give it a
/// new key when the notice is shown again: that hold starts over, which is
/// what keeps an expression pedal's bar still while the value is moving.
class NoticeCountdown extends StatefulWidget {
  /// Creates a [NoticeCountdown] for [shown].
  const new({required this.shown, required this.builder, super.key});

  /// The message whose time this draws.
  final ShownNotice shown;

  /// Draws the share still left, from 1 to 0.
  final Widget Function(BuildContext context, double left) builder;

  @override
  State<NoticeCountdown> createState() => _NoticeCountdownState();
}

class _NoticeCountdownState extends State<NoticeCountdown> {
  Timer? _hold;
  var _running = false;
  late final double _from = widget.shown.left;

  @override
  void initState() {
    super.initState();
    final hold = widget.shown.notice.settle - widget.shown.age.elapsed;
    if (hold <= Duration.zero) {
      _running = true;
    } else {
      _hold = Timer(hold, () {
        if (!mounted) return;
        setState(() => _running = true);
      });
    }
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_running) return widget.builder(context, 1);
    final from = _hold == null ? _from : 1.0;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: from, end: 0),
      duration: widget.shown.notice.duration * from,
      builder: (context, left, _) => widget.builder(context, left),
    );
  }
}
