import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/pretend_modes.dart';
import 'package:console_link_client/src/pretend_pedals.dart';
import 'package:console_link_client/src/pretend_playback.dart';
import 'package:console_link_client/src/pretend_recording.dart';
import 'package:console_link_client/src/pretend_rig.dart';
import 'package:console_link_client/src/pretend_sounds.dart';

/// The most pedals on one chain, and the most kits, that the pretend console
/// has room for.
const int _maxPedals = 10;
const int _maxKits = 4;

/// How many steps back it keeps.
const int _maxChanges = 40;

/// The input of the first kit.
const int _firstKitInput = 32;

const CommandAnswer _ok = .ok();
const CommandAnswer _notFound = .refused(.notFound);
const CommandAnswer _invalid = .refused(.invalid);

/// The console that `PretendConsoleLinkClient` plays: its state, and what each
/// command does to it. Nobody records on it, so nothing here is ever locked by
/// a recording. It knows nothing of links and starts no timers.
class PretendConsole {
  /// Creates a [PretendConsole] that plays its first session since [startedAt]
  /// and has [takes].
  new({required int startedAt, required this.takes}) : _movedAt = startedAt;

  /// Its takes.
  final TakesInfo takes;

  final List<PretendRig> _rigs = [for (final song in kPretendSongs) .of(song)];
  final List<_Kit> _kits = [_Kit(slot: 0, sound: _kitSounds.first.id)];

  /// The steps back. Each puts one change back, unless somebody changed the
  /// same thing since.
  final Map<String, bool Function()> _changes = {};
  int _lastChange = 0;
  int _lastPedal = 0;

  /// The sounds the player saved.
  List<PretendSound> _saved = [kPretendSaved];
  int _lastSound = 1;

  int _open = 0;
  int? _loading;
  int _revision = 1;
  ClickInfo _click = const ClickInfo(
    mode: ClickMode.rec,
    gain: 1,
    timing: RecordTiming.loopStart,
  );

  // Where the loops were at [_movedAt].
  bool _playing = true;
  double _position = 0;
  int _movedAt;

  final List<OutputMixInfo> _outputs = [
    for (final gain in const [0.856, 0.766])
      OutputMixInfo(gain: gain, pan: 0, muted: false, mono: false),
  ];
  final List<String> _outputNames = ['Main', 'Monitor'];
  BackingInfo _backing = const BackingInfo(gain: 0.7, pan: 0);
  final PretendRecording _recording = PretendRecording();
  final PretendPlayback _playback = PretendPlayback();
  final PretendModes _modes = PretendModes();
  double _clickPan = 0;
  FadeUnit _fadeUnit = .loops;

  // Each unit keeps its own times.
  final Map<FadeUnit, double> _fadeTimes = {
    for (final unit in FadeUnit.values) unit: unit.initial.toDouble(),
  };
  final Map<FadeUnit, Map<int, double>> _ownFadeTimes = {
    for (final unit in FadeUnit.values) unit: {},
  };

  /// What was put on footswitches, by their ids. One of a track without
  /// anything turns the track.
  Map<String, FootswitchTurn> _onSwitches = {};
  List<int> _backingOutputs = [0];
  List<int> _clickOutputs = [1];

  /// `LR.sessionRevision` of the real one: another one after each session.
  int get revision => _revision;

  /// Whether the loops run.
  bool get playing => _playing;

  /// Whether a session loads. [finishLoading] ends it.
  bool get loading => _loading != null;

  PretendRig get _rig => _rigs[_open];

  /// Forgets what `UndoEdit` could take back, which a new link does.
  void forgetChanges() => _changes.clear();

  /// The session that was asked for is there.
  void finishLoading() {
    final next = _loading;
    if (next == null) return;
    _loading = null;
    _open = next;
    _playing = false;
    _position = 0;
    _revision++;
    _changes.clear();
  }

