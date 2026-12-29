import 'package:controller_repository/controller_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/midi_labels.dart';
import 'package:segno/control/binding/midi_learn.dart';
import 'package:segno/control/binding/midi_mapping_draft.dart';
import 'package:segno/control/view/midi_controls/midi_controller_drawing.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// "Control" (the ExternalMidiLearn board): the controller drawing, the Learn
/// row, what Learn listens for and the channel the mapping reads. Under them
/// sit what the board does not draw: the message format, a control another
/// mapping already uses, and what just happened.
class MidiSourcePanel extends StatefulWidget {
  /// Creates a [MidiSourcePanel].
  const new({
    required this.deviceName,
    required this.draft,
    required this.protocol,
    required this.kind,
    required this.channel,
    required this.namedChannel,
    required this.learn,
    required this.connected,
    required this.conflicting,
    required this.onFormat,
    required this.onKind,
    required this.onChooseChannel,
    required this.onAllChannels,
    required this.onLearn,
    required this.onCancelLearn,
    required this.onEditExisting,
    this.notice,
    super.key,
  });

  /// The controller the mapping listens to.
  final String deviceName;

  /// The edit in progress.
  final MidiMappingDraft draft;

  /// The format the next Learn reads in.
  final MidiProtocol protocol;

  /// The only kind of message Learn hears, or `null` for any.
  final ControllerSourceKind? kind;

  /// The channel the mapping reads, or `null` for all.
  final int? channel;

  /// The channel the channel option names.
  final int namedChannel;

  /// The Learn in progress, or `null`.
  final MidiLearn? learn;

  /// Whether the controller is connected, which Learn needs.
  final bool connected;

  /// Whether the learned control overlaps a saved mapping.
  final bool conflicting;

  /// Opens the format picker.
  final VoidCallback onFormat;

  /// Chooses what Learn listens for.
  final ValueChanged<ControllerSourceKind?> onKind;

  /// Opens the channel picker.
  final VoidCallback onChooseChannel;

  /// Reads every channel.
  final VoidCallback onAllChannels;

  /// Starts Learn.
  final VoidCallback onLearn;

  /// Stops Learn.
  final VoidCallback onCancelLearn;

  /// Opens the mapping the control overlaps.
  final VoidCallback onEditExisting;

  /// What just happened, or what is in the way, or `null`.
  final String? notice;

  @override
  State<MidiSourcePanel> createState() => _MidiSourcePanelState();
}

class _MidiSourcePanelState extends State<MidiSourcePanel> {
  /// The encoder starts on the Learn row's button.
  final FocusNode _learnFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _learnFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _learnFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final notice = widget.notice;
    final standard = widget.protocol == MidiProtocol.standard;
    return SetupBlock(
      key: const Key('midi_source_block'),
      title: l10n.midiControlBlock,
      gap: 16,
      headRight: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Text(
          widget.deviceName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: SetupText.rowValue(context),
        ),
      ),
      children: [
        const MidiControllerDrawing(),
        _LearnRow(
          source: widget.draft.source,
          learn: widget.learn,
          connected: widget.connected,
          focusNode: _learnFocus,
          onLearn: widget.onLearn,
          onCancel: widget.onCancelLearn,
        ),
        Row(
          children: [
            Expanded(
              child: SetupChoice<ControllerSourceKind?>(
                values: const [
                  ControllerSourceKind.midiCc,
                  ControllerSourceKind.midiNote,
                  null,
                ],
                // Every other format is one kind of message already.
                selected: switch (widget.protocol) {
                  MidiProtocol.standard => widget.kind,
                  MidiProtocol.bankProgram => null,
                  MidiProtocol.cc14 ||
                  MidiProtocol.nrpn ||
                  MidiProtocol.relative => ControllerSourceKind.midiCc,
                },
                label: (kind) => switch (kind) {
                  ControllerSourceKind.midiCc => l10n.midiKindCc,
                  ControllerSourceKind.midiNote => l10n.midiKindNote,
                  _ => l10n.midiKindAny,
                },
                keyOf: (kind) => Key('midi_kind_${kind?.name ?? 'any'}'),
                minHeight: 72,
                onChanged: standard ? widget.onKind : null,
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 300,
              child: SetupChoice<bool>(
                values: const [false, true],
                selected: widget.channel == null,
                label: (all) => all
                    ? l10n.midiChannelAll
                    : l10n.midiChannelShort(widget.namedChannel + 1),
                keyOf: (all) => Key(all ? 'midi_channel_all' : 'midi_channel'),
                minHeight: 72,
                onChanged: (all) =>
                    all ? widget.onAllChannels() : widget.onChooseChannel(),
              ),
            ),
          ],
        ),
        SetupLinkRow(
          key: const Key('midi_format'),
          label: l10n.midiMessageFormat,
          explain: l10n.explainMidiFormat,
          value: midiFormatLabel(l10n, widget.protocol),
          last: true,
          onTap: widget.onFormat,
        ),
        if (widget.conflicting)
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.midiOverlaps,
                  key: const Key('midi_conflict'),
                  style: SetupText.help(context)
                      .copyWith(color: context.setupPalette.amber),
                ),
              ),
              const SizedBox(width: 14),
              SetupButton(
                key: const Key('midi_edit_existing'),
                label: l10n.midiEditExisting,
                onTap: widget.onEditExisting,
              ),
            ],
          ),
        if (notice != null)
          Semantics(
            liveRegion: true,
            child: Text(
              notice,
              key: const Key('midi_editor_notice'),
              style: SetupText.help(context)
                  .copyWith(color: context.setupPalette.amber),
            ),
          ),
      ],
    );
  }
}

