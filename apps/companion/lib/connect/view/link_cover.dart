import 'package:companion/connect/cubit/link_cubit.dart';
import 'package:companion/connect/view/link_line.dart';
import 'package:companion/connect/view/link_off_page.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Shows [child] as far as the link allows. The pages in it stay there under
/// whatever covers them.
class const LinkCover({
  required final Widget child,

  /// Whether the page in [child] shows nothing without the console.
  required final bool needsConsole,

  /// Whether the page in [child] is played with.
  required final bool isPlaying,

  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final link = context.watch<LinkCubit>().state;
    final face = needsConsole || link.face == LinkFace.starting
        ? link.face
        : LinkFace.live;
    final isWaiting = face == LinkFace.waiting;
    final isShown = isWaiting || face == LinkFace.live;
    return Column(
      children: [
        if (isPlaying && link.isSilent && link.face == LinkFace.live)
          LinkLine(context.l10n.connectSilent),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ExcludeFocus(
                excluding: !isShown,
                child: Visibility(
                  visible: isShown,
                  maintainState: true,
                  child: Opacity(opacity: isWaiting ? .4 : 1, child: child),
                ),
              ),
              if (isWaiting) const _TapsNothing(),
              if (face == LinkFace.connecting) const LinkConnectingPage(),
              if (face == LinkFace.off) const LinkOffPage(),
            ],
          ),
        ),
      ],
    );
  }
}

/// Takes every touch and says why nothing happens.
class const _TapsNothing() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final words = context.l10n.connectQuiet;
    return Semantics(
      container: true,
      liveRegion: true,
      label: words,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => CompanionToasts.of(context).show(words),
      ),
    );
  }
}