  /// Does [command] at the time [now].
  CommandAnswer run(Command command, {required int now}) {
    if (loading) return const .refused(.sessionBusy);
    return switch (command) {
      SetTrackLevel(:final channel, :final gain) => _onTrack(
        channel,
        (track) => track.gain = gain,
        valid: gain >= 0 && gain <= 2,
      ),
      SetTrackPan(:final channel, :final pan) => _onTrack(
        channel,
        (track) => track.pan = pan,
        valid: pan.abs() <= 1,
      ),
      SetTrackMute(:final channel, :final muted) => _onTrack(
        channel,
        (track) => track
          ..muted = muted
          ..parked = false,
      ),
      SetInputLevel(:final input, :final gain) => _onInput(
        input,
        (values) => values.gain = gain,
        valid: gain >= 0 && gain <= 1,
      ),
      SetInputPan(:final input, :final pan) => _onInput(
        input,
        (values) => values.pan = pan,
        valid: pan.abs() <= 1,
      ),
      SetInputMute(:final input, :final muted) => _onInput(
        input,
        (values) => values.muted = muted,
      ),
      SetInputHeard() => _hear(command),
      SetMonitorThrough(:final channel, :final mode) => _onTrack(
        channel,
        (track) => track.through = mode,
      ),
      SetTrackSolo(:final channel, :final solo) => _onTrack(
        channel,
        (track) => track.solo = solo,
      ),
      SetInputRecords(:final input) when _inputOf(input) == null => _notFound,
      SetInputRecords(:final input, :final channel, :final on) => _onTrack(
        channel,
        (track) {
          track.inputs.remove(input);
          if (on) track.inputs.add(input);
        },
      ),
      SetPlaysIn() => _playIn(command),
      SetOutputLevel(:final output, :final gain) => _setOutput(
        output,
        gain: gain,
      ),
      SetOutputPan(:final output, :final pan) => _setOutput(output, pan: pan),
      SetOutputMute(:final output, :final muted) => _setOutput(
        output,
        muted: muted,
      ),
      SetOutputMono(:final output, :final mono) => _setOutput(
        output,
        mono: mono,
      ),
      SetBackingLevel(:final gain) => _change(
        () => _backing = BackingInfo(gain: gain, pan: _backing.pan),
        valid: gain >= 0 && gain <= 2,
      ),
      SetBackingPan(:final pan) => _change(
        () => _backing = BackingInfo(gain: _backing.gain, pan: pan),
        valid: pan.abs() <= 1,
      ),
      SetClickPan(:final pan) => _change(
        () => _clickPan = pan,
        valid: pan.abs() <= 1,
      ),
      RenameSpot(:final spot, :final name) => _rename(spot, name.trim()),
      SetTrails(:final spot, :final on) => _setTrails(spot, on: on),
      SetFadeTime(:final channel, :final time) => _setFadeTime(channel, time),
      SetFadeUnit(:final unit) => _change(() => _fadeUnit = unit),
      SetTrackReversed(:final channel, :final reversed) => _onTrack(
        channel,
        (track) => track.reversed = reversed,
        valid: _rig.tracks.elementAtOrNull(channel)?.recorded ?? false,
      ),
      SetFootswitch() => _setFootswitch(command),
      SetTempo(bpm: 0) when _rig.hasLoops => const .refused(.locked),
      SetTempo(:final bpm) => _change(() {
        // The loops go on from where they are, at another speed.
        _moveTo(positionAt(now), now);
        _rig.bpm = bpm;
      }, valid: bpm >= 30 && bpm <= 300),
      SetSignature() when _rig.hasLoops => const .refused(.locked),
      SetSignature(:final numerator, :final denominator) => _change(
        () => _rig.signature = (numerator, denominator),
        valid:
            (denominator == 4 && numerator >= 2 && numerator <= 7) ||
            (denominator == 8 && numerator >= 5 && numerator <= 15),
      ),
      // Its tempo is none that a loop gave.
      ScaleLoopBars() => const .refused(.notReady),
      SetClickMode(:final mode) => _setClick(mode: mode),
      SetClickLevel(:final gain) => _setClick(gain: gain),
      SetRecordTiming(:final timing) => _setClick(timing: timing),
      SetTrackTiming(:final channel) ||
      SetLoopLength(:final channel?) ||
      SetLayerFade(:final channel?) ||
      SetPlaysOnce(:final channel?) ||
      SetFollowsTempo(:final channel?) ||
      SetPitchMode(:final channel?) ||
      SetQuantize(
        :final channel?,
      ) when channel < 0 || channel >= _rig.tracks.length => _notFound,
      SetTrackTiming(:final channel, :final timing) => _change(
        () => _recording.setTiming(channel, timing),
      ),
      SetTakeStart(:final countIn, :final onSound) =>
        _recording.setStart(countIn: countIn, onSound: onSound)
            ? _ok
            : _invalid,
      SetSecondPress(:final overdubs) => _change(
        () => _recording.overdubs = overdubs,
      ),
      // Multi has one length for all.
      SetLoopLength(channel: _?) when _modes.mode == .multi => const .refused(
        .locked,
      ),
      SetLoopLength(:final channel, :final bars) =>
        _recording.setBars(channel, bars) ? _ok : _invalid,
      SetLayerFade(:final channel, :final percent) =>
        _recording.setFade(channel, percent) ? _ok : _invalid,
      SetTrackStart(:final start) => _change(() => _playback.start = start),
      SetTrackStop(:final stop) => _change(() => _playback.stop = stop),
      SetStopInTracks(:final stop) => _change(
        () => _playback.stopInTracks = stop,
      ),
      SetPlaysOnce(:final channel, :final once) =>
        _playback.setOnce(channel, once: once) ? _ok : _invalid,
      SetFollowsTempo(:final channel, :final follows) =>
        _playback.setFollows(channel, follows: follows) ? _ok : _invalid,
      SetPitchMode(:final channel, :final pitch) =>
        _playback.setPitch(channel, pitch) ? _ok : _invalid,
      SetQuantize(:final channel, :final quantize) =>
        _playback.setQuantize(channel, quantize) ? _ok : _invalid,
      SetLoopMode() => _setMode(command, now),
      SetTimingSource() => _setSource(command, now),
      SetRhythmTrack(:final channel, :final rhythm) => _onTrack(
        channel,
        (_) =>
            rhythm ? _modes.rhythm.add(channel) : _modes.rhythm.remove(channel),
      ),
      Play() => _play(now),
      Stop() => _stop(now),
      HitPad() => _hit(command, now),
      AddKit(:final sound) => _addKit(sound),
      SetKitSound(:final kit, :final sound) => _setKitSound(kit, sound),
      SetPedalOn(:final chain, :final slot, :final on) => _onPedal(
        chain,
        slot,
        (pedals, at) => pedals[at] = pedals[at].copyWith(on: on),
      ),
      RemovePedal(:final chain, :final slot) => _onPedal(
        chain,
        slot,
        (pedals, at) => pedals.removeAt(at),
      ),
      MovePedal() => _movePedal(command),
      SwapPedal(:final chain, :final slot, :final look) =>
        pretendKindOf(look) == null
            ? _notFound
            : _onPedal(
                chain,
                slot,
                // Under the same slot, which its footswitch goes by.
                (pedals, at) => pedals[at] = .fresh(slot, pretendKindOf(look)!),
              ),
      CopyPedal() => _copyPedal(command),
      ResetPedal(:final chain, :final slot) => _onPedal(
        chain,
        slot,
        (pedals, at) => pedals[at] = pedals[at].reset(),
      ),
      SetPedalOnBeat() => _setOnBeat(command),
      SetKnob() => _turn(command),
      AddPedal() => _addPedal(command),
      LoadSound() => _loadSound(command),
      SaveSound() => _saveSound(command),
      RenameSound() => _renameSound(command),
      DeleteSound(:final sound) => _deleteSound(sound),
      SetEffectsOn(:final spot, :final on) => _setPedals(spot, {
        for (final chain in _chainsOf(spot))
          chain: [
            for (final pedal in _rig.pedalsOf(chain)) pedal.copyWith(on: on),
          ],
      }),
      UndoEdit(:final undo) => _undo(undo),
      OpenSession() => _openSession(command),
      UnknownCommand() => const .refused(.unsupported),
    };
  }

