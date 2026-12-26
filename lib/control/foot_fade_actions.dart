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
  Future<EngineResult> toggle(int channel) =>
      _inTurn(() => [channel])
          .then((results) => results.firstOrNull ?? EngineResult.invalid);

  /// Fades [channels] so they all end at the same level, and returns the
  /// engine's answer for each one it toggled. While any recorded one is up or
  /// fading in, those fade out and the rest stay; once all are out or fading
  /// out, all fade in. Empty tracks are left out.
  Future<List<EngineResult>> toggleTogether(List<int> channels) => _inTurn(() {
    final recorded = [
      for (final track in repository.state.tracks)
        if (channels.contains(track.channel) && track.hasContent) track,
    ];
    final up = recorded.where((track) => track.fade.target > 0);
    return [for (final track in up.isEmpty ? recorded : up) track.channel];
  });

  /// Toggles the tracks [targets] names, once the engine has answered every
  /// earlier fade. The engine only turns a track's fade around, and an answer
  /// comes after the new direction is published, so [targets] always reads the
  /// direction it is about to turn. A fade that waited past its session or its
  /// engine start is dropped.
  Future<List<EngineResult>> _inTurn(List<int> Function() targets) {
    final generation = repository.mixGeneration;
    Future<List<EngineResult>> run() => repository.mixGeneration != generation
        ? Future.syncValue(const [])
        : Future.wait([for (final channel in targets()) _toggle(channel)]);
    final before = _running;
    final results = before == null ? run() : before.then((_) => run());
    late final Future<void> done;
    done = results.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_running, done)) _running = null;
    });
    _running = done;
    return results;
  }

  Future<EngineResult> _toggle(int channel) {
    final durations = this.durations;
    final track = repository.state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    if (durations == null || track == null || !track.hasContent) {
      return Future.syncValue(EngineResult.invalid);
    }
    final time = durations.valueOf(channel);
    final double seconds;
    switch (durations.unit) {
      case FadeUnit.seconds:
        seconds = time / 1000;
      case FadeUnit.loops:
        final pass = repository.passSeconds(channel);
        if (pass == null) return Future.syncValue(EngineResult.invalid);
        // The engine's shortest fade, for a pass of a few milliseconds.
        seconds = max(0.01, time * pass);
    }
    return repository.toggleFade(channel: channel, seconds: seconds);
  }

  /// One step shorter (-1) or longer (1); see [FadeSettings.step].
  Future<void> step(FootFadeSelection selection, int direction) async {
    if (durations == null) return;
    await settings.step(steps: direction, channel: selection.timeChannel);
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
