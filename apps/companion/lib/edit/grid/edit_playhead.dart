import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// The line that runs with the music over what shows the columns. Nothing is
/// built again while it moves.
class const EditPlayhead({
  /// Where a place in the columns is, 0 to 1 from the left, or null when it is
  /// not in there.
  required final double? Function(double column) at,
  super.key,
}) extends StatefulWidget {
  @override
  State<EditPlayhead> createState() => _EditPlayheadState();
}

class _EditPlayheadState extends State<EditPlayhead> {
  late final ValueNotifier<double?> _position = ValueNotifier(
    widget.at(context.read<PlayheadCubit>().state),
  );

  @override
  void didUpdateWidget(EditPlayhead oldWidget) {
    super.didUpdateWidget(oldWidget);
    _position.value = widget.at(context.read<PlayheadCubit>().state);
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocListener<PlayheadCubit, double>(
    listener: (context, column) => _position.value = widget.at(column),
    child: Playhead(position: _position),
  );
}