  // Values.

  static CommandAnswer _change(void Function() change, {bool valid = true}) {
    if (!valid) return _invalid;
    change();
    return _ok;
  }

  CommandAnswer _onTrack(
    int channel,
    void Function(PretendTrackValues track) change, {
    bool valid = true,
  }) => channel < 0 || channel >= _rig.tracks.length
      ? _notFound
      : _change(() => change(_rig.tracks[channel]), valid: valid);

  PretendInputValues? _inputOf(int id) =>
      _rig.inputs[id] ??
      _kits.where((kit) => kit.input == id).firstOrNull?.values;

  CommandAnswer _onInput(
    int id,
    void Function(PretendInputValues input) change, {
    bool valid = true,
  }) => switch (_inputOf(id)) {
    null => _notFound,
    final input => _change(() => change(input), valid: valid),
  };

  CommandAnswer _setClick({
    ClickMode? mode,
    double? gain,
    RecordTiming? timing,
  }) => _change(
    () => _click = ClickInfo(
      mode: mode ?? _click.mode,
      gain: gain ?? _click.gain,
      timing: timing ?? _click.timing,
    ),
    valid: gain == null || (gain >= 0 && gain <= 2),
  );

  // Names, trails and fades.

  CommandAnswer _rename(String spot, String name) {
    final place = BoardPlace.tryParse(spot);
    final index = place?.index ?? 0;
    final input = place?.stage == .input ? _inputOf(index) : null;
    final tracks = place?.stage == .track
        ? _rig.tracks
        : const <PretendTrackValues>[];
    final outputs = place?.stage == .output ? _outputNames : const <String>[];
    final named = input != null
        ? (() => input.name, (String to) => input.name = to)
        : index < tracks.length
        ? (() => tracks[index].name, (String to) => tracks[index].name = to)
        : index < outputs.length
        ? (() => outputs[index], (String to) => outputs[index] = to)
        : null;
    if (named == null) return _notFound;
    // Without a name, a jack is called by its number.
    final isJack = outputs.isNotEmpty || _rig.inputs.containsValue(input);
    if (name.isEmpty && !isJack) return _invalid;
    final (read, write) = named;
    final before = read();
    if (before == name) return _ok;
    write(name);
    return _keep(() {
      if (read() != name) return false;
      write(before);
      return true;
    });
  }

  CommandAnswer _setTrails(String spot, {required bool on}) {
    final rig = _rig;
    if (!_trailSpots.contains(spot)) return _notFound;
    if (_looksOf(spot).isEmpty) return _ok;
    void set({required bool on}) =>
        on ? rig.cut.remove(spot) : rig.cut.add(spot);
    if (on != rig.cut.contains(spot)) return _ok;
    set(on: on);
    return _keep(() {
      if (on == rig.cut.contains(spot)) return false;
      set(on: !on);
      return true;
    });
  }

  /// What a Stop can cut the echoes of.
  List<String> get _trailSpots => [
    for (final id in _rig.inputs.keys) BoardPlace.input(id).text,
    for (final kit in _kits) BoardPlace.input(kit.input).text,
    for (final (channel, _) in _rig.tracks.indexed)
      BoardPlace.track(channel).text,
  ];

  /// Whether the echoes of each input and track with pedals ring out.
  Map<String, Trails> get _trails => {
    for (final spot in _trailSpots)
      if (_looksOf(spot).isNotEmpty)
        spot: _rig.cut.contains(spot) ? Trails.off : Trails.on,
  };

  CommandAnswer _setFadeTime(int? channel, double? time) {
    if (channel != null && (channel < 0 || channel >= _rig.tracks.length)) {
      return _notFound;
    }
    return _change(() {
      final own = _ownFadeTimes[_fadeUnit]!;
      if (channel == null) {
        _fadeTimes[_fadeUnit] = time!;
      } else if (time == null) {
        own.remove(channel);
      } else {
        own[channel] = time;
      }
    }, valid: time == null ? channel != null : _fadeUnit.has(time));
  }

  // Footswitches.

  static const _trackSwitches = 8;

  FootswitchesInfo _footswitches(String language) => FootswitchesInfo([
    for (var index = 0; index <= _trackSwitches; index++)
      FootswitchInfo(
        id: 'console:$index',
        name: index < _trackSwitches
            ? '${index + 1}'
            : language == 'es'
            ? 'Borrar'
            : 'Clear',
        plugged: true,
        turns: [
          ?_onSwitches['console:$index'] ??
              (index < _trackSwitches
                  ? FootswitchTurn(chain: BoardPlace.track(index).text)
                  : null),
        ],
      ),
  ]);

