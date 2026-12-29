import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/model/instrument_feedback.dart';
import 'package:segno/instruments/view/board_keys.dart';
import 'package:segno/instruments/view/choose_sound_page.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/device_editor_page.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/silent_reasons.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The Sound block (board `Instruments`): where the sound comes from, the
/// instrument's name, what it is playing (or why it may be silent), Choose
/// sound, Edit sound and Rename, then the sound's three controls. Remove
/// sits at the block's head.
class SoundBlock extends StatelessWidget {
  /// Creates a [SoundBlock].
  const new({required this.instrument, super.key});

  /// The instrument shown.
  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<InstrumentsCubit>().state;
    final sound = state.sound(instrument.soundId);
    final parameters = state.parameters[instrument.soundId] ?? const [];
    final values = state.paramsOf(instrument);
    final unavailable = state.runtime.unavailable.contains(instrument.id);
    final editable = switch (instrument.sound) {
      AbletonSound(:final device) when !unavailable =>
        deviceEditorLayoutOf(device) != null,
      _ => false,
    };
    final from = switch (instrument.sound) {
      PatchSound() when sound != null => l10n.instrumentsFromSegno(
        familyName(l10n, sound.family),
      ),
      AbletonSound(:final device) => l10n.instrumentsFromImported(
        abletonDeviceName(device),
      ),
      _ => l10n.instrumentsFromUnknown,
    };
    return BoardBlock(
      title: l10n.instrumentsSoundBlock,
      focus: true,
      gap: 18,
      headRight: _RemoveButton(instrument: instrument),
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 18,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                BoardText(from, size: 20, color: context.stagePalette.muted),
                BoardText(
                  instrument.name,
                  key: const Key('instruments_card_name'),
                  size: 52,
                  weight: FontWeight.w700,
                  height: 1.1,
                ),
                _FeedbackLine(instrument: instrument),
              ],
            ),
            if (state.runtime.voiceLimitReduced)
              _PolyphonyLine(limit: state.runtime.voiceLimit),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                BoardButton(
                  key: const Key('instruments_sound'),
                  primary: true,
                  label: unavailable
                      ? l10n.instrumentsChooseAnother
                      : l10n.instrumentsChooseSound,
                  onTap: () {
                    context.read<InstrumentsCubit>().openChooseSound();
                    unawaited(showChooseSound(context));
                  },
                ),
                if (editable)
                  BoardButton(
                    key: const Key('instruments_edit_sound'),
                    label: l10n.instrumentsEditSound,
                    onTap: () => Navigator.of(context)
                        .push(DeviceEditorPage.route(context, instrument.id)),
                  ),
                BoardButton(
                  key: const Key('instruments_rename'),
                  label: l10n.instrumentsRenameShort,
                  onTap: () => unawaited(_rename(context)),
                ),
              ],
            ),
            ColoredBox(
              color: context.stagePalette.bandRule,
              child: const SizedBox(height: 2),
            ),
            if (sound != null)
              for (var i = 0; i < parameters.length && i < values.length; i++)
                _ParameterControl(
                  key: Key('instruments_param_$i'),
                  instrumentId: instrument.id,
                  index: i,
                  family: sound.family,
                  parameter: parameters[i],
                  value: values[i],
                ),
          ],
        ),
      ),
    );
  }

  Future<void> _rename(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.instrumentsRenameTitle,
      subtitle: instrumentSoundName(l10n, instrument.sound),
      current: instrument.name,
      fieldLabel: l10n.instrumentsNameField,
    );
    if (name != null) await cubit.rename(name);
  }
}

/// Remove, at the Sound block's head: quiet words, since the board draws
/// no place for it.
class _RemoveButton extends StatelessWidget {
  const new({required this.instrument});

  final Instrument instrument;

  Future<void> _remove(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final confirmed = await showConfirmSheet(
      context,
      title: l10n.instrumentsRemoveTitle(instrument.name),
      body: l10n.instrumentsRemoveBody,
      confirmLabel: l10n.instrumentsRemove,
      destructive: true,
    );
    if (confirmed) await cubit.remove();
  }

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.instrumentsRemove;
    return BoardTappable(
      key: const Key('instruments_remove'),
      semanticLabel: label,
      radius: 8,
      onTap: () => unawaited(_remove(context)),
      builder: (context, pressed) => TweenAnimationBuilder<Color?>(
        tween: ColorTween(
          end: pressed ? context.stagePalette.ink : context.stagePalette.muted,
        ),
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        builder: (context, color, _) =>
            BoardText(label, size: 20, weight: FontWeight.w700, color: color),
      ),
    );
  }
}

/// One of the sound's controls: its name over its slider and value.
/// Dragging is a draft (heard, not saved); letting go saves it; a double
/// tap returns it to the sound's default.
class _ParameterControl extends StatelessWidget {
  const new({
    required this.instrumentId,
    required this.index,
    required this.family,
    required this.parameter,
    required this.value,
    super.key,
  });

  final String instrumentId;
  final int index;
  final SoundFamily family;
  final SoundParameter parameter;
  final double value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final name = parameterName(l10n, family, parameter.key);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        BoardText(name, size: 22, weight: FontWeight.w700),
        BoardSlider(
          value: value / 100,
          valueText: parameterValue(parameter, value),
          semanticLabel: name,
          semanticValueBuilder: (v) => parameterValue(parameter, v * 100),
          onChanged: (v) => cubit.setParam(instrumentId, index, v * 100),
          onChangeEnd: (v) {
            cubit.setParam(instrumentId, index, v * 100);
            unawaited(cubit.commitParams(instrumentId));
          },
          // Back during an encoder edit restores the saved value.
          onEditCancel: (_) => cubit.discardParams(instrumentId),
          onDoubleTap: () => unawaited(cubit.resetParam(instrumentId, index)),
        ),
      ],
    );
  }
}

