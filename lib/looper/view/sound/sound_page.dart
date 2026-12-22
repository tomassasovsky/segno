import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/interface_inputs_cubit.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/edit_panel/edit_panel.dart';
import 'package:segno/looper/view/edit_panel/fx_add_layer.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/sound/sound_map.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// Sound (SEG-240, `SoundMap`): every input, track and output on one page,
/// with the edit panel open under them on whatever was tapped last. The
/// panel has no close and no timeout, so the player goes from one chain to
/// the next without leaving the page.
class SoundPage extends StatelessWidget {
  /// Creates a [SoundPage] open on [initial] or [player], at [tab]; on the
  /// selected track when neither is given.
  const new({
    this.initial,
    this.player,
    this.tab = StageEditTab.effects,
    super.key,
  });

  /// The chain the panel opens on.
  final FxDestination? initial;

  /// The backing or the click, to open on it instead of a chain.
  final SoundPlayer? player;

  /// The tab the panel opens on.
  final StageEditTab tab;

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      // Read once as the page opens: which inputs have 48 V on.
      BlocProvider(
        create: (context) =>
            InterfaceInputsCubit(repository: context.read<LooperRepository>()),
      ),
      // The page's own panel: the stage's stays closed.
      BlocProvider(
        create: (context) => StageEditCubit()
          ..open(
            initial ??
                FxDestination.recordedTrack(
                  context.read<ControlCubit>().state.cursor,
                ),
            tab: tab,
          ),
      ),
    ],
    // A page of its own route: the Material gives its text the theme's
    // typeface.
    child: Material(
      color: StagePalette.band,
      child: SoundView(player: player),
    ),
  );
}

/// The Sound page's body.
@visibleForTesting
class SoundView extends StatefulWidget {
  /// Creates a [SoundView].
  const new({this.player, super.key});

  /// The backing or the click, when the page opens on it.
  final SoundPlayer? player;

  @override
  State<SoundView> createState() => _SoundViewState();
}

class _SoundViewState extends State<SoundView> {
  late final StageEditCubit _edits = context.read<StageEditCubit>();

  /// The backing or the click while the panel shows it: neither has a chain.
  late SoundPlayer? _player = widget.player;

  /// Where the encoder's focus is: the panel.
  final FocusScopeNode _panel = FocusScopeNode(debugLabel: 'sound panel');

  @override
  void initState() {
    super.initState();
    _focusPanel();
  }

  @override
  void dispose() {
    _panel.dispose();
    super.dispose();
  }

