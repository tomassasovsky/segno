import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/view/alias_rename_problem.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/rebuild_on.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/sound/board/board_ahead.dart';
import 'package:segno/looper/view/sound/board/board_around.dart';
import 'package:segno/looper/view/sound/board/board_cables.dart';
import 'package:segno/looper/view/sound/board/board_closeup.dart';
import 'package:segno/looper/view/sound/board/board_controls.dart';
import 'package:segno/looper/view/sound/board/board_deck.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/board/board_floor.dart';
import 'package:segno/looper/view/sound/board/board_footswitch.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_header.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_menus.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_plan.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_shelf.dart';
import 'package:segno/looper/view/sound/board/board_strip.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// Sound (SEG-248): one board of pedals for every input, track and output,
/// with every board along the bottom.
class SoundPage extends StatelessWidget {
  /// Creates a [SoundPage] open on `initial`, or on the selected track.
  const new({this.initial, super.key});

  /// Whose board it opens on.
  final FxDestination? initial;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => FxCubit(
      repository: context.read<LooperRepository>(),
      settings: context.read<SettingsRepository>(),
      persistence: context.read<FxChainPersistence>(),
    ),
    // A page of its own route: the Material gives its text the theme's
    // typeface.
    child: Material(
      color: context.soundBoardPalette.ground,
      child: SoundView(initial: initial),
    ),
  );
}

/// What the shelf was opened for: where a pedal goes, the pedal it takes the
/// place of, and whether it opens on the ready-made sounds. `turn` tells one
/// opening from the next.
typedef _ShelfFor = ({
  int turn,
  BoardSlot slot,
  BoardPedal? swapping,
  bool sounds,
});

/// A finger on the board.
class _Press {
  new({required this.pointer, required this.pedal, required this.at})
    : now = at;

  final int pointer;

  /// The pedal it is on.
  final BoardPedal pedal;

  /// Where it went down.
  final Offset at;

  /// Where it is.
  Offset now;

  Timer? hold;
  bool lifted = false;

  /// Where in the picture it holds the pedal, and the size it had there.
  Offset grip = Offset.zero;
  double lifting = 1;

  /// The size the pedal has in the hand.
  double size = 1;
}

/// The Sound page's body.
@visibleForTesting
class SoundView extends StatefulWidget {
  /// Creates a [SoundView].
  const new({this.initial, super.key});

  /// See [SoundPage.initial].
  final FxDestination? initial;

  @override
  State<SoundView> createState() => _SoundViewState();
}

class _SoundViewState extends State<SoundView> with TickerProviderStateMixin {
  final BoardMotion _motion = BoardMotion();
  final BoardCables _cables = BoardCables();
  final FocusNode _focus = FocusNode(debugLabel: 'sound board');
  final GlobalKey<BoardStripState> _strip = GlobalKey();

