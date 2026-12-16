import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// THROWAWAY, never merged: the touch-size check of SEG-197 (device check 1).
///
/// The parts of the one Pedals screen that are 56 px high in the accepted
/// design, where Penpot page 08 draws them, with the 72 px parts beside
/// them. Nothing is edited: a tap names the part it hit, and a touch that no
/// part took counts as a miss.
class TouchTestPage extends StatefulWidget {
  /// Creates a [TouchTestPage].
  const new({super.key});

  @override
  State<TouchTestPage> createState() => _TouchTestPageState();
}

/// One part: what it is called, and where it is in the frame.
typedef TouchPart = ({String name, double x, double y, double w, double h});

/// The editor of a jack with a dual switch, with all nine control places
/// full. At [small] 64 the rows under the 56 px ones move down by the
/// difference, so every gap under them stays as drawn.
List<TouchPart> editorParts(double small) {
  final down = small - 56;
  return [
    (name: 'Press', x: 364, y: 656, w: 497, h: 72),
    (name: 'Hold', x: 877, y: 656, w: 498, h: 72),
    (name: 'Momentary', x: 1391, y: 656, w: 240, h: 72),
    (name: 'Latching', x: 1647, y: 656, w: 241, h: 72),
    (name: 'Pedal type', x: 32, y: 748, w: 308, h: small),
    (name: 'Add control', x: 1698, y: 748, w: 190, h: small),
    (name: 'Button 1', x: 32, y: 816 + down, w: 150, h: 72),
    (name: 'Button 2', x: 190, y: 816 + down, w: 150, h: 72),
    for (var i = 0; i < 9; i++)
      (
        name: i == 8 ? 'More' : 'Control ${i + 1}',
        x: const [364.0, 877.0, 1391.0][i % 3],
        y: 816 + down + 82 * (i ~/ 3),
        w: 497,
        h: 72,
      ),
  ];
}

/// The control dialog's panel. At [small] 64 it grows by its two rows and
/// stays centred.
Rect dialogPanel(double small) {
  final grow = 2 * (small - 56);
  return Rect.fromLTWH(400, 348 - grow / 2, 1120, 384 + grow);
}

/// The control dialog's parts.
List<TouchPart> dialogParts(double small) {
  final down = small - 56;
  final top = dialogPanel(small).top;
  return [
    (name: 'On', x: 441, y: top + 151, w: 254, h: small),
    (name: 'Off', x: 702, y: top + 151, w: 254, h: small),
    (name: 'Held', x: 964, y: top + 151, w: 254, h: small),
    (name: 'Released', x: 1226, y: top + 151, w: 254, h: small),
    (name: 'Change control', x: 1030, y: top + 287 + down, w: 197, h: small),
    (name: 'Remove', x: 1243, y: top + 287 + down, w: 123, h: small),
    (name: 'Done', x: 1382, y: top + 287 + down, w: 97, h: small),
  ];
}

class _TouchTestPageState extends State<TouchTestPage> {
  double _small = 56;
  bool _dialog = false;
  String? _last;
  int _hits = 0;
  int _misses = 0;

  void _hit(String name) => setState(() {
    _last = name;
    _hits++;
  });

  /// Counts a touch no part took: beside the parts, or one that slid off.
  /// A part's tap fires later in the same event, so this looks after it.
  void _touchEnded(PointerUpEvent event) {
    final before = _hits;
    scheduleMicrotask(() {
      if (!mounted || _hits != before) return;
      setState(() {
        _last = null;
        _misses++;
      });
    });
  }

  void _restart({double? small, bool? dialog}) => setState(() {
    _small = small ?? _small;
    _dialog = dialog ?? _dialog;
    _last = null;
    _hits = 0;
    _misses = 0;
  });

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final inset = LoopSettingsFrame.insetOf(context);
    final panel = dialogPanel(_small);
    return Scaffold(
      body: LoopSettingsFrame(
        title: 'Touch test',
        onBack: () => Navigator.of(context).maybePop(),
        onStage: () => Navigator.of(context).popUntil((route) => route.isFirst),
        tabs: Row(
          children: [
            for (final (label, dialog) in const [
              ('Editor', false),
              ('Dialog', true),
            ]) ...[
              LoopChoiceButton(
                key: Key('touch_test_$label'),
                label: label,
                selected: _dialog == dialog,
                onTap: () => _restart(dialog: dialog),
                width: 180,
                height: 64,
              ),
              const SizedBox(width: 12),
            ],
            const SizedBox(width: 48),
            for (final size in const [56.0, 64.0]) ...[
              LoopChoiceButton(
                key: Key('touch_test_${size.toInt()}'),
                label: 'Small: ${size.toInt()} px',
                selected: _small == size,
                onTap: () => _restart(small: size),
                width: 230,
                height: 64,
              ),
              const SizedBox(width: 12),
            ],
            const SizedBox(width: 48),
            LoopOutlinedButton(
              key: const Key('touch_test_restart'),
              width: 180,
              label: 'Count again',
              onTap: _restart,
            ),
          ],
        ),
        children: [
          Positioned(
            left: 300,
            top: 24,
            right: 0,
            height: 76,
            child: Align(
              alignment: Alignment.centerRight,
              child: AppText(
                'Last: ${_last ?? (_misses > 0 ? 'missed' : 'none')}'
                '   ·   Hits: $_hits   ·   Misses: $_misses',
                key: const Key('touch_test_result'),
                style: TextStyle(
                  color: _last == null && _misses > 0
                      ? surface.warning
                      : surface.textPrimary,
                  fontSize: 40,
                  height: 1,
                ),
              ),
            ),
          ),
          // The frame's own coordinates, from under the title row down.
          Positioned(
            left: -inset,
            right: -inset,
            top: 108,
            bottom: 0,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerUp: _touchEnded,
              child: Stack(
                children: [
                  if (_dialog)
                    Positioned.fromRect(
                      rect: panel.translate(0, -_areaTop),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: surface.card,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: surface.borderStrong),
                        ),
                      ),
                    ),
                  for (final part
                      in _dialog ? dialogParts(_small) : editorParts(_small))
                    Positioned(
                      left: part.x,
                      top: part.y - _areaTop,
                      width: part.w,
                      height: part.h,
                      child: _Part(
                        key: Key('touch_part_${part.name}'),
                        name: part.name,
                        lit: part.name == _last,
                        onTap: () => _hit(part.name),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Where the counted area starts in the frame: 108 under the top bar.
  static const double _areaTop = kLoopTopBarHeight + 108;
}

/// A part to hit. It lights while it is the last one hit.
class _Part extends StatelessWidget {
  const new({
    required this.name,
    required this.lit,
    required this.onTap,
    super.key,
  });

  final String name;
  final bool lit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Material(
      color: surface.cardHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: lit ? surface.textPrimary : surface.borderStrong,
          width: lit ? 3 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: AppText(
            name,
            maxLines: 1,
            style: TextStyle(
              color: surface.textPrimary,
              fontSize: 22,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}
