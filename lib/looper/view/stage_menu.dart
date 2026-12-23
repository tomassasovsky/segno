import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/stage_instrument_cubit.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';

/// The stage menu (SEG-228, `STAGE / Menu open`): a sheet that hangs from
/// the top band's menu button over the stage dimmed to 40%. The loops keep
/// playing under it.
///
/// Four tiles in two columns (Sessions, Sound, Instruments, Setup), then
/// Record performance across the sheet, then a note. A tile, the band's
/// close button, a tap outside and Escape close it; locking closes it too.
///
/// It grows out of the button (`STAGE / Menu and Lock`): in 160 ms, eased
/// out, the sheet fades in, comes down 24 px and grows from 88% to full
/// size from the top right while the stage dims; halfway it is the board's
/// 80 ms frame (half visible, 12 px high, 94%). Closing runs back in 120 ms.
/// With reduced motion the sheet only fades.
class StageMenuLayer extends StatefulWidget {
  /// Creates a [StageMenuLayer].
  const new({required this.onClose, required this.closeRequests, super.key});

  /// Hides the layer, after its closing motion.
  final VoidCallback onClose;

  /// Fires when the band's close button asks the menu to close, so that
  /// close runs the same closing motion as every other.
  final Listenable closeRequests;

  /// The sheet's width.
  static const double width = 820;

  /// The sheet's gap under the band.
  static const double drop = 12;

  @override
  State<StageMenuLayer> createState() => _StageMenuLayerState();
}

