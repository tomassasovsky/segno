import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The colour of a track or an input on this page.
extension SpotColor on SoundsState {
  /// The colour of [spot]: a track has its own, and an input that of the first
  /// track it records to.
  Color colorOf(BoardPlace? spot, CompanionColors colors) {
    final channel = switch (spot) {
      BoardPlace(stage: BoardStage.input, :final index) => firstTrackOf(index),
      BoardPlace(:final index) => index,
      null => null,
    };
    return channel == null ? colors.noTrack : colors.track(channel);
  }
}

/// What a spot is among everything that plays.
extension SpotSource on BoardPlace {
  PlaySource get source => stage == BoardStage.input
      ? PlaySource.input(index)
      : PlaySource.track(index);
}