  CommandAnswer _setFootswitch(SetFootswitch command) {
    final SetFootswitch(:chain, :slot, :to) = command;
    final place = BoardPlace.tryParse(chain);
    final isThere = slot != null
        ? _find(chain, slot).$2 >= 0
        : place?.stage != .loop &&
              place?.stage != .allTracks &&
              _hasChain(chain);
    final ids = {for (final each in _footswitches('en').switches) each.id};
    if (!isThere || (to != null && !ids.contains(to))) return _notFound;
    if (to == null && slot == null && place!.stage == .track) return _invalid;
    final turn = FootswitchTurn(chain: chain, slot: slot);
    final before = _onSwitches;
    final isOwn =
        slot == null &&
        to == 'console:${place!.index}' &&
        place.stage == .track;
    _onSwitches = {
      for (final MapEntry(key: id, value: each) in before.entries)
        if (each != turn && id != to) id: each,
      if (to != null && !isOwn) to: turn,
    };
    final left = _onSwitches;
    return _keep(() {
      if (!identical(_onSwitches, left)) return false;
      _onSwitches = before;
      return true;
    });
  }

  // Outputs.

  CommandAnswer _setOutput(
    int output, {
    double? gain,
    double? pan,
    bool? muted,
    bool? mono,
  }) {
    if (output < 0 || output >= _outputs.length) return _notFound;
    final before = _outputs[output];
    return _change(
      () => _outputs[output] = OutputMixInfo(
        gain: gain ?? before.gain,
        pan: pan ?? before.pan,
        muted: muted ?? before.muted,
        mono: mono ?? before.mono,
      ),
      valid: (gain == null || gain >= 0 && gain <= 1) && (pan ?? 0).abs() <= 1,
    );
  }

  CommandAnswer _playIn(SetPlaysIn command) {
    final SetPlaysIn(:source, :output, :on) = command;
    final place = PlaySource.tryParse(source);
    final before = _plays[source];
    if (place == null || before == null || output < 0 || output > 1) {
      return _notFound;
    }
    if (before.contains(output) == on) return _ok;
    final after = [
      for (var each = 0; each <= 1; each++)
        if (each == output ? on : before.contains(each)) each,
    ];
    final input = place.kind == PlaySourceKind.input
        ? _inputOf(place.index!)
        : null;
    final heard = input?.heard;
    _setOutputs(place, after);
    // An input that is off is heard from then on.
    if (heard == InputHeard.off) input!.heard = .on;
    return _keep(() {
      if (!identical(_plays[source], after)) return false;
      _setOutputs(place, before);
      if (heard != null) input!.heard = heard;
      return true;
    });
  }

  CommandAnswer _hear(SetInputHeard command) {
    final SetInputHeard(input: id, :heard) = command;
    final input = _inputOf(id);
    if (input == null) return _notFound;
    final before = input.heard;
    if (before == heard) return _ok;
    input.heard = heard;
    return _keep(() {
      if (input.heard != heard) return false;
      input.heard = before;
      return true;
    });
  }

  /// Where each source plays, by its `PlaySource.text`.
  Map<String, List<int>> get _plays => {
    for (final MapEntry(key: id, value: input) in _rig.inputs.entries)
      PlaySource.input(id).text: _outputsOf(input),
    for (final kit in _kits)
      PlaySource.input(kit.input).text: _outputsOf(kit.values),
    for (final (channel, track) in _rig.tracks.indexed)
      PlaySource.track(channel).text: track.outputs,
    const PlaySource.backing().text: _backingOutputs,
    const PlaySource.click().text: _clickOutputs,
  };

  static List<int> _outputsOf(PretendInputValues input) =>
      input.heard == InputHeard.off ? const [] : input.outputs;

  void _setOutputs(PlaySource source, List<int> outputs) => switch (source) {
    PlaySource(kind: .input, :final index!) =>
      _inputOf(index)!.outputs = outputs,
    PlaySource(kind: .track, :final index!) =>
      _rig.tracks[index].outputs = outputs,
    PlaySource(kind: .backing) => _backingOutputs = outputs,
    PlaySource() => _clickOutputs = outputs,
  };

  RoutingInfo _routing(Map<String, List<int>> plays, String language) =>
      RoutingInfo(
        outputs: [
          for (final (id, name) in _outputNames.indexed)
            if ('${pretendText('Outputs', language)} '
                    '${2 * id + 1}–${2 * id + 2}'
                case final jacks)
              OutputInfo(
                id: id,
                name: name.isEmpty ? jacks : name,
                jacks: jacks,
              ),
        ],
        plays: plays,
      );

  // Playing.

  int get _lapMicros {
    final (numerator, denominator) = _rig.signature;
    final beats = kPretendBars * numerator * 4 / denominator;
    return (beats * Duration.microsecondsPerMinute / _rig.bpm).round();
  }

  /// Where the loops are at [now], 0 to 1.
  double positionAt(int now) => _anchor.positionAt(now);

  LoopAnchor get _anchor => LoopAnchor(
    at: _movedAt,
    position: _position,
    lapMicros: _lapMicros,
    running: _playing,
  );

  void _moveTo(double position, int now) {
    _position = position;
    _movedAt = now;
  }

  CommandAnswer _play(int now) {
    if (_playing || !_rig.hasLoops) return const .refused(.notReady);
    _playing = true;
    _moveTo(0, now);
    for (final track in _rig.tracks.where((track) => track.parked)) {
      track
        ..muted = false
        ..parked = false;
    }
    return _ok;
  }

  /// Like the console's: it mutes what is heard, and Play knows by that which
  /// tracks the player muted.
  CommandAnswer _stop(int now) {
    if (!_playing) return _ok;
    _playing = false;
    _moveTo(0, now);
    for (final track in _rig.tracks.where((t) => t.recorded && !t.muted)) {
      track
        ..muted = true
        ..parked = true;
    }
    return _ok;
  }

