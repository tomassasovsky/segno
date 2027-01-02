import 'package:companion_protocol/companion_protocol.dart' as wire;
import 'package:companion_protocol/companion_protocol.dart'
    show BoardPlace, KnobValue, KnobsInfo, PedalSettings;
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_art/pedal_art.dart';
import 'package:segno/companion/application/effect_sounds.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';

/// A chain on a board, as the companion app gets it.
class BoardChain {
  /// Creates a [BoardChain].
  const new(this.destination, this.entries, {required this.on});

  /// Whose chain it is.
  final FxDestination destination;

  /// Its pedals, without one that the console only tries out.
  final List<TrackEffect> entries;

  /// Whether its switch lets them be heard.
  final bool on;

  /// Its address on the rig. Every chain of a board has one.
  FxAddress get address => destination.address!;

  /// How messages name it.
  String get text => switch (destination) {
    FxDestination(kind: FxDestinationKind.liveInput, :final index) =>
      BoardPlace.input(index).text,
    FxDestination(:final index, part: FxRecordedPart(:final lane)) =>
      BoardPlace.loop(index, lane).text,
    FxDestination(kind: FxDestinationKind.output, :final index) =>
      BoardPlace.output(index).text,
    FxDestination(isAllTracks: true) => const BoardPlace.allTracks().text,
    FxDestination(:final index) => BoardPlace.track(index).text,
  };
}

/// A cable of a board: the chains it runs through, and the one input it comes
/// from, or null when several share it or none is its own.
typedef BoardCable = ({int? input, List<BoardChain> chains});

/// The pedals of [cables], with [sound] as their name. [lookOf] says which
/// drawing a pedal has.
wire.BoardInfo boardInfoOf(
  List<BoardCable> cables,
  AppLocalizations l10n, {
  required wire.BoardSound sound,
  String Function(TrackEffect entry) lookOf = effectLook,
}) => wire.BoardInfo(
  sound: sound,
  runs: [
    for (final (:input, :chains) in cables)
      wire.BoardRun(
        input: input,
        chains: [for (final chain in chains) chain.text],
        pedals: [
          for (final chain in chains)
            for (final entry in chain.entries)
              if (entry.slotId case final slot?)
                wire.PedalInfo(
                  slot: slot,
                  chain: chain.text,
                  look: lookOf(entry),
                  name: fxBlockName(l10n, entry),
                  plugin: entry is PluginEffect,
                  controls: _controlsOf(entry, l10n),
                ),
        ],
      ),
  ],
);

List<wire.PedalControl> _controlsOf(TrackEffect entry, AppLocalizations l10n) {
  final face = _faceOf(entry);
  return [
    for (final control in boardControls(l10n, entry))
      wire.PedalControl(
        index: control.index,
        label: control.label,
        rest: _rounded(control.resting),
        face: face.contains(control.index),
        choices: control.param.isStepped ? control.choices(l10n) : null,
      ),
  ];
}

/// The controls that [entry]'s drawn pedal has as knobs.
Set<int> _faceOf(TrackEffect entry) {
  final art = fxEntryArt(entry, live: false);
  final spec = kFxStompSpecs[art?.look];
  if (art == null || spec == null) return const {};
  return {
    for (final i in fxStompKnobs(
      art.look,
      art.controls,
      room: spec.face.maxKnobs,
    ))
      art.controls.params[i],
  };
}

/// How the pedals of [cables] are set.
KnobsInfo knobsInfoOf(List<BoardCable> cables, AppLocalizations l10n) =>
    KnobsInfo({
      for (final cable in cables)
        for (final chain in cable.chains)
          for (final entry in chain.entries)
            ?entry.slotId: PedalSettings(
              on: chain.on && entry.effectiveEnabled,
              values: {
                for (final control in boardControls(l10n, entry))
                  control.index: KnobValue(
                    _rounded(control.setting),
                    control.text(l10n),
                  ),
              },
            ),
    });

/// A setting as it is sent: finer than any knob turns, and a third of the
/// digits.
double _rounded(double setting) => (setting * 10000).round() / 10000;