class _StageMenuLayerState extends State<StageMenuLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 120),
  );

  late final CurvedAnimation _eased = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'stage menu');

  bool _closing = false;

  @override
  void initState() {
    super.initState();
    widget.closeRequests.addListener(_requestClose);
    StageLayers.opened(dismiss: _dismiss, close: _requestClose);
    _motion.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
  }

  void _requestClose() => unawaited(_close());

  @override
  void dispose() {
    widget.closeRequests.removeListener(_requestClose);
    StageLayers.closed(_dismiss);
    _eased.dispose();
    _motion.dispose();
    _scope.dispose();
    super.dispose();
  }

  /// Another layer opens: the menu goes at once.
  void _dismiss() {
    if (_closing || !mounted) return;
    _closing = true;
    widget.onClose();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    await _motion.reverse();
    widget.onClose();
  }

  /// Closes the menu, then does [then]; once only, so a second tap while it
  /// closes does nothing.
  void _go(VoidCallback then) {
    if (_closing) return;
    unawaited(_close());
    then();
  }

  /// A turn moves focus between the menu's entries. The first turn after
  /// the menu opens lands on its first entry.
  void _turn(int delta) {
    if (!_scope.hasFocus) return;
    if (_scope.focusedChild == null) {
      _scope.traversalDescendants.firstOrNull?.requestFocus();
      return;
    }
    for (var step = 0; step < delta.abs(); step++) {
      final node = FocusManager.instance.primaryFocus;
      if (node == null) return;
      delta > 0 ? node.nextFocus() : node.previousFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return BlocListener<StageLockCubit, StageLockState>(
      listenWhen: (before, now) => now.locked && !before.locked,
      listener: (_, _) => unawaited(_close()),
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => _close(),
            ),
            // The encoder, as the note says: a press closes, a turn moves
            // between the entries.
            StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
              onInvoke: (_) => _close(),
            ),
            StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
              onInvoke: (intent) => _turn(intent.delta),
            ),
          },
          child: FocusScope(
            node: _scope,
            child: Stack(
              children: [
                // Under the band, which stays live: its close button is the
                // menu button, and Lock still locks.
                Positioned.fill(
                  top: StageTopBar.height,
                  child: GestureDetector(
                    key: const Key('stage_menu_scrim'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _close,
                    child: FadeTransition(
                      opacity: _eased,
                      child: ColoredBox(color: context.stagePalette.scrim),
                    ),
                  ),
                ),
                Positioned(
                  top: StageTopBar.height + StageMenuLayer.drop,
                  right: StageTopBar.bandInset,
                  width: StageMenuLayer.width,
                  child: AnimatedBuilder(
                    animation: _eased,
                    builder: (context, child) {
                      final t = _eased.value;
                      return Opacity(
                        opacity: t,
                        child: reduced
                            ? child
                            : Transform.translate(
                                offset: Offset(0, -24 * (1 - t)),
                                child: Transform.scale(
                                  scale: 0.88 + 0.12 * t,
                                  alignment: Alignment.topRight,
                                  child: child,
                                ),
                              ),
                      );
                    },
                    child: BlocProvider(
                      create: (context) => StageInstrumentCubit(
                        instruments: context.read<InstrumentRepository?>(),
                        midi: context.read<MidiDeviceRepository>(),
                      ),
                      child: _MenuSheet(onGo: _go),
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

/// The open session's name and when it was last written.
typedef _OpenSession = ({String name, DateTime? saved});

/// The Sessions tile's line: `Evening loop · saved 2 min ago`, the name
/// alone before the first save, `Unsaved` with no session open.
String _sessionNote(AppLocalizations l10n, _OpenSession? session) {
  if (session == null) return l10n.sessionUnsaved;
  final saved = session.saved;
  if (saved == null) return session.name;
  final ago = clock.now().difference(saved);
  final when = ago.inMinutes < 1
      ? l10n.stageSavedJustNow
      : ago.inHours < 1
      ? l10n.stageSavedMinutesAgo(ago.inMinutes)
      : ago.inDays < 1
      ? l10n.stageSavedHoursAgo(ago.inHours)
      : l10n.stageSavedDaysAgo(ago.inDays);
  return l10n.stageMenuSessionNote(session.name, when);
}

class _MenuSheet extends StatelessWidget {
  const new({required this.onGo});

  final void Function(VoidCallback then) onGo;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final session = context.select<SessionCubit, _OpenSession?>((cubit) {
      final state = cubit.state;
      final name = state.currentSessionName;
      if (name == null) return null;
      final saved = state.sessions
          .where((summary) => summary.id == state.currentSessionId)
          .firstOrNull
          ?.modifiedAt;
      return (name: name, saved: saved);
    });
    final instrument = context.watch<StageInstrumentCubit>().state;
    // Agrees with the band's timer (SEG-232): recording, being saved, or
    // free to start. A take an Open or New session ended is not shown over
    // the new session, here as on the band.
    final recorder = context.select<PerformanceRecorderCubit, Type>(
      (cubit) => switch (cubit.state) {
        PerformanceRecorderArmed() => PerformanceRecorderArmed,
        PerformanceRecorderFinalizing(endedBySessionChange: false) ||
        PerformanceRecorderRendering(
          endedBySessionChange: false,
        ) => PerformanceRecorderRendering,
        _ => PerformanceRecorderIdle,
      },
    );
    final recording = recorder == PerformanceRecorderArmed;
    final backing = context.select<BackingCubit, _Backing?>((cubit) {
      final state = cubit.state.backing;
      final loaded = state.loaded;
      if (loaded == null) return null;
      return (
        name: loaded.name,
        at: Duration(seconds: state.player.positionTime.inSeconds),
        length: Duration(seconds: state.player.length.inSeconds),
      );
    });
    final saving = recorder == PerformanceRecorderRendering;
    return DecoratedBox(
      key: const Key('stage_menu'),
      decoration: BoxDecoration(
        color: context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.stagePalette.edge, width: 2),
        boxShadow: [
          BoxShadow(
            color: context.stagePalette.shadow,
            offset: const Offset(0, 24),
            blurRadius: 60,
          ),
        ],
      ),
      child: Padding(
        // The board's 20 inside its 2 px edge.
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            Row(
              spacing: 14,
              children: [
                Expanded(
                  child: _MenuTile(
                    key: const Key('stage_menu_sessions'),
                    glyph: StageGlyph.sessions,
                    title: l10n.stageMenuSessions,
                    note: _sessionNote(l10n, session),
                    onTap: () => onGo(() => unawaited(openLibrary())),
                  ),
                ),
                Expanded(
                  child: _MenuTile(
                    key: const Key('stage_menu_sound'),
                    glyph: StageGlyph.sound,
                    title: l10n.stageMenuSound,
                    note: l10n.stageMenuSoundNote,
                    onTap: () => onGo(() => unawaited(openSound())),
                  ),
                ),
              ],
            ),
            Row(
              spacing: 14,
              children: [
                Expanded(
                  child: _MenuTile(
                    key: const Key('stage_menu_instruments'),
                    glyph: StageGlyph.instruments,
                    title: l10n.stageMenuInstruments,
                    note: switch (instrument) {
                      StageInstrumentNote(instrument: null) =>
                        l10n.stageMenuNoInstruments,
                      StageInstrumentNote(
                        :final String instrument,
                        device: null,
                      ) =>
                        instrument,
                      StageInstrumentNote(
                        :final String instrument,
                        :final String device,
                      ) =>
                        l10n.stageMenuInstrumentOn(instrument, device),
                    },
                    onTap: () => onGo(() => unawaited(openInstruments())),
                  ),
                ),
                Expanded(
                  child: _MenuTile(
                    key: const Key('stage_menu_setup'),
                    glyph: StageGlyph.setup,
                    title: l10n.stageMenuSetup,
                    note: l10n.stageMenuSetupNote,
                    onTap: () => onGo(() => unawaited(openSegnoSettings())),
                  ),
                ),
              ],
            ),
            // Record performance and Backing track, side by side
            // (owner, 2026-12-21: the backing panel opens from the menu).
            Row(
              spacing: 14,
              children: [
                Expanded(
                  child: _MenuCard(
                    key: const Key('stage_menu_record'),
                    lead: SizedBox.square(
                      dimension: 18,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: context.stagePalette.record,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    title: recording
                        ? l10n.stageMenuRecordStop
                        : saving
                        ? l10n.stageMenuRecordSaving
                        : l10n.stageMenuRecord,
                    line: l10n.stageMenuRecordNote,
                    onTap: saving
                        ? null
                        : () {
                            final recorder = context
                                .read<PerformanceRecorderCubit>();
                            onGo(() => unawaited(recorder.toggleArm()));
                          },
                  ),
                ),
                Expanded(
                  child: _MenuCard(
                    key: const Key('stage_menu_backing'),
                    lead: CustomPaint(
                      size: const Size.square(28),
                      painter: _DiscPainter(stagePalette: context.stagePalette),
                    ),
                    title: l10n.stageMenuBacking,
                    line: _backingLine(l10n, backing),
                    onTap: () => onGo(() => unawaited(openBackingPanel())),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: AppText(
                l10n.stageMenuNote,
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 20,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A 168-high tile: the place's glyph at the top, its name and what is there
/// at the foot.
class _MenuTile extends StatelessWidget {
  const new({
    required this.glyph,
    required this.title,
    required this.note,
    required this.onTap,
    super.key,
  });

  final StageGlyph glyph;
  final String title;
  final String note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FocusableTapTarget(
    semanticLabel: '$title, $note',
    borderRadius: 16,
    onTap: onTap,
    child: Container(
      height: 168,
      // The board's 22 by 24 inside the 2 px edge.
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
      decoration: BoxDecoration(
        color: context.stagePalette.tile,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.stagePalette.edge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          StageGlyphView(
            glyph: glyph,
            color: context.stagePalette.ink,
            size: 40,
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              AppText(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                ),
              ),
              AppText(
                note,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 20,
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// One of the two cards under the tiles: 96 high, a 28 px slot for its
/// mark, then its name over a muted line. Only the line ellipsizes.
class _MenuCard extends StatelessWidget {
  const new({
    required this.lead,
    required this.title,
    required this.line,
    required this.onTap,
    super.key,
  });

  final Widget lead;
  final String title;
  final String line;

  /// Null while it can't be used (a take being saved).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FocusableTapTarget(
    semanticLabel: '$title, $line',
    borderRadius: 16,
    onTap: onTap,
    child: StagePressed(
      enabled: onTap != null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 160),
        opacity: onTap == null ? 0.4 : 1,
        child: Container(
          height: 96,
          // The board's 24 inside the 2 px edge.
          padding: const EdgeInsets.symmetric(horizontal: 22),
          decoration: BoxDecoration(
            color: context.stagePalette.tile,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.stagePalette.edge, width: 2),
          ),
          child: Row(
            spacing: 16,
            children: [
              SizedBox.square(dimension: 28, child: Center(child: lead)),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    AppText(
                      title,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: context.stagePalette.ink,
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    AppText(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 20,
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

/// The loaded backing file as the menu says it.
typedef _Backing = ({String name, Duration at, Duration length});

/// `Intro click · 0:42 of 3:10`, or where files come from with none loaded.
String _backingLine(AppLocalizations l10n, _Backing? backing) {
  if (backing == null) return l10n.stageMenuBackingNone;
  String time(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  return l10n.stageMenuBackingLine(
    backing.name,
    time(backing.at),
    time(backing.length),
  );
}

/// The Backing track mark: a disc, `circle r10`, `circle r2` and two arcs,
/// stroke 2 in a 24-unit box.
class _DiscPainter extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = stagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawCircle(const Offset(12, 12), 10, paint)
      ..drawCircle(const Offset(12, 12), 2, paint)
      // M6 12c0-1.7.7-3.2 1.8-4.2 and its turn about the centre.
      ..drawPath(
        Path()
          ..moveTo(6, 12)
          ..cubicTo(6, 10.3, 6.7, 8.8, 7.8, 7.8),
        paint,
      )
      ..drawPath(
        Path()
          ..moveTo(18, 12)
          ..cubicTo(18, 13.7, 17.3, 15.2, 16.2, 16.2),
        paint,
      );
  }

  @override
  bool shouldRepaint(_DiscPainter oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}