  CommandAnswer _setMode(SetLoopMode command, int now) {
    if (command.mode == _modes.mode) return _ok;
    if (_playing && !command.agreed.stops) {
      return const .refused(.wouldInterrupt);
    }
    _stop(now);
    return _change(() => _modes.mode = command.mode);
  }

  CommandAnswer _setSource(SetTimingSource command, int now) {
    final SetTimingSource(:channel, :stops) = command;
    if (!_modes.hasSource || !_recorded.contains(channel)) return _notFound;
    if (_playing && !stops) return const .refused(.wouldInterrupt);
    _stop(now);
    return _change(() => _modes.source = channel);
  }

  Set<int> get _recorded => {
    for (final (channel, track) in _rig.tracks.indexed)
      if (track.recorded) channel,
  };

  CommandAnswer _openSession(OpenSession command) {
    final next = kPretendSongs.indexWhere((song) => song.id == command.session);
    if (next < 0) return _notFound;
    if (next == _open) return _ok;
    if (_playing && !command.interrupt) return const .refused(.wouldInterrupt);
    _loading = next;
    return _ok;
  }

  // Kits.

  CommandAnswer _hit(HitPad command, int now) {
    final kit = _kits.where((kit) => kit.id == command.kit).firstOrNull;
    if (kit == null) return _notFound;
    if (command.velocity < 1 || command.velocity > 127) return _invalid;
    if (_pads.any((pad) => pad.note == command.note)) {
      kit
        ..hitAt = now
        ..hitLevel = command.velocity / 127;
    }
    return _ok;
  }

  static bool _isKitSound(String id) =>
      _kitSounds.any((sound) => sound.id == id);

  CommandAnswer _addKit(String sound) {
    if (!_isKitSound(sound)) return _notFound;
    if (_kits.length == _maxKits) return const .refused(.noRoom);
    _kits.add(_Kit(slot: _kits.length, sound: sound));
    return _ok;
  }

  CommandAnswer _setKitSound(String id, String sound) {
    final kit = _kits.where((kit) => kit.id == id).firstOrNull;
    if (kit == null || !_isKitSound(sound)) return _notFound;
    kit.sound = sound;
    return _ok;
  }

  // Pedals.

  /// The chains of [spot], or none when the console does not have it.
  List<String> _chainsOf(String spot) => switch (BoardPlace.tryParse(spot)) {
    BoardPlace(stage: .track, :final index)
        when index >= 0 && index < _rig.tracks.length =>
      [
        // A track that records no input still has its own cable.
        for (final (lane, _) in _rig.tracks[index].inputs.indexed)
          BoardPlace.loop(index, lane).text,
        spot,
      ],
    BoardPlace(stage: .input, :final index) when _inputOf(index) != null => [
      spot,
    ],
    BoardPlace(stage: .allTracks) => [spot],
    BoardPlace(stage: .output, :final index) when index < _outputs.length => [
      spot,
    ],
    _ => const [],
  };

  /// The spot that shows [chain].
  static String _spotOf(String chain) => switch (BoardPlace.tryParse(chain)) {
    BoardPlace(stage: .loop, :final index) => BoardPlace.track(index).text,
    _ => chain,
  };

  bool _hasChain(String chain) => _chainsOf(_spotOf(chain)).contains(chain);

  /// Puts [pedals] on the chains of [spot] they are for, as one step that
  /// `UndoEdit` can take back. With [loaded] they are what a sound has.
  CommandAnswer _setPedals(
    String spot,
    Map<String, List<PretendPedal>> pedals, {
    ({PretendSound? sound})? loaded,
  }) {
    if (pedals.isEmpty) return _notFound;
    final before = {
      for (final chain in pedals.keys) chain: _rig.pedalsOf(chain),
    };
    final sound = _rig.sounds[spot];
    _rig.chains.addAll(pedals);
    if (loaded != null) _rig.sounds[spot] = loaded.sound;
    return _keep(() {
      if (pedals.entries.any(
        (entry) => !_same(_rig.pedalsOf(entry.key), entry.value),
      )) {
        return false;
      }
      _rig.chains.addAll(before);
      _rig.sounds[spot] = sound;
      return true;
    });
  }

  /// Keeps the step [back], and answers with its key.
  CommandAnswer _keep(bool Function() back) {
    final key = 'change-${++_lastChange}';
    _changes[key] = back;
    if (_changes.length > _maxChanges) _changes.remove(_changes.keys.first);
    return .ok(undo: key);
  }

  CommandAnswer _onPedal(
    String chain,
    String slot,
    void Function(List<PretendPedal> pedals, int at) change,
  ) {
    final (pedals, at) = _find(chain, slot);
    if (at < 0) return _notFound;
    change(pedals, at);
    return _setPedals(_spotOf(chain), {chain: pedals});
  }

  /// A copy of the pedals on [chain], and where [slot] is in it, or -1.
  (List<PretendPedal>, int) _find(String chain, String slot) {
    final pedals = [if (_hasChain(chain)) ..._rig.pedalsOf(chain)];
    return (pedals, pedals.indexWhere((pedal) => pedal.slot == slot));
  }

  CommandAnswer _undo(String key) =>
      _changes.remove(key)?.call() ?? false ? _ok : _notFound;

  static bool _same(List<PretendPedal> a, List<PretendPedal> b) =>
      a.length == b.length && a.indexed.every((at) => at.$2 == b[at.$1]);

