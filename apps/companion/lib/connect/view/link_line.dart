import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';

/// One quiet line above a page.
class const LinkLine(final String text, {super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.spacing.pagePhone,
        vertical: context.scale(3),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: context.type.caption.copyWith(color: context.colors.attention),
      ),
    ),
  );
}
