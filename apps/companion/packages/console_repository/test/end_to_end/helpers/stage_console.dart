import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';

import '../../../../../../../packages/companion_protocol/test/helpers/examples.dart';

/// A console that does what it is told: each command changes the state as the
/// real one does, some milliseconds later, and then answers.
class StageConsole implements CompanionConsole {
  /// The longest a command takes, in µs.
  static const int _slowest = 4000;

  final Random _random = Random(7);
  final StreamController<void> _changes = StreamController.broadcast();
  final StreamController<bool> _armed = StreamController.broadcast();

  @override
  int revision = 1;

  /// Everything it has. A device is sent the boards and the shelf only when it
  /// asked for them.
  Map<String, StateValue> state = songOf('First', tracks: 4);

  /// Each command that ran, with the time it did and the session it ran in.
  final List<({Command command, int at, int revision})> ran = [];

  /// How each step back is done, by its key.
  final Map<String, void Function()> _back = {};
  int _undoKeys = 0;

  /// The files of each take, by its id.
  final Map<String, ServedTake> takes = {};

  /// The pedals of every take.
  TakePedalsReply pedals = const TakePedalsReply({});

  /// The board it answers to other pedals.
  late TakeBoard board;

  /// The pedals that a device asked for.
  final List<PedalsAsk> pedalAsks = [];

  /// The file of a remade sound, which is all samples, and how far it is.
  File? remadeFile;
  RemadeReply remadeReply = const RemadeReply(.waiting);

  /// What the picture of a take waits for.
  Future<void> Function() onPeaks = () async {};

  LiveLevels level = const LiveLevels(tracks: [0], inputs: {});
  Anchors? _nextAnchors;
  final Map<int, Wave> waves = {};

  /// The state of a song that has a loop on each of [tracks] tracks.
  static Map<String, StateValue> songOf(String name, {required int tracks}) => {
    ...stateExamples,
    for (var channel = 0; channel < tracks; channel++)
      StateKeys.track(channel): _with(StateKeys.track(0), {
        'name': '$name $channel',
        'gain': 1.0,
      }, of: stateExamples),
  };

  static StateValue _with(
    String key,
    Map<String, Object?> fields, {
    required Map<String, StateValue> of,
  }) => StateValue.fromJson(key, {...of[key]!.toJson(), ...fields})!;

  /// Changes [fields] of the value of [key], as the player at the console does.
  void put(String key, Map<String, Object?> fields) {
    state[key] = _with(key, fields, of: state);
    _changes.add(null);
  }

  /// The gain of the track at [channel].
  double gainOf(int channel) =>
      (state[StateKeys.track(channel)]! as TrackInfo).gain;

  /// Loads another song: other tracks, and nothing of before.
  void load(Map<String, StateValue> song) {
    revision++;
    state = {...song};
    waves.clear();
    _back.clear();
    move(tracks: const {});
    _changes.add(null);
  }

  /// The playheads are somewhere else now.
  void move({required Map<int, double> tracks}) {
    final at = Timeline.now;
    _nextAnchors = Anchors(
      at: at,
      loop: tracks.isEmpty
          ? null
          : LoopAnchor(at: at, position: 0, lapMicros: 2000000),
      tracks: {
        for (final MapEntry(key: channel, value: position) in tracks.entries)
          channel: LoopAnchor(at: at, position: position, lapMicros: 2000000),
      },
    );
  }

  /// Whether a take of the set is recorded.
  bool get armed => _isArmed;
  bool _isArmed = false;
  set armed(bool armed) => _armed.add(_isArmed = armed);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Map<String, StateValue> view({
    required Set<String> boards,
    required String language,
    required bool shelf,
  }) => {
    for (final MapEntry(:key, :value) in state.entries)
      if (switch (key) {
        StateKeys.shelf => shelf,
        _ when key.startsWith(StateKeys.boardPrefix) => boards.contains(
          key.substring(StateKeys.boardPrefix.length),
        ),
        _ when key.startsWith(StateKeys.knobsPrefix) => boards.contains(
          key.substring(StateKeys.knobsPrefix.length),
        ),
        _ => true,
      })
        key: value,
  };

