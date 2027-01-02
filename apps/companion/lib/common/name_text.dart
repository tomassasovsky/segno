import 'package:flutter/widgets.dart';

/// A name. One that the player gave is cut where it is too long; one of the
/// app's own gets smaller instead, and stays whole.
class const NameText(
  final String name, {
  required final TextStyle style,
  required final bool isOwn,
  final int maxLines = 1,
  final AlignmentDirectional alignment = AlignmentDirectional.center,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => isOwn
      ? FittedBox(
          fit: BoxFit.scaleDown,
          alignment: alignment,
          child: Text(name, style: style),
        )
      : Text(
          name,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
}
