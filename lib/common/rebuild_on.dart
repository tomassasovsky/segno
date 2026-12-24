import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Builds [builder] again only when one of [values] changes, whatever its
/// parent does (SEG-251).
///
/// A page that rebuilds as a whole on every touch rebuilds everything in it.
/// Around a large part that shows none of the change, this leaves that part
/// alone. What the part watches through its own context still rebuilds it.
class RebuildOn extends StatefulWidget {
  /// Creates a [RebuildOn].
  const new({required this.values, required this.builder, super.key});

  /// Everything of the parent's that [builder] reads, compared by value.
  final List<Object?> values;

  /// Builds the part.
  final WidgetBuilder builder;

  @override
  State<RebuildOn> createState() => _RebuildOnState();
}

class _RebuildOnState extends State<RebuildOn> {
  Widget? _built;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built = null;
  }

  @override
  void didUpdateWidget(RebuildOn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.values, widget.values)) _built = null;
  }

  @override
  void reassemble() {
    super.reassemble();
    _built = null;
  }

  @override
  Widget build(BuildContext context) => _built ??= widget.builder(context);
}
