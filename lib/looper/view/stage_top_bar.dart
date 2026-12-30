import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/control/model/foot_speed.dart' show speedFactorLabel;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_manage.dart';
import 'package:segno/looper/cubit/keyboard_instrument_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/missing_beat.dart';
import 'package:segno/looper/view/foot_mode_name.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_keyboard_panel.dart';
import 'package:segno/looper/view/stage_lock_layer.dart';
import 'package:segno/looper/view/stage_menu.dart';
import 'package:segno/looper/view/stage_mode_reason.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_session_menu.dart';
import 'package:segno/looper/view/stage_tempo_panel.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';

/// The stage's top band (SEG-228, `STAGE / Top band`): the session name
/// at the leading edge with the foot mode under it outside Record, then the
/// tempo and the loop mode with its start rule, then Menu and Lock.
///
/// The session name opens Save, Save as… and Rename under the band
/// (SEG-193), the tempo the tempo panel, and the loop mode Loop settings on
/// its Loop mode tab. Sessions, Sound, Instruments, Setup and
/// Record performance are behind the menu button ([StageMenuLayer]).
///
/// Locked, the readouts ignore touches, Menu folds away and Lock turns into
/// the white unlock square, the one way back ([StageLockButton]).
///
/// Each element subscribes to its own slice, so a session rename rebuilds the
/// name and a tempo change the tempo.
class StageTopBar extends StatefulWidget {
  /// Creates a [StageTopBar].
  const new({super.key});

  /// The band's height: the redesign's 112.
  static const double height = 112;

  /// The rule along the band's bottom edge.
  static const double rule = 2;

  /// The track run's inset from the screen edges: the pen's 60.
  static const double sideInset = 60;

  /// The least room a band message keeps on the centre, whatever the
  /// session name or the readouts on the right: its mark and a few words
  /// on two lines.
  static const double messageRoom = 360;

  /// The band's own inset from the screen edges: the board's 24.
  static const double bandInset = 24;

  /// The narrowest row the band's groups fit at full size. In a narrower
  /// window the row is laid out at this width and scaled down as one piece.
  static const double rowWidth = 1200;

  /// How much the row is scaled in a stage [width] wide.
  static double rowScale(double width) =>
      ((width - 2 * bandInset) / rowWidth).clamp(0, 1).toDouble();

  /// The board's gap between the band's groups.
  static const double _gap = 24;

  @override
  State<StageTopBar> createState() => _StageTopBarState();
}

class _StageTopBarState extends State<StageTopBar> {
  final _KeyboardFit _keyboard = _KeyboardFit();

  @override
  void initState() {
    super.initState();
    _keyboard.addListener(_decideAgain);
  }

  @override
  void dispose() {
    _keyboard.dispose();
    super.dispose();
  }

  bool _namesInstrument() => _keyboard.value;

  /// The layout found that the button's room came or went: what the band says
  /// of a press depends on it, so it is built again after this frame.
  void _decideAgain() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) setState(() {});
  });

  @override
  Widget build(BuildContext context) {
    final locked = context.select<StageLockCubit, bool>(
      (cubit) => cubit.state.locked,
    );
    final reason = StageModeReason.of(context);
    return Container(
      key: const Key('stage_top_bar'),
      height: StageTopBar.height,
      decoration: BoxDecoration(
        color: context.stagePalette.band,
        border: Border(
          bottom: BorderSide(
            color: context.stagePalette.bandRule,
            width: StageTopBar.rule,
          ),
        ),
      ),
      // The backing panel hangs from the band: its pill and the menu's
      // Backing track open it (SEG-232).
      child: DefaultTextStyle.merge(
        style: const TextStyle(fontFamily: SurfaceTheme.displayFont),
        child: StageNoticeBand(
          child: StageBackingPanelHost(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: StageTopBar.bandInset,
              ),
              child: BlocProvider(
                create: (context) => KeyboardInstrumentCubit(
                  instruments: context.read<InstrumentRepository?>(),
                ),
                child: _NarrowScale(
                  child: _BandRow(
                    locked: locked,
                    reason: reason,
                    message:
                        reason != null ||
                        StageNoticeMessage.shows(
                          context,
                          namesInstrument: _namesInstrument,
                        ),
                    keyboard: _keyboard,
                    backing: StageBackingPill.roomOf(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether the band has room for the keyboard's button, as it was last laid
/// out with no message up. A message makes the readouts beside it shorter, so
/// its own time does not count: the answer holds until it has gone.
class _KeyboardFit extends ValueNotifier<bool> {
  new() : super(false);
}

/// Menu and Lock (`Top band: icon Lock`). Nothing beside them moves
/// sideways: locking fades Menu out where it sits in 160 ms, eased out,
/// while Lock turns white in place ([StageLockButton]); unlocking fades it
/// back. The held pill grows to the left over Menu's place and the loop
/// mode, which fades out under it ([opened]) and back as it closes. Menu
/// sits 16 from the loop mode, the board's 24 less its 8, and 10 from Lock.
/// With reduced motion the change is instant.
class _TrailingButtons extends StatelessWidget {
  const new({required this.locked, required this.opened});

  final bool locked;

  /// How far the held pill is open.
  final ValueNotifier<double> opened;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      TweenAnimationBuilder<double>(
        tween: Tween(end: locked ? 1 : 0),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : StageLockButton.morph,
        curve: Curves.easeOut,
        builder: (context, folded, menu) =>
            _MenuFade(folded: folded, locked: locked, child: menu!),
        child: const _MenuButton(),
      ),
      // The held pill is wider than Lock: it overflows to the left, over
      // Menu's place and the loop mode, and takes no room in the row.
      SizedBox.square(
        dimension: StageLockButton.size,
        child: OverflowBox(
          alignment: Alignment.centerRight,
          minWidth: 0,
          maxWidth: double.infinity,
          child: StageLockButton(opened: opened),
        ),
      ),
    ],
  );
}

/// Menu at a point of its fade: [folded] 0 is Menu, 1 is its empty place.
/// Locked, Menu takes no touch, focus or reader: a tap on Menu just after
/// Lock must not open the menu over the locked stage.
class _MenuFade extends StatelessWidget {
  const new({required this.folded, required this.locked, required this.child});

  final double folded;
  final bool locked;
  final Widget child;

  /// Menu's place: 16, Menu's 64 and the 10 before Lock.
  static const double slot = 16 + StageLockButton.size + 10;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 10),
    child: IgnorePointer(
      ignoring: locked,
      child: ExcludeFocus(
        excluding: locked,
        child: ExcludeSemantics(
          excluding: locked,
          child: Opacity(opacity: 1 - folded, child: child),
        ),
      ),
    ),
  );
}

/// The band's tempo, loop mode and buttons. It owns how far the held pill
/// is open, so the loop mode fades under the pill as it grows.
class _BandTail extends StatefulWidget {
  const new({required this.locked});

  final bool locked;

  @override
  State<_BandTail> createState() => _BandTailState();
}

class _BandTailState extends State<_BandTail> {
  final ValueNotifier<double> _opened = ValueNotifier(0);

  @override
  void dispose() {
    _opened.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      AbsorbPointer(
        absorbing: widget.locked,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _TempoBlock(),
            const SizedBox(width: 20),
            ValueListenableBuilder<double>(
              valueListenable: _opened,
              builder: (context, opened, mode) =>
                  Opacity(opacity: 1 - opened, child: mode),
              // At least as wide as the held pill reaches past Menu's
              // place, so the pill never covers the tempo: only a short
              // rule under long words (`Empieza al instante`) needs it.
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: math.max(
                    0,
                    StageLockButton.heldWidthOf(context) -
                        StageLockButton.size -
                        _MenuFade.slot -
                        20,
                  ),
                ),
                child: const Align(
                  alignment: Alignment.centerRight,
                  widthFactor: 1,
                  child: _LoopModeBlock(),
                ),
              ),
            ),
          ],
        ),
      ),
      _TrailingButtons(locked: widget.locked, opened: _opened),
    ],
  );
}

