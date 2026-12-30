import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';

/// What is heard of a [loop] of the console, on the time that [now] tells. Null
/// while the console has sent no [picture] of it.
LoopSound? soundOfLoop(
  LoopAnchor? loop,
  Uint8List? picture, {
  required bool isSilent,
  required ValueGetter<int> now,
}) => loop == null || picture == null
    ? null
    : LoopSound(
        peaks: picture,
        position: () => loop.positionAt(now()),
        isPlaying: loop.running && !isSilent,
      );
