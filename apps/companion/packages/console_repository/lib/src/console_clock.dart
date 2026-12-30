import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/src/link_delay.dart';

/// Where the loops are, on this device's own time, and their pictures: what a
/// playhead draws in each frame without asking anyone.
///
/// While the link is down all of it stays as the console said it last, because
/// the music goes on.
abstract interface class ConsoleClock {
  /// This device's time now, in µs. It never goes back.
  int get now;

  /// What the loops belong to: which start of the console, and which of the
  /// sessions it loaded since. With another one, counting rounds starts over.
  /// Null before the first link.
  ({String boot, int revision})? get epoch;

  /// How long a message to the console and back takes now. Null while there is
  /// no link, and before the first answer on it.
  LinkDelay? get delay;

  /// Where the shared loop is, with [LoopAnchor.at] on the time of [now]. Null
  /// without one.
  LoopAnchor? get loop;

  /// Where the loop of the track at [channel] is. Null without one.
  LoopAnchor? track(int channel);

  /// At most [kPeakCount] peaks over the loop of the track at [channel], each 0
  /// to 255. Null while the console has sent none.
  Uint8List? picture(int channel);

  /// Says when something other than [now] and [delay] changed.
  Stream<void> get changes;
}
