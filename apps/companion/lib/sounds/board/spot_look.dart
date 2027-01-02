import 'package:companion/common/input_picture.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// How what has a board looks on this page.
extension SpotLook on SoundsState {
  /// The colour of [spot]: a track has its own, and an input that of the first
  /// track it records to. What plays everything has none.
  Color colorOf(BoardPlace? spot, CompanionColors colors) => switch (spot) {
    BoardPlace(stage: BoardStage.input, :final index) => colors.input([
      ?firstTrackOf(index),
    ]),
    BoardPlace(stage: BoardStage.track || BoardStage.loop, :final index) =>
      colors.track(index),
    BoardPlace(stage: BoardStage.allTracks || BoardStage.output) =>
      colors.label,
    null => colors.noTrack,
  };

  /// How the chosen one is called. Empty until the console says it.
  String nameIn(AppLocalizations l10n) => switch (spot) {
    final spot? => nameOf(spot, l10n),
    null => '',
  };

  /// How [spot] is called. Empty for what is gone.
  String nameOf(BoardPlace spot, AppLocalizations l10n) =>
      switch (spot.stage) {
        BoardStage.input => inputs[spot.index]?.name,
        BoardStage.track || BoardStage.loop => tracks[spot.index]?.name,
        BoardStage.allTracks => l10n.soundsAllTracks,
        BoardStage.output => outputs[spot.index]?.name,
      } ??
      '';

  /// The picture of [spot]. Null for a track, which has its number.
  CompanionIcons? iconOf(BoardPlace spot) => switch (spot.stage) {
    BoardStage.input => inputs[spot.index]?.source.icon,
    BoardStage.track || BoardStage.loop => null,
    BoardStage.allTracks => CompanionIcons.allTracks,
    BoardStage.output => CompanionIcons.speaker,
  };
}
