import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/edit_panel/edit_panel.dart';
import 'package:segno/looper/view/edit_panel/fx_add_layer.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// The edit panel over the stage (SEG-233, `PanelFx`): it slides up from the
/// bottom while the loops stay in view above it, and the add sheet opens
/// over both.
///
/// Shown while [StageEditCubit] holds a destination. It opens in 180 ms
/// and closes in 120 ms, easing out; with reduced motion it only fades. A
/// tap above it, its close button, Escape, eight idle seconds or locking
/// the stage closes it. While it is open the encoder is its own: a turn
/// changes the focused tile, a push does what the strip says.
class StageEditLayer extends StatelessWidget {
  /// Creates a [StageEditLayer].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final destination = context.select<StageEditCubit, FxDestination?>(
      (c) => c.state.destination,
    );
    return _EditLayerSwitch(destination: destination);
  }
}

/// Keeps the open panel on screen through its closing motion after the
/// cubit has let it go.
class _EditLayerSwitch extends StatefulWidget {
  const new({required this.destination});

  final FxDestination? destination;

  @override
  State<_EditLayerSwitch> createState() => _EditLayerSwitchState();
}

class _EditLayerSwitchState extends State<_EditLayerSwitch> {
  FxDestination? _shown;

  @override
  void initState() {
    super.initState();
    _shown = widget.destination;
  }

  @override
  void didUpdateWidget(_EditLayerSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.destination != null) _shown = widget.destination;
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    if (shown == null) return const SizedBox.shrink();
    return BlocProvider(
      key: ValueKey(shown),
      create: (context) => FxCubit(
        repository: context.read<LooperRepository>(),
        settings: context.read<SettingsRepository>(),
        persistence: context.read<FxChainPersistence>(),
        initial: shown,
      ),
      child: _EditPanelMotion(
        destination: shown,
        open: widget.destination == shown,
        onGone: () => setState(() => _shown = null),
      ),
    );
  }
}

class _EditPanelMotion extends StatefulWidget {
  const new({
    required this.destination,
    required this.open,
    required this.onGone,
  });

  final FxDestination destination;

  /// Whether the cubit still holds this panel; false runs the close.
  final bool open;

  final VoidCallback onGone;

  @override
  State<_EditPanelMotion> createState() => _EditPanelMotionState();
}