  /// The app knows the old setting, so there is no key to take this back.
  CommandAnswer _turn(SetKnob command) {
    final (pedals, at) = _find(command.chain, command.slot);
    if (at < 0) return _notFound;
    final pedal = pedals[at];
    final control = pedal.controls
        .where((control) => control.index == command.index)
        .firstOrNull;
    if (control == null) return _notFound;
    return _change(() {
      pedals[at] = pedal.copyWith(
        settings: {
          ...pedal.settings,
          control.index: control.settle(command.setting),
        },
      );
      _rig.chains[command.chain] = pedals;
    }, valid: command.setting >= 0 && command.setting <= 1);
  }

  PretendPedal _newPedal(String kind) => .fresh('pedal-${++_lastPedal}', kind);

  CommandAnswer _addPedal(AddPedal command) {
    final AddPedal(:chain, :index, :look) = command;
    final kind = pretendKindOf(look);
    if (kind == null || !_hasChain(chain)) return _notFound;
    final pedals = [..._rig.pedalsOf(chain)];
    if (index < 0 || index > pedals.length) return _invalid;
    if (pedals.length == _maxPedals) return const .refused(.noRoom);
    return _setPedals(_spotOf(chain), {
      chain: pedals..insert(index, _newPedal(kind)),
    });
  }

  CommandAnswer _movePedal(MovePedal command) {
    final MovePedal(:chain, :slot, :to, :index) = command;
    final (left, at) = _find(chain, slot);
    if (at < 0 || !_chainsOf(_spotOf(chain)).contains(to)) return _notFound;
    final pedal = left.removeAt(at);
    final joined = to == chain ? left : [..._rig.pedalsOf(to)];
    if (index < 0 || index > joined.length) return _invalid;
    if (joined.length == _maxPedals) return const .refused(.noRoom);
    joined.insert(index, pedal);
    return _setPedals(_spotOf(chain), {chain: left, to: joined});
  }

  CommandAnswer _copyPedal(CopyPedal command) {
    final CopyPedal(:chain, :slot, :to) = command;
    final (pedals, at) = _find(chain, slot);
    if (at < 0 || !_hasChain(to)) return _notFound;
    final target = _rig.pedalsOf(to);
    if (target.length == _maxPedals) return const .refused(.noRoom);
    return _setPedals(_spotOf(to), {
      to: [...target, pedals[at].copyWith(slot: 'pedal-${++_lastPedal}')],
    });
  }

  CommandAnswer _setOnBeat(SetPedalOnBeat command) {
    final SetPedalOnBeat(:chain, :slot, :onBeat) = command;
    final (pedals, at) = _find(chain, slot);
    if (at >= 0 && pedals[at].onBeat == null) return _invalid;
    return _onPedal(
      chain,
      slot,
      (pedals, at) => pedals[at] = pedals[at].copyWith(onBeat: onBeat),
    );
  }

  CommandAnswer _loadSound(LoadSound command) {
    final LoadSound(:spot, sound: id) = command;
    final choice = _soundOf(id);
    if (id != null && choice == null) return _notFound;
    final pedals = [
      for (final pedal in choice?.pedals ?? const <PretendPedal>[])
        pedal.copyWith(slot: 'pedal-${++_lastPedal}'),
    ];
    return _setPedals(
      spot,
      {
        // All of it goes on the spot's own chain.
        for (final chain in _chainsOf(spot))
          chain: chain == spot ? pedals : const [],
      },
      loaded: (
        sound: choice == null
            ? null
            : PretendSound(id: choice.id, name: choice.name, pedals: pedals),
      ),
    );
  }

  /// The sound [id], a ready one or one that the player saved.
  PretendSound? _soundOf(String? id) => [
    ..._saved,
    for (final sound in kPretendShelf)
      if (sound.id == id)
        PretendSound(
          id: sound.id,
          name: sound.name,
          pedals: [for (final kind in sound.kinds) .fresh('', kind)],
        ),
  ].where((sound) => sound.id == id).firstOrNull;

  /// The saved sound called [name], or null.
  PretendSound? _savedAs(String name) => _saved
      .where((sound) => sound.name.toLowerCase() == name.toLowerCase())
      .firstOrNull;

  CommandAnswer _saveSound(SaveSound command) {
    final SaveSound(:spot, :replacing) = command;
    final name = command.name.trim();
    final chains = _chainsOf(spot);
    if (chains.isEmpty) return _notFound;
    final pedals = [for (final chain in chains) ..._rig.pedalsOf(chain)];
    if (pedals.isEmpty || name.isEmpty) return _invalid;
    final same = _savedAs(name);
    if (same != null && same.id != replacing) return _invalid;
    final sound = PretendSound(
      id: same?.id ?? 'mine-${++_lastSound}',
      name: same?.name ?? name,
      pedals: pedals,
    );
    _saved = [
      for (final each in _saved)
        if (each == same) sound else each,
      if (same == null) sound,
    ];
    _rig.sounds[spot] = sound;
    return _ok;
  }

  CommandAnswer _renameSound(RenameSound command) {
    final RenameSound(:spot, sound: id, :replacing) = command;
    final name = command.name.trim();
    final old = _saved.where((sound) => sound.id == id).firstOrNull;
    if (old == null || _chainsOf(spot).isEmpty) return _notFound;
    final same = _savedAs(name);
    if (name.isEmpty || (same != null && same != old && same.id != replacing)) {
      return _invalid;
    }
    _saved = [
      for (final each in _saved)
        if (each == old)
          PretendSound(id: id, name: name, pedals: old.pedals)
        else if (each != same)
          each,
    ];
    if (_rig.sounds[spot] case final here? when here.id == id) {
      _rig.sounds[spot] = PretendSound(id: id, name: name, pedals: here.pedals);
    }
    return _ok;
  }

