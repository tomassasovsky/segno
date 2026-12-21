import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// Which colours the pedals light in (`SETUP / Pedal colours`, Colour set).
enum PedalColourSet {
  /// Each pedal its own colour, [PedalColours.onePerPedal].
  onePerPedal,

  /// Every pedal white.
  allWhite,

  /// The player's own colours.
  custom,
}

/// Each pedal's own colour: its LED in every foot mode, and its card on the
/// stage (`Foot modes: the rules`, Idea 4). MODE has none: it shows the
/// mode's colour.
///
/// Pure data, stored with the pedal setup.
class PedalColours extends Equatable {
  /// The default set, one colour per pedal.
  const new() : set = PedalColourSet.onePerPedal, custom = const {};

  const new _(this.set, this.custom);

  /// Rebuilds the colours from their [toJson] form, rejecting anything
  /// malformed.
  factory fromJson(Map<String, dynamic> json) {
    final set = PedalColourSet.values
        .where((value) => value.name == json['set'])
        .firstOrNull;
    if (set == null) throw const FormatException('Invalid pedal colour set');
    if (set != PedalColourSet.custom) return PedalColours._(set, const {});
    final raw = json['custom'];
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid pedal colours');
    }
    final custom = <PedalButton, PedalColor>{};
    for (final MapEntry(:key, :value) in raw.entries) {
      final button = coloured.where((b) => b.name == key).firstOrNull;
      if (button == null || value is! int || value < 0 || value > 0xFFFFFF) {
        throw const FormatException('Invalid pedal colour');
      }
      custom[button] = PedalColor.fromRgb(value);
    }
    if (custom.length != coloured.length) {
      throw const FormatException('Incomplete pedal colours');
    }
    return PedalColours._(set, Map.unmodifiable(custom));
  }

  /// The pedals that have a colour of their own: all but MODE.
  static const List<PedalButton> coloured = [
    PedalButton.recPlay,
    PedalButton.stop,
    PedalButton.undo,
    PedalButton.track1,
    PedalButton.track2,
    PedalButton.track3,
    PedalButton.track4,
    PedalButton.clear,
    PedalButton.bank,
  ];

  /// The twelve colours a pedal can take, in the board's order.
  static const List<PedalColor> palette = [
    PedalColor(0xF3, 0xF4, 0xF7),
    PedalColor(0xFB, 0x71, 0x85),
    PedalColor(0xFB, 0x92, 0x3C),
    PedalColor(0xFA, 0xCC, 0x15),
    PedalColor(0xA3, 0xE6, 0x35),
    PedalColor(0x34, 0xD3, 0x99),
    PedalColor(0x22, 0xD3, 0xEE),
    PedalColor(0x3B, 0x82, 0xF6),
    PedalColor(0x81, 0x8C, 0xF8),
    PedalColor(0xC0, 0x84, 0xFC),
    PedalColor(0xE8, 0x79, 0xF9),
    PedalColor(0xF4, 0x72, 0xB6),
  ];

  /// White, the All white set's colour.
  static const PedalColor white = PedalColor(0xF3, 0xF4, 0xF7);

  /// The One per pedal set.
  static const Map<PedalButton, PedalColor> onePerPedal = {
    PedalButton.track1: PedalColor(0x3B, 0x82, 0xF6),
    PedalButton.track2: PedalColor(0xE8, 0x79, 0xF9),
    PedalButton.track3: PedalColor(0xFA, 0xCC, 0x15),
    PedalButton.track4: PedalColor(0x22, 0xD3, 0xEE),
    PedalButton.recPlay: PedalColor(0xFB, 0x71, 0x85),
    PedalButton.stop: PedalColor(0xF3, 0xF4, 0xF7),
    PedalButton.undo: PedalColor(0xA3, 0xE6, 0x35),
    PedalButton.clear: PedalColor(0xFB, 0x92, 0x3C),
    PedalButton.bank: PedalColor(0x81, 0x8C, 0xF8),
  };

  /// The set the colours follow.
  final PedalColourSet set;

  /// Every coloured pedal's colour while [set] is Custom; empty otherwise.
  final Map<PedalButton, PedalColor> custom;

  /// [button]'s colour, or null for MODE, which shows the mode's colour.
  PedalColor? of(PedalButton button) {
    if (button == PedalButton.mode) return null;
    return switch (set) {
      PedalColourSet.onePerPedal => onePerPedal[button],
      PedalColourSet.allWhite => white,
      PedalColourSet.custom => custom[button],
    };
  }

  /// Every pedal back to [set]'s colours.
  PedalColours withSet(PedalColourSet set) => set == PedalColourSet.custom
      ? withColour(PedalButton.stop, of(PedalButton.stop)!)
      : PedalColours._(set, const {});

  /// [button] in [colour]; the set becomes Custom.
  PedalColours withColour(PedalButton button, PedalColor colour) {
    if (button == PedalButton.mode) return this;
    return PedalColours._(PedalColourSet.custom, {
      for (final pedal in coloured) pedal: of(pedal)!,
      button: colour,
    });
  }

  /// [button] back to its One per pedal colour, the rest as they are.
  PedalColours withDefault(PedalButton button) {
    final colour = onePerPedal[button];
    if (colour == null) return this;
    final next = withColour(button, colour);
    // Every pedal at its default colour is the One per pedal set again.
    return coloured.every((pedal) => next.of(pedal) == onePerPedal[pedal])
        ? const PedalColours()
        : next;
  }

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'set': set.name,
    if (set == PedalColourSet.custom)
      'custom': {for (final pedal in coloured) pedal.name: custom[pedal]!.rgb},
  };

  @override
  List<Object?> get props => [set, for (final pedal in coloured) custom[pedal]];
}
