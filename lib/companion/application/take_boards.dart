import 'dart:convert';

import 'package:companion_protocol/companion_protocol.dart' as wire;
import 'package:companion_protocol/companion_protocol.dart'
    show
        BoardPlace,
        CompanionFormatException,
        PedalPress,
        PedalsAsk,
        RemadeNames,
        TakeBoard,
        TakePedal;
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart'
    show
        EffectSnapshot,
        RecordedPedal,
        RemakeLane,
        RemakeMove,
        TakeInputPedals,
        TakeSourcePedals,
        TakeTrackPedals,
        TrackRemake;
import 'package:segno/companion/application/board_infos.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/shelf_pedal.dart';
import 'package:segno/looper/model/sound_board.dart';

/// The boards of the tracks of a take for the companion app, as the take has
/// them and with other pedals.
class TakeBoards {
  /// How many remakes are remembered. A device that asks for a forgotten one
  /// sends its pedals again.
  static const _remembered = 64;

  final _remakes = <(String, String, String), TrackRemake>{};

  /// How messages name [track], a `BoardPlace.text`.
  static String placeOf(TakeSourcePedals track) => switch (track) {
    TakeTrackPedals(:final channel) => BoardPlace.track(channel),
    TakeInputPedals(:final input) => BoardPlace.input(input),
  }.text;

  /// The boards of [tracks] as the take has them, by their [placeOf]. [takeId]
  /// is the take.
  Map<String, TakeBoard> boardsOf(
    String takeId,
    List<TakeSourcePedals> tracks,
    AppLocalizations l10n,
  ) => {
    for (final track in tracks)
      placeOf(track): _boardOf(takeId, track, _Pedals.of(track), l10n),
  };

  /// The board of [track] with the pedals of [ask].
  ///
  /// Throws: a [CompanionFormatException] for an [ask] that makes no sense.
  TakeBoard boardWith(
    String takeId,
    TakeSourcePedals track,
    PedalsAsk ask,
    AppLocalizations l10n,
  ) => _boardOf(takeId, track, _Pedals.of(track).changedBy(ask), l10n);

  /// What makes the sound [name] of [track], a [placeOf], or null when
  /// its pedals are not known, or not any more.
  TrackRemake? remakeOf(String takeId, String track, String name) {
    final key = (takeId, track, name);
    final remake = _remakes.remove(key);
    if (remake != null) _remakes[key] = remake;
    return remake;
  }

  TakeBoard _boardOf(
    String takeId,
    TakeSourcePedals track,
    _Pedals pedals,
    AppLocalizations l10n,
  ) {
    final cables = pedals.cables;
    return TakeBoard(
      board: boardInfoOf(
        cables,
        l10n,
        sound: const wire.BoardSound(changed: false),
      ),
      knobs: knobsInfoOf(cables, l10n),
      presses: [
        for (final chain in pedals.chains)
          for (final pedal in chain.pedals)
            for (final (:frame, :on) in pedal.switches)
              PedalPress(frame: frame, slot: pedal.slot, on: on),
      ]..sort((a, b) => a.frame.compareTo(b.frame)),
      sound: _soundOf(takeId, track, pedals),
    );
  }

  /// The names of the sound of [track] through [pedals], or null when the
  /// files of the take are that.
  RemadeNames? _soundOf(String takeId, TakeSourcePedals track, _Pedals pedals) {
    final taken = _Pedals.of(track);
    // No file of an older take goes through the pedals of the whole track.
    final isUnheard =
        track is TakeTrackPedals &&
        !track.ownLogged &&
        taken.chains.last.pedals.any((pedal) => pedal.entry.effectiveEnabled);
    if (!isUnheard &&
        pedals.chains.indexed.every((it) => it.$2.isAs(taken.chains[it.$1]))) {
      return null;
    }

    final effects = pedals.chains.last.effects;
    final moves = [for (final chain in pedals.chains) ...chain.moves];
    String keep({required bool isUnmuted}) {
      final remake = switch (track) {
        // What was not heard of it live is not to be heard now either.
        TakeInputPedals(:final input) => TrackRemake.live(
          input: input,
          effects: effects,
          moves: moves,
        ),
        TakeTrackPedals(:final channel, :final isTogether) => TrackRemake(
          channel: channel,
          isUnmuted: isUnmuted,
          // The app places it as it does the recorded sound.
          isCentred: isTogether,
          lanes: [
            for (final (i, chain) in pedals.chains.indexed)
              if (chain.lane case final lane?)
                RemakeLane(
                  lane: lane,
                  // Its recording may hold the sound of the pedals that came
                  // with it.
                  isClean: !chain.hasPrintOf(taken.chains[i]),
                  effects: chain.effects,
                ),
          ],
          effects: effects,
          moves: moves,
        ),
      };
      final key = (takeId, placeOf(track), remake.name);
      _remakes
        ..remove(key)
        ..[key] = remake;
      if (_remakes.length > _remembered) _remakes.remove(_remakes.keys.first);
      return remake.name;
    }

    return RemadeNames(
      played: keep(isUnmuted: false),
      unmuted: keep(isUnmuted: true),
    );
  }
}

