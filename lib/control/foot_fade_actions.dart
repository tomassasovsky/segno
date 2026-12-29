import 'dart:math';

import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/model/foot_fade.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:settings_repository/settings_repository.dart';

/// Fade semantics over the envelope and duration owners. Control owns contacts
/// and selection; this component only puts the fades in order.
class FootFadeActions {
  /// Connects the already shared owners without introducing a new lifetime.
  new({required this.repository, required this.settings});

  /// Callback-owned envelopes.
  final LooperRepository repository;

  /// Sole owner of next-gesture durations.
  final FadeSettings settings;

  // The last fade still waiting for the engine's answer.
  Future<void>? _running;

  /// Live durations, including a held controller value, or null while
  /// settings need recovery.
  FadeDurations? get durations => settings.needsRecovery ? null : settings.live;

  /// Reads the same projection used by the screen, without retaining it.
  FootFadeProjection project(
    FootFadeSelection selection, {
    required int bank,
    LooperState? looper,
  }) => projectFootFade(
    looper ?? repository.state,
    selection,
    bank: bank,
    durations: durations,
  );

  /// Selects one recorded track's duration, resolved at dispatch time
  /// against the current bank.
  FootFadeSelection selectTrackTime(
    FootFadeSelection selection,
    int slot, {
    required int bank,
  }) {
    final current = project(selection, bank: bank);
    if (slot < 0 || slot >= 4 || !current.trackAt(slot).available) {
      return current.selection;
    }
    return FootFadeSelection(timeChannel: current.channelAt(slot));
  }

  /// Fades one recorded track toward the opposite end over its effective
  /// time: seconds, or passes of its own loop as it plays now. The fade keeps
  /// that length: a later change of Speed or tempo does not move it. Refuses
  /// an empty track or unconfirmed settings. Shared by the Fade surface and
  /// assigned Fade actions.
  Future<EngineResult> toggle(int channel) => _inTurn(
    () => [
      _fade(
        channel,
        (seconds) => repository.toggleFade(channel: channel, seconds: seconds),
      ),
    ],
  ).then((results) => results.firstOrNull ?? EngineResult.invalid);

  /// Fades [channels] so they all end at the same level, and returns the
  /// engine's answer for each. While any recorded one is up or fading in, all
  /// go to silence; once all are out or fading out, all go to full level.
  /// Every track is told the end it goes to, so one already there stays, and
  /// an answer that comes late cannot turn a track the wrong way. Empty tracks
  /// and tracks still on their first take are left out.
  Future<List<EngineResult>> toggleTogether(List<int> channels) => _inTurn(() {
    final recorded = [
      for (final track in repository.state.tracks)
        if (channels.contains(track.channel) &&
            track.hasContent &&
            track.state != TrackState.recording)
          track,
    ];
    final fadeIn = !recorded.any((track) => track.fade.target > 0);
    return [
      for (final track in recorded)
        _fade(
          track.channel,
          (seconds) => repository.fadeTo(
            channel: track.channel,
            fadeIn: fadeIn,
            seconds: seconds,
          ),
        ),
    ];
  });

  /// Starts [fades] once the engine has answered every earlier one, so that
  /// they read the directions those left. A fade that waited past its session
  /// or its engine start is dropped.
  Future<List<EngineResult>> _inTurn(
    List<Future<EngineResult>> Function() fades,
  ) {
    final generation = repository.mixGeneration;
    Future<List<EngineResult>> run() => repository.mixGeneration != generation
        ? Future.syncValue(const [])
        : Future.wait(fades());
    final before = _running;
    final results = before == null ? run() : before.then((_) => run());
    late final Future<void> done;
    done = results.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_running, done)) _running = null;
    });
    _running = done;
    return results;
  }

  /// Runs [start] with the seconds a fade of [channel] lasts now.
  Future<EngineResult> _fade(
    int channel,
    Future<EngineResult> Function(double seconds) start,
  ) {
    final seconds = secondsOf(channel);
    return seconds == null
        ? Future.syncValue(EngineResult.invalid)
        : start(seconds);
  }

  /// How long a whole Fade of [channel] lasts now, in seconds. Null for an
  /// empty track or unconfirmed settings.
  double? secondsOf(int channel) {
    final durations = this.durations;
    final track = repository.state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    if (durations == null || track == null || !track.hasContent) {
      return null;
    }
    final time = durations.valueOf(channel);
    switch (durations.unit) {
      case FadeUnit.seconds:
        return time / 1000;
      case FadeUnit.loops:
        final pass = repository.passSeconds(channel);
        // The engine's shortest fade, for a pass of a few milliseconds.
        return pass == null ? null : max(0.01, time * pass);
    }
  }

  /// [steps] shorter (negative) or longer; see [FadeSettings.step].
  Future<void> step(FootFadeSelection selection, int steps) async {
    if (durations == null) return;
    await settings.step(steps: steps, channel: selection.timeChannel);
  }

  /// A track inherits Default again; Default returns to one pass, or four
  /// seconds.
  Future<void> reset(FootFadeSelection selection) async {
    if (durations == null) return;
    final channel = selection.timeChannel;
    if (channel == null) {
      await settings.resetDefault();
    } else {
      await settings.setOverride(channel, null);
    }
  }

  /// Counts the times in the other unit; each unit keeps its own.
  Future<void> switchUnit() async {
    final unit = durations?.unit;
    if (unit != null) await settings.setUnit(unit.other);
  }
}
