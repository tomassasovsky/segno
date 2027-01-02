import 'dart:async';

import 'package:audio_values/audio_values.dart'
    show mixerGainAt, mixerTravelFor;
import 'package:companion/beat/cubit/beat_cubit.dart';
import 'package:companion/beat/view/beat_dialogs.dart';
import 'package:companion/common/click_mode_words.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The kit, the time signature, the click and the record timing. In a column
/// beside the pads when it is [wide], in two columns under them otherwise.
class const BeatControls({required final bool wide, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final hasKit = context.select<BeatCubit, bool>(
      (cubit) => cubit.state.kit != null,
    );
    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(9),
        children: [
          if (hasKit) const Expanded(child: _KitTile()),
          const Expanded(child: _SignatureTile()),
          const Expanded(child: _ClickTile()),
          const Expanded(child: _TimingTile()),
          if (hasKit) ...const [_KitLevel(), _HitsNote()],
        ],
      );
    }
    return Column(
      spacing: context.scale(6),
      children: [
        if (hasKit) const _Pair(_KitTile(), _SignatureTile()),
        if (hasKit)
          const _Pair(_ClickTile(), _TimingTile())
        else ...const [
          _Pair(_SignatureTile(), _ClickTile()),
          SizedBox(width: double.infinity, child: _TimingTile()),
        ],
        if (hasKit) const _Pair(_KitLevel(), _HitsNote(), gap: 14),
      ],
    );
  }
}

class const _Pair(
  final Widget first,
  final Widget second, {
  final double gap = 6,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(gap),
      children: [
        Expanded(child: first),
        Expanded(child: second),
      ],
    ),
  );
}

class const _KitTile() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (kit, sound) = context.select<BeatCubit, (String, String?)>(
      (cubit) => (cubit.state.kit?.name ?? '', cubit.state.sound?.name),
    );
    return _Tile(
      title: kit,
      caption: sound ?? context.l10n.beatKit,
      onOpen: () => unawaited(showBeatDialog(context, const KitDialog())),
    );
  }
}

class const _SignatureTile() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (signature, isLocked) = context
        .select<TransportCubit, ((int, int)?, bool)>(
          (cubit) => (cubit.state.signature, cubit.state.signatureLocked),
        );
    return _Tile(
      title: signature == null ? '–' : signatureText(signature),
      caption: isLocked ? l10n.playingSignatureLoops : l10n.playingSignature,
      label: isLocked && signature != null
          ? '${l10n.playingSignature} ${signatureText(signature)}. '
                '${l10n.playingSignatureLoops}'
          : null,
      isLocked: isLocked,
      onOpen: () => unawaited(showSignatureDialog(context)),
    );
  }
}

class const _ClickTile() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = context.select<BeatCubit, ClickMode?>(
      (cubit) => cubit.state.click?.mode,
    );
    return _Tile(
      title: mode?.text(l10n) ?? '–',
      caption: l10n.beatClick,
      onOpen: () => unawaited(showBeatDialog(context, const ClickDialog())),
    );
  }
}

class const _TimingTile() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final timing = context.select<BeatCubit, RecordTiming?>(
      (cubit) => cubit.state.click?.timing,
    );
    return _Tile(
      title: timing?.text(l10n) ?? '–',
      caption: l10n.beatTiming,
      onOpen: () => unawaited(showBeatDialog(context, const TimingDialog())),
    );
  }
}

/// A setting that a dialog changes, which [onOpen] shows: what it is now, and
/// under it what it is about, or why it cannot change.
class const _Tile({
  required final String title,
  required final String caption,
  required final VoidCallback onOpen,
  final String? label,
  final bool isLocked = false,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    return CompanionTap(
      onTap: isLocked ? null : onOpen,
      label: label,
      radius: context.spacing.tileCorner,
      ground: colors.tile,
      // The reason has to be read, and the value counts all the same.
      disabledOpacity: 1,
      minSize: Size(44, scale(wide ? 58 : 54)),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(wide ? 16 : 14),
          vertical: scale(wide ? 6 : 4),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.name.copyWith(
                      fontSize: wide ? null : scale(16),
                      color: isLocked ? colors.sub : colors.ink,
                    ),
                  ),
                  Text(
                    caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.small.copyWith(
                      fontSize: wide ? null : scale(13),
                      color: colors.sub,
                    ),
                  ),
                ],
              ),
            ),
            if (isLocked)
              CompanionIcon(
                CompanionIcons.locked,
                size: scale(18),
                color: colors.sub,
                stroke: 2.2,
              ),
          ],
        ),
      ),
    );
  }
}

class const _KitLevel() extends StatelessWidget {
  /// An input goes no louder than it is: 0 dB is the end of its slider.
  static final double _top = mixerTravelFor(1);

  static double _gainAt(double value) => mixerGainAt(value * _top).clamp(0, 1);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final beat = context.read<BeatCubit>();
    final (name, gain) = context.select<BeatCubit, (String, double?)>(
      (cubit) => (cubit.state.kit?.name ?? '', cubit.state.input?.gain),
    );
    return LevelSlider(
      label: l10n.beatLevel,
      semanticLabel: l10n.levelOf(name),
      text: gain == null ? '–' : levelText(l10n, gain),
      textAt: (value) => levelText(l10n, _gainAt(value)),
      value: gain == null ? 0 : (mixerTravelFor(gain) / _top).clamp(0, 1),
      resetValue: 1,
      onStart: beat.levelTouched,
      onChanged: gain == null
          ? null
          : (value) => beat.levelTurned(_gainAt(value)),
      onEnd: beat.levelReleased,
    );
  }
}

/// When a hit sounds, or why it does not.
class const _HitsNote() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final silence = context.select<BeatCubit, KitSilence?>(
      (cubit) => cubit.state.silence,
    );
    return Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      child: Semantics(
        liveRegion: silence != null,
        child: Text(
          switch (silence) {
            null => l10n.beatHits,
            KitSilence.muted => l10n.beatKitMuted,
            KitSilence.unheard => l10n.beatKitUnheard,
            KitSilence.recordingOnly => l10n.beatKitRecordingOnly,
          },
          style: context.type.caption.copyWith(
            color: silence == null ? colors.dim : colors.attention,
          ),
        ),
      ),
    );
  }
}