/// The Learn row, 110 high whatever it says: listening with its dot, the
/// control it learned, or that there is none yet, and the one button that
/// turns from Learn to Cancel to Learn again.
class _LearnRow extends StatelessWidget {
  const new({
    required this.source,
    required this.learn,
    required this.connected,
    required this.focusNode,
    required this.onLearn,
    required this.onCancel,
  });

  final MidiSource? source;
  final MidiLearn? learn;
  final bool connected;
  final FocusNode focusNode;
  final VoidCallback onLearn;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = this.source;
    final reading = learn?.reading;
    final listening = learn?.isListening ?? false;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : SetupMorphButton.duration;
    final sub = listening
        ? null
        : !connected
        ? l10n.midiReconnectController
        // A plain message's value shows in Coming in; the parts of a
        // compound one do not add up to it there.
        : reading == null || reading.source.protocol == MidiProtocol.standard
        ? null
        : midiReceivedLine(l10n, reading);
    return CustomPaint(
      painter: _LearnEdge(
        dashed: listening,
        setupPalette: context.setupPalette,
      ),
      child: SizedBox(
        height: 110,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 29),
          child: Row(
            children: [
              _LearnDot(
                listening: listening,
                color: listening
                    ? context.setupPalette.ink
                    : source != null && connected
                    ? context.setupPalette.green
                    : context.setupPalette.knobOff,
              ),
              const SizedBox(width: 20),
              Expanded(
                child: AnimatedSwitcher(
                  duration: duration,
                  // As the button's words: the old ones fade out over the
                  // first half and the new ones in over the second, never
                  // both at once.
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: CurvedAnimation(
                      parent: animation,
                      curve: const Interval(0.5, 1, curve: Curves.easeOut),
                    ),
                    child: child,
                  ),
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...previous, ?current],
                  ),
                  child: Semantics(
                    key: ValueKey((listening, source)),
                    liveRegion: true,
                    child: Column(
                      key: listening ? const Key('midi_listening') : null,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            listening
                                ? l10n.midiListening
                                : source == null
                                ? l10n.midiNoControlSelected
                                : midiLearnedLabel(l10n, source),
                            key: listening
                                ? null
                                : const Key('midi_source_name'),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w700,
                              color: context.setupPalette.ink,
                              height: 1.2,
                            ),
                          ),
                        ),
                        if (sub != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            sub,
                            key: Key(
                              connected ? 'midi_received' : 'midi_reconnect',
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SetupText.rowValue(context).copyWith(
                              color: connected
                                  ? null
                                  : context.setupPalette.amber,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 20),
              SetupMorphButton(
                key: const Key('midi_learn'),
                focusNode: focusNode,
                anchor: SetupMorphAnchor.end,
                label: listening
                    ? l10n.pedalSetupCancel
                    : source == null
                    ? l10n.midiLearn
                    : l10n.midiLearnAgain,
                onTap: listening
                    ? onCancel
                    : connected
                    ? onLearn
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The Learn row's edge: 3 px dashed while it listens, else 2 px solid.
class _LearnEdge extends CustomPainter {
  const new({required this.dashed, required this.setupPalette});

  final SetupPalette setupPalette;

  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final width = dashed ? 3.0 : 2.0;
    final paint = Paint()
      ..color = dashed ? setupPalette.outline : setupPalette.line
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    final edge = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(16),
    ).deflate(width / 2);
    if (!dashed) {
      canvas.drawRRect(edge, paint);
      return;
    }
    for (final metric in (Path()..addRRect(edge)).computeMetrics()) {
      // Whole dashes round the edge, 6 on and about 3 off.
      final step = metric.length / (metric.length / 9).round();
      for (var at = 0.0; at < metric.length - 1; at += step) {
        canvas.drawPath(metric.extractPath(at, at + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_LearnEdge oldDelegate) =>
      oldDelegate.dashed != dashed || oldDelegate.setupPalette != setupPalette;
}

/// The Learn row's dot. While it listens its two rings swell out and back,
/// 0.9 s each way; with reduced motion they hold still at the board's size.
class _LearnDot extends StatefulWidget {
  const new({required this.listening, required this.color});

  final bool listening;
  final Color color;

  @override
  State<_LearnDot> createState() => _LearnDotState();
}

class _LearnDotState extends State<_LearnDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(_LearnDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listening != widget.listening) _run();
  }

  void _run() {
    if (widget.listening && !MediaQuery.disableAnimationsOf(context)) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else {
      _pulse
        ..stop()
        ..value = 1;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(18),
    painter: _DotPainter(
      pulse: _pulse,
      rings: widget.listening,
      color: widget.color,
    ),
  );
}

class _DotPainter extends CustomPainter {
  new({required this.pulse, required this.rings, required this.color})
    : super(repaint: pulse);

  final Animation<double> pulse;
  final bool rings;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    if (rings) {
      final swell = 0.35 + 0.65 * Curves.easeInOut.transform(pulse.value);
      canvas
        ..drawCircle(
          centre,
          9 + 18 * swell,
          Paint()..color = color.withValues(alpha: 0.06),
        )
        ..drawCircle(
          centre,
          9 + 8 * swell,
          Paint()..color = color.withValues(alpha: 0.15),
        );
    }
    canvas.drawCircle(centre, 9, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DotPainter oldDelegate) =>
      oldDelegate.rings != rings || oldDelegate.color != color;
}
