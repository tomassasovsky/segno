import 'dart:async';
import 'dart:math' as math;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_tap.dart';
import 'package:material_ui/material_ui.dart';

/// Shows short messages over [child], one at a time. It goes above the
/// navigator, so a message outlives the page it is about.
class CompanionToasts extends StatefulWidget {
  /// Creates a [CompanionToasts].
  const new({required this.child, super.key});

  /// What is in it.
  final Widget child;

  /// The one above [context].
  static CompanionToastsState of(BuildContext context) =>
      context.findAncestorStateOfType<CompanionToastsState>()!;

  @override
  State<CompanionToasts> createState() => CompanionToastsState();
}

typedef _Toast = ({
  String message,
  String? action,
  VoidCallback? onAction,
  bool atTop,
});

/// Shows and takes away the message.
class CompanionToastsState extends State<CompanionToasts>
    with SingleTickerProviderStateMixin {
  static const Duration _short = Duration(milliseconds: 2800);
  static const Duration _withAction = Duration(seconds: 6);

  /// Slides the message in, and out again.
  late final AnimationController _in = AnimationController(vsync: this)
    ..addStatusListener(_onStatus);

  _Toast? _toast;
  Timer? _timer;
  StreamSubscription<void>? _until;

  /// Shows [message] in place of the one that shows. With an [action], a word
  /// on a button, it stays longer and [onAction] is what the button does.
  /// [atTop] puts it under the header, out of the way of a dock; there only
  /// the button takes touches, and the grid under the words gets the rest.
  /// The message goes before its time when [until] says something.
  void show(
    String message, {
    String? action,
    VoidCallback? onAction,
    bool atTop = false,
    Stream<void>? until,
  }) {
    _stopWaiting();
    _until = until?.listen((_) => hide());
    setState(
      () => _toast = (
        message: message,
        action: action,
        onAction: onAction,
        atTop: atTop,
      ),
    );
    _slide(shown: true);
    // With a screen reader the button cannot be reached in time.
    if (action != null && MediaQuery.accessibleNavigationOf(context)) return;
    _timer = Timer(action == null ? _short : _withAction, hide);
  }

  /// Takes the message away.
  void hide() {
    _stopWaiting();
    _slide(shown: false);
  }

  void _stopWaiting() {
    _timer?.cancel();
    unawaited(_until?.cancel());
    _until = null;
  }

  void _slide({required bool shown}) {
    final still = context.isStill;
    _in.duration = still ? Duration.zero : const Duration(milliseconds: 200);
    unawaited(shown ? _in.forward() : _in.reverse());
  }

  void _onStatus(AnimationStatus status) {
    if (status.isDismissed) setState(() => _toast = null);
  }

  void _act() {
    final act = _toast?.onAction;
    hide();
    act?.call();
  }

  @override
  void dispose() {
    _stopWaiting();
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(child: widget.child),
      if (_toast case final toast?)
        _ToastPlace(
          atTop: toast.atTop,
          slide: _in,
          // It is above the pages, which bring a text style of their own.
          child: Material(
            type: MaterialType.transparency,
            child: _ToastPill(
              message: toast.message,
              action: toast.action,
              atTop: toast.atTop,
              onAction: _act,
              onDismiss: hide,
            ),
          ),
        ),
    ],
  );
}

/// Where the message is, and how it comes from the near edge of the screen.
class const _ToastPlace({
  required final bool atTop,
  required final Animation<double> slide,
  required final Widget child,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    // Clear of the header, and of the tabs of a phone or of the keyboard.
    final near = atTop
        ? scale(wide ? 86 : 122)
        : math.max(
            scale(wide ? 24 : 82),
            MediaQuery.viewInsetsOf(context).bottom + scale(12),
          );
    return Positioned.fill(
      child: SafeArea(
        minimum: const EdgeInsets.symmetric(horizontal: 12),
        child: Align(
          alignment: atTop ? Alignment.topCenter : Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.only(
              top: atTop ? near : 0,
              bottom: atTop ? 0 : near,
            ),
            child: AnimatedBuilder(
              animation: slide,
              builder: (context, child) {
                final hidden = 1 - Curves.ease.transform(slide.value);
                return IgnorePointer(
                  // A button that is leaving would do its work twice.
                  ignoring: slide.status == AnimationStatus.reverse,
                  child: Transform.translate(
                    offset: Offset(
                      0,
                      hidden * (near + scale(96)) * (atTop ? -1 : 1),
                    ),
                    child: child,
                  ),
                );
              },
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class const _ToastPill({
  required final String message,
  required final String? action,
  required final bool atTop,
  required final VoidCallback onAction,
  required final VoidCallback onDismiss,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final action = this.action;
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            ignoring: atTop,
            child: Material(
              color: colors.ink,
              borderRadius: BorderRadius.circular(context.spacing.pill),
            ),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: scale(56)),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              scale(22),
              4,
              scale(
                action == null
                    ? 22
                    : atTop
                    ? 18
                    : 6,
              ),
              4,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: scale(14),
              children: [
                Flexible(
                  child: Semantics(
                    container: true,
                    liveRegion: true,
                    label: message,
                    onDismiss: onDismiss,
                    excludeSemantics: true,
                    child: IgnorePointer(
                      child: Text(
                        message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.button.copyWith(
                          color: colors.onInk,
                          fontSize: scale(15),
                        ),
                      ),
                    ),
                  ),
                ),
                if (action != null)
                  CompanionTap(
                    onTap: onAction,
                    radius: context.spacing.pill,
                    ground: const Color(0xFF050506),
                    minSize: Size(44, scale(context.isWide ? 52 : 48)),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: scale(18)),
                      child: Center(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          action,
                          maxLines: 1,
                          style: context.type.button.copyWith(
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