  CommandAnswer _deleteSound(String id) {
    final at = _saved.indexWhere((sound) => sound.id == id);
    if (at < 0) return _notFound;
    final sound = _saved[at];
    _saved = [..._saved]..removeAt(at);
    return _keep(() {
      if (_savedAs(sound.name) != null) return false;
      _saved = [..._saved]..insert(math.min(at, _saved.length), sound);
      return true;
    });
  }

  // What the app is told.

  /// The whole state, with the pedals of [board] when there is one, and with
  /// the shelf, in [language].
  Map<String, StateValue> state({
    required String language,
    required bool shelf,
    String? board,
  }) {
    final (numerator, denominator) = _rig.signature;
    final hasLoops = _rig.hasLoops;
    return {
      StateKeys.rig: RigInfo(
        running: true,
        starting: false,
        mode: _modes.mode,
        takeArmed: false,
        busy: loading,
        trackCount: _rig.tracks.length,
      ),
      StateKeys.transport: TransportInfo(
        playing: _playing,
        canPlay: !_playing && hasLoops && !loading,
        canStop: _playing,
        bpm: _rig.bpm,
        numerator: numerator,
        denominator: denominator,
        loopBars: hasLoops ? kPretendBars : 0,
        countingIn: false,
        tempoLocked: false,
        externalClock: false,
        signatureLocked: hasLoops,
      ),
      StateKeys.click: _click,
      StateKeys.routing: _routing(_plays, language),
      for (final (id, output) in _outputs.indexed) StateKeys.output(id): output,
      StateKeys.listen: ListenInfo([
        for (final track in _rig.tracks)
          TrackListen(solo: track.solo, through: track.through),
      ]),
      StateKeys.sharedBoards: SharedBoardsInfo({
        for (final spot in [
          const BoardPlace.allTracks().text,
          for (final (id, _) in _outputs.indexed) BoardPlace.output(id).text,
        ])
          spot: _looksOf(spot),
      }),
      StateKeys.backing: _backing,
      StateKeys.clickPan: ClickPanInfo(pan: _clickPan),
      StateKeys.fade: FadeInfo(
        unit: _fadeUnit,
        time: _fadeTimes[_fadeUnit]!,
        own: {...?_ownFadeTimes[_fadeUnit]},
      ),
      StateKeys.directions: DirectionsInfo([
        for (final track in _rig.tracks)
          TrackDirection(reversed: track.reversed, canTurn: track.recorded),
      ]),
      StateKeys.trails: TrailsInfo(_trails),
      StateKeys.recording: _recording.infoWith(_click.mode),
      StateKeys.playback: _playback.infoWith(_modes.missingBeat),
      StateKeys.loopModes: _modes.infoOf(
        _recorded,
        length: LoopLength(
          seconds: kPretendBars * numerator * 60 / _rig.bpm,
          bars: kPretendBars,
        ),
        playing: _playing,
      ),
      StateKeys.footswitches: _footswitches(language),
      for (final (channel, track) in _rig.tracks.indexed)
        StateKeys.track(channel): TrackInfo(
          name: track.name,
          state: !track.recorded
              ? TrackState.empty
              : _playing
              ? TrackState.playing
              : TrackState.stopped,
          gain: track.gain,
          pan: track.pan,
          muted: track.muted,
          parked: track.parked,
          inputs: [...track.inputs],
          locked: false,
          looks: _looksOf(BoardPlace.track(channel).text),
        ),
      for (final MapEntry(key: id, value: input) in _rig.inputs.entries)
        StateKeys.input(id): _inputInfo(id, input, language),
      for (final kit in _kits)
        StateKeys.input(kit.input): _inputInfo(kit.input, kit.values, language),
      StateKeys.instruments: InstrumentsInfo(
        kits: [
          for (final kit in _kits)
            KitInfo(
              id: kit.id,
              input: kit.input,
              name: kit.values.name,
              sound: kit.sound,
              pads: _pads,
            ),
        ],
        sounds: _kitSounds,
        canAdd: _kits.length < _maxKits,
      ),
      StateKeys.sessions: SessionsInfo(
        current: kPretendSongs[_open].id,
        currentName: kPretendSongs[_open].name,
        status: loading ? .working : .idle,
        items: [
          for (final (index, song) in kPretendSongs.indexed)
            SessionItem(
              id: song.id,
              name: song.name,
              tracks: _rigs[index].tracks.where((t) => t.recorded).length,
              bpm: _rigs[index].bpm,
              numerator: _rigs[index].signature.$1,
              denominator: _rigs[index].signature.$2,
            ),
        ],
      ),
      StateKeys.takes: takes,
      if (shelf) StateKeys.shelf: _shelf(language),
      if (board != null && _chainsOf(board).isNotEmpty) ...{
        StateKeys.board(board): _board(board, language),
        StateKeys.knobs(board): KnobsInfo({
          for (final chain in _chainsOf(board))
            for (final pedal in _rig.pedalsOf(chain))
              pedal.slot: pedal.knobs(language),
        }),
      },
    };
  }

  List<LookInfo> _looksOf(String spot) => [
    for (final chain in _chainsOf(spot))
      for (final pedal in _rig.pedalsOf(chain)) pedal.look,
  ];

  InputInfo _inputInfo(int id, PretendInputValues input, String language) =>
      InputInfo(
        name: input.name.isEmpty
            ? '${pretendText('Input', language)} ${id + 1}'
            : input.name,
        source: _sourceOf(input),
        pair: false,
        gain: input.gain,
        pan: input.pan,
        muted: input.muted,
        heard: input.heard,
        looks: _looksOf(BoardPlace.input(id).text),
      );