  void _focusPanel() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _panel.requestFocus();
  });

  void _close() => Navigator.maybePop(context);

  void _select(FxDestination destination) {
    setState(() => _player = null);
    _edits.open(destination, tab: _edits.state.tab);
    _focusPanel();
  }

  void _selectPlayer(SoundPlayer player) {
    setState(() => _player = player);
    _focusPanel();
  }

  /// What the panel shows can go when the interface changes: it then shows
  /// the first track.
  void _keepSelection(SoundRig rig) {
    final destination = _edits.state.destination;
    if (destination == null) return;
    final index = destination.index;
    final there = switch (destination.kind) {
      FxDestinationKind.recordedTrack => true,
      FxDestinationKind.output => index < rig.buses,
      FxDestinationKind.liveInput => [
        ...rig.inputs,
        ...rig.instruments,
      ].any((source) => source.input == index),
    };
    if (!there) {
      _edits.open(const FxDestination.recordedTrack(0), tab: _edits.state.tab);
    }
  }

  @override
  Widget build(BuildContext context) {
    final destination = context.select<StageEditCubit, FxDestination?>(
      (c) => c.state.destination,
    );
    final player = _player;
    return BlocListener<LooperBloc, LooperState>(
      listenWhen: (before, now) => SoundRig.of(before) != SoundRig.of(now),
      listener: (_, now) => _keepSelection(SoundRig.of(now)),
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        child: Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => _close(),
            ),
          },
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: StagePalette.ink),
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: 112,
                  child: _SoundHeader(onClose: _close),
                ),
                Positioned(
                  left: 24,
                  right: 24,
                  top: 124,
                  child: SoundMap(
                    selected: player == null ? destination : null,
                    player: player,
                    onSelect: _select,
                    onPlayer: _selectPlayer,
                  ),
                ),
                if (player != null)
                  _PanelPlace(
                    scope: _panel,
                    child: _PlayerPanel(player: player),
                  )
                else if (destination != null)
                  Positioned.fill(
                    child: BlocProvider(
                      key: ValueKey(destination),
                      create: (context) => FxCubit(
                        repository: context.read<LooperRepository>(),
                        settings: context.read<SettingsRepository>(),
                        persistence: context.read<FxChainPersistence>(),
                        initial: destination,
                      ),
                      child: _ChainPanel(
                        destination: destination,
                        scope: _panel,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The 112-high band: close, the title, and what a tap does.
class _SoundHeader extends StatelessWidget {
  const new({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: StagePalette.bandRule, width: 2),
        ),
      ),
      child: Row(
        children: [
          // A 64 target around the board's 32 cross.
          StageTap(
            key: const Key('sound_close'),
            semanticLabel: l10n.soundClose,
            borderRadius: 14,
            onTap: onClose,
            child: const SizedBox.square(
              dimension: 64,
              child: Center(
                child: StageGlyphView(
                  glyph: StageGlyph.close,
                  color: StagePalette.ink,
                  size: 32,
                  stroke: 2.4,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          AppText(
            l10n.stageMenuSound,
            style: const TextStyle(
              color: StagePalette.ink,
              fontSize: 38,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 28),
          AppText(
            l10n.soundHint,
            style: const TextStyle(color: StagePalette.muted, fontSize: 22),
          ),
        ],
      ),
    );
  }
}

/// The panel's place under the map, holding the encoder's focus.
class _PanelPlace extends StatelessWidget {
  const new({required this.scope, required this.child});

  final FocusScopeNode scope;
  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 24,
    right: 24,
    bottom: 20,
    height: 588,
    child: FocusScope(node: scope, child: child),
  );
}

/// The backing's or the click's panel: its name and its mix and routing.
/// There are no effects on it, so no tabs.
class _PlayerPanel extends StatelessWidget {
  const new({required this.player});

  final SoundPlayer player;

  @override
  Widget build(BuildContext context) => EditPanelFrame(
    docked: true,
    header: [
      Flexible(
        child: EditPanelTitle(
          name: player.label(context.l10n),
          word: watchSoundPlayerSub(context, player),
        ),
      ),
    ],
    child: PlayerMixTab(key: ValueKey(player), player: player),
  );
}

/// The edit panel on [destination]'s chain, and the add sheet over the page.
class _ChainPanel extends StatefulWidget {
  const new({required this.destination, required this.scope});

  final FxDestination destination;
  final FocusScopeNode scope;

  @override
  State<_ChainPanel> createState() => _ChainPanelState();
}

class _ChainPanelState extends State<_ChainPanel> {
  /// Whether the add sheet is on screen, open or closing.
  bool _sheetUp = false;

  /// The rack the sheet adds into, kept while it closes.
  String? _rack;

  void _cancelAdding() {
    unawaited(context.read<FxCubit>().stopTrial());
    context.read<StageEditCubit>().stopAdding();
  }

  @override
  Widget build(BuildContext context) {
    final adding = context.select<StageEditCubit, bool>((c) => c.state.adding);
    return BlocListener<StageEditCubit, StageEditState>(
      listenWhen: (before, now) => before.adding != now.adding,
      listener: (_, now) {
        if (now.adding) {
          setState(() {
            _sheetUp = true;
            _rack = now.rack;
          });
        } else {
          widget.scope.requestFocus();
        }
      },
      child: Actions(
        actions: {
          // Escape closes the sheet first, then the page.
          if (adding)
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => _cancelAdding(),
            ),
        },
        child: Stack(
          children: [
            _PanelPlace(
              scope: widget.scope,
              child: ExcludeFocus(
                excluding: adding,
                child: EditPanel(destination: widget.destination),
              ),
            ),
            if (adding || _sheetUp)
              FxAddLayer(
                key: const Key('fx_add_layer'),
                destination: widget.destination,
                rack: _rack,
                reduced: MediaQuery.disableAnimationsOf(context),
                open: adding,
                onGone: () => setState(() => _sheetUp = false),
              ),
          ],
        ),
      ),
    );
  }
}
