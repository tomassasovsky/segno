import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/playback_options_cubit.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/loop_settings/loop_track_names.dart';
import 'package:segno/settings/view/setup_kit.dart';

/// Loops play: again and again, or once to the end. Nothing here locks
/// during a take.
class LoopPlaysBlock extends StatelessWidget {
  /// Creates a [LoopPlaysBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  void _set(BuildContext context, bool? once) {
    final cubit = context.read<PlaybackOptionsCubit>();
    if (!cubit.state.oneShotReady) return;
    final scope = track;
    if (scope == null) {
      unawaited(cubit.setDefaultOneShot(value: once!));
    } else {
      unawaited(cubit.setTrackOneShot(channel: scope, oneShot: once));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final options = context.watch<PlaybackOptionsCubit>().state;
    final own = options.trackOneShotOverrides[track];
    final custom = track != null && own != null;
    return SetupBlock(
      title: l10n.setupLoopPlaysTitle,
      help: loopScopeHelp(l10n, track: track, custom: custom),
      headRight: custom
          ? LoopUseDefaultButton(
              key: const Key('loop_playback_use_default'),
              onTap: options.oneShotReady ? () => _set(context, null) : null,
            )
          : null,
      children: [
        LoopBlockFoot(
          child: SetupChoice<bool>(
            values: const [false, true],
            selected: own ?? options.defaultOneShot,
            label: (once) =>
                once ? l10n.loopPlaybackOnce : l10n.setupLoopPlaysAgain,
            keyOf: (once) =>
                Key(once ? 'loop_playback_once' : 'loop_playback_loop'),
            onChanged: options.oneShotReady
                ? (once) => _set(context, once)
                : null,
          ),
        ),
      ],
    );
  }
}

/// Older layers when overdubbing: the overdub decay, from keeping every
/// layer (Off) to replacing it. A drag shows the value and sets it on
/// release; a double tap goes back to Off, or a track to the default.
class LoopLayersBlock extends StatefulWidget {
  /// Creates a [LoopLayersBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  @override
  State<LoopLayersBlock> createState() => _LoopLayersBlockState();
}

class _LoopLayersBlockState extends State<LoopLayersBlock> {
  /// The decay under the finger while the slider is dragged.
  int? _draft;

  static int _percentOf(double fraction) => (fraction * 100).round();

  void _set(int? percent) {
    final cubit = context.read<PlaybackOptionsCubit>();
    if (!cubit.state.decayReady) return;
    final scope = widget.track;
    if (scope == null) {
      unawaited(cubit.setOverdubDecay(percent ?? 0));
    } else {
      unawaited(cubit.setTrackOverdubDecay(channel: scope, percent: percent));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final options = context.watch<PlaybackOptionsCubit>().state;
    final scope = widget.track;
    final own = options.trackOverdubDecayOverrides[scope];
    final custom = scope != null && own != null;
    final decay =
        _draft ?? (scope == null ? null : own) ?? options.overdubDecay;
    return SetupBlock(
      title: l10n.setupLoopLayersTitle,
      explain: l10n.explainLayers,
      help: loopScopeHelp(l10n, track: scope, custom: custom),
      headRight: custom && options.decayReady
          ? LoopUseDefaultButton(
              key: const Key('loop_decay_use_default'),
              onTap: () => _set(null),
            )
          : null,
      children: [
        LoopBlockFoot(
          ownHeight: true,
          child: SetupSlider(
            key: const Key('loop_decay_slider'),
            value: decay / 100,
            label: options.decayReady
                ? overdubDecayReadout(l10n, decay)
                : l10n.expressionUnavailable,
            semanticLabel: l10n.loopDecaySliderLabel,
            labelOf: (fraction) =>
                overdubDecayReadout(l10n, _percentOf(fraction)),
            step: 0.01,
            low: l10n.setupLoopLayersKeep,
            high: l10n.setupLoopLayersReplace,
            onChanged: options.decayReady
                ? (fraction) => setState(() => _draft = _percentOf(fraction))
                : null,
            onChangeEnd: (fraction) {
              setState(() => _draft = null);
              _set(_percentOf(fraction));
            },
            onChangeCancel: () {
              if (mounted) setState(() => _draft = null);
            },
            onDoubleTap: () {
              setState(() => _draft = null);
              _set(scope == null ? 0 : null);
            },
          ),
        ),
      ],
    );
  }
}

/// When the tempo changes (no place on the board): recorded loops follow
/// the session tempo, or keep the speed they were recorded at.
class LoopFollowBlock extends StatelessWidget {
  /// Creates a [LoopFollowBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  void _set(BuildContext context, bool? follow) {
    final cubit = context.read<PlaybackOptionsCubit>();
    if (cubit.state.followTempo == null) return;
    unawaited(cubit.setFollowTempo(channel: track, follow: follow));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final follow = context.watch<PlaybackOptionsCubit>().state.followTempo;
    final scope = track;
    final custom = scope != null && follow?.trackOverrides[scope] != null;
    final follows =
        (scope == null ? follow?.defaultValue : follow?.effective(scope)) ??
        true;
    return SetupBlock(
      title: l10n.setupLoopFollowTitle,
      help: [
        ?loopScopeHelp(l10n, track: scope, custom: custom),
        if (follows) l10n.loopAudioNoteOn else l10n.loopAudioNoteOff,
      ].join(' · '),
      headRight: custom
          ? LoopUseDefaultButton(
              key: const Key('loop_audio_follow_use_default'),
              onTap: follow != null ? () => _set(context, null) : null,
            )
          : null,
      children: [
        LoopBlockFoot(
          child: SetupChoice<bool>(
            values: const [true, false],
            selected: follows,
            label: (on) =>
                on ? l10n.setupLoopFollowOn : l10n.setupLoopFollowOff,
            keyOf: (on) =>
                Key(on ? 'loop_audio_follow_on' : 'loop_audio_follow_off'),
            onChanged: follow != null ? (on) => _set(context, on) : null,
          ),
        ),
      ],
    );
  }
}

