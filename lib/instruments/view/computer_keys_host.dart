import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/computer_keys_cubit.dart';

/// Plays instruments from the computer keyboard on desktop builds (#1197
/// D9): above every page in the focus chain, it takes the keys an
/// instrument with its computer keys on maps. A page's own handler sees a
/// key first; Tracks leaves the claimed ones to this one.
///
/// The stuck-key rules (review M8): only a key down is gated (an instrument
/// claims the key, no text field is focused, no Cmd, Ctrl or Alt is held);
/// every key up is passed on, so a sounding key always ends; a key repeat
/// plays nothing; focus leaving the app, the window deactivating and the
/// app pausing let go of every key. Absent on the appliance and in a build
/// without instruments.
class ComputerKeysHost extends StatelessWidget {
  /// Creates a [ComputerKeysHost] over [child].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (context.read<InstrumentSettings?>() == null ||
        context.read<ApplianceHost>().isConsole) {
      return child;
    }
    return BlocProvider(
      create: (context) =>
          ComputerKeysCubit(settings: context.read<InstrumentSettings>()),
      child: _ComputerKeys(child: child),
    );
  }
}

class _ComputerKeys extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_ComputerKeys> createState() => _ComputerKeysState();
}

class _ComputerKeysState extends State<_ComputerKeys> {
  late final ComputerKeysCubit _cubit = context.read<ComputerKeysCubit>();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () => _cubit.releaseAll(),
      onHide: () => _cubit.releaseAll(),
      onPause: () => _cubit.releaseAll(),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final label = computerKeyLabel(event.logicalKey);
    if (label == null) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _cubit.keyUp(label);
      return KeyEventResult.ignored;
    }
    if (!_cubit.state.claims.containsKey(label)) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (_typing() ||
        keyboard.isMetaPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // A repeat of a key that plays plays nothing more.
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    _cubit.keyDown(label);
    return KeyEventResult.handled;
  }

  /// Whether a text field has the focus: its keys are the field's.
  static bool _typing() =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorStateOfType<EditableTextState>() !=
      null;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    onFocusChange: (focused) {
      if (!focused) _cubit.releaseAll();
    },
    child: widget.child,
  );
}

/// The label a computer key mapping names [key] by (`A`, `;`, `1`), upper
/// case, or null for a key no mapping can name (Space, Enter, a modifier).
String? computerKeyLabel(LogicalKeyboardKey key) {
  final label = key.keyLabel;
  if (label.length != 1 || label.trim().isEmpty) return null;
  return label.toUpperCase();
}
