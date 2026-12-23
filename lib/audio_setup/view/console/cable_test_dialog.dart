import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Opens the cable test (AudioCable) over [context]'s [AudioSetupCubit]. It
/// closes itself when the test is done, cancelled or closed; Cancel and
/// leaving the page cancel a run in flight.
Future<void> showCableTestDialog(BuildContext context) {
  final cubit = context.read<AudioSetupCubit>();
  final l10n = context.l10n;
  final state = cubit.state;
  // Said once, as the sheet opens: the run it starts changes the state.
  final reason = !state.hasLoopback
      ? l10n.audioCableBodyNoLoopback
      : state.loopbackMeasure == LoopbackMeasure.failed
      ? l10n.audioCableBody
      : l10n.audioCableBodyConverters;
  return showSystemSheet<void>(
    context,
    barrierDismissible: false,
    builder: (_) => BlocProvider.value(
      value: cubit,
      child: CableTestDialog(reason: reason),
    ),
  );
}

/// The four jacks a row of the cable test offers: the group of four that
/// holds [jack], cut at [count]. A press on the chosen one steps to the
/// next, so every jack can be reached.
List<int> cableJackWindow(int jack, int count) {
  if (count <= 0) return [jack];
  final first = jack - (jack - 1) % 4;
  return [for (var j = first; j < first + 4 && j <= count; j++) j];
}

/// The cable test: a drawing of the cable from the chosen output to the
/// chosen input, a row of output jacks and a row of input jacks, then Start
/// test.
///
/// The encoder alone can run it: focus starts on the chosen output, and
/// turns through the jacks, Cancel and Start test.
class CableTestDialog extends StatelessWidget {
  /// Creates a [CableTestDialog].
  const new({required this.reason, super.key});

  /// Why a cable is needed, and what to connect.
  final String reason;

  /// The jack after [jack], wrapping past [count] back to 1.
  static int next(int jack, int count) =>
      count <= 0 || jack >= count ? 1 : jack + 1;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<AudioSetupCubit>().state;
    final cubit = context.read<AudioSetupCubit>();
    final running = state.measurePhase == MeasurePhase.running;
    final outputs = state.engineStatus.outputChannels;
    final inputs = state.engineStatus.inputChannels;
    final refusal = state.refusal?.busyKind;
    final output = l10n.audioCableOut(state.measureOutput);
    final input = l10n.audioCableIn(state.measureInput);
    final problem = refusal != null
        ? l10n.operationBusy(refusal)
        : state.measurePhase == MeasurePhase.noReturn
        ? l10n.audioCableNoReturn
        : null;

    void chooseOutput(int jack) => cubit.chooseCableJacks(
      output: jack == state.measureOutput ? next(jack, outputs) : jack,
    );
    void chooseInput(int jack) => cubit.chooseCableJacks(
      input: jack == state.measureInput ? next(jack, inputs) : jack,
    );

