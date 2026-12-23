import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Where a MIDI input stands, as its card says it.
enum MidiDeviceStatus {
  /// Plugged in and captured: its messages feed its mappings.
  connected,

  /// Not plugged in. Its mappings are kept.
  disconnected,

  /// Plugged in, but its port would not open.
  openFailed,
}

/// One MIDI input the page can configure.
class MidiDeviceCard {
  /// Creates a [MidiDeviceCard].
  const new({
    required this.id,
    required this.name,
    required this.status,
    required this.selected,
  });

  /// The device's stable identity, which its mappings name.
  final String id;

  /// What it is called.
  final String name;

  /// Where it stands.
  final MidiDeviceStatus status;

  /// Whether the page lists this device's mappings.
  final bool selected;

  /// Whether it is plugged in.
  bool get online => status != MidiDeviceStatus.disconnected;
}

/// The cards [connection] gives: every enumerated input, and each absent
/// device the page still has to reach — the selected one and every device
/// in [mapped] (the devices the mappings name) — so its mappings stay
/// editable while it is unplugged.
List<MidiDeviceCard> midiDeviceCards(
  MidiConnection connection, {
  Iterable<String> mapped = const [],
}) {
  MidiDeviceCard card(String id, String name) => MidiDeviceCard(
    id: id,
    name: name,
    status: switch (connection.statusOf(id)) {
      MidiConnectionStatus.connected => MidiDeviceStatus.connected,
      MidiConnectionStatus.error => MidiDeviceStatus.openFailed,
      MidiConnectionStatus.deviceGone ||
      MidiConnectionStatus.none => MidiDeviceStatus.disconnected,
    },
    selected: id == connection.selectedId,
  );
  final cards = <String, MidiDeviceCard>{};
  for (final device in connection.devices) {
    // A device with several ports is listed once per port under one id.
    cards.putIfAbsent(device.id, () => card(device.id, device.name));
  }
  if (connection.hasSelection) {
    cards.putIfAbsent(
      connection.selectedId,
      () => card(
        connection.selectedId,
        connection.names[connection.selectedId] ??
            (connection.selectedName.isEmpty
                ? connection.selectedId
                : connection.selectedName),
      ),
    );
  }
  for (final id in mapped) {
    cards.putIfAbsent(id, () => card(id, connection.names[id] ?? id));
  }
  return [...cards.values];
}

/// The Controllers block's grid (the SetupMidi board): every MIDI input as
/// an option, two to a row, the selected one ticked, and a dashed tile in
/// the next free place that says another can be plugged in. Every plugged-in
/// input feeds its own mappings; choosing one lists them.
class MidiDeviceCards extends StatelessWidget {
  /// Creates a [MidiDeviceCards].
  const new({required this.cards, required this.onSelect, super.key});

  /// The inputs, in the order the host lists them.
  final List<MidiDeviceCard> cards;

  /// Lists an input's mappings.
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cells = <Widget>[
      for (final card in cards)
        _DeviceOption(card: card, onTap: () => onSelect(card.id)),
      _PlugTile(
        key: cards.isEmpty ? const Key('midi_no_devices') : null,
        label: cards.isEmpty ? l10n.midiNoDevices : l10n.setupMidiPlugAnother,
      ),
    ];
    // With no controller the tile takes the whole row.
    final perRow = cards.isEmpty ? 1 : 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var row = 0; row * perRow < cells.length; row++) ...[
          if (row > 0) const SizedBox(height: 10),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < perRow; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: row * perRow + i < cells.length
                        ? cells[row * perRow + i]
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _DeviceOption extends StatelessWidget {
  const new({required this.card, required this.onTap});

  final MidiDeviceCard card;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupOption(
      key: Key('midi_device_${card.id}'),
      label: card.name,
      sub: switch (card.status) {
        MidiDeviceStatus.connected => l10n.midiDeviceConnected,
        MidiDeviceStatus.disconnected => l10n.midiDeviceDisconnected,
        MidiDeviceStatus.openFailed => l10n.midiDeviceOpenFailed,
      },
      selected: card.selected,
      minHeight: 90,
      onTap: onTap,
    );
  }
}

/// The board's dashed tile: 2 px dashed line edge, radius 14, its words
/// centred in 20 px muted.
class _PlugTile extends StatelessWidget {
  const new({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _DashedEdge(setupPalette: context.setupPalette),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 90),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              color: context.setupPalette.muted,
              height: 1.2,
            ),
          ),
        ),
      ),
    ),
  );
}

/// A 2 px dashed edge inside the box, radius 14, as a browser draws
/// `border: 2px dashed`: dashes three times the line's width, gaps as long.
class _DashedEdge extends CustomPainter {
  const new({required this.setupPalette});

  final SetupPalette setupPalette;

  static const double _width = 2;
  static const double _dash = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = setupPalette.line
      ..style = PaintingStyle.stroke
      ..strokeWidth = _width;
    final edge = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(_width / 2),
      const Radius.circular(14 - _width / 2),
    );
    for (final metric in (Path()..addRRect(edge)).computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 2 * _dash) {
        canvas.drawPath(metric.extractPath(at, at + _dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge oldDelegate) =>
      oldDelegate.setupPalette != setupPalette;
}