class _EditPanelMotionState extends State<_EditPanelMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 120),
  );

  late final CurvedAnimation _eased = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'edit panel');

  late final StageEditCubit _edits = context.read<StageEditCubit>();

  Timer? _idle;

  /// Whether the add sheet is still on screen, closing or open. The panel
  /// can open with it up (`openFx(add: true)` from Sound's `+`).
  late bool _sheetUp = _edits.state.adding;

  /// The rack the add sheet adds into, kept while the sheet closes so its
  /// title does not change on the way out.
  late String? _addRack = _edits.state.rack;

  /// Fingers on the panel: a held block or tile is not idle.
  int _pointers = 0;

  /// How long the panel stays open with nothing touched.
  static const Duration idleClose = Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    _motion.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
    _touched();
  }

  @override
  void didUpdateWidget(_EditPanelMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open && !widget.open) unawaited(_leave());
    // Opened again while it was closing: it comes back.
    if (!oldWidget.open && widget.open) {
      _motion.forward();
      _touched();
    }
  }

  @override
  void dispose() {
    _idle?.cancel();
    _eased.dispose();
    _motion.dispose();
    _scope.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    _idle?.cancel();
    await _motion.reverse();
    if (mounted && !widget.open) widget.onGone();
  }

  void _close() {
    if (widget.open) _edits.dismiss();
  }

  /// Whether a page (Sound, Pedals) is pushed over the stage.
  bool _covered = false;

  /// Whether a block's options or a rack's menu is open in the chain, or a
  /// `?` bubble in the Mix tab.
  bool _menu = false;

  void _menuChanged(bool open) {
    if (!mounted || open == _menu) return;
    _menu = open;
    _touched();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The idle count waits while a page covers the stage, and starts again
    // when the stage is back in front.
    final covered = !(ModalRoute.of(context)?.isCurrent ?? true);
    if (covered == _covered) return;
    _covered = covered;
    _touched();
  }

  /// Starts the idle count again. The add sheet holds it: a sound being
  /// chosen is not idle; so does a held finger, a page over the stage, an
  /// open block or rack menu and an open `?` bubble.
  void _touched() {
    _idle?.cancel();
    if (_edits.state.adding || _pointers > 0 || _covered || _menu) return;
    _idle = Timer(idleClose, _close);
  }

  void _lifted() {
    if (_pointers > 0) _pointers--;
    _touched();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final adding = context.select<StageEditCubit, bool>((c) => c.state.adding);
    return MultiBlocListener(
      listeners: [
        BlocListener<StageLockCubit, StageLockState>(
          listenWhen: (before, now) => now.locked && !before.locked,
          listener: (_, _) => _close(),
        ),
        BlocListener<StageEditCubit, StageEditState>(
          listenWhen: (before, now) => before.adding != now.adding,
          listener: (_, now) {
            if (now.adding) {
              setState(() {
                _sheetUp = true;
                _addRack = now.rack;
              });
            }
            _touched();
          },
        ),
      ],
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        child: Actions(
          // Sees every encoder turn and press the panel's controls take, so
          // the encoder keeps the panel open as a touch does.
          dispatcher: _TouchDispatcher(_touched),
          actions: <Type, Action<Intent>>{
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) {
                if (adding) {
                  unawaited(context.read<FxCubit>().stopTrial());
                  _edits.stopAdding();
                } else {
                  _close();
                }
                return null;
              },
            ),
          },
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              _pointers++;
              _touched();
            },
            onPointerUp: (_) => _lifted(),
            onPointerCancel: (_) => _lifted(),
            child: FocusScope(
              node: _scope,
              onKeyEvent: (_, _) {
                _touched();
                return KeyEventResult.ignored;
              },
              child: Stack(
                children: [
                  // Above the panel the loops stay in view, dimmed toward
                  // it; a tap there closes the panel.
                  Positioned(
                    top: StageTopBar.height,
                    left: 0,
                    right: 0,
                    bottom: EditPanel.inset + EditPanel.height,
                    child: GestureDetector(
                      key: const Key('edit_panel_outside'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _close,
                      child: FadeTransition(
                        opacity: _eased,
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: SizedBox(
                            height: 260,
                            width: double.infinity,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    context.stagePalette.panelFadeTop,
                                    context.stagePalette.panelFadeBottom,
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: EditPanel.inset,
                    right: EditPanel.inset,
                    bottom: EditPanel.inset,
                    height: EditPanel.height,
                    child: AnimatedBuilder(
                      animation: _eased,
                      builder: (context, child) {
                        final t = _eased.value;
                        if (reduced) return Opacity(opacity: t, child: child);
                        return FractionalTranslation(
                          translation: Offset(0, 1.1 * (1 - t)),
                          child: child,
                        );
                      },
                      child: ExcludeFocus(
                        excluding: adding,
                        child: EditPanel(
                          destination: widget.destination,
                          onClose: _close,
                          onMenu: _menuChanged,
                        ),
                      ),
                    ),
                  ),
                  if (adding || _sheetUp)
                    FxAddLayer(
                      key: const Key('fx_add_layer'),
                      destination: widget.destination,
                      rack: _addRack,
                      reduced: reduced,
                      open: adding,
                      onGone: () => setState(() => _sheetUp = false),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Runs actions as usual and calls [onEncoder] for each encoder turn or
/// press the stage takes.
class _TouchDispatcher extends ActionDispatcher {
  const new(this.onEncoder);

  final VoidCallback onEncoder;

  @override
  Object? invokeAction(
    covariant Action<Intent> action,
    covariant Intent intent, [
    BuildContext? context,
  ]) {
    if (intent is StageEncoderTurnIntent || intent is StageEncoderPressIntent) {
      onEncoder();
    }
    return super.invokeAction(action, intent, context);
  }
}