/// Pitch (no place on the board): while loops follow the tempo, the pitch
/// stays or moves with the speed. A loop that keeps its recorded speed keeps
/// its pitch: the choice is shown dimmed at Unchanged.
class LoopPitchBlock extends StatelessWidget {
  /// Creates a [LoopPitchBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  void _set(BuildContext context, PitchMode? mode) {
    final cubit = context.read<PlaybackOptionsCubit>();
    if (cubit.state.pitchMode == null) return;
    unawaited(cubit.setPitchMode(channel: track, mode: mode));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final options = context.watch<PlaybackOptionsCubit>().state;
    final follow = options.followTempo;
    final pitch = options.pitchMode;
    final scope = track;
    final follows =
        (scope == null ? follow?.defaultValue : follow?.effective(scope)) ??
        true;
    final custom = scope != null && pitch?.trackOverrides[scope] != null;
    final mode = follows
        ? (scope == null ? pitch?.defaultValue : pitch?.effective(scope)) ??
              PitchMode.unchanged
        : PitchMode.unchanged;
    return SetupBlock(
      title: l10n.loopAudioPitchLabel,
      help: [
        if (follows) ?loopScopeHelp(l10n, track: scope, custom: custom),
        if (!follows)
          l10n.loopAudioNotePitchUnchanged
        else if (mode == PitchMode.unchanged)
          l10n.loopAudioNotePitchKept
        else
          l10n.loopAudioNotePitchFollows,
      ].join(' · '),
      headRight: follows && custom
          ? LoopUseDefaultButton(
              key: const Key('loop_audio_pitch_use_default'),
              onTap: pitch != null ? () => _set(context, null) : null,
            )
          : null,
      children: [
        LoopBlockFoot(
          child: SetupChoice<PitchMode>(
            values: const [PitchMode.unchanged, PitchMode.followsSpeed],
            selected: mode,
            label: (mode) => mode == PitchMode.unchanged
                ? l10n.loopAudioPitchUnchanged
                : l10n.loopAudioPitchFollows,
            keyOf: (mode) => Key(
              mode == PitchMode.unchanged
                  ? 'loop_audio_pitch_unchanged'
                  : 'loop_audio_pitch_follows',
            ),
            onChanged: follows && pitch != null
                ? (mode) => _set(context, mode)
                : null,
          ),
        ),
      ],
    );
  }
}

/// Why Quantize has nothing to act on.
enum _NoBeat {
  /// Loops do not follow the tempo in this session.
  tempoSyncOff,

  /// Free mode: each track runs on its own length.
  free,

