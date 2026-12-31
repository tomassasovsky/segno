import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/link_exception.dart';
import 'package:console_link_client/src/pretend_pedals.dart';
import 'package:console_link_client/src/pretend_take.dart';
import 'package:console_link_client/src/pretend_takes.dart';
import 'package:equatable/equatable.dart';

/// How long a remade sound waits, in µs, and how many seconds of it are made in
/// one second.
const int _wait = 300000;
const int _speed = 8;

/// The pedals of the takes of the pretend console, and the sounds it remakes.
/// It keeps them for as long as the app runs.
class PretendTakePedals {
  /// Creates a [PretendTakePedals]. Its time is [_now], in µs.
  new({required this._now});

  final int Function() _now;
  final Map<_SoundKey, _Sound> _sounds = {};

  // The last one that was asked for, because each takes megabytes.
  _Sound? _made;
  Future<Uint8List>? _bytes;

  /// The pedals of every track of a take.
  ///
  /// Throws: a [NotFound] when there is no such take.
  TakePedalsReply of(String takeId, {required String language}) {
    final take = _takeOf(takeId);
    return TakePedalsReply({
      for (final channel in take.tracks.indexed.map((track) => track.$1))
        BoardPlace.track(channel).text: _Board.of(take, channel).info(language),
    });
  }

  /// The board of [track] with the pedals of [ask].
  ///
  /// Throws: a [NotFound] when there is no such take or track, a [BadReply] for
  /// an [ask] that makes no sense.
  TakeBoard change(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  }) {
    final take = _takeOf(takeId);
    final channel = switch (BoardPlace.tryParse(track)) {
      BoardPlace(stage: .track, :final index) when index < take.tracks.length =>
        index,
      _ => throw const NotFound(),
    };
    final own = _Board.of(take, channel);
    final board = own.changed(ask);
    if (board == own) return board.info(language);
    final names = RemadeNames(
      played: board.digest,
      unmuted: '${board.digest}-unmuted',
    );
    for (final (name, muted) in [
      (names.played, true),
      (names.unmuted, false),
    ]) {
      _sounds.putIfAbsent((
        takeId,
        track,
        name,
      ), () => _Sound(take, channel, board, muted: muted));
    }
    return board.info(language, sound: names);
  }

  /// How far the sound [name] is. It is made from the first time on that
  /// somebody asks.
  ///
  /// Throws: a [NotFound] when there is no such take.
  RemadeReply remade(String takeId, String track, String name) {
    final PretendTake(frames: total, :sampleRate) = _takeOf(takeId);
    final sound = _sounds[(takeId, track, name)];
    if (sound == null) return const RemadeReply(.unknown);
    sound.askedAt ??= _now();
    final frames = _framesOf(sound);
    return RemadeReply(
      frames == 0
          ? .waiting
          : frames < total
          ? .making
          : .ready,
      frames: frames,
      total: total,
      sampleRate: sampleRate,
    );
  }

  /// The bytes of a [piece] of the sound [name].
  ///
  /// Throws: a [NotFound] when it is not ready.
  Future<Uint8List> piece(
    String takeId,
    String track,
    String name,
    int piece,
  ) async {
    final sound = _sounds[(takeId, track, name)];
    if (sound == null) throw const NotFound();
    final PretendTake(:frames, :sampleRate) = sound.take;
    final length = kRemadePieceSeconds * sampleRate;
    final from = piece * length;
    final to = math.min(from + length, frames);
    if (from >= frames || to > _framesOf(sound)) throw const NotFound();
    if (_made != sound) {
      _made = sound;
      _bytes = sound.make();
    }
    const frame = 2 * Float32List.bytesPerElement;
    return Uint8List.sublistView(await _bytes!, from * frame, to * frame);
  }

  /// How many frames of [sound] are ready by now.
  int _framesOf(_Sound sound) {
    final askedAt = sound.askedAt;
    if (askedAt == null) return 0;
    final made = (_now() - askedAt - _wait) * _speed * sound.take.sampleRate;
    return (made ~/ Duration.microsecondsPerSecond).clamp(0, sound.take.frames);
  }

  static PretendTake _takeOf(String id) =>
      kPretendTakes.where((take) => take.id == id).firstOrNull ??
      (throw const NotFound());
}

/// The take, the track and the name of a sound.
typedef _SoundKey = (String, String, String);