  @override
  LiveLevels levels() => level;

  @override
  Anchors? anchors() {
    final next = _nextAnchors;
    _nextAnchors = null;
    return next;
  }

  @override
  Wave? wave(int channel) => waves[channel];

  @override
  Future<CommandAnswer> run(Command command, {required String deviceId}) async {
    ran.add((command: command, at: Timeline.now, revision: revision));
    final session = revision;
    // They start in their order and end in any.
    await Future<void>.delayed(
      Duration(microseconds: _random.nextInt(_slowest)),
    );
    if (session != revision) return const .refused(.sessionBusy);
    return _do(command);
  }

  CommandAnswer _do(Command command) {
    switch (command) {
      case SetTrackLevel(:final channel, :final gain):
        put(StateKeys.track(channel), {'gain': gain});
      case SetTrackPan(:final channel, :final pan):
        put(StateKeys.track(channel), {'pan': pan});
      case SetTrackMute(:final channel, :final muted):
        put(StateKeys.track(channel), {'muted': muted});
      case SetInputLevel(:final gain):
        put(_input, {'gain': gain});
      case SetInputPan(:final pan):
        put(_input, {'pan': pan});
      case SetInputMute(:final muted):
        put(_input, {'muted': muted});
      case SetInputHeard(:final heard):
        return _undoably(_input, {'heard': heard.name});
      case SetMonitorThrough(:final channel, :final mode):
        _listen(channel, {'through': mode.name});
      case SetTrackSolo(:final channel, :final solo):
        _listen(channel, {'solo': solo});
      case SetInputRecords(:final input, :final channel, :final on):
        final TrackInfo(:inputs) =
            state[StateKeys.track(channel)]! as TrackInfo;
        put(StateKeys.track(channel), {
          'inputs': [...inputs.where((id) => id != input), if (on) input],
        });
      case SetPlaysIn(:final source, :final output, :final on):
        final RoutingInfo(:plays) = state[StateKeys.routing]! as RoutingInfo;
        return _undoably(StateKeys.routing, {
          'plays': {
            ...plays,
            source: [
              ...plays[source]!.where((id) => id != output),
              if (on) output,
            ],
          },
        });
      case SetOutputLevel(:final output, :final gain):
        put(StateKeys.output(output), {'gain': gain});
      case SetOutputPan(:final output, :final pan):
        put(StateKeys.output(output), {'pan': pan});
      case SetOutputMute(:final output, :final muted):
        put(StateKeys.output(output), {'muted': muted});
      case SetOutputMono(:final output, :final mono):
        put(StateKeys.output(output), {'mono': mono});
      case SetBackingLevel(:final gain):
        put(StateKeys.backing, {'gain': gain});
      case SetBackingPan(:final pan):
        put(StateKeys.backing, {'pan': pan});
      case SetClickPan(:final pan):
        put(StateKeys.clickPan, {'pan': pan});
      case RenameSpot(:final name):
        return _undoably(_input, {'name': name});
      case SetTrails(:final spot, :final on):
        return _undoably(StateKeys.trails, {
          'spots': {spot: (on ? Trails.on : Trails.off).name},
        });
      case SetFadeTime(:final time):
        put(StateKeys.fade, {'time': time});
      case SetFadeUnit(:final unit):
        put(StateKeys.fade, {'unit': unit.name});
      case SetTrackReversed(:final channel, :final reversed):
        final DirectionsInfo(:tracks) =
            state[StateKeys.directions]! as DirectionsInfo;
        put(StateKeys.directions, {
          'tracks': [
            for (final (each, track) in tracks.indexed)
              {...track.toJson(), if (each == channel) 'reversed': reversed},
          ],
        });
      case SetFootswitch(:final chain, :final slot, :final to):
        final FootswitchesInfo(:switches) =
            state[StateKeys.footswitches]! as FootswitchesInfo;
        final turn = FootswitchTurn(chain: chain, slot: slot).toJson();
        return _undoably(StateKeys.footswitches, {
          'switches': [
            for (final each in switches)
              {
                ...each.toJson(),
                'turns': [if (each.id == to) turn],
              },
          ],
        });
      case SetTempo(:final bpm):
        put(StateKeys.transport, {'bpm': bpm});
      case SetSignature(:final numerator, :final denominator):
        put(StateKeys.transport, {'num': numerator, 'den': denominator});
      case ScaleLoopBars(:final twice):
        final TransportInfo(:bpm, :loopBars) =
            state[StateKeys.transport]! as TransportInfo;
        return _undoably(StateKeys.transport, {
          'bpm': twice ? bpm * 2 : bpm / 2,
          'loopBars': twice ? loopBars * 2 : loopBars ~/ 2,
        });
      case SetClickMode(:final mode):
        put(StateKeys.click, {'mode': mode.name});
      case SetClickLevel(:final gain):
        put(StateKeys.click, {'gain': gain});
      case SetRecordTiming(:final timing):
        put(StateKeys.click, {'timing': timing.name});
      case SetTrackTiming(:final channel, :final timing):
        put(StateKeys.recording, {
          'ownTimings': {'$channel': ?timing?.name},
        });
      case SetTakeStart(:final countIn, :final onSound):
        put(StateKeys.recording, {'countIn': countIn, 'onSound': onSound});
      case SetSecondPress(:final overdubs):
        put(StateKeys.recording, {'overdubs': overdubs});
      case SetLoopLength(:final channel, :final bars):
        put(
          StateKeys.recording,
          channel == null
              ? {'bars': bars}
              : {
                  'ownBars': {'$channel': ?bars},
                },
        );
      case SetLayerFade(:final channel, :final percent):
        put(
          StateKeys.recording,
          channel == null
              ? {'fade': percent}
              : {
                  'ownFades': {'$channel': ?percent},
                },
        );
      case SetTrackStart(:final start):
        put(StateKeys.playback, {'start': start.name});
      case SetTrackStop(:final stop):
        put(StateKeys.playback, {'stop': stop.name});
      case SetStopInTracks(:final stop):
        put(StateKeys.playback, {'stopInTracks': stop.name});
      case SetPlaysOnce(:final channel, :final once):
        put(
          StateKeys.playback,
          channel == null
              ? {'once': once}
              : {
                  'ownOnce': {'$channel': ?once},
                },
        );
      case SetFollowsTempo(:final channel, :final follows):
        put(
          StateKeys.playback,
          channel == null
              ? {'follows': follows}
              : {
                  'ownFollows': {'$channel': ?follows},
                },
        );
      case SetPitchMode(:final channel, :final pitch):
        put(
          StateKeys.playback,
          channel == null
              ? {'pitch': pitch?.name}
              : {
                  'ownPitches': {'$channel': ?pitch?.name},
                },
        );
      case SetQuantize(:final channel):
        put(
          StateKeys.playback,
          channel == null
              ? {'quantize': command.toJson()['quantize']}
              : {
                  'ownQuantizes': {'$channel': ?command.toJson()['quantize']},
                },
        );
      case SetLoopMode(:final mode):
        put(StateKeys.rig, {'mode': mode.name});
      case SetTimingSource(:final channel):
        put(StateKeys.loopModes, {'source': channel});
      case SetRhythmTrack(:final channel, :final rhythm):
        put(StateKeys.loopModes, {
          'rhythm': [if (rhythm) channel],
        });
      case Play():
        put(StateKeys.transport, {'playing': true});
      case Stop():
        put(StateKeys.transport, {'playing': false});
      case HitPad():
        level = LiveLevels(tracks: level.tracks, inputs: const {32: 255});
      case AddKit(:final sound) || SetKitSound(:final sound):
        final InstrumentsInfo(:kits) =
            state[StateKeys.instruments]! as InstrumentsInfo;
        put(StateKeys.instruments, {
          'kits': [
            {...kits.single.toJson(), 'sound': sound},
          ],
        });
      case SetPedalOn(:final on) || SetEffectsOn(:final on):
        return _undoably(_knobs, {_slot: _pedal(on: on)});
      case SetKnob(:final setting):
        put(_knobs, {_slot: _pedal(setting: setting)});
      case AddPedal(:final look):
        return _undoably(_board, {
          'sound': {'name': look, 'changed': true},
        });
      case RemovePedal():
        return _undoably(_board, {'runs': const <Object>[]});
      case MovePedal(:final slot):
        return _undoably(_board, {
          'sound': {'name': slot, 'changed': true},
        });
      case SwapPedal(:final look):
        return _undoably(_board, {
          'sound': {'name': look, 'changed': true},
        });
      case CopyPedal(:final to):
        return _undoably(_board, {
          'sound': {'name': to, 'changed': true},
        });
      case ResetPedal():
        return _undoably(_knobs, {_slot: _pedal(setting: 0.5)});
      case SetPedalOnBeat(:final onBeat):
        return _undoably(_knobs, {_slot: _pedal(onBeat: onBeat)});
      case LoadSound(:final sound):
        return _undoably(_board, {
          'sound': {'id': ?sound, 'changed': false},
        });
      case SaveSound(:final name) || RenameSound(:final name):
        put(_board, {
          'sound': {'name': name, 'changed': false},
        });
      case DeleteSound():
        return _undoably(_board, {
          'sound': {'changed': false},
        });
      case UndoEdit(:final undo):
        final back = _back.remove(undo);
        if (back == null) return const .refused(.notFound);
        back();
      case OpenSession(:final session):
        load(songOf(session, tracks: 2));
      case UnknownCommand():
        return const .refused(.unsupported);
    }
    return const .ok();
  }