  /// Ticks when the encoder turned the level.
  final ValueNotifier<int> _shown = ValueNotifier(0);
  late final Ticker _ticker = createTicker(_tick);
  late final AnimationController _light = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );
  late final BoardEdits _edits = BoardEdits(
    fx: context.read<FxCubit>(),
    looper: context.read<LooperBloc>(),
    monitors: context.read<MonitorCubit>(),
    tempo: context.read<TempoCubit>(),
    backing: context.read<BackingMixCubit>(),
    inputs: context.read<InputsCubit>(),
    report: (result, action) {
      if (mounted) notifyFxEditResult(context, result, action: action);
    },
  );
  Duration _last = Duration.zero;

  // What is on show.
  late ChainSpot _spot;
  int _open = 0;

  /// Whether the player opened the pedals every input shares (true) or the
  /// input's own (false). Null until they choose: the input's own then, unless
  /// it has none and there are shared ones.
  bool? _shared;
  double _scroll = 0;
  bool _levels = false;
  String? _zoomed;
  bool _swapping = false;
  bool _copying = false;
  int _control = 0;
  BoardMenu? _menu;
  bool _menuOpen = false;

  /// The menu the finger that is down now closed, so its own button does not
  /// open it again.
  BoardMenu? _menuShut;
  bool _onMenu = false;
  _ShelfFor? _shelf;
  bool _shelfOpen = false;
  ChainSpot? _got;
  Timer? _gotTimer;

  // A finger on the board.
  _Press? _press;
  BoardPedal? _downOn;
  String? _pressed;

  /// Where a pedal in the hand would stand: its section and its place there.
  ({int run, int at})? _preview;

  /// The pedal just let go, until its move has landed.
  String? _landing;
  ChainSpot? _overTile;

  /// Where new pedals come from and where those that leave go, once.
  Offset Function(int index)? _enter;
  Offset? _exit;
  int? _overInput;
  bool _overRemove = false;

  // The board as it was last laid out.
  int _board = 0;
  bool _fresh = true;
  bool _opening = true;
  List<BoardRun> _runs = const [];
  List<List<BoardPedal>> _pedals = const [];
  BoardPlan _plan = BoardPlan(const []);
  InputsBoxPlan _box = InputsBoxPlan(0);
  BoardEnds _ends = (pad: false, recording: false);
  List<List<ChainSpot>> _groups = const [];
  final Map<String, BoardPedal> _seen = {};
  BoardPedal? _closeUp;

  /// The pedal going back from its close-up, over the ground that clears
  /// behind it.
  String? _returning;
  Timer? _returned;

  /// The sound picked from the shelf, until it is loaded.
  VoidCallback? _picked;
  Timer? _loads;

  // The encoder's turn, kept as one step.
  Timer? _turnEnds;
  VoidCallback? _keepTurn;

  /// Where the encoder has turned it to. What is on show can be a frame
  /// behind, and a quick turn would lose steps to it.
  double? _turned;

  bool get _reduced => _motion.reduced;
  String? get _held => _press?.lifted ?? false ? _press?.pedal.id : null;

  @override
  void initState() {
    super.initState();
    final initial =
        widget.initial ??
        FxDestination.recordedTrack(context.read<ControlCubit>().state.cursor);
    _spot = ChainSpot(_shownFor(initial));
    if (initial.part case FxRecordedPart()) {
      final inputs = boardInputs(_track(initial.index));
      _open = math.max(
        0,
        inputs.indexWhere((each) => each.destination == initial),
      );
      _shared = false;
    }
    _edits
      ..here = _here
      ..addListener(_edited);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion.reduced = MediaQuery.disableAnimationsOf(context);
    _lightUp();
  }

  @override
  void dispose() {
    _press?.hold?.cancel();
    _gotTimer?.cancel();
    _turnEnds?.cancel();
    _returned?.cancel();
    _loadNow();
    _ticker.dispose();
    _light.dispose();
    _motion.dispose();
    _focus.dispose();
    _shown.dispose();
    _edits
      ..removeListener(_edited)
      ..dispose();
    super.dispose();
  }

  BoardPlaceShown get _here => (spot: _spot, open: _open, shared: _shared);

  void _edited() {
    if (mounted) setState(() {});
  }

  /// The light runs while the whole board shows.
  void _lightUp() {
    if (_reduced || _zoomed != null || _levels || _shelfOpen) {
      _light.stop();
    } else if (!_light.isAnimating) {
      _light.repeat();
    }
  }

  Track? _track(int channel) => context
      .read<LooperBloc>()
      .state
      .tracks
      .where((track) => track.channel == channel)
      .firstOrNull;

  /// The board [destination] is on: the left of a stereo pair for its right,
  /// and the whole track for one of its inputs.
  FxDestination _shownFor(FxDestination destination) =>
      switch (destination.kind) {
        FxDestinationKind.liveInput => FxDestination.liveInput(
          soundInputShown(context.read<LooperBloc>().state, destination.index),
        ),
        FxDestinationKind.recordedTrack =>
          destination.isAllTracks
              ? const FxDestination.allTracks()
              : FxDestination.recordedTrack(destination.index),
        FxDestinationKind.output => destination,
      };

  // ---------- motion ----------

  void _kick() {
    if (_ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  void _tick(Duration at) {
    final seconds = (at - _last).inMicroseconds / 1e6;
    _last = at;
    final press = _press;
    final held = press != null && press.lifted;
    if (held) {
      if (press.now.dy > 850) {
        _strip.currentState?.slideAt(press.now.dx, seconds);
      }
      _carry(press);
    }
    final count = _motion.motes.length;
    final moving = _motion.step(seconds, _lay);
    if (_motion.motes.length != count) setState(() {});
    if (!moving && !held) _ticker.stop();
  }

  void _lay() => layBoard(
    _cables,
    _motion,
    _plan,
    key: '$_board',
    ends: _ends,
    lifted: _held,
    inputs: _box.middles(_motion.value('inputs')),
    others: _box.others,
    open: _open,
  );

  /// Sends every pedal to its place in the board as it is now.
  void _settle(BoardPedal? zoomed) {
    final held = _held;
    final shown = <String>{};
    final fresh = <BoardPlace>[];
    for (final section in _plan.sections) {
      for (final place in section.places) {
        shown.add(place.id);
        final mote = _motion.motes[place.id];
        if (mote == null || mote.leaving || mote.kind != place.kind) {
          fresh.add(place);
        }
      }
    }
    BoardPose pose(BoardPlace place) {
      if (place.id != zoomed?.id) {
        return (x: place.x, y: place.y, scale: place.scale, opacity: 1);
      }
      return boardClosePose(place.kind.size);
    }

    for (final (i, place) in fresh.indexed) {
      final to = pose(place);
      // A pedal carried to another chain is a new one there. It goes on from
      // where the player let it go.
      final landed = _landing == null ? null : _motion.motes.remove(_landing);
      if (landed != null) _landing = null;
      final from = _enter?.call(i) ?? const Offset(60, 0);
      _motion.motes[place.id] = BoardMote(
        id: place.id,
        kind: place.kind,
        pose: _reduced
            ? to
            : landed != null
            ? (x: landed.x, y: landed.y, scale: landed.scale, opacity: 1)
            : (
                x: to.x + from.dx,
                y: to.y + from.dy,
                scale: to.scale * 0.94,
                opacity: 0,
              ),
      )..target = to;
    }
    for (final section in _plan.sections) {
      for (final place in section.places) {
        if (place.id == held) continue;
        _motion.motes[place.id]!
          ..target = pose(place)
          ..row = place.row;
      }
    }
    var left = false;
    for (final mote in _motion.motes.values) {
      if (mote.leaving || shown.contains(mote.id) || mote.id == held) continue;
      left = true;
      final by = _exit ?? const Offset(0, 40);
      mote
        ..leaving = true
        ..target = (
          x: mote.x + by.dx,
          y: mote.y + by.dy,
          scale: mote.scale,
          opacity: 0,
        );
    }
    if (fresh.isNotEmpty) _enter = null;
    if (left) _exit = null;
    sendBoard(_motion, _plan, fresh: _fresh);
    if (_plan.shape == BoardShape.box) {
      _scroll = _box.keeping(_open, _scroll);
      _motion.send('inputs', _scroll, jump: _fresh);
    } else {
      _motion.drop('inputs');
    }
    for (final i in [0, 1, 2]) {
      // The buttons go with the pedals.
      _motion.sendAdd(i, _plan.sections.elementAtOrNull(i), jump: _fresh);
    }
    _fresh = false;
    _seen.removeWhere((id, _) => !_motion.motes.containsKey(id));
    if (_opening) {
      // The page comes in as a picture of its first frame, so the board has
      // to be standing in it.
      _opening = false;
      _motion.settle(_lay);
    }
    _kick();
  }

  // ---------- what is on show ----------

  int _orderOf(ChainSpot spot) =>
      [for (final group in _groups) ...group].indexOf(spot);

  void _pick(ChainSpot spot, {int open = 0}) {
    if (spot == _spot) return _openInput(open);
    final way = _orderOf(spot) > _orderOf(_spot) ? 1.0 : -1.0;
    _endTurn();
    _edits.forgetRefusal();
    setState(() {
      _enter = (_) => Offset(120 * way, 0);
      _exit = Offset(-90 * way, 0);
      _spot = spot;
      _open = open;
      _shared = null;
      _scroll = 0;
      _board++;
      _fresh = true;
      _zoomed = null;
      _copying = false;
      _menuOpen = false;
      _edits.here = _here;
    });
    _lightUp();
  }

  void _openInput(int open) {
    if (open == _open) return _openGroup(shared: false);
    if (_plan.shape != BoardShape.box) return _openNext(open);
    final way = open > _open ? 1.0 : -1.0;
    setState(() {
      _enter = (_) => Offset(0, 150 * way);
      _exit = Offset(0, -150 * way);
      _open = open;
      _shared = null;
      // A pedal of the input that was open left with it.
      _zoomed = null;
      _copying = false;
      _menuOpen = false;
      _edits.here = _here;
    });
    _lightUp();
  }

  /// Stands the pedals every input shares on the board and folds the open
  /// input's into their case, or the other way round.
  void _openGroup({required bool shared}) {
    if (_plan.shape != BoardShape.box || _plan.sharedOpen == shared) return;
    _endTurn();
    setState(() {
      _shared = shared;
      _zoomed = null;
      _copying = false;
      _menuOpen = false;
      _edits.here = _here;
    });
    _lightUp();
  }

  /// Makes input [open] the one a box would open: while two inputs show side
  /// by side, the one changed last.
  void _openNext(int open, {bool? shared}) {
    _open = open;
    _shared = shared;
    _edits.here = _here;
  }

  /// Keeps the pedals of [home] on show if what is done to it turns two inputs
  /// side by side into a box.
  void _touched(FxDestination home) {
    if (_plan.shape case BoardShape.line || BoardShape.box) return;
    final run = _runs.indexWhere((run) => run.chains.contains(home));
    if (run < 0) return;
    final shared = _runs[run].input == null;
    _openNext(shared ? _open : run, shared: shared);
  }

  /// Has the pedals of [home] on the board when the next ones come: what the
  /// player adds is not put away in the case.
  void _shows(FxDestination home) {
    if (_plan.shape != BoardShape.box) return _touched(home);
    _openNext(_open, shared: _runs.last.chains.contains(home));
  }

  void _zoom(String id) {
    _endTurn();
    if (_find(id) case final pedal?) _touched(pedal.home);
    setState(() {
      if (_zoomed != id) _control = 0;
      _zoomed = id;
      _returning = null;
      _copying = false;
      _menuOpen = false;
    });
    _lightUp();
  }

  void _leaveCloseUp() {
    _endTurn();
    _returned?.cancel();
    _returned = Timer(const Duration(milliseconds: 260), () {
      if (mounted) setState(() => _returning = null);
    });
    setState(() {
      _returning = _zoomed;
      _zoomed = null;
      _copying = false;
      _menuOpen = false;
    });
    _lightUp();
  }

  void _showLevels({required bool on}) {
    _endTurn();
    setState(() {
      _levels = on;
      _menuOpen = false;
    });
    _lightUp();
  }

  /// Opens the footswitches for the pedal seen close up or, as
  /// [BoardMenu.wholeFootswitch], the whole board, the arrow on the button
  /// wherever its words put it.
  void _toggleFootswitches(BoardMenu menu) {
    if (_menuShut == menu) return;
    final button = (menu == BoardMenu.footswitch ? _footswitch : _whole)
        .currentContext
        ?.findRenderObject();
    if (button is RenderBox) {
      _footswitchAt = button
          .localToGlobal(
            button.size.center(Offset.zero),
            ancestor: context.findRenderObject(),
          )
          .dx;
    }
    _toggleMenu(menu);
  }

  void _toggleMenu(BoardMenu menu) {
    if (_menuShut == menu) return;
    _edits.forgetRefusal();
    setState(() {
      _menuOpen = !(_menuOpen && _menu == menu);
      _menu = menu;
    });
  }

  void _shutMenu() {
    if (!_menuOpen) return;
    _edits.forgetRefusal();
    setState(() => _menuOpen = false);
  }

  /// Back: whatever is on top goes first, then the page.
  void _back() {
    if (_shelfOpen) return _closeShelf();
    _loadNow();
    if (_menuOpen) return _shutMenu();
    if (_copying) return setState(() => _copying = false);
    if (_zoomed != null) return _leaveCloseUp();
    if (_levels) return _showLevels(on: false);
    Navigator.maybePop(context);
  }

  void _undo() {
    _endTurn();
    final at = _edits.undoAt;
    if (at == null) return;
    if (at.spot != _spot) {
      _pick(at.spot, open: at.open);
    } else if (at.open != _open) {
      _openInput(at.open);
    }
    setState(() {
      _shared = at.shared;
      _edits.here = _here;
    });
    unawaited(_edits.undo());
  }

  void _flash(ChainSpot spot) {
    _gotTimer?.cancel();
    setState(() => _got = spot);
    _gotTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _got = null);
    });
  }

  void _tapTile(ChainSpot spot) {
    if (_levels) return;
    if (!_copying) return _pick(spot);
    final pedal = _find(_zoomed);
    if (pedal != null) _copy(pedal, spot);
  }

  void _copy(BoardPedal pedal, ChainSpot spot) {
    if (spot == _spot) return;
    unawaited(() async {
      final result = await _edits.copy(spot.destination, pedal.fx);
      if (result.committed && mounted) _flash(spot);
    }());
  }

  BoardPedal? _find(String? id) {
    if (id == null) return null;
    for (final run in _pedals) {
      for (final pedal in run) {
        if (pedal.id == id) return pedal;
      }
    }
    return null;
  }

  // ---------- the shelf ----------

  void _openShelf(BoardSlot slot, {BoardPedal? swapping, bool sounds = false}) {
    _endTurn();
    final address = slot.destination.address!;
    final chain = readFxChain(context, address);
    context.read<FxCubit>().weighAdditions(
      address,
      [
        for (final fx in chain)
          if (swapping == null || fx.slotId != swapping.fx.slotId) fx,
      ],
      {
        for (final kind in PedalKind.values)
          for (final name in kind.pedals)
            if (shelfPedal(name) case final pedal?) name: [pedal.entry],
      },
    );
    setState(() {
      _menuOpen = false;
      _shelf = (
        turn: (_shelf?.turn ?? 0) + 1,
        slot: slot,
        swapping: swapping,
        sounds: sounds,
      );
      _shelfOpen = true;
    });
    _lightUp();
  }

  void _closeShelf() {
    setState(() => _shelfOpen = false);
    _focus.requestFocus();
    _lightUp();
  }

  void _addAt(int section, [int? at]) {
    final run = _plan.runs[section];
    final owners = [for (final pedal in _pedals[run]) pedal.home];
    _openShelf(boardSlot(_runs[run], owners, at ?? owners.length));
  }

  void _put(FxLibraryChoice choice, _ShelfFor shelf) {
    _closeShelf();
    if (shelf.swapping case final old?) {
      unawaited(_swap(old, choice));
      return;
    }
    _shows(shelf.slot.destination);
    _enter = (_) => const Offset(140, 0);
    unawaited(_arrives(_edits.insert(shelf.slot, choice)));
  }

  Future<void> _swap(BoardPedal old, FxLibraryChoice choice) async {
    final close = _zoomed == old.id;
    _swapping = close;
    final result = await _edits.swap(old.home, old.id, choice);
    if (!mounted) return;
    setState(() {
      _swapping = false;
      if (close && result.committed && _zoomed == old.id) {
        _zoomed = result.groupId;
        _control = 0;
      }
    });
  }

  /// Puts a sound from the shelf on the board once the shelf is on its way
  /// down, so its pedals are seen to arrive.
  void _loadFromShelf(FxDestination home, FxLibraryChoice choice) {
    _closeShelf();
    _loadNow();
    _picked = () => _load(home, choice);
    _loads = Timer(const Duration(milliseconds: 120), _loadNow);
  }

  /// Loads the sound just picked without waiting for the shelf: before
  /// anything else is done to the board, or as the page goes.
  void _loadNow() {
    _loads?.cancel();
    final load = _picked;
    _picked = null;
    load?.call();
  }

  void _load(FxDestination home, FxLibraryChoice choice, {int way = 1}) {
    _shows(home);
    _enter = (i) => Offset((160.0 + 60 * i) * way, 0);
    unawaited(_arrives(_edits.load(home, choice)));
  }

  /// Waits for [edit]. When it is refused no pedal comes or goes, and the way
  /// this one was to is not the next one's.
  Future<void> _arrives(Future<FxEditResult> edit) async {
    final (enter, exit) = (_enter, _exit);
    final result = await edit;
    if (result.committed || !mounted) return;
    if (_enter == enter) _enter = null;
    if (_exit == exit) _exit = null;
  }

  Future<void> _save(FxDestination home, String suggested) async {
    final entries = readFxChain(context, home.address!);
    final art = fxSoleRack(entries)?.art;
    final name = await saveFxSound(
      context,
      entries: entries,
      suggested: suggested,
      art: art,
      overStage: false,
    );
    if (name != null) await _edits.named(home, name, art: art);
  }

  Future<void> _rename(int input) async {
    _shutMenu();
    final l10n = context.l10n;
    final label = l10n.routingInputOrdinal(input + 1);
    final inputs = context.read<InputsCubit>().state;
    await showConsoleRenameSheet(
      context,
      title: l10n.routingRenameTitle,
      subtitle: label,
      current: inputs.names[input] ?? '',
      fieldLabel: l10n.routingRenameField(label),
      allowEmpty: true,
      onSave: (name) async => l10n.aliasRenameProblem(
        await _edits.rename(input, name, lifetime: inputs.lifetime),
      ),
    );
  }

  // ---------- the encoder ----------

  void _endTurn() {
    _turnEnds?.cancel();
    _turnEnds = null;
    final keep = _keepTurn;
    _keepTurn = null;
    _turned = null;
    keep?.call();
  }

  void _turn(int delta) {
    final before = _keepTurn;
    final pedal = _find(_zoomed);
    if (pedal != null) {
      final controls = boardControls(context.l10n, pedal.fx);
      if (controls.isEmpty) return;
      final control = controls[math.min(_control, controls.length - 1)];
      final was = control.entry.params[control.index];
      _keepTurn =
          before ??
          () => _edits.keepParams(pedal.home, pedal.id, {control.index: was});
      final to = _turned =
          ((_turned ?? control.setting) + delta * control.detent).clamp(
            0.0,
            1.0,
          );
      _edits.setParam(pedal.home, pedal.id, control.index, control.written(to));
    } else {
      final spot = _spot;
      final was = readSpotLevel(context, spot);
      if (was == null) return;
      _keepTurn = before ?? () => _edits.keepLevel(spot, was);
      final to = _turned = ((_turned ?? was) + delta * 0.01).clamp(
        0.0,
        spotLevelMost(spot),
      );
      _edits.setLevel(spot, to);
      _shown.value++;
    }
    _turnEnds?.cancel();
    _turnEnds = Timer(const Duration(milliseconds: 600), _endTurn);
  }

  // ---------- touch ----------

  void _down(PointerDownEvent event) {
    _loadNow();
    _endTurn();
    final pedal = _downOn;
    final onMenu = _onMenu;
    _downOn = null;
    _onMenu = false;
    _menuShut = null;
    if (_menuOpen && !onMenu) {
      _menuShut = _menu;
      _shutMenu();
    }
    if (_press != null || pedal == null) return;
    final press = _press = _Press(
      pointer: event.pointer,
      pedal: pedal,
      at: event.localPosition,
    );
    setState(() => _pressed = pedal.id);
    if (_zoomed == null) {
      press.hold = Timer(const Duration(milliseconds: 280), () => _lift(press));
    }
  }

  void _lift(_Press press) {
    final mote = _motion.motes[press.pedal.id];
    if (!mounted || _press != press || mote == null) return;
    press
      ..hold?.cancel()
      ..lifted = true
      ..lifting = mote.scale
      // A small one grows, to be seen round the finger.
      ..size = math.max(mote.target.scale, 0.24)
      ..grip = press.at - Offset(mote.x, mote.y);
    setState(() => _pressed = null);
    _kick();
  }

  /// Keeps the pedal in the hand under the finger.
  void _carry(_Press press) {
    final mote = _motion.motes[press.pedal.id];
    if (mote == null) return;
    final at = press.now;
    final small = _overBox(at) || at.dy > 850;
    final share = mote.scale / press.lifting;
    final to = _overBox(at)
        ? at.translate(30, -60)
        : Offset(
            at.dx - press.grip.dx * share,
            at.dy - (small ? 230 : press.grip.dy * share),
          );
    mote
      ..place(to.dx, to.dy)
      ..target = (
        x: to.dx,
        y: to.dy,
        scale: small ? 0.24 : press.size * 1.06,
        opacity: 1,
      );
  }

  bool _overBox(Offset at) =>
      _plan.shape == BoardShape.box && at.dx < 250 && at.dy < _box.bottom;

  void _move(PointerMoveEvent event) {
    final press = _press;
    if (press == null || press.pointer != event.pointer) return;
    press.now = event.localPosition;
    final moved = press.now - press.at;
    if (press.lifted) return _over(press);
    if (_zoomed != null || moved.distance <= 18) return;
    press.hold?.cancel();
    _lift(press);
  }

  /// Works out what is under a pedal in the hand.
  void _over(_Press press) {
    final at = press.now;
    final id = press.pedal.id;
    ChainSpot? tile;
    int? input;
    var preview = _preview;
    final remove = at.dy < 118;
    if (_overBox(at)) {
      final middles = _box.middles(_motion.value('inputs'));
      final on = middles.indexWhere(
        (y) => (y - at.dy).abs() < InputsBoxPlan.spacing / 2,
      );
      if (on >= 0 && on != _open) input = on;
    } else if (at.dy > 870) {
      final box = context.findRenderObject()! as RenderBox;
      final spot = _strip.currentState?.spotAt(box.localToGlobal(at));
      if (spot != null && spot != _spot) tile = spot;
    } else if (!remove) {
      var near = 0;
      for (final (i, section) in _plan.sections.indexed) {
        if (section.distance(at.dx, at.dy) <
            _plan.sections[near].distance(at.dx, at.dy)) {
          near = i;
        }
      }
      preview = (
        run: _plan.runs[near],
        at: _plan.sections[near].indexAt(at.dx, at.dy, lifted: id),
      );
    }
    if (tile == _overTile &&
        input == _overInput &&
        remove == _overRemove &&
        preview == _preview) {
      return;
    }
    setState(() {
      _overTile = tile;
      _overInput = input;
      _overRemove = remove;
      _preview = preview;
    });
  }

  void _up(PointerEvent event) {
    final press = _press;
    if (press == null || press.pointer != event.pointer) return;
    press.hold?.cancel();
    final pedal = press.pedal;
    if (press.lifted) return _letGo(press, let: event is PointerUpEvent);
    setState(() {
      _press = null;
      _pressed = null;
    });
    if (event is! PointerUpEvent) return;
    final mote = _motion.motes[pedal.id];
    final now = _find(pedal.id);
    if (mote == null || now == null) return;
    final down = (press.at.dy - mote.y) / mote.rect.height;
    if (down > boardSwitchTop(mote.kind)) {
      _touched(now.home);
      _edits.toggle(now.home, now.fx, shownOn: now.on);
    } else if (_zoomed == null) {
      _zoom(pedal.id);
    }
  }

  void _letGo(_Press press, {required bool let}) {
    final pedal = _find(press.pedal.id);
    final preview = _preview;
    final tile = _overTile;
    final input = _overInput;
    final remove = _overRemove;
    setState(() {
      _press = null;
      _overTile = null;
      _overInput = null;
      _overRemove = false;
      if (!let || pedal == null || tile != null || input != null || remove) {
        _preview = null;
      }
    });
    _kick();
    if (!let || pedal == null) return;
    if (remove) {
      _touched(pedal.home);
      _exit = const Offset(0, -200);
      unawaited(_arrives(_edits.remove(pedal.home, pedal.id)));
    } else if (tile != null) {
      _copy(pedal, tile);
    } else if (input != null) {
      final run = _runs[input];
      unawaited(
        _moveTo(pedal, (
          destination: run.chains.last,
          at: _pedals[input].length,
        ), open: input),
      );
    } else if (preview != null) {
      final owners = [
        for (final each in _pedals[preview.run])
          if (each.id != pedal.id) each.home,
      ];
      unawaited(
        _moveTo(
          pedal,
          boardSlot(_runs[preview.run], owners, preview.at, from: pedal.home),
        ),
      );
    }
  }

  Future<void> _moveTo(BoardPedal pedal, BoardSlot slot, {int? open}) async {
    _touched(slot.destination);
    if (slot.destination != pedal.home) _landing = pedal.id;
    final id = await _edits.move(pedal.home, pedal.id, slot);
    if (!mounted) return;
    setState(() {
      _preview = null;
      // The pedal is still where it was: nothing took its place.
      if (id == null) _landing = null;
    });
    if (id != null && open != null) _openInput(open);
  }

  // ---------- what it looks like ----------

  /// The chain that is the board's sound: what everything on it goes through,
  /// or a lone input's own while nothing else is there.
  FxDestination? _soundHome() {
    if (_runs.isEmpty) return null;
    final last = _runs.last;
    if (_runs.length > 1 || last.chains.length < 2) return last.chains.last;
    final own = last.chains.last;
    final pedals = _pedals.last;
    return pedals.isNotEmpty && pedals.every((each) => each.home != own)
        ? pedals.first.home
        : own;
  }

  /// The sounds beside [name] in its family, or none.
  List<FxLibraryChoice> _family(
    SoundName name,
    FxCatalogue catalogue,
    List<FxUserPreset> mine,
  ) => switch (name) {
    SoundName(saved: _?) => [for (final each in mine) FxSavedChoice(each)],
    SoundName(:final preset?) => [
      for (final each
          in catalogue.family(preset.family)?.presets ?? const <FxPreset>[])
        FxRackChoice(each),
    ],
    _ => const [],
  };

  List<List<BoardPedal>> _previewed() {
    final held = _find(_press?.pedal.id ?? _landing) ?? _find(_landing);
    final preview = _preview;
    final moving = held ?? _previewPedal;
    if (preview == null || moving == null || preview.run >= _pedals.length) {
      return _pedals;
    }
    return [
      for (final (i, run) in _pedals.indexed)
        () {
          final rest = [
            for (final each in run)
              if (each.id != moving.id) each,
          ];
          if (i == preview.run) {
            rest.insert(math.min(preview.at, rest.length), moving);
          }
          return rest;
        }(),
    ];
  }

  BoardPedal? _previewPedal;

  final GlobalKey _footswitch = GlobalKey();
  final GlobalKey _whole = GlobalKey();
  double _footswitchAt = 1526;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rig = context.select<LooperBloc, SoundRig>((b) => .of(b.state));
    _groups = soundSpots(rig);
    if (!_groups.any((group) => group.contains(_spot))) {
      // What it showed went with the interface.
      _spot = _groups[1].firstOrNull ?? _groups[2].first;
      _open = 0;
      _shared = null;
      _board++;
      _fresh = true;
      _zoomed = null;
      _edits.here = _here;
    }
    final spot = _spot;
    final (track, input) = switch (spot) {
      ChainSpot(:final destination) when !destination.isAllTracks =>
        switch (destination.kind) {
          FxDestinationKind.recordedTrack => (destination.index, null),
          FxDestinationKind.liveInput => (null, destination.index),
          FxDestinationKind.output => (null, null),
        },
      _ => (null, null),
    };
    Track? of(LooperBloc bloc) =>
        bloc.state.tracks.where((each) => each.channel == track).firstOrNull;
    final inputs = context.select<LooperBloc, List<BoardInput>>(
      (b) => boardInputs(of(b)),
    );
    final empty =
        track != null &&
        !context.select<LooperBloc, bool>((b) => of(b)?.hasContent ?? false);
    final soloed =
        track != null &&
        context.select<LooperBloc, bool>((b) => of(b)?.solo ?? false);
    _runs = boardRuns(spot, inputs);
    _pedals = [
      for (final run in _runs)
        [
          for (final home in run.chains)
            for (final fx in watchFxChain(context, home.address!))
              BoardPedal(
                fx: fx,
                home: home,
                chainOn: watchFxChainOn(context, home.address!),
              ),
        ],
    ];
    for (final run in _pedals) {
      for (final pedal in run) {
        _seen[pedal.id] = pedal;
      }
    }
    _open = inputs.isEmpty ? 0 : _open.clamp(0, inputs.length - 1);
    final held = _find(_held);
    if (held != null) _previewPedal = held;
    if (_preview == null) _previewPedal = null;
    final laid = _previewed();
    _plan = BoardPlan(
      [
        for (final run in laid) [for (final pedal in run) pedal.size],
      ],
      open: _open,
      sharedOpen: held != null
          ? _plan.sharedOpen
          : _shared ??
                (_pedals.length > 1 &&
                    _pedals[_open].isEmpty &&
                    _pedals.last.isNotEmpty),
      keep: held == null ? null : _plan.shape,
    );
    if (_box.count != inputs.length) _box = InputsBoxPlan(inputs.length);
    _ends = (
      pad: input != null,
      recording:
          input != null &&
          context.select<LooperBloc, bool>(
            (b) => b.state.tracks.any(
              (each) =>
                  TrackRoute.of(b.state, each.channel).inputs.contains(input),
            ),
          ),
    );
    final onShow = _plan.sections.any(
      (section) =>
          section.fold == null &&
          section.places.any((place) => place.id == _zoomed),
    );
    final folded = {
      for (final section in _plan.sections)
        if (section.fold != null)
          for (final place in section.places) place.id,
    };
    final zoomed = onShow ? _find(_zoomed) : null;
    if (zoomed != null) {
      _closeUp = zoomed;
    } else if (_zoomed != null && !_swapping) {
      // It left the board: an undo took it off, or opened another input.
      _zoomed = null;
      _copying = false;
      if (_menu case BoardMenu.choice || BoardMenu.footswitch) {
        _menuOpen = false;
      }
      _lightUp();
    }
    _settle(zoomed);

    final name = watchSpotName(context, spot);
    final catalogue = context.select<FxCatalogueCubit, FxCatalogue>(
      (c) => c.state.catalogue ?? FxCatalogue.empty,
    );
    final mine = context.watch<FxPresetsCubit>().state;
    final home = _soundHome();
    List<TrackEffect> chainOf(FxDestination home) => [
      for (final run in _pedals)
        for (final pedal in run)
          if (pedal.home == home) pedal.fx,
    ];
    final sound = home == null
        ? null
        : SoundName.of(chainOf(home), catalogue, mine);
    final family = sound == null
        ? const <FxLibraryChoice>[]
        : _family(sound, catalogue, mine);
    final pedals = [for (final run in _pedals) ...run];
    final trails = track == null
        ? null
        : BoardTrails.of([for (final pedal in pedals) pedal.fx]);
    if (trails == null && _menu == BoardMenu.trails) _menuOpen = false;
    final here = _edits.here;
    final close = zoomed != null || (_zoomed != null && _swapping);
    final closeUp = zoomed ?? _closeUp;
    final controls = closeUp == null
        ? const <BoardControl>[]
        : boardControls(l10n, closeUp.fx);
    final behind = close || _levels;
    final returning =
        _returning != _held && _motion.motes.containsKey(_returning)
        ? _seen[_returning]
        : null;
    final still = _reduced;
    final shelf = _shelf;
    final menu = _menu;
    final homes = {for (final pedal in pedals) pedal.home};

    final footswitches = watchFootswitches(context);
    final whole = pedals.isEmpty || input == null && track == null
        ? null
        : footswitches.of(FxChainTarget(spot.destination.address!));
    if (whole == null && _menu == BoardMenu.wholeFootswitch) _menuOpen = false;
    // The rows of these boards are close to one another.
    final chipsSmall = _plan.deck != null || _plan.shape == BoardShape.pair;
    final hand = (
      footswitches: footswitches,
      motion: _motion,
      pressed: _pressed,
      onDown: (BoardPedal pedal) => _downOn = pedal,
      onOpen: _zoom,
    );

    final palette = context.soundBoardPalette;
    final board = Stack(
      children: [
        for (final painter in [
          BoardLoomPainter(
            cables: _cables,
            motion: _motion,
            soundBoardPalette: palette,
          ),
          null,
          BoardRailPainter(motion: _motion, soundBoardPalette: palette),
        ])
          Positioned.fill(
            child: IgnorePointer(
              child: painter == null
                  ? BoardDecks(motion: _motion)
                  : RepaintBoundary(child: CustomPaint(painter: painter)),
            ),
          ),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: BoardCablePainter(
                  cables: _cables,
                  motion: _motion,
                  soundBoardPalette: context.soundBoardPalette,
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: BoardSignalPainter(
                  cables: _cables,
                  motion: _motion,
                  phase: _light,
                  soundBoardPalette: context.soundBoardPalette,
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: BoardMetalPainter(
                  cables: _cables,
                  motion: _motion,
                  soundBoardPalette: context.soundBoardPalette,
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: BoardGaps(
            cables: _cables,
            motion: _motion,
            onTap: (gap) => _addAt(gap.section, gap.at),
          ),
        ),
        for (final (i, section) in _plan.sections.indexed)
          BoardAddButton(
            key: ValueKey(('board_add', _plan.runs[i])),
            index: i,
            section: section,
            motion: _motion,
            alone: _runs.length < 2 && section.places.isEmpty,
            onTap: () => _addAt(i),
          ),
        if (_plan.shape == BoardShape.box)
          for (final (i, shared) in [(0, false), (1, true)])
            BoardCase(
              key: ValueKey(('board_case', shared)),
              place: shared ? BoardPlan.sharedCase : BoardPlan.ownCase,
              count: laid[_plan.runs[i]].length,
              whose: shared
                  ? boardSharedName(l10n, inputs.length)
                  : l10n.boardOnly(
                      watchInputName(context, inputs[_open].input),
                    ),
              folded: _plan.sections[i].fold != null,
              target: held != null && _preview?.run == _plan.runs[i],
              onTap: () => _openGroup(shared: shared),
            ),
        Positioned.fill(
          child: BoardAround(
            spot: spot,
            inputs: inputs,
            counts: [
              for (final pedals in _pedals.take(inputs.length)) pedals.length,
            ],
            cables: _cables,
            empty: empty,
            open: _open,
            target: _overInput,
            plan: _plan,
            box: _box,
            motion: _motion,
            edits: _edits,
            shown: _shown,
            onSource: () => _toggleMenu(BoardMenu.source),
            onOutputs: () => _toggleMenu(BoardMenu.outputs),
            onThrough: () => _toggleMenu(BoardMenu.through),
            trails: trails,
            onTrails: () => _toggleMenu(BoardMenu.trails),
            onOpen: _openInput,
            onScroll: (by) {
              _scroll = (_scroll + by).clamp(0.0, _box.over);
              _motion.send('inputs', _scroll, jump: true);
              _kick();
            },
          ),
        ),
        for (final mote in _motion.motes.values)
          if (mote.id != _held && mote.id != _zoomed && mote.id != _returning)
            if (_seen[mote.id] case final pedal?)
              _HandledPedal(
                key: ValueKey(('board_pedal', pedal.id)),
                pedal: pedal,
                hand: hand,
                folded: folded.contains(pedal.id),
                onDeck: _plan.deck != null,
              ),
        for (final mote in _motion.motes.values)
          if (mote.id != _held && mote.id != _zoomed && mote.id != _returning)
            if (_seen[mote.id] case final pedal?)
              _Footswitch(
                key: ValueKey(('board_chip', pedal.id)),
                pedal: pedal,
                hand: hand,
                folded: folded.contains(pedal.id),
                small: chipsSmall,
              ),
      ],
    );

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) => _back(),
          ),
          StageEncoderTurnIntent: _TurnAction(
            onTurn: _turn,
            taken: () => !_shelfOpen && !_levels && !_menuOpen,
          ),
        },
        child: BlocListener<LooperBloc, LooperState>(
          listenWhen: (before, now) =>
              before.mixGeneration != now.mixGeneration,
          listener: (_, _) => _edits.forget(),
          child: Focus(
            focusNode: _focus,
            autofocus: true,
            child: DefaultTextStyle.merge(
              style: TextStyle(color: context.soundBoardPalette.ink),
              child: Listener(
                onPointerDown: _down,
                onPointerMove: _move,
                onPointerUp: _up,
                onPointerCancel: _up,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: BoardAhead(
                        pedals: [
                          for (final section in _plan.sections)
                            if (section.fold == null)
                              for (final run in _pedals)
                                if (run.any(
                                  (pedal) => section.places.any(
                                    (place) => place.id == pedal.id,
                                  ),
                                ))
                                  run,
                        ],
                        resting:
                            !behind &&
                            !_shelfOpen &&
                            !_menuOpen &&
                            returning == null &&
                            held == null &&
                            !_reduced,
                      ),
                    ),
                    const Positioned.fill(child: SoundFloor()),
                    Positioned.fill(
                      child: IgnorePointer(
                        ignoring: _levels,
                        child: ExcludeFocus(
                          excluding: behind || _shelfOpen,
                          child: AnimatedOpacity(
                            opacity: _levels ? 0 : 1,
                            duration: still ? Duration.zero : boardBack,
                            curve: boardEase,
                            child: board,
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        ignoring: !close,
                        child: GestureDetector(
                          key: const Key('board_dim'),
                          behavior: HitTestBehavior.opaque,
                          onTap: _leaveCloseUp,
                          child: AnimatedOpacity(
                            opacity: close ? 1 : 0,
                            duration: still
                                ? Duration.zero
                                : const Duration(milliseconds: 300),
                            curve: boardEase,
                            child: ColoredBox(
                              color: context.soundBoardPalette.ground,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (zoomed ?? returning case final pedal?)
                      _HandledPedal(
                        key: ValueKey(('board_pedal', pedal.id)),
                        pedal: pedal,
                        hand: hand,
                        close: true,
                      ),
                    if (zoomed ?? returning case final pedal?)
                      _Footswitch(
                        key: ValueKey(('board_chip', pedal.id)),
                        pedal: pedal,
                        hand: hand,
                      ),
                    if (closeUp != null)
                      Positioned.fromRect(
                        // Without a key the header takes its place in this list
                        // when it goes, and is built again from nothing.
                        key: const ValueKey('board_controls'),
                        rect: boardCloseUpPlace,
                        child: _SlideIn(
                          open: close,
                          still: still,
                          onGone: () {
                            if (mounted && _zoomed == null) {
                              setState(() => _closeUp = null);
                            }
                          },
                          child: BoardCloseUp(
                            key: ValueKey(closeUp.id),
                            pedal: closeUp,
                            controls: controls,
                            selected: _control,
                            copying: _copying,
                            onSelect: (i) {
                              if (i == _control) return;
                              _endTurn();
                              setState(() => _control = i);
                            },
                            onSet: (param, value) => _edits.setParam(
                              closeUp.home,
                              closeUp.id,
                              param,
                              value,
                            ),
                            onKept: (before) => _edits.keepParams(
                              closeUp.home,
                              closeUp.id,
                              before,
                              at: here,
                            ),
                            onChoose: (_) => _toggleMenu(BoardMenu.choice),
                            onSwap: () => _openShelf((
                              destination: closeUp.home,
                              at: 0,
                            ), swapping: closeUp),
                            onCopy: () => setState(() => _copying = !_copying),
                            onReset: () => _edits.reset(
                              closeUp.home,
                              closeUp.id,
                              closeUp.fx,
                            ),
                            footswitchKey: _footswitch,
                            footswitchOpen:
                                _menuOpen && _menu == BoardMenu.footswitch,
                            onFootswitch: () =>
                                _toggleFootswitches(BoardMenu.footswitch),
                            onRemove: () {
                              _leaveCloseUp();
                              unawaited(
                                _edits.remove(closeUp.home, closeUp.id),
                              );
                            },
                          ),
                        ),
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      child: ExcludeFocus(
                        excluding: _shelfOpen,
                        child: AnimatedOpacity(
                          opacity: held == null ? 1 : 0.15,
                          duration: const Duration(milliseconds: 200),
                          curve: boardEase,
                          child: BoardHeader(
                            title: close
                                ? closeUp == null
                                      ? ''
                                      : fxBlockName(l10n, closeUp.fx)
                                : _levels
                                ? l10n.boardLevels
                                : name,
                            onBack: _back,
                            onUndo: _edits.canUndo ? _undo : null,
                            sound: behind || home == null || sound == null
                                ? null
                                : BoardSoundPill(
                                    name: switch (sound.name) {
                                      final name? when sound.changed =>
                                        l10n.boardSoundChanged(name),
                                      final name? => name,
                                      null when pedals.isEmpty =>
                                        l10n.boardChooseSound,
                                      null => l10n.boardOwnSound,
                                    },
                                    onChoose: () => _openShelf((
                                      destination: home,
                                      at: chainOf(home).length,
                                    ), sounds: true),
                                    onStep: family.length < 2
                                        ? null
                                        : (way) {
                                            final at = family.indexWhere(
                                              (each) => switch (each) {
                                                FxSavedChoice(:final preset) =>
                                                  preset.id == sound.saved?.id,
                                                FxRackChoice(:final preset) =>
                                                  preset.id == sound.preset?.id,
                                                _ => false,
                                              },
                                            );
                                            _load(
                                              home,
                                              family[(at + way) %
                                                  family.length],
                                              way: way,
                                            );
                                          },
                                  ),
                            footswitch: behind || whole == null
                                ? null
                                : (
                                    // Several in full would take the title's
                                    // room.
                                    shown: footswitchNames(
                                      l10n,
                                      whole,
                                      among: footswitches,
                                      short: whole.length > 1,
                                    ),
                                    name: footswitchNames(
                                      l10n,
                                      whole,
                                      among: footswitches,
                                    ),
                                    open:
                                        _menuOpen &&
                                        _menu == BoardMenu.wholeFootswitch,
                                    key: _whole,
                                    onTap: () => _toggleFootswitches(
                                      BoardMenu.wholeFootswitch,
                                    ),
                                  ),
                            solo: behind || track == null
                                ? null
                                : (
                                    on: soloed,
                                    label: soloed
                                        ? l10n.a11yMixerUnsolo(track + 1)
                                        : l10n.a11yMixerSolo(track + 1),
                                    onTap: () => context.read<LooperBloc>().add(
                                      LooperTrackSoloToggled(track),
                                    ),
                                  ),
                            effects: behind || pedals.isEmpty
                                ? null
                                : (
                                    off: boardEffectsOff(pedals),
                                    onTap: () => _edits.allEffects(
                                      homes,
                                      on: boardEffectsOff(pedals),
                                    ),
                                  ),
                            onLevels: behind
                                ? null
                                : () => _showLevels(on: true),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _Swapped(
                        first: !close || _copying,
                        still: still,
                        one: ExcludeFocus(
                          excluding: _shelfOpen,
                          child: RebuildOn(
                            values: [
                              rig,
                              spot,
                              _levels,
                              held != null,
                              _overTile,
                              _got,
                            ],
                            builder: (context) => BoardStrip(
                              key: _strip,
                              groups: _groups,
                              selected: spot,
                              levels: _levels,
                              held: held != null,
                              target: _overTile,
                              got: _got,
                              onTap: _tapTile,
                              onLevel: _edits.setLevel,
                              onLevelKept: _edits.keepLevel,
                            ),
                          ),
                        ),
                        two: BoardThumbs(
                          pedals: [
                            for (final run in _pedals)
                              if (run.any((each) => each.id == closeUp?.id))
                                ...run,
                          ],
                          selected: closeUp?.id ?? '',
                          onTap: _zoom,
                        ),
                      ),
                    ),
                    _DropPill(open: held != null, hot: _overRemove),
                    if (held != null)
                      _HandledPedal(
                        key: ValueKey(('board_pedal', held.id)),
                        pedal: held,
                        hand: hand,
                        lifted: true,
                        onDeck: _plan.deck != null,
                      ),
                    if (held != null)
                      _Footswitch(
                        key: ValueKey(('board_chip', held.id)),
                        pedal: held,
                        hand: hand,
                        small: chipsSmall,
                      ),
                    if (menu != null)
                      BoardMenuPlace(
                        menu: menu,
                        open: _menuOpen,
                        spot: spot,
                        edits: _edits,
                        trails: trails,
                        pedal: closeUp,
                        footswitchAt: _footswitchAt,
                        control: controls.elementAtOrNull(_control),
                        onDown: () => _onMenu = true,
                        onRename: () => unawaited(_rename(input!)),
                        onDone: _shutMenu,
                        onPick: (position) {
                          final control = controls[_control];
                          final before = control.entry.params[control.index];
                          _edits
                            ..setParam(
                              closeUp!.home,
                              closeUp.id,
                              control.index,
                              control.written(
                                position / (control.param.steps - 1),
                              ),
                            )
                            ..keepParams(closeUp.home, closeUp.id, {
                              control.index: before,
                            });
                        },
                      ),
                    if (shelf != null)
                      Positioned.fill(
                        key: ValueKey(shelf.turn),
                        child: _RiseUp(
                          open: _shelfOpen,
                          still: still,
                          onGone: () {
                            if (mounted && !_shelfOpen) {
                              setState(() => _shelf = null);
                            }
                          },
                          child: BoardShelf(
                            swapping: shelf.swapping == null
                                ? null
                                : fxBlockName(l10n, shelf.swapping!.fx),
                            sounds: shelf.sounds,
                            current: (
                              name: SoundName.of(
                                chainOf(shelf.slot.destination),
                                catalogue,
                                mine,
                              ),
                              chain: chainOf(shelf.slot.destination),
                            ),
                            guess: _guess(context, inputs, input, track),
                            fits: context.select<FxCubit, Map<String, bool>>(
                              (c) => c.state.fitsRoom,
                            ),
                            chainFull:
                                shelf.swapping == null &&
                                chainOf(shelf.slot.destination).length >=
                                    kTrackEffectMax,
                            canSave: chainOf(shelf.slot.destination).isNotEmpty,
                            onPedal: (pedal) => _put(pedal.choice, shelf),
                            onSpare: (preset, pedal) => _put(pedal.choice, (
                              turn: shelf.turn,
                              swapping: null,
                              sounds: false,
                              slot: (
                                destination: shelf.slot.destination,
                                at: fxSparePlace(
                                  preset,
                                  chainOf(shelf.slot.destination),
                                  pedal.name,
                                ),
                              ),
                            )),
                            onSound: (choice) =>
                                _loadFromShelf(shelf.slot.destination, choice),
                            onSave: () =>
                                unawaited(_save(shelf.slot.destination, name)),
                            onClose: _closeShelf,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The family of sounds that suits what comes in, by its slug.
  String _guess(
    BuildContext context,
    List<BoardInput> inputs,
    int? input,
    int? track,
  ) {
    final from =
        input ??
        inputs.firstOrNull?.input ??
        (track == null ? null : watchTrackSources(context, track).firstOrNull);
    return switch (from == null ? null : watchInputGlyph(context, from)) {
      BoardGlyph.mic => 'vocal',
      BoardGlyph.guitar => 'guitar',
      _ => 'studio',
    };
  }
}

/// What every pedal of the page shares: what moves it, the one a finger is on,
/// and what a finger does.
typedef _Hand = ({
  FxFootswitches footswitches,
  BoardMotion motion,
  String? pressed,
  ValueChanged<BoardPedal> onDown,
  ValueChanged<String> onOpen,
});

/// A pedal of the page, in one of its layers.
class _HandledPedal extends StatelessWidget {
  const new({
    required this.pedal,
    required this.hand,
    this.close = false,
    this.lifted = false,
    this.folded = false,
    this.onDeck = false,
    super.key,
  });

  final BoardPedal pedal;
  final _Hand hand;
  final bool close;
  final bool lifted;
  final bool folded;
  final bool onDeck;

  @override
  Widget build(BuildContext context) => BoardPedalView(
    // The same view in every layer, so what is easing in it goes on.
    key: GlobalObjectKey(hand.motion.motes[pedal.id]!),
    pedal: pedal,
    mote: hand.motion.motes[pedal.id]!,
    motion: hand.motion,
    onDown: () => hand.onDown(pedal),
    onOpen: () => hand.onOpen(pedal.id),
    pressed: hand.pressed == pedal.id,
    close: close,
    lifted: lifted,
    folded: folded,
    onDeck: onDeck,
  );
}

/// The footswitch of a pedal of the page, over it in the same layer.
class _Footswitch extends StatelessWidget {
  const new({
    required this.pedal,
    required this.hand,
    this.folded = false,
    this.small = false,
    super.key,
  });

  final BoardPedal pedal;
  final _Hand hand;
  final bool folded;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final among = hand.footswitches;
    final on = among.of(boardFootswitchTarget(pedal));
    String? name({required bool short}) =>
        footswitchNames(context.l10n, on, among: among, short: short);
    return BoardFootswitchChip(
      name: name(short: false),
      shortName: name(short: true),
      mote: hand.motion.motes[pedal.id]!,
      motion: hand.motion,
      folded: folded,
      small: small,
    );
  }
}

/// Turns what the page has selected, unless something over it wants the
/// encoder to move between its buttons.
class _TurnAction extends Action<StageEncoderTurnIntent> {
  new({required this.onTurn, required this.taken});

  final ValueChanged<int> onTurn;
  final ValueGetter<bool> taken;

  @override
  bool isEnabled(StageEncoderTurnIntent intent) => taken();

  @override
  void invoke(StageEncoderTurnIntent intent) => onTurn(intent.delta);
}

/// Runs [then] once the frame is drawn: with motion reduced, what closes has
/// closed while the page is still being built.
void _afterFrame(VoidCallback then) =>
    WidgetsBinding.instance.addPostFrameCallback((_) => then());

/// Slides [child] in from the right while it is [open], and out again.
class _SlideIn extends StatelessWidget {
  const new({
    required this.open,
    required this.still,
    required this.onGone,
    required this.child,
  });

  final bool open;
  final bool still;
  final VoidCallback onGone;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 50, end: open ? 0 : 50),
    duration: still ? Duration.zero : const Duration(milliseconds: 350),
    curve: const Cubic(0.2, 0.8, 0.3, 1),
    onEnd: open ? null : () => _afterFrame(onGone),
    child: IgnorePointer(
      ignoring: !open,
      child: ExcludeFocus(
        excluding: !open,
        // It fades in less time than it slides.
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: open ? 1 : 0),
          duration: still ? Duration.zero : const Duration(milliseconds: 220),
          curve: boardEase,
          builder: (context, opacity, child) =>
              Opacity(opacity: opacity, child: child),
          child: child,
        ),
      ),
    ),
    builder: (context, x, child) =>
        Transform.translate(offset: Offset(x, 0), child: child),
  );
}

/// Brings [child] up over the page while it is [open], and down again.
class _RiseUp extends StatelessWidget {
  const new({
    required this.open,
    required this.still,
    required this.onGone,
    required this.child,
  });

  final bool open;
  final bool still;
  final VoidCallback onGone;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 1, end: open ? 0 : 1),
    duration: still ? Duration.zero : const Duration(milliseconds: 420),
    curve: const Cubic(0.2, 0.85, 0.25, 1),
    onEnd: open ? null : () => _afterFrame(onGone),
    child: IgnorePointer(
      ignoring: !open,
      child: ExcludeFocus(
        excluding: !open,
        child: RepaintBoundary(child: child),
      ),
    ),
    builder: (context, t, child) =>
        FractionalTranslation(translation: Offset(0, t), child: child),
  );
}

/// [one] or [two] in the same place, one fading into the other.
class _Swapped extends StatelessWidget {
  const new({
    required this.first,
    required this.still,
    required this.one,
    required this.two,
  });

  final bool first;
  final bool still;
  final Widget one;
  final Widget two;

  @override
  Widget build(BuildContext context) {
    final duration = still ? Duration.zero : const Duration(milliseconds: 200);
    return Stack(
      alignment: Alignment.bottomCenter,
      children: [
        for (final (on, child) in [(first, one), (!first, two)])
          IgnorePointer(
            ignoring: !on,
            child: ExcludeSemantics(
              excluding: !on,
              child: AnimatedOpacity(
                opacity: on ? 1 : 0,
                duration: duration,
                curve: boardEase,
                child: ExcludeFocus(excluding: !on, child: child),
              ),
            ),
          ),
      ],
    );
  }
}

/// Where a pedal in the hand is let go to take it off the board.
class _DropPill extends StatelessWidget {
  const new({required this.open, required this.hot});

  final bool open;
  final bool hot;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : boardBack;
    final ink = hot
        ? context.soundBoardPalette.bright
        : context.soundBoardPalette.removeInk;
    return AnimatedPositioned(
      duration: duration,
      curve: boardEase,
      left: 0,
      right: 0,
      top: open ? 14 : -106,
      child: IgnorePointer(
        child: ExcludeSemantics(
          excluding: !open,
          child: AnimatedOpacity(
            opacity: open ? 1 : 0,
            duration: duration,
            curve: boardEase,
            child: Center(
              child: AnimatedContainer(
                duration: duration,
                curve: boardEase,
                width: 460,
                height: 92,
                decoration: BoxDecoration(
                  color: hot
                      ? context.soundBoardPalette.removeHot
                      : context.soundBoardPalette.remove,
                  borderRadius: BorderRadius.circular(46),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 16,
                  children: [
                    BoardGlyphView(glyph: BoardGlyph.trash, color: ink),
                    AppText(
                      context.l10n.boardRemove,
                      style: TextStyle(
                        color: ink,
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
