import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/rig_shows.dart';
import 'package:segno/looper/application/record_settings.dart';

/// The loop mode, for the companion app, and what the tracks are in Sync and
/// Band.
class LoopModeArea extends BridgeArea {
  /// Creates a [LoopModeArea].
  new({
    required this._looper,
    required this._fxPersistence,
    required this._record,
    required this._undo,
    required this._takeLocked,
  });

  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final RecordSettings _record;
  final EditUndo _undo;
  final bool Function() _takeLocked;

  @override
  Iterable<Stream<Object?>> get wakes => [
    _looper.looperState.map(_gateSignature).distinct(),
  ];

  /// Changes with everything that the engine measures a switch by. How far a
  /// first take is counts for nothing.
  static int _gateSignature(LooperState state) => Object.hash(
    state.status.sampleRate,
    state.transport.deviceRunning,
    state.transport.countingIn,
    state.transport.looperMode,
    state.transport.primaryTrack,
    state.transport.primaryDesignation,
    state.transport.loopBeats,
    state.transport.masterLengthFrames,
    state.transport.tempoBpm,
    state.transport.tsNum,
    Object.hashAllUnordered(state.transport.rhythmTracks),
    Object.hashAll([
      for (final track in state.tracks) ...[
        track.state,
        track.pending,
        track.wait,
        track.layerInFlight,
        if (_isRecorded(track)) track.lengthFrames,
      ],
    ]),
  );