  /// Song mode: each section runs on its own length.
  song,
}

/// Watches whether the loops have a beat to snap to; null while they do. Off
/// tempo sync comes first, since no other mode brings the beat back.
_NoBeat? _watchNoBeat(BuildContext context) =>
    context.select<LooperBloc, _NoBeat?>((bloc) {
      final transport = bloc.state.transport;
      if (!transport.syncTempo) return _NoBeat.tempoSyncOff;
      return switch (transport.looperMode) {
        LooperMode.free => _NoBeat.free,
        LooperMode.song => _NoBeat.song,
        LooperMode.multi || LooperMode.sync || LooperMode.band => null,
      };
    });

/// Quantize (SEG-306): the note value a recorded loop's notes move to, and
/// how far. With Off chosen the amount is dimmed and keeps its value; with no
/// beat to snap to the whole setting is, and the help says why.
class LoopQuantizeBlock extends StatefulWidget {
  /// Creates a [LoopQuantizeBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  @override
  State<LoopQuantizeBlock> createState() => _LoopQuantizeBlockState();
}

class _LoopQuantizeBlockState extends State<LoopQuantizeBlock> {
  /// The amount under the finger while the slider is dragged.
  int? _draft;

  /// The amount at a place on the slider, in steps of 5%.
  static int _percentOf(double fraction) => (fraction * 20).round() * 5;

