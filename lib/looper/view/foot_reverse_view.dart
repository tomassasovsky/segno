import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_reverse.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';

/// The Reverse foot mode on the stage (`STAGE / Reverse foot mode`): each
/// column shows which way its loop plays, and its track pedal turns it
/// around. A quiet mode: no cards and no strip; the pedals the screen does
/// not show work as in Tracks.
class FootReverseView extends StatelessWidget {
  /// Creates a [FootReverseView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final projection = context.select<LooperBloc, FootReverseProjection>(
      (bloc) => projectFootReverse(bloc.state, bank: bank),
    );
    final control = context.read<ControlCubit>();
    final contacts = FootContacts(
      pressed: control.footReversePressed,
      released: control.footReverseReleased,
      cancelled: control.footReverseCancelled,
      activate: (button, {hold = false}) =>
          control.activateFootReversePedal(button),
    );
    return FootStage(
      key: const Key('foot_reverse_view'),
      body: FootColumns(
        children: [
          for (var slot = 0; slot < 4; slot++)
            _ReverseColumn(
              key: ValueKey(projection.channelAt(slot)),
              slot: slot,
              track: projection.trackAt(slot),
              selected: projection.channelAt(slot) == cursor,
              contacts: contacts,
            ),
        ],
      ),
    );
  }
}

class _ReverseColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.track,
    required this.selected,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootReverseTrack track;
  final bool selected;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final button = PedalButton.values[PedalButton.track1.index + slot];
    final usable = track.recorded && !track.busy;
    return FootColumn(
      channel: track.channel,
      mode: InteractionMode.reverse,
      selected: selected && track.recorded,
      contacts: contacts,
      pedal: FootPedal(
        button: button,
        press: track.reversed ? l10n.footReverseForward : l10n.footReverseOn,
        kind: FootPedalKind.same,
        enabled: usable,
      ),
      body: FootPanel(
        // A first take still recording reads Forward with why it waits.
        child: track.recorded || track.busy
            ? _Direction(
                reversed: track.reversed,
                note: track.busy
                    ? l10n.footReverseBusy
                    : track.reversed
                    ? l10n.footReverseBackwards
                    : l10n.footReverseTurns,
              )
            : Align(
                alignment: AlignmentDirectional.topStart,
                child: FootSoft(l10n.readoutStateEmpty, size: 26),
              ),
      ),
    );
  }
}

/// Which way a loop plays: a chevron, the word, and what that means now.
/// A turn morphs: the old direction fades out, then the new one in.
class _Direction extends StatelessWidget {
  const new({required this.reversed, required this.note});

  final bool reversed;
  final String note;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colour = reversed
        ? context.stagePalette.ink
        : context.stagePalette.segmentGrey;
    return Center(
      child: AnimatedSwitcher(
        duration: footSwapDuration,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: CurvedAnimation(
            parent: animation,
            curve: const Interval(0.5, 1, curve: Curves.easeOut),
          ),
          child: child,
        ),
        child: Column(
          key: ValueKey((reversed, note)),
          mainAxisSize: MainAxisSize.min,
          spacing: 14,
          children: [
            CustomPaint(
              size: const Size.square(140),
              painter: _Chevron(back: reversed, colour: colour),
            ),
            AppText(
              reversed ? l10n.footReverseOn : l10n.footReverseForward,
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w600,
                color: colour,
              ),
            ),
            AppText(
              note,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                height: 1.35,
                color: context.stagePalette.dim,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The board's chevron: a 24-unit path stroked at 1.6, rounded.
class _Chevron extends CustomPainter {
  const new({required this.back, required this.colour});

  final bool back;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final path = back
        ? (Path()
            ..moveTo(15 * k, 6 * k)
            ..lineTo(9 * k, 12 * k)
            ..lineTo(15 * k, 18 * k))
        : (Path()
            ..moveTo(9 * k, 6 * k)
            ..lineTo(15 * k, 12 * k)
            ..lineTo(9 * k, 18 * k));
    canvas.drawPath(
      path,
      Paint()
        ..color = colour
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6 * k
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Chevron old) => old.back != back || old.colour != colour;
}