  // One input, one board and one pedal are enough to change.
  static final String _input = StateKeys.input(1);
  static final String _board = StateKeys.board('track:0');
  static final String _knobs = StateKeys.knobs('track:0');
  static const String _slot = '1f2e3d4c-1';

  Map<String, Object?> _pedal({bool? on, double? setting, bool? onBeat}) {
    final now = (state[_knobs]! as KnobsInfo).pedals[_slot]!;
    return PedalSettings(
      on: on ?? now.on,
      values: {
        ...now.values,
        if (setting != null) 0: KnobValue(setting, '$setting s'),
      },
      onBeat: onBeat ?? now.onBeat,
    ).toJson();
  }

  void _listen(int channel, Map<String, Object?> fields) {
    final ListenInfo(:tracks) = state[StateKeys.listen]! as ListenInfo;
    put(StateKeys.listen, {
      'tracks': [
        for (final (each, track) in tracks.indexed)
          {...track.toJson(), if (each == channel) ...fields},
      ],
    });
  }

  CommandAnswer _undoably(String key, Map<String, Object?> fields) {
    final before = state[key]!;
    put(key, fields);
    final undo = 'u${++_undoKeys}';
    _back[undo] = () {
      state[key] = before;
      _changes.add(null);
    };
    return .ok(undo: undo);
  }

  @override
  Future<ServedTake?> takeFiles(String takeId) async => takes[takeId];

  @override
  Future<PeaksReply> takePeaks(String takeId) async {
    if (!takes.containsKey(takeId)) return const PeaksRefused(.notFound);
    await onPeaks();
    return PeaksReady(Uint8List(kPeakCount)..[3] = 200);
  }

  @override
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  }) async => takes.containsKey(takeId) ? pedals : null;

  @override
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  }) async {
    pedalAsks.add(ask);
    return pedals.tracks.containsKey(track) ? board : null;
  }

  @override
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  }) async => takes.containsKey(takeId) ? remadeReply : null;

  @override
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  }) async {
    final RemadeReply(:frames, :total, :sampleRate) = remadeReply;
    final from = piece * kRemadePieceSeconds * sampleRate;
    final to = min(from + kRemadePieceSeconds * sampleRate, total);
    return to > frames || from >= to
        ? null
        : RemadePiece(
            path: remadeFile!.path,
            start: from * 8,
            bytes: (to - from) * 8,
          );
  }

  @override
  Stream<bool> get takeArmed => Stream.multi((listener) {
    listener.add(_isArmed);
    final changes = _armed.stream.listen(listener.add);
    listener.onCancel = changes.cancel;
  });
}