/// A pedal on the board of a take.
class _Pedal {
  const new(this.entry, {this.switches = const [], this.settings = const []});

  final TrackEffect entry;
  final List<({int frame, bool on})> switches;
  final List<({int frame, int param, double value})> settings;

  String get slot => entry.slotId!;

  bool isAs(_Pedal other) =>
      entry == other.entry &&
      switches.length == other.switches.length &&
      settings.length == other.settings.length;

  _Pedal placed(FxPlacement placement) => entry.placement == placement
      ? this
      : _Pedal(
          switch (entry) {
            final BuiltInEffect fx => fx.copyWith(placement: placement),
            final PluginEffect fx => fx.copyWith(placement: placement),
          },
          switches: switches,
          settings: settings,
        );

  _Pedal withoutRack() =>
      _Pedal(entry.inRack(null), switches: switches, settings: settings);

  /// This pedal as [ask] wants it.
  _Pedal changedBy(TakePedal ask) {
    final TakePedal(:on, :values) = ask;
    if (on == null && values.isEmpty) return this;
    final start = switch (entry) {
      // It cannot be heard again, so nothing on it can be set.
      PluginEffect() => throw const CompanionFormatException('slot'),
      final BuiltInEffect fx => on == null ? fx : fx.copyWith(enabled: on),
    };
    var changed = start;
    final settings = <int, double>{};
    for (final MapEntry(key: index, value: setting) in values.entries) {
      // Only the names of the controls are in a language.
      final control = boardControls(
        AppLocalizationsEn(),
        changed,
      ).where((control) => control.index == index).firstOrNull;
      if (control == null || !(setting >= 0 && setting <= 1)) {
        throw const CompanionFormatException('values');
      }
      final param = control.param;
      final to = param.isStepped
          ? param.positionOf(setting) / (param.steps - 1)
          : setting;
      settings[index] = control.written(to);
      changed = fxEntryWithSettings(start, settings);
    }
    final written = {
      for (final MapEntry(key: index, :value) in settings.entries)
        ...fxEntryWrites(start, index, value).keys,
    };
    return _Pedal(
      changed,
      switches: on == null ? switches : const [],
      settings: [
        for (final move in this.settings)
          if (!written.contains(move.param)) move,
      ],
    );
  }
}

/// A chain on the board of a take.
class _Chain {
  const new(this.destination, this.input, this.pedals);

  final FxDestination destination;

  /// The input whose chain it is, or that its lane was recorded from. Null for
  /// the track's own chain, and when the take does not say.
  final int? input;
  final List<_Pedal> pedals;

  /// The lane whose chain it is, or null for the track's own or an input's.
  int? get lane => switch (destination.part) {
    FxRecordedPart(:final lane) => lane,
    FxWholeTrack() => null,
  };

  BoardChain get shown => BoardChain(destination, [
    for (final pedal in pedals) pedal.entry,
  ], on: true);

  bool isAs(_Chain other) => _areAs(pedals, other.pedals);

  /// Whether the pedals that came with the recording are those of [other]: a
  /// change to one after them leaves the recording as it was heard.
  bool hasPrintOf(_Chain other) => _areAs(_printed, other._printed);

  List<_Pedal> get _printed => pedals.take(fxPreCount(shown.entries)).toList();

  static bool _areAs(List<_Pedal> some, List<_Pedal> others) =>
      some.length == others.length &&
      some.indexed.every((pedal) => pedal.$2.isAs(others[pedal.$1]));

  /// Its pedals as they stand when the take begins.
  List<EffectSnapshot> get effects => trackEffectsSnapshot(shown.entries);

  /// What changes on them after that.
  List<RemakeMove> get moves => [
    for (final (slot, pedal) in pedals.indexed) ...[
      for (final (:frame, :on) in pedal.switches)
        RemakeMove.switched(frame: frame, lane: lane, slot: slot, on: on),
      for (final (:frame, :param, :value) in pedal.settings)
        RemakeMove.set(
          frame: frame,
          lane: lane,
          slot: slot,
          param: param,
          value: value,
        ),
    ],
  ];
}

/// The pedals of a track of a take.
class _Pedals {
  const new _(this.chains);

