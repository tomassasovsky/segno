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
  String nameIn(AppLocalizations l10n) =>
      name ?? (spot?.stage == BoardStage.allTracks ? l10n.soundsAllTracks : '');
}