/// A track of a take through other pedals.
class _Sound {
  new(this.take, this._channel, this._board, {required this._muted});

  final PretendTake take;
  final int _channel;
  final _Board _board;
  final bool _muted;

  /// When somebody asked for it first, in µs.
  int? askedAt;

  Future<Uint8List> make() => _make(
    take,
    _channel,
    pedals: _board.pedals,
    presses: _board.presses,
    muted: _muted,
  );

  // Not on the isolate that draws.
  static Future<Uint8List> _make(
    PretendTake take,
    int channel, {
    required List<PretendPedal> pedals,
    required List<PedalPress> presses,
    required bool muted,
  }) => Isolate.run(
    () => Uint8List.sublistView(
      remakePretendTrack(
        take,
        channel,
        pedals: pedals,
        presses: presses,
        muted: muted,
      ),
    ),
  );
}

/// The pedals of a track of a take.
class _Board extends Equatable {
  const new(this._chains, this.presses);

  /// The board as the [take] has it. All of its pedals are on what the input
  /// recorded, and none is on the whole track.
  new of(PretendTake take, int channel)
    : _chains = {
        BoardPlace.loop(channel, 0).text: take.pedalsOf(channel),
        BoardPlace.track(channel).text: const [],
      },
      presses = take.pressesOf(channel);

  final Map<String, List<PretendPedal>> _chains;

  /// The switches that move during the take.
  final List<PedalPress> presses;

  /// The pedals in the order they are heard in.
  List<PretendPedal> get pedals => [
    for (final chain in _chains.values) ...chain,
  ];

  /// This board, which the take has, with the pedals of [ask].
  _Board changed(PedalsAsk ask) {
    if (ask.chains.length != _chains.length ||
        !ask.chains.keys.every(_chains.containsKey)) {
      throw const BadReply();
    }
    final own = {for (final pedal in pedals) pedal.slot: pedal};
    final asked = [for (final pedals in ask.chains.values) ...pedals];
    // How it moves is as the take has it, unless the player set the switch.
    final left = {
      for (final pedal in asked)
        if (pedal.on == null) pedal.slot,
    };
    if ({for (final pedal in asked) pedal.slot}.length != asked.length) {
      throw const BadReply();
    }
    return _Board(
      {
        for (final chain in _chains.keys)
          chain: [for (final pedal in ask.chains[chain]!) _read(pedal, own)],
      },
      [
        for (final press in presses)
          if (left.contains(press.slot)) press,
      ],
    );
  }

  static PretendPedal _read(TakePedal ask, Map<String, PretendPedal> own) {
    final kind = switch (ask.look) {
      final look? => pretendKindOf(look),
      null => null,
    };
    final pedal =
        own[ask.slot] ??
        (kind == null
            ? throw const BadReply()
            : PretendPedal.fresh(ask.slot, kind));
    final controls = {
      for (final control in pedal.controls) control.index: control,
    };
    return pedal.copyWith(
      on: ask.on,
      settings: {
        ...pedal.settings,
        for (final MapEntry(key: index, :value) in ask.values.entries)
          index: value >= 0 && value <= 1 && controls.containsKey(index)
              ? controls[index]!.settle(value)
              : throw const BadReply(),
      },
    );
  }

  /// The same for the same pedals, whatever their slots are.
  String get digest {
    final slots = [for (final pedal in pedals) pedal.slot];
    final text = jsonEncode([
      for (final chain in _chains.values)
        [
          for (final PretendPedal(:kind, :on, :settings) in chain)
            [kind, on, ...settings.values],
        ],
      for (final press in presses)
        [press.frame, slots.indexOf(press.slot), press.on],
    ]);
    // FNV-1a.
    var hash = 0x811c9dc5;
    for (final unit in text.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// What the app is told of it in [language].
  TakeBoard info(String language, {RemadeNames? sound}) => TakeBoard(
    board: BoardInfo(
      sound: const BoardSound(changed: false),
      runs: [
        BoardRun(
          input: 0,
          chains: [..._chains.keys],
          pedals: [
            for (final MapEntry(key: chain, value: pedals) in _chains.entries)
              for (final pedal in pedals) pedal.info(chain, language),
          ],
        ),
      ],
    ),
    knobs: KnobsInfo({
      for (final pedal in pedals) pedal.slot: pedal.knobs(language),
    }),
    presses: presses,
    sound: sound,
  );

  @override
  List<Object?> get props => [_chains, presses];
}
