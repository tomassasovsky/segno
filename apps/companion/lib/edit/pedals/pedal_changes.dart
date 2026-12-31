import 'package:companion/pedals/board/board_cable.dart';
import 'package:edit_repository/edit_repository.dart';

/// What a player does to the pedals of a track. Each gives new ones.
extension PedalChanges on PedalChains {
  /// These with the pedal in [slot] on, or off, for the whole track.
  PedalChains switched(String slot, {required bool on}) => _change(
    slot,
    (pedal) => EditPedal(slot, look: pedal.look, on: on, values: pedal.values),
  );

  /// These with the control at [index] of the pedal in [slot] at [setting].
  PedalChains turned(String slot, int index, double setting) => _change(
    slot,
    (pedal) => EditPedal(
      slot,
      look: pedal.look,
      on: pedal.on,
      values: {...pedal.values, index: setting},
    ),
  );

  /// These with a new pedal at [place], which looks as [look].
  PedalChains added(String look, PedalPlace place) {
    final slots = {
      for (final pedals in values)
        for (final pedal in pedals) pedal.slot,
    };
    var number = 1;
    while (slots.contains('added-$number')) {
      number++;
    }
    return _put(EditPedal('added-$number', look: look), place);
  }

  /// These without the pedal in [slot].
  PedalChains without(String slot) => {
    for (final MapEntry(key: chain, value: pedals) in entries)
      chain: [
        for (final pedal in pedals)
          if (pedal.slot != slot) pedal,
      ],
  };

  /// These with the pedal in [slot] at [place].
  PedalChains moved(String slot, PedalPlace place) {
    final pedal = values
        .expand((pedals) => pedals)
        .where((pedal) => pedal.slot == slot)
        .firstOrNull;
    return pedal == null ? this : without(slot)._put(pedal, place);
  }

  PedalChains _put(EditPedal pedal, PedalPlace place) => {
    for (final MapEntry(key: chain, value: pedals) in entries)
      chain: chain == place.chain
          ? [...pedals.take(place.index), pedal, ...pedals.skip(place.index)]
          : pedals,
  };

  PedalChains _change(String slot, EditPedal Function(EditPedal pedal) to) => {
    for (final MapEntry(key: chain, value: pedals) in entries)
      chain: [
        for (final pedal in pedals)
          if (pedal.slot == slot) to(pedal) else pedal,
      ],
  };
}