/// What is sounding (notes, the sustain, or Ready) after a dot that is
/// green while anything sounds, or, idle, every reason the instrument may
/// be silent, with Retry after an audio start failure.
class _FeedbackLine extends StatelessWidget {
  const new({required this.instrument});

  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final runtime = context.select<InstrumentsCubit, InstrumentsState>(
      (cubit) => cubit.state.runtime,
    );
    final reasons = watchSilentReasons(context, instrument);
    final voices = runtime.voices[instrument.id] ?? 0;
    final sustained = runtime.sustained.contains(instrument.id);
    final notes = l10n.instrumentsNotes(voices);
    final sounding = voices > 0 || sustained;
    final text = voices > 0
        ? (sustained
              ? l10n.instrumentsActivityWithSustain(notes)
              : l10n.instrumentsActivityPlaying(notes))
        : sustained
        ? l10n.instrumentsSustain
        : reasons.isEmpty
        ? l10n.instrumentsReady
        : silentReasonsLine(context, instrument, reasons);
    return Row(
      spacing: 10,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: sounding
                ? context.stagePalette.live
                : context.stagePalette.edge,
          ),
        ),
        Flexible(
          child: BoardText(
            text,
            key: const Key('instruments_activity'),
            size: 21,
            color: context.stagePalette.muted,
            maxLines: 2,
          ),
        ),
        if (reasons.contains(SilentReason.audioFailed) && !sounding) ...[
          const SizedBox(width: 6),
          _QuietAction(
            key: const Key('instruments_retry'),
            label: l10n.instrumentsRetry,
            onTap: context.read<InstrumentsCubit>().retryAudio,
          ),
        ],
      ],
    );
  }
}

/// The voice limit the engine was lowered to, with Restore.
class _PolyphonyLine extends StatelessWidget {
  const new({required this.limit});

  final int limit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      spacing: 16,
      children: [
        Flexible(
          child: BoardText(
            l10n.instrumentsPolyphonyReduced(limit),
            size: 19,
            color: context.surface.warning,
            maxLines: 2,
          ),
        ),
        _QuietAction(
          key: const Key('instruments_restore_voices'),
          label: l10n.instrumentsRestore,
          onTap: context.read<InstrumentsCubit>().restoreVoiceLimit,
        ),
      ],
    );
  }
}

/// A line's own action, as words in white.
class _QuietAction extends StatelessWidget {
  const new({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: label,
    radius: 8,
    onTap: onTap,
    builder: (context, pressed) => TweenAnimationBuilder<Color?>(
      tween: ColorTween(
        end: pressed ? context.stagePalette.muted : context.stagePalette.ink,
      ),
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      builder: (context, color, _) =>
          BoardText(label, size: 21, weight: FontWeight.w700, color: color),
    ),
  );
}

/// The Keyboard block: the touch keys (two octaves and a C, C3 to C5 at
/// first) or, for a kit, sixteen pads, with Octave down and Octave up.
/// Paging changes only what is shown.
class KeyboardBlock extends StatefulWidget {
  /// Creates a [KeyboardBlock].
  const new({required this.instrument, super.key});

  /// The instrument played.
  final Instrument instrument;

  @override
  State<KeyboardBlock> createState() => _KeyboardBlockState();
}

class _KeyboardBlockState extends State<KeyboardBlock> {
  late bool _drums = _isDrums();

  /// The view's first note: C3 for keys, C1 (the kick) for pads.
  late int _base = _drums ? 36 : 60;

  bool _isDrums() =>
      context
          .read<InstrumentsCubit>()
          .state
          .sound(widget.instrument.soundId)
          ?.isDrums ??
      false;

  int get _span => _drums ? 15 : 24;
  int get _step => _drums ? 16 : 12;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final drums = context.select<InstrumentsCubit, bool>(
      (cubit) => cubit.state.sound(widget.instrument.soundId)?.isDrums ?? false,
    );
    if (drums != _drums) {
      _drums = drums;
      _base = drums ? 36 : 60;
    }
    final held = context
        .select<InstrumentsCubit, Map<int, int>>((cubit) => cubit.state.held)
        .values
        .toSet();
    final cubit = context.read<InstrumentsCubit>();
    return BoardBlock(
      title: l10n.instrumentsKeyboard,
      gap: 10,
      headRight: Row(
        spacing: 10,
        children: [
          BoardButton(
            key: const Key('instruments_octave_down'),
            label: l10n.instrumentsOctaveDown,
            onTap: _base - _step >= 0
                ? () => setState(() => _base -= _step)
                : null,
          ),
          BoardButton(
            key: const Key('instruments_octave_up'),
            label: l10n.instrumentsOctaveUp,
            onTap: _base + _step + _span <= 127
                ? () => setState(() => _base += _step)
                : null,
          ),
        ],
      ),
      child: SizedBox(
        height: 150,
        child: drums
            ? BoardPads(
                base: _base,
                held: held,
                onDown: cubit.press,
                onUp: cubit.release,
              )
            : BoardKeys(
                base: _base,
                held: held,
                onDown: cubit.press,
                onUp: cubit.release,
              ),
      ),
    );
  }
}