  /// The pedals of [track] as the take has them.
  factory of(TakeSourcePedals track) {
    final slots = <String>{};
    List<_Pedal> read(FxDestination destination, List<RecordedPedal> pedals) {
      final text = BoardChain(destination, const [], on: true).text;
      return [
        for (final (i, pedal) in pedals.indexed)
          if (decodeTrackEffects(jsonEncode([pedal.entry])).firstOrNull
              case final entry?)
            () {
              final saved = entry.slotId;
              final slot = saved != null && slots.add(saved)
                  ? saved
                  : '$text-$i';
              return _Pedal(
                switch (entry) {
                  final BuiltInEffect fx => fx.copyWith(slotId: slot),
                  final PluginEffect fx => fx.copyWith(slotId: slot),
                },
                switches: pedal.switches,
                settings: pedal.settings,
              );
            }(),
      ];
    }

    _Chain chain(
      FxDestination destination,
      int? input,
      List<RecordedPedal> p,
    ) => _Chain(destination, input, read(destination, p));
    return _Pedals._(switch (track) {
      TakeInputPedals(:final input, :final pedals) => [
        chain(FxDestination.liveInput(input), input, pedals),
      ],
      TakeTrackPedals(:final channel, :final lanes, :final own) => [
        for (final lane in lanes)
          chain(
            FxDestination.recordedTrack(
              channel,
              part: FxTrackPart.part(lane.lane),
            ),
            lane.input,
            lane.pedals,
          ),
        chain(FxDestination.recordedTrack(channel), null, own),
      ],
    });
  }

  /// Those of its lanes, and then the track's own, or that of the input.
  final List<_Chain> chains;

  /// The board they are on, as the console's Sound page lays it out.
  List<BoardCable> get cables {
    final shown = {for (final chain in chains) chain.destination: chain.shown};
    final inputs = [
      for (final chain in chains)
        if (chain.lane case final lane?)
          // A cable without an input is the one that all share, so a lane that
          // does not know its input has its own number.
          (input: chain.input ?? lane, destination: chain.destination),
    ];
    return [
      for (final run in boardRuns(ChainSpot(chains.last.destination), inputs))
        (
          // One cable needs no number to tell it from others.
          input: inputs.length < 2 ? chains.first.input : run.input,
          chains: [for (final each in run.chains) shown[each]!],
        ),
    ];
  }

  /// The pedals that [ask] wants.
  _Pedals changedBy(PedalsAsk ask) {
    final asked = {...ask.chains};
    final taken = {
      for (final chain in chains)
        for (final pedal in chain.pedals) pedal.slot: pedal,
    };
    // A pedal goes where the others of the board are, as on the Sound page.
    final placement = switch (BoardTrails.of([
      for (final pedal in taken.values) pedal.entry,
    ])) {
      BoardTrails.off => FxPlacement.pre,
      BoardTrails.on || BoardTrails.mixed || null => FxPlacement.post,
    };
    final used = <String>{};
    final changed = [
      for (final chain in chains)
        if (asked.remove(chain.shown.text) case final wanted?)
          _Chain(
            chain.destination,
            chain.input,
            _inRacks([
              for (final each in wanted)
                () {
                  final pedal = switch (each.look) {
                    null => taken[each.slot],
                    final look => _added(look, each.slot, placement),
                  };
                  if (pedal == null || !used.add(each.slot)) {
                    throw const CompanionFormatException('slot');
                  }
                  final stays = chain.pedals.contains(pedal);
                  return (stays ? pedal : pedal.placed(placement)).changedBy(
                    each,
                  );
                }(),
            ]),
          )
        else
          chain,
    ];
    if (asked.isNotEmpty ||
        changed.any((chain) => chain.pedals.length > kTrackEffectMax)) {
      throw const CompanionFormatException('chains');
    }
    final slots = [
      for (final chain in changed)
        for (final pedal in chain.pedals) pedal.slot,
    ];
    if (slots.toSet().length != slots.length) {
      throw const CompanionFormatException('slot');
    }
    return _Pedals._(changed);
  }

  static _Pedal? _added(String look, String slot, FxPlacement placement) =>
      switch (shelfPedal(look)?.entry) {
        final BuiltInEffect fx => _Pedal(
          fx.copyWith(slotId: slot, placement: placement),
        ),
        PluginEffect() || null => null,
      };

  /// [pedals] with their racks. The pedals of a rack stand together, so one
  /// that was moved away from the most of them is out of it.
  static List<_Pedal> _inRacks(List<_Pedal> pedals) {
    final longest = <String, ({int start, int length})>{};
    for (var start = 0; start < pedals.length;) {
      final rack = pedals[start].entry.rack?.id;
      var end = start + 1;
      while (end < pedals.length && pedals[end].entry.rack?.id == rack) {
        end++;
      }
      if (rack != null && end - start > (longest[rack]?.length ?? 0)) {
        longest[rack] = (start: start, length: end - start);
      }
      start = end;
    }
    return [
      for (final (i, pedal) in pedals.indexed)
        if (pedal.entry.rack?.id case final rack?
            when i < longest[rack]!.start ||
                i >= longest[rack]!.start + longest[rack]!.length)
          pedal.withoutRack()
        else
          pedal,
    ];
  }
}