  void _set(LoopQuantize? value) {
    final cubit = context.read<PlaybackOptionsCubit>();
    if (cubit.state.loopQuantize == null) return;
    unawaited(cubit.setLoopQuantize(channel: widget.track, value: value));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scope = widget.track;
    final setting = context
        .select<PlaybackOptionsCubit, InheritSnapshot<LoopQuantize>?>(
          (cubit) => cubit.state.loopQuantize,
        );
    final own = scope == null ? null : setting?.trackOverrides[scope];
    final value = own ?? setting?.defaultValue ?? LoopQuantize.off;
    final noBeat = _watchNoBeat(context);
    // On the defaults' page, any track that uses them.
    final preparing = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.tracks.any(
        (track) =>
            track.loopQuantizeState == LoopQuantizeState.preparing &&
            (scope == null
                ? track.loopQuantizeOverride == null
                : track.channel == scope),
      ),
    );
    final off = value.note == LoopQuantizeNote.off;
    final ready = setting != null && noBeat == null;
    final amount = _draft ?? value.amount;
    final amountOn = ready && !off;
    return SetupBlock(
      title: l10n.loopQuantizeTitle,
      explain: l10n.explainLoopQuantize,
      help: switch (noBeat) {
        _NoBeat.tempoSyncOff => l10n.loopQuantizeNoSync,
        _NoBeat.free => l10n.loopQuantizeNoBeat(l10n.looperModeFreeLabel),
        _NoBeat.song => l10n.loopQuantizeNoBeat(l10n.looperModeSongLabel),
        null => [
          ?loopScopeHelp(l10n, track: scope, custom: own != null),
          if (preparing)
            l10n.loopQuantizePreparing
          else if (off)
            l10n.loopQuantizeHelpOff
          else
            l10n.loopQuantizeHelpOn(loopQuantizeNoteLabel(l10n, value.note)),
        ].join(' · '),
      },
      headRight: own != null && ready
          ? LoopUseDefaultButton(
              key: const Key('loop_quantize_use_default'),
              onTap: () => _set(null),
            )
          : null,
      children: [
        LoopBlockFoot(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The drawing's widths, on the page and on a track's page.
              Expanded(
                flex: scope == null ? 1120 : 792,
                child: SetupChoice<LoopQuantizeNote>(
                  values: LoopQuantizeNote.values,
                  selected: value.note,
                  underTick: true,
                  size: 21,
                  flex: (note) => switch (note) {
                    LoopQuantizeNote.eighthTriplet ||
                    LoopQuantizeNote.sixteenthTriplet => 3,
                    _ => 2,
                  },
                  label: (note) => loopQuantizeNoteLabel(l10n, note),
                  keyOf: (note) => Key('loop_quantize_${note.name}'),
                  dimChosen: noBeat != null,
                  onChanged: ready
                      ? (note) => _set(LoopQuantize(note, amount: value.amount))
                      : null,
                ),
              ),
              SizedBox(width: scope == null ? 32 : 28),
              Expanded(
                flex: scope == null ? 672 : 376,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Opacity(
                    opacity: amountOn ? 1 : 0.4,
                    child: SetupSlider(
                      key: const Key('loop_quantize_amount'),
                      value: amount / 100,
                      label: l10n.loopQuantizeAmount(amount),
                      semanticLabel: l10n.loopQuantizeAmountLabel,
                      labelOf: (fraction) =>
                          l10n.loopQuantizeAmount(_percentOf(fraction)),
                      low: l10n.loopQuantizeAsPlayed,
                      high: l10n.loopQuantizeOnTheBeat,
                      onChanged: amountOn
                          ? (fraction) =>
                                setState(() => _draft = _percentOf(fraction))
                          : null,
                      onChangeEnd: (fraction) {
                        setState(() => _draft = null);
                        _set(
                          LoopQuantize(
                            value.note,
                            amount: _percentOf(fraction),
                          ),
                        );
                      },
                      onChangeCancel: () {
                        if (mounted) setState(() => _draft = null);
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// How many settings the track on [channel] keeps of its own.
int _ownSettings(BuildContext context, int channel) {
  final record = context.select<RecordOptionsCubit, (bool, int?)>(
    (cubit) => (
      cubit.state.options.recordLengthMode == LooperMode.multi,
      cubit.state.options.trackLengthPresetOverrides[channel],
    ),
  );
  final timing = context.select<RecordTimingCubit, bool>(
    (cubit) => cubit.state.trackOverrides.containsKey(channel),
  );
  final playback = context.select<PlaybackOptionsCubit, int>((cubit) {
    final state = cubit.state;
    return [
      state.trackOneShotOverrides[channel] != null,
      state.trackOverdubDecayOverrides[channel] != null,
      state.followTempo?.trackOverrides[channel] != null,
      state.pitchMode?.trackOverrides[channel] != null,
      state.loopQuantize?.trackOverrides[channel] != null,
    ].where((own) => own).length;
  });
  return (!record.$1 && record.$2 != null ? 1 : 0) +
      (timing ? 1 : 0) +
      playback;
}

/// Each track (no place on the board): one option per track, saying
/// whether it keeps settings of its own. A tap opens that track's page.
class LoopTracksBlock extends StatelessWidget {
  /// Creates a [LoopTracksBlock].
  const new({required this.onOpen, super.key});

  /// Opens the track on the channel's page.
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = context.select<LooperBloc, int>(
      (bloc) => bloc.state.tracks.length,
    );
    final names = trackDisplayNames(context, count);
    return SetupBlock(
      title: l10n.setupLoopTracksTitle,
      help: l10n.setupLoopTracksHelp,
      children: [
        LoopBlockFoot(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < count; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: _TrackOption(
                    key: Key('loop_scope_track_$i'),
                    channel: i,
                    name: names[i],
                    onTap: () => onOpen(i),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TrackOption extends StatelessWidget {
  const new({
    required this.channel,
    required this.name,
    required this.onTap,
    super.key,
  });

  final int channel;
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final own = _ownSettings(context, channel);
    return SetupOption(
      label: name,
      selected: null,
      sub: own == 0 ? l10n.setupLoopTrackDefaults : l10n.setupLoopTrackOwn(own),
      onTap: onTap,
    );
  }
}

/// The track page's track choice: every track, the one shown ticked. A tap
/// shows another track's settings.
class LoopTrackPickBlock extends StatelessWidget {
  /// Creates a [LoopTrackPickBlock].
  const new({required this.track, required this.onTrack, super.key});

  /// The channel shown.
  final int track;

  /// Shows another channel.
  final ValueChanged<int> onTrack;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final count = context.select<LooperBloc, int>(
      (bloc) => bloc.state.tracks.length,
    );
    final names = trackDisplayNames(context, count);
    return SetupBlock(
      title: l10n.loopScopeTracks,
      children: [
        LoopBlockFoot(
          // The drawing's 72 px choices, clear of the title above them.
          child: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: SetupChoice<int>(
              values: [for (var i = 0; i < count; i++) i],
              selected: track,
              label: (channel) => names[channel],
              keyOf: (channel) => Key('loop_scope_track_$channel'),
              onChanged: onTrack,
            ),
          ),
        ),
      ],
    );
  }
}
