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

/// The picture of what is plugged into an input.
extension InputPicture on InputSource {
  CompanionIcons get icon => switch (this) {
    InputSource.guitar => CompanionIcons.guitar,
    InputSource.keys ||
    InputSource.synth ||
    InputSource.instrument => CompanionIcons.keyboard,
    InputSource.drum => CompanionIcons.kick,
    InputSource.pads => CompanionIcons.beat,
    InputSource.mic || InputSource.unknown => CompanionIcons.microphone,
  };
}