/// Lays the band's row out at [StageTopBar.rowWidth] and scales it down
/// as one piece in a window narrower than that, so no group overflows or
/// squeezes the name to nothing.
class _NarrowScale extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        constraints.maxWidth >= StageTopBar.rowWidth
        ? child
        : FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: StageTopBar.rowWidth,
              // As high as the band once scaled, so a message's time line
              // stays on the band's edge.
              height:
                  constraints.maxHeight *
                  StageTopBar.rowWidth /
                  constraints.maxWidth,
              child: child,
            ),
          ),
  );
}

/// The line under the session name: the foot mode's chip, then the set being
/// played.
class _UnderName extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final chip = context.select<ControlCubit, bool>(
      (cubit) => cubit.state.mode != InteractionMode.record,
    );
    final setlist = context.select<ControlCubit, bool>(
      (cubit) => cubit.state.sessionCatalogue.setlist != null,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 14,
      children: [
        if (chip) const _FootModeChip(),
        if (setlist) const Flexible(child: _SetlistLine()),
      ],
    );
  }
}

/// The set being played (SEG-309): the song's place and the one after it, or
/// the song that waits for the loops to stop.
class _SetlistLine extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final catalogue = context.select<ControlCubit, FootSessionCatalogue>(
      (cubit) => cubit.state.sessionCatalogue,
    );
    final setlist = catalogue.setlist;
    if (setlist == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    String nameOf(String id) =>
        catalogue.sessions.where((s) => s.id == id).firstOrNull?.name ?? '';
    final waiting = setlist.waiting;
    final next = setlist.songBy(1);
    final color = waiting == null
        ? context.stagePalette.muted
        : context.stagePalette.sky;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        Icon(LucideIcons.listOrdered, size: 24, color: color),
        Flexible(
          child: AppText(
            waiting != null
                ? l10n.stageSongWaits(nameOf(waiting))
                : next != null
                ? l10n.stageSongPlace(
                    setlist.numberOf(setlist.now),
                    setlist.songs.length,
                    nameOf(next),
                  )
                : l10n.stageSongLast(
                    setlist.numberOf(setlist.now),
                    setlist.songs.length,
                  ),
            key: const Key('stage_setlist'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 22,
              fontWeight: waiting == null ? FontWeight.w500 : FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

/// Under the session name in a foot mode: the mode, outlined in its colour,
/// `CUSTOM MODE`, and in Mute, `MUTE MODE`, whose columns look like Record's. A
/// tap leaves the mode as the MODE pedal does, for the player's Record or Mute,
/// and Mute for Record, so a console with no pedal board plugged in can always
/// leave.
class _FootModeChip extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final mode = context.select<ControlCubit, InteractionMode>(
      (cubit) => cubit.state.mode,
    );
    if (mode == InteractionMode.record) return const SizedBox.shrink();
    final l10n = context.l10n;
    final color = context.stagePalette.footMode(mode);
    final label = l10n.stageFootModeChip(footModeName(l10n, mode));
    return FocusableTapTarget(
      key: const Key('stage_foot_mode'),
      semanticLabel: l10n.stageFootModeChipBack(label),
      borderRadius: 8,
      onTap: context.read<ControlCubit>().exitMode,
      child: PressDim(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color, width: 2),
          ),
          child: AppText(
            label.toUpperCase(),
            maxLines: 1,
            style: TextStyle(
              color: color,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }
}

/// The menu button: three lines, or the close cross on white while the menu
/// is open (`STAGE / Top band`). It owns the menu's layer, which draws over
/// the stage under the band.
class _MenuButton extends StatefulWidget {
  const new();

  @override
  State<_MenuButton> createState() => _MenuButtonState();
}

class _MenuButtonState extends State<_MenuButton> {
  final OverlayPortalController _menu = OverlayPortalController();

  /// Asks the open menu to run its closing motion.
  final ValueNotifier<int> _closeRequests = ValueNotifier(0);

  /// Whether the menu is open and not on its way out: the button shows the
  /// cross. It turns back as soon as the menu starts to close.
  bool _open = false;

  void _toggle() {
    if (_open) {
      setState(() => _open = false);
      _closeRequests.value++;
    } else if (!_menu.isShowing) {
      StageLayers.dismissOpen();
      setState(() {
        _open = true;
        _menu.show();
      });
    }
  }

  void _closed() {
    if (!mounted) return;
    setState(() {
      _open = false;
      if (_menu.isShowing) _menu.hide();
    });
  }

  @override
  void dispose() {
    _closeRequests.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final open = _open;
    return OverlayPortal(
      controller: _menu,
      overlayChildBuilder: (_) =>
          StageMenuLayer(onClose: _closed, closeRequests: _closeRequests),
      child: _BandButton(
        key: const Key('stage_menu_button'),
        semanticLabel: open ? l10n.stageMenuClose : l10n.stageMenu,
        onTap: _toggle,
        inverted: open,
        // The lines turn into the cross: a quarter turn and a cross-fade in
        // the menu's 160 ms, while the button fills white.
        child: AnimatedSwitcher(
          duration: _BandButton.morph,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeOut,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: RotationTransition(
              turns: Tween<double>(begin: -0.25, end: 0).animate(animation),
              child: child,
            ),
          ),
          child: open
              ? StageGlyphView(
                  key: const ValueKey('close'),
                  glyph: StageGlyph.close,
                  color: context.stagePalette.band,
                  stroke: 2.4,
                )
              : StageGlyphView(
                  key: const ValueKey('menu'),
                  glyph: StageGlyph.menu,
                  color: context.stagePalette.ink,
                ),
        ),
      ),
    );
  }
}

/// A 64-high band button (`STAGE / Top band`): 12 radius, a 2 px edge, white
/// when [inverted], and the board's pressed fill while a finger is on it.
class _BandButton extends StatefulWidget {
  const new({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.inverted = false,
    this.height = size,
    this.wide = false,
    this.edge,
    super.key,
  });

  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;
  final bool inverted;
  final double height;

  /// Whether it is as wide as its contents instead of square.
  final bool wide;

  /// Its edge at rest, in place of the usual one.
  final Color? edge;

  static const double size = 64;

  /// How long the button takes to turn white and back: the menu's 160 ms.
  static const Duration morph = Duration(milliseconds: 160);

  @override
  State<_BandButton> createState() => _BandButtonState();
}

class _BandButtonState extends State<_BandButton> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (mounted && pressed != _pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final fill = widget.inverted
        ? context.stagePalette.ink
        : _pressed
        ? context.stagePalette.buttonPressed
        : context.stagePalette.button;
    final edge = widget.inverted
        ? context.stagePalette.ink
        : _pressed
        ? context.stagePalette.edgePressed
        : widget.edge ?? context.stagePalette.edge;
    return Listener(
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: FocusableTapTarget(
        semanticLabel: widget.semanticLabel,
        borderRadius: 14,
        onTap: widget.onTap,
        child: AnimatedContainer(
          // A press shows at once; turning white eases.
          duration: _pressed ? Duration.zero : _BandButton.morph,
          curve: Curves.easeOut,
          height: widget.height,
          width: widget.wide ? null : _BandButton.size,
          padding: widget.wide
              ? const EdgeInsets.symmetric(horizontal: 20)
              : null,
          alignment: widget.wide ? null : Alignment.center,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: edge, width: 2),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// The band's row: the session name at the leading edge, the readouts
/// and buttons at the trailing edge, and a message centred on the band
/// (SEG-232). The message is out of the row's flow, so nothing else moves
/// when it comes or goes, and it stays on the centre whatever is beside
/// it: with too little room its words are cut short, it never slides.
/// The message is part 3's `StageNoticeMessage` (SEG-230).
///
/// The backing pill makes way for a message as one change of 160 ms: the
/// pill shortens over the first half and the message comes up in the second.
/// The message gone, the pill takes its width back over 160 ms. The MIDI
/// clock's readout makes way with it: beside it a message has no room for
/// its detail.
class _BandRow extends StatefulWidget {
  const new({
    required this.locked,
    required this.message,
    required this.backing,
    required this.keyboard,
    this.reason,
  });

  final bool locked;

  /// Why the foot mode has nothing to act on, said while no notice shows.
  final MissingBeat? reason;

  /// Whether a message shows.
  final bool message;

  /// The room the backing pill takes; null with none.
  final StageBackingRoom? backing;

  /// Where the layout says whether the keyboard's button has room.
  final _KeyboardFit keyboard;

  @override
  State<_BandRow> createState() => _BandRowState();
}

class _BandRowState extends State<_BandRow>
    with SingleTickerProviderStateMixin {
  /// 0 with no message, 1 with one.
  late final AnimationController _message = AnimationController(
    vsync: this,
    duration: StageMorph.duration,
    reverseDuration: stageNoticeOut + StageMorph.duration,
    value: widget.message ? 1 : 0,
  );

  /// The part of the way back in which the pill grows, after the message
  /// has faded out.
  static final double _back =
      StageMorph.duration.inMicroseconds /
      (stageNoticeOut + StageMorph.duration).inMicroseconds;

  /// Whether the REC timer and the take's warnings are at their shortest: from
  /// a message's coming until it has faded out.
  bool get _makesWay => widget.message || _message.value > _back;

  late final CurvedAnimation _pillShort = CurvedAnimation(
    parent: _message,
    curve: const Interval(0, 0.5, curve: Curves.easeOut),
    reverseCurve: Interval(0, _back, curve: Curves.easeOut.flipped),
  );

  late final CurvedAnimation _messageIn = CurvedAnimation(
    parent: _message,
    curve: const Interval(0.5, 1, curve: Curves.easeOut),
    reverseCurve: Interval(0, _back),
  );

  @override
  void didUpdateWidget(_BandRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message == oldWidget.message) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _message.value = widget.message ? 1 : 0;
    } else {
      unawaited(widget.message ? _message.forward() : _message.reverse());
    }
  }

  @override
  void dispose() {
    _pillShort.dispose();
    _messageIn.dispose();
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _BandLayout(
      backing: widget.backing,
      pillShort: _pillShort,
      nameLine: _SessionName.lineOf(context),
      keyboard: context.select<KeyboardInstrumentCubit, bool>(
        (cubit) => cubit.state.chosen != null,
      ),
      keyboardFit: widget.keyboard,
    ),
    children: [
      LayoutId(
        id: _Band.name,
        child: AbsorbPointer(
          absorbing: widget.locked,
          child: const _SessionName(),
        ),
      ),
      // After the name, so it takes the touches where it reaches over the
      // foot of the name's button.
      LayoutId(
        id: _Band.footMode,
        child: AbsorbPointer(
          absorbing: widget.locked,
          child: const _UnderName(),
        ),
      ),
      LayoutId(id: _Band.edited, child: const _EditedWord()),
      // The readouts on the right, in four parts so the take's warnings and
      // the backing pill can be given what is left: the MIDI clock, the Loop
      // speed, a count-in and the REC timer; the warnings; the backing pill;
      // the tempo, the mode and the buttons.
      LayoutId(
        id: _Band.lead,
        child: AbsorbPointer(
          absorbing: widget.locked,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _MakesWay(making: _pillShort, child: const _MidiClock()),
              const _LoopSpeed(),
              const StageCountInBeats(),
              ListenableBuilder(
                listenable: _message,
                builder: (context, _) => StageRecTimer(short: _makesWay),
              ),
            ],
          ),
        ),
      ),
      LayoutId(
        id: _Band.warnings,
        // The words wait for a message to fade out before they come back, as
        // the backing pill's name does.
        child: ListenableBuilder(
          listenable: _message,
          builder: (context, _) => StageRecWarnings(short: _makesWay),
        ),
      ),
      LayoutId(
        id: _Band.backing,
        child: AbsorbPointer(
          absorbing: widget.locked,
          child: const StageBackingPill(),
        ),
      ),
      LayoutId(
        id: _Band.tail,
        child: _BandTail(locked: widget.locked),
      ),
      // On the centre until a message takes its place.
      LayoutId(
        id: _Band.keyboard,
        child: AbsorbPointer(
          absorbing: widget.locked,
          child: _KeyboardButton(fades: _pillShort),
        ),
      ),
      // Last, so it is drawn over the readouts when they crowd the centre
      // (a count-in, the REC timer and a backing pill all up).
      LayoutId(
        id: _Band.message,
        // While a status on the right still shrinks away the room can be a
        // few pixels: the message lays out at no less than its least, on
        // the centre, and shows what the room holds.
        child: ClipRect(
          clipper: const _MessageClip(),
          child: LayoutBuilder(
            builder: (context, box) => OverflowBox(
              maxWidth: math.max(box.maxWidth, _BandLayout.least),
              child: FadeTransition(
                opacity:
                    widget.backing == null &&
                        context.select<KeyboardInstrumentCubit, bool>(
                          (cubit) => cubit.state.chosen == null,
                        )
                    ? kAlwaysCompleteAnimation
                    : _messageIn,
                child: AbsorbPointer(
                  absorbing: widget.locked,
                  child: StageNoticeMessage(
                    namesInstrument: () => widget.keyboard.value,
                    standing: switch (widget.reason) {
                      final reason? => StageModeReason(
                        reason,
                        key: ValueKey('reason_${reason.name}'),
                      ),
                      null => null,
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// The band's first readout as it makes way for a message: it fades where
/// it is and gives up its width, and nothing beside it moves.
class _MakesWay extends StatelessWidget {
  const new({required this.making, required this.child});

  final Animation<double> making;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: making,
    builder: (context, child) => Align(
      alignment: Alignment.centerRight,
      widthFactor: 1 - making.value,
      heightFactor: 1,
      child: _Fades(going: making, child: child!),
    ),
    child: child,
  );
}

/// [child] as it fades out where it is, out of the encoder's way as soon as
/// it starts to go.
class _Fades extends StatelessWidget {
  const new({required this.going, required this.child});

  final Animation<double> going;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: going,
    builder: (context, child) => IgnorePointer(
      ignoring: going.value > 0,
      child: ExcludeFocus(
        excluding: going.value > 0,
        child: Opacity(opacity: 1 - going.value, child: child),
      ),
    ),
    child: child,
  );
}

/// The message's box, down over the band's rule, where its time line is.
class _MessageClip extends CustomClipper<Rect> {
  const new();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, 0, size.width, size.height + StageTopBar.rule);

  @override
  bool shouldReclip(_MessageClip oldClipper) => false;
}

/// Which of [_BandLayout]'s children.
enum _Band {
  name,
  footMode,
  edited,
  keyboard,
  message,
  lead,
  warnings,
  backing,
  tail,
}

/// The trailing group at the end, centred on the line, and at the start the
/// name with the foot mode's chip under it, centred as a pair; the message on
/// the row's centre, which is the band's, as wide as it can be while it stays
/// 24 clear of both. `Edited` takes what is free after the name. The
/// keyboard's button has the same centre while there is no message.
class _BandLayout extends MultiChildLayoutDelegate {
  new({
    required this.backing,
    required this.pillShort,
    required this.nameLine,
    required this.keyboard,
    required this.keyboardFit,
  }) : super(relayout: pillShort);

  /// The height of the name's words. Its button is higher and is centred on
  /// them.
  final double nameLine;

  /// The gap under the name's words, before the foot mode's chip. It is kept
  /// with no chip too.
  static const double _nameGap = 6;

  /// The room the backing pill takes in each of its forms; null with none.
  final StageBackingRoom? backing;

  /// How far the pill has made way for a message.
  final Animation<double> pillShort;

  /// Whether there is an instrument for the keyboard's button to name.
  final bool keyboard;

  /// Told whether that button has room, while no message is up.
  final _KeyboardFit keyboardFit;

  /// The least room the keyboard's button shows in: its icon and the start
  /// of a name.
  static const double keyboardRoom = 180;

  static const double _clear = 24;

  /// The narrowest a message lays out: its mark and the start of its words.
  static const double least = 64;

  /// The room the session name keeps before the warnings' words give way.
  static const double nameRoom = 240;

  /// The least room a message keeps.
  static const double room = StageTopBar.messageRoom;

  /// The room a message keeps before the backing pill's time gives way.
  static const double tight = 240;

  /// The room a message keeps over readouts that reach past the centre:
  /// its mark and a word or two on two lines.
  static const double crowded = 180;

  /// How much of [room] the pill takes: its name is cut to fit, then left
  /// out. The time stays whole while [timeRoom] holds it; without that the
  /// pill is its play mark.
  static double _pillRoom(
    StageBackingRoom pill,
    double room, {
    double timeRoom = 0,
  }) => room >= pill.named
      ? math.min(room, pill.full)
      : math.max(room, timeRoom) >= pill.timed
      ? pill.timed
      : pill.mark;

  @override
  void performLayout(Size size) {
    double middle(Size child) => (size.height - child.height) / 2;
    // The tempo, the mode and the buttons at the end; they never move for
    // what comes and goes before them.
    final tail = layoutChild(_Band.tail, BoxConstraints.loose(size));
    final tailLeft = size.width - tail.width;
    positionChild(_Band.tail, Offset(tailLeft, middle(tail)));
    final lead = layoutChild(_Band.lead, BoxConstraints.loose(size));
    // The warnings keep their words only where the name keeps [nameRoom],
    // and always the room of their mark.
    final warnings = layoutChild(
      _Band.warnings,
      BoxConstraints.loose(
        Size(
          math.max(
            StageRecWarnings.markRoom,
            tailLeft -
                lead.width -
                (backing?.timed ?? 0) -
                StageTopBar._gap -
                nameRoom,
          ),
          size.height,
        ),
      ),
    );
    final leadWidth = lead.width + warnings.width;
    final centre = size.width / 2;
    // A long session name gives way, so a message always keeps [room] on
    // the name's side of the centre.
    final nameWidth = math.max<double>(
      0,
      math.min(
        tailLeft - leadWidth - (backing?.timed ?? 0) - StageTopBar._gap,
        centre - _clear - room / 2,
      ),
    );
    final name = layoutChild(
      _Band.name,
      // Its pressed fill reaches past the row's edge, so the words stay on it.
      BoxConstraints.loose(Size(nameWidth + _BandReadout.inset, size.height)),
    );
    final chip = layoutChild(
      _Band.footMode,
      BoxConstraints.loose(Size(nameWidth, size.height)),
    );
    final nameTop = (size.height - nameLine - _nameGap - chip.height) / 2;
    final nameMiddle = nameTop + nameLine / 2;
    positionChild(
      _Band.name,
      Offset(-_BandReadout.inset, nameMiddle - name.height / 2),
    );
    positionChild(_Band.footMode, Offset(0, nameTop + nameLine + _nameGap));
    final wordsRight = name.width - _BandReadout.inset;
    final nameRight = math.max(wordsRight, chip.width);
    // The backing pill takes what is left beside the session name. A
    // message coming takes room back from it, down to what the message needs
    // on this side of the centre.
    var pillRoom = size.width;
    if (backing case final backing?) {
      final free = tailLeft - leadWidth;
      final alone = _pillRoom(backing, free - nameRight - StageTopBar._gap);
      final beside = _pillRoom(
        backing,
        free - centre - _clear - room / 2,
        timeRoom: free - centre - _clear - tight / 2,
      );
      // The keyboard's button needs the centre as a message does.
      final short = keyboard ? 1.0 : pillShort.value;
      pillRoom = alone + (math.min(alone, beside) - alone) * short;
    }
    final pill = layoutChild(
      _Band.backing,
      BoxConstraints.loose(Size(pillRoom, size.height)),
    );
    final backingLeft = tailLeft - pill.width;
    positionChild(_Band.backing, Offset(backingLeft, middle(pill)));
    final trailingLeft = backingLeft - leadWidth;
    positionChild(_Band.lead, Offset(trailingLeft, middle(lead)));
    positionChild(
      _Band.warnings,
      Offset(trailingLeft + lead.width, middle(warnings)),
    );
    // Centred on the band exactly, never moved: the room is twice the
    // distance from the centre to the nearer neighbour.
    final half = math.max<double>(
      0,
      math.min(centre - nameRight - _clear, trailingLeft - _clear - centre),
    );
    final fits = keyboard && 2 * half >= keyboardRoom;
    if (pillShort.value == 0) keyboardFit.value = fits;
    final button = layoutChild(
      _Band.keyboard,
      BoxConstraints(maxWidth: fits ? 2 * half : 0, maxHeight: size.height),
    );
    positionChild(
      _Band.keyboard,
      Offset(centre - button.width / 2, middle(button)),
    );
    // Never nothing: a count-in, the REC timer and a backing pill all up
    // can reach past the centre. The message then keeps [crowded] there,
    // drawn over them.
    final message = layoutChild(
      _Band.message,
      BoxConstraints(
        maxWidth: math.max(2 * half, crowded),
        minHeight: size.height,
        maxHeight: size.height,
      ),
    );
    positionChild(_Band.message, Offset(centre - message.width / 2, 0));
    // Up to a message's own room and the keyboard's button, whether a message
    // is up or not: the word does not come and go with messages.
    final free = math.min(
      trailingLeft,
      centre - math.max(message.width, button.width) / 2,
    );
    final edited = layoutChild(
      _Band.edited,
      BoxConstraints.loose(
        Size(math.max(0, free - _clear - wordsRight), size.height),
      ),
    );
    positionChild(
      _Band.edited,
      Offset(wordsRight, nameMiddle - edited.height / 2),
    );
  }

  @override
  bool shouldRelayout(_BandLayout oldDelegate) =>
      backing != oldDelegate.backing ||
      nameLine != oldDelegate.nameLine ||
      keyboard != oldDelegate.keyboard;
}

/// Whether the stage marks the open session as edited. One that is not on
/// disk, as after a New session that could not be written, is marked too.
/// With no session open the name already says `Unsaved`.
bool _marksEdited(SessionState state) =>
    state.currentSessionId != null &&
    (state.edited || !state.currentSessionSaved);

/// The open session's name at the band's leading edge, `Unsaved` while no
/// session is open, with a small chevron: a tap opens Save, Save as… and
/// Rename under it (SEG-193). A dot after it says that something changed
/// since the last save. The dot's place is kept while there is none, so it
/// moves and shortens nothing.
class _SessionName extends StatefulWidget {
  const new();

  static TextStyle _styleOf(BuildContext context) =>
      context.noticeTheme.barTitle.copyWith(
        color: context.stagePalette.ink,
        fontSize: 32,
        fontWeight: FontWeight.w700,
      );

  /// The height of the name's words, as [AppText] lays them out.
  static double lineOf(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        text: ' ',
        style: DefaultTextStyle.of(context).style.merge(_styleOf(context)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      textHeightBehavior: kAppTextHeightBehavior,
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return height;
  }

  @override
  State<_SessionName> createState() => _SessionNameState();
}

class _SessionNameState extends State<_SessionName> {
  final OverlayPortalController _menu = OverlayPortalController();

  /// Looks for edits while the stage is up. Every setting, take and effect a
  /// session keeps is compared, and they have no one stream to listen to.
  late final Timer _look;

  static const Duration _lookEvery = Duration(seconds: 1);

  /// The room the name keeps before its dot and its chevron give way.
  static const double _nameLeast = 80;

  static const double _gap = 8;
  static const double _chevronSize = 24;
  static const double _dotSize = 12;

  @override
  void initState() {
    super.initState();
    final session = context.read<SessionCubit>();
    _look = Timer.periodic(_lookEvery, (_) => session.followEdits());
  }

  @override
  void dispose() {
    _look.cancel();
    super.dispose();
  }

  /// A toggle: a tap while its menu is open closes it.
  void _toggle() {
    if (context.read<StageLockCubit>().state.locked) return;
    if (_menu.isShowing) {
      StageLayers.closeOpen();
      return;
    }
    StageLayers.dismissOpen();
    _menu.show();
  }

  /// The name sheet says why it refused, so the band does not say it too.
  void _answeredInSheet() {
    if (mounted) context.read<NoticesCubit>().clear(AppNoticeId.session);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name =
        context.select<SessionCubit, String?>(
          (cubit) => cubit.state.currentSessionName,
        ) ??
        l10n.sessionUnsaved;
    final edited = context.select<SessionCubit, bool>(
      (cubit) => _marksEdited(cubit.state),
    );
    return OverlayPortal(
      controller: _menu,
      overlayChildBuilder: (_) => StageSessionMenuLayer(
        onClose: _menu.hide,
        onSaveAs: () =>
            unawaited(saveOpenSessionAs(context, onRefused: _answeredInSheet)),
        onRename: () =>
            unawaited(renameOpenSession(context, onRefused: _answeredInSheet)),
      ),
      child: _BandReadout(
        semanticLabel: edited
            ? l10n.a11yStageSessionEdited(name)
            : l10n.a11yStageSession(name),
        onTap: _toggle,
        child: LayoutBuilder(
          key: const Key('stage_session_button'),
          builder: (context, box) {
            final style = _SessionName._styleOf(context);
            // In a crowded band the name keeps its first letters: the dot
            // gives way, then the chevron.
            final chevron =
                math.min(noticeTextWidth(context, name, style), _nameLeast) +
                _gap +
                _chevronSize;
            final dot = chevron + _gap + _dotSize;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  // The top bar's centre line, which a message takes over in
                  // its place.
                  child: AppText(
                    name,
                    key: const Key('stage_session_name'),
                    textAlign: TextAlign.start,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    // So the chevron follows a name that is cut short.
                    textWidthBasis: TextWidthBasis.longestLine,
                    style: style,
                  ),
                ),
                if (box.maxWidth >= chevron) ...[
                  const SizedBox(width: _gap),
                  RotatedBox(
                    key: const Key('stage_session_chevron'),
                    quarterTurns: 1,
                    child: StageGlyphView(
                      glyph: StageGlyph.chevron,
                      color: context.stagePalette.muted,
                      size: _chevronSize,
                    ),
                  ),
                ],
                if (box.maxWidth >= dot) ...[
                  const SizedBox(width: _gap),
                  _EditedFade(
                    edited: edited,
                    child: SizedBox.square(
                      key: const Key('stage_session_edited'),
                      dimension: _dotSize,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: context.stagePalette.ink,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The edited mark coming and going as the band's readouts do, in 160 ms.
class _EditedFade extends StatelessWidget {
  const new({required this.edited, required this.child});

  final bool edited;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: edited ? 1 : 0,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _BandButton.morph,
    curve: Curves.easeOut,
    child: child,
  );
}

/// `Edited` after the session name's dot, where the band has the room for
/// the whole word; nothing where it has not. The name's button says it to a
/// screen reader.
class _EditedWord extends StatelessWidget {
  const new();

  static const double _gap = 4;

  @override
  Widget build(BuildContext context) {
    final edited = context.select<SessionCubit, bool>(
      (cubit) => _marksEdited(cubit.state),
    );
    final word = context.l10n.sessionEdited;
    final style = TextStyle(color: context.stagePalette.muted, fontSize: 20);
    return LayoutBuilder(
      builder: (context, box) {
        final width = noticeTextWidth(context, word, style).ceilToDouble();
        if (_gap + width > box.maxWidth) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(left: _gap),
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: _EditedFade(
                edited: edited,
                child: AppText(
                  word,
                  key: const Key('stage_session_edited_word'),
                  maxLines: 1,
                  softWrap: false,
                  style: style,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The tempo slice the band renders. A record, so `context.select` compares
/// it structurally and a per-poll engine tick rebuilds nothing until a drawn
/// fact changes.
typedef _TempoFacts = ({double bpm, bool hasTempo, int tsNum, int tsDen});

/// The tempo panel of the band on screen, for what opens it from elsewhere.
abstract final class StageTempoPanelHost {
  /// Shows it; nothing without a band.
  static void show() {
    final panel = _TempoBlockState._onScreen?._panel;
    if (panel == null || panel.isShowing) return;
    StageLayers.dismissOpen();
    panel.show();
  }
}

/// The band's tempo: `84` large and `BPM · 4/4` under it. The figure reads
/// `—` on the tempo-free path (`TempoSource.none`): drawing `0` over a grid
/// that does not exist would state a wrong fact. A whole tempo has no
/// decimal; a tapped `84.5` keeps it. A tap opens the tempo panel under the
/// band (SEG-194), which sets the tempo, the count-in and the click.
class _TempoBlock extends StatefulWidget {
  const new();

  /// The figure's box, sized for `999.9` at 44, so no tempo moves the band.
  static const double bpmWidth = 132;

  @override
  State<_TempoBlock> createState() => _TempoBlockState();
}

class _TempoBlockState extends State<_TempoBlock> {
  /// The tempo of the band on screen.
  static _TempoBlockState? _onScreen;

  final OverlayPortalController _panel = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    _onScreen = this;
  }

  @override
  void dispose() {
    if (identical(_onScreen, this)) _onScreen = null;
    super.dispose();
  }

  void _openAllSettings() {
    _panel.hide();
    unawaited(openLoopSettings(initial: LoopSettingsTab.tempo));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.select<LooperBloc, _TempoFacts>((bloc) {
      final transport = bloc.state.transport;
      return (
        bpm: transport.tempoBpm,
        hasTempo: transport.tempoSource != TempoSource.none,
        tsNum: transport.tsNum,
        tsDen: transport.tsDen,
      );
    });
    final bpm = tempoFigure(tempo.hasTempo ? tempo.bpm : 0);
    final signature = '${tempo.tsNum}/${tempo.tsDen}';
    return OverlayPortal(
      controller: _panel,
      overlayChildBuilder: (_) => StageTempoPanelLayer(
        onClose: _panel.hide,
        onAllSettings: _openAllSettings,
      ),
      child: _BandReadout(
        semanticLabel: l10n.a11yStageTempo(bpm, signature),
        // A toggle: a tap while its panel is open closes it.
        onTap: () {
          if (_panel.isShowing) {
            StageLayers.closeOpen();
            return;
          }
          StageLayers.dismissOpen();
          _panel.show();
        },
        child: Column(
          key: const Key('stage_band_tempo'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              width: _TempoBlock.bpmWidth,
              child: AppText(
                bpm,
                key: const Key('stage_band_bpm'),
                textAlign: TextAlign.end,
                maxLines: 1,
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 44,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1,
                ),
              ),
            ),
            AppText(
              '${l10n.stageBpmUnit} · $signature',
              key: const Key('stage_band_signature'),
              maxLines: 1,
              style: TextStyle(color: context.stagePalette.muted, fontSize: 20),
            ),
          ],
        ),
      ),
    );
  }
}

/// The instrument the keyboard plays, on the band's centre (SEG-308): its
/// name over `1 of 2 · Next: Azizam Lead`, or over `Keyboard` when it is the
/// only one. A tap opens the panel that chooses it. Nothing without one.
class _KeyboardButton extends StatefulWidget {
  const new({required this.fades});

  /// How far the button has faded out for a message. The panel stays.
  final Animation<double> fades;

  @override
  State<_KeyboardButton> createState() => _KeyboardButtonState();
}

class _KeyboardButtonState extends State<_KeyboardButton> {
  final OverlayPortalController _panel = OverlayPortalController();

  void _toggle() {
    if (_panel.isShowing) {
      StageLayers.closeOpen();
      return;
    }
    StageLayers.dismissOpen();
    setState(_panel.show);
  }

  void _hide() {
    if (mounted) setState(_panel.hide);
  }

  void _openAll() {
    _hide();
    unawaited(openInstruments());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final keyboard = context.watch<KeyboardInstrumentCubit>().state;
    final chosen = keyboard.chosen;
    if (chosen == null) return const SizedBox.shrink();
    final next = keyboard.next;
    final place = next == null
        ? l10n.stageKeyboard
        : l10n.stageKeyboardPlace(
            keyboard.index + 1,
            keyboard.choices.length,
            next.name,
          );
    return OverlayPortal(
      controller: _panel,
      overlayChildBuilder: (_) =>
          StageKeyboardPanelLayer(onClose: _hide, onAllInstruments: _openAll),
      // With no room between its neighbours it is not laid out at all.
      child: _Fades(
        going: widget.fades,
        child: LayoutBuilder(
          builder: (context, box) => box.maxWidth == 0
              ? const SizedBox.shrink()
              : _BandButton(
                  key: const Key('stage_keyboard_button'),
                  semanticLabel:
                      '${l10n.stageKeyboardChoose}, ${chosen.name}, $place',
                  onTap: _toggle,
                  height: 80,
                  wide: true,
                  edge: _panel.isShowing ? context.stagePalette.ink : null,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 16,
                    children: [
                      StageGlyphView(
                        glyph: StageGlyph.instruments,
                        color: context.stagePalette.ink,
                        size: 34,
                      ),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 6,
                          children: [
                            AppText(
                              chosen.name,
                              key: const Key('stage_keyboard_name'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.stagePalette.ink,
                                fontSize: 28,
                                fontWeight: FontWeight.w800,
                                height: 1,
                              ),
                            ),
                            AppText(
                              place,
                              key: const Key('stage_keyboard_place'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.stagePalette.muted,
                                fontSize: 20,
                                height: 1,
                              ),
                            ),
                          ],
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

/// `2×` over `Loop speed` while the loop plays at another Speed (SEG-56),
/// before the tempo; nothing at 1×. The boards draw no speed, so it takes the
/// loop mode block's two lines (owner to review, redesign decisions note).
/// Every factor takes the width of the widest, so a change of factor moves
/// nothing, and the marker fades in and out over 160 ms.
class _LoopSpeed extends StatelessWidget {
  const new();

  /// The widest factor, so every factor takes the same width.
  static const String _widest = '8×';

  static TextStyle _figure(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 30,
    fontWeight: FontWeight.w800,
    height: 1,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final speed = context.select<LooperBloc, SpeedFactor>(
      (bloc) => bloc.state.speed,
    );
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 160),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeOut,
      child: speed == SpeedFactor.normal
          ? const SizedBox.shrink(key: ValueKey(SpeedFactor.normal))
          : Padding(
              key: const Key('stage_band_speed'),
              padding: const EdgeInsets.symmetric(horizontal: StageTopBar._gap),
              child: Semantics(
                label: '${l10n.stageLoopSpeed} ${speedFactorLabel(speed)}',
                excludeSemantics: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Stack(
                      children: [
                        Opacity(
                          opacity: 0,
                          child: AppText(_widest, style: _figure(context)),
                        ),
                        AppText(
                          speedFactorLabel(speed),
                          style: _figure(context),
                        ),
                      ],
                    ),
                    AppText(
                      l10n.stageLoopSpeed,
                      maxLines: 1,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// `MIDI` over what the other device's clock is doing, while one is to set
/// the tempo (#1228); nothing while Segno does. A tap opens Clock & sync.
/// The boards draw none of it, so it takes [_LoopSpeed]'s look (owner to
/// review). Every state takes the width of the widest, so a change
/// of state moves nothing.
class _MidiClock extends StatelessWidget {
  const new();

  static String _words(AppLocalizations l10n, ClockState state) =>
      switch (state) {
        ClockState.internal => '',
        ClockState.waiting => l10n.stageClockWaiting,
        ClockState.synced => l10n.stageClockSynced,
        ClockState.lost => l10n.stageClockLost,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final clock = context.select<LooperBloc, ClockState>(
      (bloc) => bloc.state.transport.clock.state,
    );
    final words = _words(l10n, clock);
    final reduce = MediaQuery.disableAnimationsOf(context);
    // Following is a plain statement; without a clock it is in white.
    final style = TextStyle(
      color: clock == ClockState.synced
          ? context.stagePalette.muted
          : context.stagePalette.ink,
      fontSize: 20,
    );
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 160),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeOut,
      child: clock == ClockState.internal
          ? const SizedBox.shrink()
          : Padding(
              key: const Key('stage_band_clock'),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: _BandReadout(
                semanticLabel: '${l10n.stageClock}, $words',
                onTap: () => unawaited(openMidiSync()),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    AppText(
                      l10n.stageClock,
                      style: _LoopSpeed._figure(context),
                    ),
                    Stack(
                      children: [
                        for (final state in ClockState.values)
                          Opacity(
                            opacity: 0,
                            child: AppText(
                              _words(l10n, state),
                              maxLines: 1,
                              style: style,
                            ),
                          ),
                        AppText(
                          words,
                          key: const Key('stage_band_clock_state'),
                          maxLines: 1,
                          style: style,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// The loop mode in capitals, `MULTI`, with the rule a new take starts on
/// under it, `Starts on the bar`, both against the box's right edge, beside
/// Menu. A tap opens Loop settings on its Loop mode
/// tab (#1653, #1659).
class _LoopModeBlock extends StatelessWidget {
  const new();

  static String startRule(AppLocalizations l10n, RecordTiming timing) =>
      switch (timing) {
        RecordTiming.immediately => l10n.stageStartsImmediately,
        RecordTiming.loopStart => l10n.stageStartsLoopStart,
        RecordTiming.bar => l10n.stageStartsBar,
        RecordTiming.half ||
        RecordTiming.quarter ||
        RecordTiming.eighth ||
        RecordTiming.sixteenth => l10n.stageStartsNote(
          recordTimingLabels(l10n)[timing]!,
        ),
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final timing = context.select<RecordTimingCubit, RecordTiming>(
      (cubit) => cubit.state.defaultTiming,
    );
    final label = switch (mode) {
      LooperMode.multi => l10n.looperModeMultiLabel,
      LooperMode.sync => l10n.looperModeSyncLabel,
      LooperMode.song => l10n.looperModeSongLabel,
      LooperMode.band => l10n.looperModeBandLabel,
      LooperMode.free => l10n.looperModeFreeLabel,
    };
    final rule = startRule(l10n, timing);
    return _BandReadout(
      semanticLabel: '${l10n.a11yStageLoopMode(label)}, $rule',
      onTap: () => unawaited(openLoopSettings(initial: LoopSettingsTab.mode)),
      // As wide as its words, so the tempo sits the board's 20 from them
      // (owner, 2026-12-21). A mode or rule change moves the tempo; the
      // buttons on the right never move.
      child: KeyedSubtree(
        key: const Key('stage_band_mode'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 4,
          children: [
            AppText(
              label.toUpperCase(),
              key: const Key('stage_band_mode_name'),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.stagePalette.ink,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                height: 1,
              ),
            ),
            AppText(
              rule,
              key: const Key('stage_band_start_rule'),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.stagePalette.muted, fontSize: 20),
            ),
          ],
        ),
      ),
    );
  }
}

/// A band readout as a button (#1653): one encoder stop, as tall as the
/// band's buttons. A press fills it with the band buttons' pressed colour at
/// once and lets go in 160 ms, with no ink ripple.
class _BandReadout extends StatefulWidget {
  const new({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
  });

  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;

  /// How far its pressed fill reaches past its content at either side.
  static const double inset = 6;

  @override
  State<_BandReadout> createState() => _BandReadoutState();
}

class _BandReadoutState extends State<_BandReadout> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (mounted && pressed != _pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _press(true),
    onPointerUp: (_) => _press(false),
    onPointerCancel: (_) => _press(false),
    child: FocusableTapTarget(
      semanticLabel: widget.semanticLabel,
      borderRadius: 8,
      onTap: widget.onTap,
      child: AnimatedContainer(
        // A press shows at once; letting go eases.
        duration: _pressed ? Duration.zero : _BandButton.morph,
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: _BandButton.size),
        padding: const EdgeInsets.symmetric(horizontal: _BandReadout.inset),
        decoration: BoxDecoration(
          color: _pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.buttonPressed.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Align(widthFactor: 1, child: widget.child),
      ),
    ),
  );
}
