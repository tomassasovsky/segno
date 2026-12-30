import 'package:companion/l10n/l10n.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// Goes to the next part, and says so when there is none.
void goToNextPart(BuildContext context) {
  final words = context.read<WordsCubit>();
  if (words.state.isLastPart) {
    CompanionToasts.of(context).show(context.l10n.wordsIsLast);
  } else {
    words.next();
  }
}

/// Listens for a page-turn pedal, which types like a keyboard. A foot does not
/// tap the page first, so the keys count wherever the focus is.
class const WordsKeys({required final Widget child, super.key})
    extends StatefulWidget {
  @override
  State<WordsKeys> createState() => _WordsKeysState();
}

class _WordsKeysState extends State<WordsKeys> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// Whether this page shows, with nothing over it. A dialog lies over the
  /// route of the tabs, not over the one of this page.
  bool get _isShown =>
      TickerMode.getValuesNotifier(context).value.enabled &&
      (ModalRoute.isCurrentOf(context) ?? true) &&
      (ModalRoute.isCurrentOf(Navigator.of(context).context) ?? true);

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !_isShown) return false;
    // A control that the keyboard is on has these keys for itself.
    final isFree = FocusManager.instance.primaryFocus is FocusScopeNode?;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.pageDown:
        goToNextPart(context);
      case LogicalKeyboardKey.arrowRight when isFree:
        goToNextPart(context);
      case LogicalKeyboardKey.space when isFree:
        final words = context.read<WordsCubit>();
        if (words.state.place.isOn || words.state.isByHand) {
          goToNextPart(context);
        } else {
          words.start();
        }
      default:
        return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