  static bool _isRecorded(Track track) =>
      track.hasContent && track.state != TrackState.recording;

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    final state = _looper.lastState;
    final LooperState(:transport, :tracks, status: EngineStatus(:sampleRate)) =
        state;
    final channels = {for (final track in tracks) track.channel};
    final recorded = {
      for (final track in tracks)
        if (_isRecorded(track)) track.channel,
    };
    final source = transport.primaryDesignation;
    view[StateKeys.loopModes] = LoopModesInfo(
      switches: {
        for (final mode in LooperMode.values)
          if (mode != transport.looperMode) mode: _switchTo(mode),
      },
      lengths: {
        for (final track in tracks)
          if (_isRecorded(track) && sampleRate > 0)
            track.channel: LoopLength(
              seconds: track.lengthFrames / sampleRate,
              bars: track.wholeBars(
                transport: transport,
                sampleRate: sampleRate,
              ),
            ),
      },
      // It stays the one that was chosen while it is empty.
      source: recorded.contains(source) ? source : null,
      sources: {
        for (final track in tracks)
          if (_sourceGate(track) case final gate?)
            if (gate != LooperModeGate.spans)
              track.channel: gate == LooperModeGate.playing,
      },
      rhythm: transport.rhythmTracks.intersection(channels),
    );
  }

  ModeSwitch _switchTo(LooperMode mode) {
    final LooperModeBlock(:gate, :channels) = _record.looperModeBlock(mode);
    return switch (gate) {
      LooperModeGate.playing => const ModeSwitch(stops: true),
      LooperModeGate.spans => ModeSwitch(
        stops: _plays,
        clears: channels.toSet(),
      ),
      LooperModeGate.open ||
      LooperModeGate.capturing ||
      LooperModeGate.queued => const ModeSwitch(),
    };
  }

  bool get _plays => _looper.lastState.tracks.any(
    (track) => track.hasContent && (track.isRunning || track.waitsToStart),
  );

  /// What speaks against [track] as the source, or null when it can be none:
  /// it is empty, or the mode has no source.
  LooperModeGate? _sourceGate(Track track) {
    final TransportState(:deviceRunning, :looperMode) =
        _looper.lastState.transport;
    return deviceRunning &&
            (looperMode == LooperMode.sync || looperMode == LooperMode.band) &&
            _isRecorded(track)
        ? _looper.timingTrackGate(channel: track.channel)
        : null;
  }

  /// Switches to another mode, if that stops and clears no more than the
  /// player agreed to. What it cleared comes back with the mode before.
  Future<CommandAnswer> setLoopMode(
    SetLoopMode command, {
    required String deviceId,
  }) async {
    final SetLoopMode(:mode, :agreed) = command;
    if (_refusal() case final refused?) return CommandAnswer.refused(refused);
    final revision = _looper.sessionRevision;
    // A change of a loop that is on its way would hold back its clear.
    await _looper.settleBounce();
    if (await _looper.clearAllReady == false) {
      return const CommandAnswer.refused(CommandReason.notReady);
    }
    if (_refusal() case final refused?) return CommandAnswer.refused(refused);
    if (revision != _looper.sessionRevision) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    final before = _looper.state.transport.looperMode;
    if (mode == before) return const CommandAnswer.ok();
    if (_record.looperModeBlock(mode).gate
        case LooperModeGate.capturing || LooperModeGate.queued) {
      return const CommandAnswer.refused(CommandReason.locked);
    }
    final ModeSwitch(:stops, :clears) = _switchTo(mode);
    if (stops && !agreed.stops || !agreed.clears.containsAll(clears)) {
      return const CommandAnswer.refused(CommandReason.wouldInterrupt);
    }
    if (clears.isEmpty) return await _change(mode);

    _record.clearLooperModeBlock(mode);
    final clear = _looper.clearCount;
    if (_record.looperModeBlock(mode).gate == LooperModeGate.spans) {
      await _restore(clears, clear: clear, revision: revision);
      return const CommandAnswer.refused(CommandReason.notReady);
    }
    final answer = await _change(mode);
    if (answer.status != ResultStatus.ok) {
      await _restore(clears, clear: clear, revision: revision);
      return answer;
    }
    return CommandAnswer.ok(
      undo: _undo.keep(
        deviceId,
        EditStep(
          revision: revision,
          stands: () =>
              _looper.state.transport.looperMode == mode &&
              _cleared.containsAll(clears) &&
              // A later clear would come back in their place.
              _looper.clearCount == clear,
          back: () => _bringBack(clears, from: mode, to: before),
        ),
      ),
    );
  }

  /// Brings back those of [clears] that were cleared, for a switch that did not
  /// happen. After a later [clear], or in another session, an undo would bring
  /// back something else.
  Future<void> _restore(
    Set<int> clears, {
    required int clear,
    required int revision,
  }) async {
    // The engine takes no undo of a clear that is still on its way to it.
    await _looper.clearAllReady;
    if (_looper.clearCount != clear || _looper.sessionRevision != revision) {
      return;
    }
    final channel = clears.where(_cleared.contains).firstOrNull;
    if (channel != null) _looper.undo(channel: channel);
  }

  /// The tracks whose clear can be undone.
  Set<int> get _cleared => {
    for (final track in _looper.state.tracks)
      if (track.clearRestore && !track.hasContent) track.channel,
  };

  /// Only the mode they were recorded in is sure to take the loops of [clears].
  Future<CommandAnswer> _bringBack(
    Set<int> clears, {
    required LooperMode from,
    required LooperMode to,
  }) async {
    if (_refusal() case final refused?) return CommandAnswer.refused(refused);
    if (_plays) {
      return const CommandAnswer.refused(CommandReason.wouldInterrupt);
    }
    final answer = await _change(to);
    if (answer.status != ResultStatus.ok) return answer;
    final result = _looper.undo(channel: clears.first);
    if (!result.isOk) await _change(from);
    return answerOf(result);
  }

  Future<CommandAnswer> _change(LooperMode mode) async {
    final answer = answerOfSetting(await _record.changeLooperMode(mode));
    if (answer.status == ResultStatus.ok) {
      await rigShows(_looper, (state) => state.transport.looperMode == mode);
    }
    return answer;
  }

  /// Lets the other tracks take their timing from one. Loops stop for it only
  /// when the player agreed.
  Future<CommandAnswer> setTimingSource(SetTimingSource command) async {
    final SetTimingSource(:channel, :stops) = command;
    if (_busy() case final refused?) return CommandAnswer.refused(refused);
    final track = _looper.state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    final refused = switch (track == null ? null : _sourceGate(track)) {
      null => CommandReason.notFound,
      LooperModeGate.spans => CommandReason.invalid,
      LooperModeGate.capturing || LooperModeGate.queued => CommandReason.locked,
      LooperModeGate.playing when !stops => CommandReason.wouldInterrupt,
      LooperModeGate.playing || LooperModeGate.open => null,
    };
    if (refused != null) return CommandAnswer.refused(refused);
    final result = _looper.crownPrimary(channel: channel);
    if (result.isOk) {
      await rigShows(
        _looper,
        (state) => state.transport.primaryDesignation == channel,
      );
    }
    return answerOf(result);
  }

  /// Lets a track always play in Band, or take turns.
  Future<CommandAnswer> setRhythmTrack(SetRhythmTrack command) async {
    final SetRhythmTrack(:channel, :rhythm) = command;
    final refused = _looper.state.tracks.any((t) => t.channel == channel)
        ? _busy()
        : CommandReason.notFound;
    return refused != null
        ? CommandAnswer.refused(refused)
        : answerOfSetting(
            await _record.setRhythmTrack(channel, rhythm: rhythm),
          );
  }

  CommandReason? _busy() =>
      refusalWhileBusy(fxPersistence: _fxPersistence, takeLocked: _takeLocked);

  CommandReason? _refusal() =>
      _busy() ??
      refusalOfSettingNow(_record.owner, fxPersistence: _fxPersistence);
}
