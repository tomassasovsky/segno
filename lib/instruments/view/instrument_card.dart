import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/console_surface.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/model/instrument_feedback.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/device_editor_page.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/silent_reasons.dart';
import 'package:segno/instruments/view/sound_dialog.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The selected instrument's card (pen `gGTXF`, `instrument`): its name
/// with Rename, its sound with the sound dialog and Remove, the sound's
/// three parameters (or, for a Live device's preset, Edit sound, which
/// opens the device editor), the feedback line, and the touch keyboard.
class InstrumentCard extends StatelessWidget {
  /// Creates an [InstrumentCard].
  const new({required this.instrument, super.key});

  /// The instrument shown.
  final Instrument instrument;

  /// The pen's size.
  static const Size size = Size(1274, 813);

  /// The card's inner margin.
  static const double pad = 33;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final state = context.watch<InstrumentsCubit>().state;
    final sound = state.sound(instrument.soundId);
    final parameters = state.parameters[instrument.soundId] ?? const [];
    final values = state.paramsOf(instrument);
    return PanelBox(
      width: size.width,
      height: size.height,
      child: Stack(
        children: [
          Positioned(
            left: pad,
            right: pad,
            top: pad,
            height: 64,
            child: _CardHead(
              instrument: instrument,
              unavailable: state.runtime.unavailable.contains(instrument.id),
            ),
          ),
          if (instrument.sound case AbletonSound(:final device)
              when !state.runtime.unavailable.contains(instrument.id))
            Positioned(
              left: pad,
              right: pad,
              top: 131,
              height: 80,
              child: switch (deviceEditorLayoutOf(device)) {
                final layout? => _EditSoundRow(
                  instrumentId: instrument.id,
                  device: device,
                  layout: layout,
                ),
                null => _DeviceLine(device: device),
              },
            ),
          if (sound != null)
            for (var i = 0; i < parameters.length && i < values.length; i++)
              Positioned(
                left: pad + i * 410.5,
                top: 123,
                width: 387,
                child: _ParameterControl(
                  key: Key('instruments_param_$i'),
                  instrumentId: instrument.id,
                  index: i,
                  family: sound.family,
                  parameter: parameters[i],
                  value: values[i],
                ),
              ),
          Positioned(
            left: pad,
            right: pad,
            top: 245,
            height: 62,
            child: _FeedbackLine(instrument: instrument),
          ),
          if (state.runtime.voiceLimitReduced)
            Positioned(
              left: pad,
              right: pad,
              top: 316,
              height: 56,
              child: _PolyphonyLine(limit: state.runtime.voiceLimit),
            ),
          Positioned(
            left: pad,
            right: pad,
            top: 388,
            height: 1,
            child: ColoredBox(color: surface.frameRule),
          ),
          Positioned(
            left: pad,
            top: 417,
            child: InstrumentKeyboard(drums: sound?.isDrums ?? false),
          ),
        ],
      ),
    );
  }
}

/// The card's head: the name with Rename, the sound button and Remove.
class _CardHead extends StatelessWidget {
  const new({required this.instrument, required this.unavailable});

  final Instrument instrument;
  final bool unavailable;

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

  Future<void> _remove(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final confirmed = await showConsoleConfirmDialog(
      context,
      title: l10n.instrumentsRemoveTitle(instrument.name),
      body: l10n.instrumentsRemoveBody,
      confirmLabel: l10n.instrumentsRemove,
    );
    if (confirmed) await cubit.remove();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      children: [
        // The name gives way before the buttons on its right do.
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: PanelText(
                  instrument.name,
                  key: const Key('instruments_card_name'),
                  size: 30,
                ),
              ),
              const SizedBox(width: 20),
              PanelButton(
                key: const Key('instruments_rename'),
                width: 64,
                tone: PanelButtonTone.quiet,
                icon: LucideIcons.pencil,
                semanticLabel: l10n.instrumentsRename,
                onTap: () => unawaited(_rename(context)),
              ),
            ],
          ),
        ),
        const SizedBox(width: 20),
        PanelButton(
          key: const Key('instruments_sound'),
          padding: 25,
          label: unavailable
              ? l10n.instrumentsChooseAnother
              : instrumentSoundName(l10n, instrument.sound),
          trailingIcon: LucideIcons.chevronRight,
          onTap: () {
            context.read<InstrumentsCubit>().openChooseSound();
            unawaited(showSoundDialog(context));
          },
        ),
        const SizedBox(width: 20),
        PanelButton(
          key: const Key('instruments_remove'),
          width: 64,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.trash2,
          semanticLabel: l10n.instrumentsRemove,
          onTap: () => unawaited(_remove(context)),
        ),
      ],
    );
  }
}

