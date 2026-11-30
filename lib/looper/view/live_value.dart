import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/looper/cubit/live_cubit.dart';

/// Builds a widget from the [LiveCubit] above it (#1301, #1563).
///
/// The cubit follows the stream only while this is on screen, and only a
/// change in the value it picked rebuilds [builder]. It follows only while
/// its route is drawn ([TickerMode]): a page pushed over the stage would
/// otherwise keep the stage's meters and progress bars rebuilding under it.
///
/// What it builds paints in a layer of its own ([RepaintBoundary]): the value
/// changes at the engine's poll rate, and its repaint must not repaint the
/// page around it.
class LiveValue<S, T extends Object> extends StatelessWidget {
  /// Creates a [LiveValue] for the [LiveCubit] above it.
  const new({required this.builder, super.key});

  /// Draws the widget for a value.
  final Widget Function(BuildContext context, T value) builder;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: _FollowWhileVisible<S, T>(
        child: BlocBuilder<LiveCubit<S, T>, T>(builder: builder),
      ),
    );
  }
}

/// Tells the [LiveCubit] above whether its route is drawn.
class _FollowWhileVisible<S, T extends Object> extends StatefulWidget {
  const new({required this.child, super.key});

  final Widget child;

  @override
  State<_FollowWhileVisible<S, T>> createState() =>
      _FollowWhileVisibleState<S, T>();
}

class _FollowWhileVisibleState<S, T extends Object>
    extends State<_FollowWhileVisible<S, T>> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.read<LiveCubit<S, T>>().follow(
      visible: TickerMode.valuesOf(context).enabled,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