  /// What is plugged in, which the name says as it does on the console.
  static InputSource _sourceOf(PretendInputValues input) {
    if (input.source == .instrument) return .instrument;
    final name = input.name.toLowerCase();
    for (final (word, source) in const <(String, InputSource)>[
      ('drum', .drum),
      ('bater', .drum),
      ('guitar', .guitar),
      ('key', .keys),
      ('teclado', .keys),
      ('mic', .mic),
      ('voz', .mic),
    ]) {
      if (name.contains(word)) return source;
    }
    return .unknown;
  }

  BoardInfo _board(String spot, String language) {
    final chains = _chainsOf(spot);
    final place = BoardPlace.tryParse(spot)!;
    final inputs = switch (place.stage) {
      .track => _rig.tracks[place.index].inputs,
      .input => [place.index],
      .loop || .allTracks || .output => const <int>[],
    };
    BoardRun run(int? input, List<String> chains) => BoardRun(
      input: input,
      chains: chains,
      pedals: [
        for (final chain in chains)
          for (final pedal in _rig.pedalsOf(chain)) pedal.info(chain, language),
      ],
    );

    final sound = _rig.sounds[spot];
    return BoardInfo(
      sound: BoardSound(
        id: _soundOf(sound?.id)?.id,
        name: sound?.name,
        changed:
            sound != null &&
            _soundOf(sound.id) != null &&
            !_same(sound.pedals, [
              for (final chain in chains) ..._rig.pedalsOf(chain),
            ]),
      ),
      runs: [
        if (inputs.length < 2)
          run(inputs.firstOrNull, chains)
        else ...[
          for (final (lane, input) in inputs.indexed)
            run(input, [chains[lane]]),
          run(null, [chains.last]),
        ],
      ],
    );
  }

  ShelfInfo _shelf(String language) => ShelfInfo(
    groups: [
      for (final MapEntry(key: name, value: kinds) in kPretendGroups.entries)
        PedalGroup(
          name: pretendText(name, language),
          pedals: [
            for (final kind in kinds)
              if (kPretendPedals[kind]!.look case final look)
                PedalChoice(look: look, name: pretendText(look, language)),
          ],
        ),
    ],
    families: [
      for (final family in kPretendSounds.keys)
        SoundFamily(
          name: pretendText(family, language),
          sounds: [
            for (final sound in kPretendShelf)
              if (sound.family == family) _info(_soundOf(sound.id)!),
          ],
        ),
    ],
    saved: [..._saved.map(_info)],
  );

  static SoundInfo _info(PretendSound sound) => SoundInfo(
    id: sound.id,
    name: sound.name,
    looks: [for (final pedal in sound.pedals) pedal.look],
  );

  /// Where the loops are.
  Anchors anchors(int now) {
    final anchor = LoopAnchor(
      at: now,
      position: positionAt(now),
      lapMicros: _lapMicros,
      running: _playing,
    );
    return Anchors(
      at: now,
      loop: _rig.hasLoops ? anchor : null,
      tracks: {
        for (final (channel, track) in _rig.tracks.indexed)
          if (track.recorded) channel: anchor,
      },
    );
  }

  /// The picture of each track that has a loop, by its channel.
  Map<int, Uint8List> get pictures => {
    for (final (channel, track) in _rig.tracks.indexed)
      if (track.recorded) channel: _rig.pictureOf(channel),
  };

  /// How loud it all is at [now].
  LiveLevels levels(int now) {
    double loop(int channel) =>
        _playing ? _rig.levelOf(channel, positionAt(now)) : 0;
    int level(double value, double gain, {required bool muted}) =>
        muted ? 0 : math.min(255, (255 * value * gain).round());
    final isAnySolo = _rig.tracks.any((track) => track.solo);

    return LiveLevels(
      tracks: [
        for (final (channel, track) in _rig.tracks.indexed)
          level(
            track.recorded ? loop(channel) : 0,
            track.gain,
            muted: track.muted || (isAnySolo && !track.solo),
          ),
      ],
      inputs: {
        // Somebody plays along while the loops run.
        for (final MapEntry(key: id, value: input) in _rig.inputs.entries)
          id: level(loop(2 + 2 * id), input.gain, muted: input.muted),
        for (final kit in _kits)
          kit.input: level(
            kit.levelAt(now),
            kit.values.gain,
            muted: kit.values.muted,
          ),
      },
    );
  }
}

const List<KitSound> _kitSounds = [
  KitSound(id: 'drums', name: 'Drums'),
  KitSound(id: 'electronic-drums', name: 'Electronic drums'),
];

/// What the console's own kits play.
const List<PadInfo> _pads = [
  PadInfo(note: 36, kind: PadKind.kick),
  PadInfo(note: 38, kind: PadKind.snare),
  PadInfo(note: 39, kind: PadKind.clap),
  PadInfo(note: 42, kind: PadKind.hat),
];

/// A drum kit, and its last hit.
class _Kit {
  new({required this.slot, required this.sound});

  final int slot;
  String sound;
  int? hitAt;
  double hitLevel = 0;

  late final PretendInputValues values = PretendInputValues(
    slot == 0 ? 'Drum kit' : 'Drum kit ${slot + 1}',
    InputSource.instrument,
    gain: 0.8,
  );

  String get id => 'kit-${slot + 1}';

  int get input => _firstKitInput + slot;

  /// A hit dies away in a fifth of a second.
  double levelAt(int now) => switch (hitAt) {
    final at? when now >= at => hitLevel * math.exp(-(now - at) / 60000),
    _ => 0,
  };
}