/// One of the sound's parameters: its name and readout over a slider.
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
    final surface = context.surface;
    final cubit = context.read<InstrumentsCubit>();
    final name = parameterName(l10n, family, parameter.key);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 26,
          child: Row(
            children: [
              Expanded(child: PanelText(name, size: 21)),
              PanelText(
                parameterValue(parameter, value),
                size: 20,
                mono: true,
                color: surface.panelValue,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        LoopSlider(
          tone: LoopSliderTone.panel,
          width: 387,
          value: value / 100,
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

/// What an instrument plays when its device has no editor: the device's
/// name.
class _DeviceLine extends StatelessWidget {
  const new({required this.device});

  final String device;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: PanelText(
      context.l10n.instrumentsAbletonDevice(abletonDeviceName(device)),
      key: const Key('instruments_device'),
      size: 24,
      color: context.surface.panelQuiet,
    ),
  );
}

/// Edit sound: the device's name and the editor's groups; opens the device
/// editor over the page.
class _EditSoundRow extends StatelessWidget {
  const new({
    required this.instrumentId,
    required this.device,
    required this.layout,
  });

  final String instrumentId;
  final String device;
  final DeviceEditorLayout layout;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final groups = [
      for (final tab in layout.tabs) l10n.deviceEditorTab(tab.name),
    ];
    return PanelButton(
      key: const Key('instruments_edit_sound'),
      height: 80,
      padding: 24,
      alignStart: true,
      semanticLabel: l10n.instrumentsEditSound,
      onTap: () =>
          Navigator.of(context)
              .push(DeviceEditorPage.route(context, instrumentId)),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                PanelText(l10n.instrumentsEditSound, size: 24),
                const SizedBox(height: 6),
                PanelText(
                  l10n.instrumentsEditSoundDetail(
                    abletonDeviceName(device),
                    groups.join(', '),
                  ),
                  size: 18,
                  color: surface.panelQuiet,
                ),
              ],
            ),
          ),
          Icon(LucideIcons.chevronRight, size: 24, color: surface.frameText),
        ],
      ),
    );
  }
}

/// The feedback line: what is sounding (notes, Sustain, or Ready), and
/// every reason the instrument may be silent, in the page's order, with
/// Retry after an audio start failure (the page's only Retry, D6).
class _FeedbackLine extends StatelessWidget {
  const new({required this.instrument});

  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final runtime = context.select<InstrumentsCubit, InstrumentsState>(
      (cubit) => cubit.state.runtime,
    );
    final reasons = watchSilentReasons(context, instrument);
    final voices = runtime.voices[instrument.id] ?? 0;
    final sustained = runtime.sustained.contains(instrument.id);
    final notes = l10n.instrumentsNotes(voices);
    final activity = voices > 0
        ? (sustained ? l10n.instrumentsActivityWithSustain(notes) : notes)
        : sustained
        ? l10n.instrumentsSustain
        : l10n.instrumentsReady;
    final reasonText = silentReasonsLine(context, instrument, reasons);
    // Idle with a reason it may be silent: the reasons speak, not Ready.
    final showActivity = voices > 0 || sustained || reasons.isEmpty;
    return Row(
      children: [
        if (showActivity) ...[
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: voices > 0 || sustained
                  ? surface.panelSelectedLine
                  : surface.frameControlLine,
            ),
          ),
          const SizedBox(width: 12),
          PanelText(activity, key: const Key('instruments_activity'), size: 21),
          const SizedBox(width: 32),
        ],
        Expanded(
          child: PanelText(
            reasonText,
            key: const Key('instruments_reasons'),
            size: 19,
            color: surface.frameCrumb,
            align: TextAlign.right,
          ),
        ),
        if (reasons.contains(SilentReason.audioFailed)) ...[
          const SizedBox(width: 20),
          PanelButton(
            key: const Key('instruments_retry'),
            padding: 20,
            height: 52,
            label: l10n.instrumentsRetry,
            fontSize: 21,
            onTap: context.read<InstrumentsCubit>().retryAudio,
          ),
        ],
      ],
    );
  }
}

/// The voice limit the engine was lowered to, with Restore (D2).
class _PolyphonyLine extends StatelessWidget {
  const new({required this.limit});

  final int limit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return Row(
      children: [
        Flexible(
          child: PanelText(
            l10n.instrumentsPolyphonyReduced(limit),
            size: 19,
            color: surface.warning,
          ),
        ),
        const SizedBox(width: 20),
        PanelButton(
          key: const Key('instruments_restore_voices'),
          padding: 20,
          height: 52,
          label: l10n.instrumentsRestore,
          fontSize: 21,
          onTap: context.read<InstrumentsCubit>().restoreVoiceLimit,
        ),
      ],
    );
  }
}