    return BlocListener<AudioSetupCubit, AudioSetupState>(
      listenWhen: (previous, current) =>
          previous.measurePhase != current.measurePhase &&
          switch (current.measurePhase) {
            MeasurePhase.idle ||
            MeasurePhase.done ||
            MeasurePhase.cancelled => true,
            _ => false,
          },
      // This sheet's own route, which another (the power prompt) may have
      // covered: popping the top route would close that one instead.
      listener: (context, _) {
        final route = ModalRoute.of(context);
        if (route == null) return;
        final navigator = Navigator.of(context);
        if (route.isCurrent) {
          navigator.pop();
        } else {
          navigator.removeRoute(route);
        }
      },
      child: SystemSheet(
        key: const Key('cable_test_dialog'),
        width: 1180,
        title: l10n.audioCableTitle,
        actions: [
          SystemButton(
            key: const Key('cable_test_cancel'),
            label: l10n.cancel,
            onPressed: cubit.cancelMeasure,
          ),
          const Spacer(),
          // Start test, Measuring… and Retry are one button that changes.
          SystemMorphButton(
            key: const Key('cable_test_primary'),
            labelKey: Key(
              running
                  ? 'cable_test_measuring'
                  : state.measurePhase == MeasurePhase.noReturn
                  ? 'cable_test_retry'
                  : 'cable_test_start',
            ),
            label: running
                ? l10n.measuringEllipsis
                : state.measurePhase == MeasurePhase.noReturn
                ? l10n.audioCableRetry
                : l10n.audioCableStart,
            onPressed: running
                ? null
                : () => cubit.startCableTest(
                    state.measureOutput,
                    state.measureInput,
                  ),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 28,
          children: [
            AppText(
              reason,
              style: TextStyle(color: context.stagePalette.muted, fontSize: 26),
            ),
            Center(
              child: _CableDrawing(
                output: output.toUpperCase(),
                input: input.toUpperCase(),
              ),
            ),
            Center(
              child: _JackGrid(
                rows: [
                  (
                    label: l10n.audioCableOutput,
                    rowKey: 'cable_test_output',
                    jacks: cableJackWindow(state.measureOutput, outputs),
                    chosen: state.measureOutput,
                    name: l10n.audioCableOut,
                    onChoose: running ? null : chooseOutput,
                  ),
                  (
                    label: l10n.audioCableInput,
                    rowKey: 'cable_test_input',
                    jacks: cableJackWindow(state.measureInput, inputs),
                    chosen: state.measureInput,
                    name: l10n.audioCableIn,
                    onChoose: running ? null : chooseInput,
                  ),
                ],
              ),
            ),
            // Two lines are kept for the note, so a longer refusal does not
            // grow the sheet (one size while the player chooses).
            SizedBox(
              height: 2 * 22 * 1.25,
              child: AppText(
                problem ??
                    (state.playbackRunning
                        ? l10n.audioCableNoteStops(output)
                        : l10n.audioCableNote(output)),
                key: Key(
                  refusal != null
                      ? 'cable_test_refused'
                      : problem != null
                      ? 'cable_test_no_return'
                      : 'cable_test_note',
                ),
                textAlign: TextAlign.center,
                maxLines: 2,
                style: TextStyle(
                  color: problem != null
                      ? context.systemPalette.amber
                      : context.systemPalette.faint,
                  fontSize: 22,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef _JackRow = ({
  String label,
  String rowKey,
  List<int> jacks,
  int chosen,
  String Function(int jack) name,
  ValueChanged<int>? onChoose,
});

/// The labels in one column and the chips in the next, 28 apart, the rows
/// 16 apart.
class _JackGrid extends StatelessWidget {
  const new({required this.rows});

  final List<_JackRow> rows;

  @override
  Widget build(BuildContext context) {
    return Table(
      defaultColumnWidth: const IntrinsicColumnWidth(),
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        for (final (index, row) in rows.indexed)
          TableRow(
            children: [
              Padding(
                padding: EdgeInsets.only(right: 28, top: index == 0 ? 0 : 16),
                child: AppText(
                  row.label,
                  style: TextStyle(
                    color: context.stagePalette.ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : 16),
                child: Row(
                  key: Key(row.rowKey),
                  mainAxisSize: MainAxisSize.min,
                  spacing: 18,
                  children: [
                    for (final jack in row.jacks)
                      _JackChip(
                        key: Key('${row.rowKey}_$jack'),
                        label: row.name(jack),
                        chosen: jack == row.chosen,
                        // The chosen jack takes the encoder when nothing
                        // has it: on opening (outputs first), and when a
                        // step past the fourth swaps the row and drops the
                        // focused chip.
                        autofocus: jack == row.chosen,
                        onTap: row.onChoose == null
                            ? null
                            : () => row.onChoose!(jack),
                      ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// One jack: 64 high, filled in ink when chosen, outlined otherwise.
class _JackChip extends StatelessWidget {
  const new({
    required this.label,
    required this.chosen,
    required this.onTap,
    this.autofocus = false,
    super.key,
  });

  final String label;
  final bool chosen;
  final VoidCallback? onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return FocusableTapTarget(
      onTap: onTap,
      semanticLabel: label,
      selected: chosen,
      borderRadius: 12,
      autofocus: autofocus,
      child: Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: chosen ? context.stagePalette.ink : null,
          borderRadius: BorderRadius.circular(12),
          border: chosen
              ? null
              : Border.all(color: context.systemPalette.line, width: 2),
        ),
        child: AppText(
          label,
          style: TextStyle(
            color: chosen
                ? context.systemPalette.ground
                : context.systemPalette.buttonInk,
            fontSize: 24,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// The board's drawing: the interface's panel with the input jack on the
/// left and the output on the right, the cable looping under from one to
/// the other. 960 by 240, the board's 480 by 150 drawing scaled to fit.
class _CableDrawing extends StatelessWidget {
  const new({required this.output, required this.input});

  final String output;
  final String input;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 960,
      height: 240,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _CablePainter(
                systemPalette: context.systemPalette,
                stagePalette: context.stagePalette,
              ),
            ),
          ),
          for (final (x, text, color) in [
            (270.0, input, context.stagePalette.muted),
            (490.0, output, context.stagePalette.ink),
          ])
            Positioned(
              left: _CablePainter.toX(x) - 100,
              width: 200,
              // The board's baseline at y 40, for 16 px type.
              top: _CablePainter.toY(40) - 16 * _CablePainter.scale * 0.95,
              child: AppText(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontSize: 16 * _CablePainter.scale,
                  height: 1.2,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CablePainter extends CustomPainter {
  const new({required this.systemPalette, required this.stagePalette});

  final SystemPalette systemPalette;

  final StagePalette stagePalette;

  /// The board draws 480 by 150 units into 960 by 240: 1.6 a unit, the
  /// drawing centred across.
  static const double scale = 1.6;

  static double toX(double x) => (x - 140) * scale + (960 - 480 * scale) / 2;

  static double toY(double y) => y * scale;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..translate((960 - 480 * scale) / 2, 0)
      ..scale(scale)
      ..translate(-140, 0);
    final panel = RRect.fromRectAndRadius(
      const Rect.fromLTWH(200, 20, 360, 110),
      const Radius.circular(14),
    );
    canvas
      ..drawRRect(panel, Paint()..color = systemPalette.panel)
      ..drawRRect(
        panel,
        Paint()
          ..color = systemPalette.panelEdge
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      )
      ..drawCircle(
        const Offset(270, 75),
        22,
        Paint()
          ..color = stagePalette.muted
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      )
      ..drawCircle(
        const Offset(490, 75),
        22,
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      )
      ..drawPath(
        Path()
          ..moveTo(490, 97)
          ..cubicTo(490, 150, 270, 150, 270, 97),
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round,
      );
  }

  @override
  bool shouldRepaint(_CablePainter oldDelegate) =>
      oldDelegate.systemPalette != systemPalette ||
      oldDelegate.stagePalette != stagePalette;
}
