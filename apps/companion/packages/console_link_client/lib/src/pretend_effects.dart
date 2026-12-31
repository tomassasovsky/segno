import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/pretend_pedals.dart';

/// [dry] through [pedals], one after the other, while [presses] switch them.
///
/// These are not the console's effects: each group of the shelf has one simple
/// sound, and every control of a pedal changes how much of it there is.
Float32List playThrough(
  Float32List dry,
  List<PretendPedal> pedals, {
  required List<PedalPress> presses,
  required int sampleRate,
}) {
  final sound = Float32List.fromList(dry);
  for (final pedal in pedals) {
    final wet = _effectOf(pedal, sound, sampleRate);
    var on = pedal.on;
    var from = 0;
    void playTo(int frame) {
      if (on) sound.setRange(from, frame, wet, from);
      from = frame;
    }

    for (final press in presses.where((press) => press.slot == pedal.slot)) {
      playTo(press.frame);
      on = press.on;
    }
    playTo(sound.length);
  }
  return sound;
}

Float32List _effectOf(PretendPedal pedal, Float32List from, int sampleRate) {
  final settings = pedal.settings.values;
  // A hosted plugin has none, and does nothing.
  if (settings.isEmpty) return from;
  final amount = settings.reduce((a, b) => a + b) / settings.length;
  final to = Float32List(from.length);
  final group = kPretendGroups.keys.firstWhere(
    (group) => kPretendGroups[group]!.contains(pedal.kind),
  );
  double wave(double hertz, int frame) =>
      math.sin(2 * math.pi * hertz * frame / sampleRate);

  switch (group) {
    case 'Drive':
      final gain = 2 + 30 * amount;
      for (var i = 0; i < from.length; i++) {
        final driven = gain * from[i];
        to[i] = 0.25 * driven / (1 + driven.abs());
      }
    case 'Reverb' || 'Delay':
      final seconds = group == 'Delay' ? 0.1 + 0.4 * amount : 0.03;
      final gap = (seconds * sampleRate).round();
      final back = 0.2 + 0.5 * amount;
      final echo = Float32List(from.length);
      for (var i = 0; i < from.length; i++) {
        if (i >= gap) echo[i] = from[i - gap] + back * echo[i - gap];
        to[i] = from[i] + back * echo[i];
      }
    case 'Movement':
      for (var i = 0; i < from.length; i++) {
        to[i] = from[i] * (0.6 + 0.4 * wave(2 + 6 * amount, i));
      }
    case 'Pitch':
      for (var i = 0; i < from.length; i++) {
        to[i] = from[i] * wave(40 + 200 * amount, i);
      }
    case 'Tone':
      final open = 0.02 + 0.4 * amount;
      var last = 0.0;
      for (var i = 0; i < from.length; i++) {
        to[i] = last += open * (from[i] - last);
      }
    case _:
      for (var i = 0; i < from.length; i++) {
        to[i] = from[i] * (0.3 + 1.4 * amount);
      }
  }
  return to;
}
