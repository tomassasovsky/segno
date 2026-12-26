import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/audio_setup/view/audio_interfaces.dart';
import 'package:segno/common/system_glyphs.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// One setting the apply changes: its name, what runs now, and what it
/// becomes.
typedef AudioSettingChange = ({String label, String was, String now});

/// What applying [state]'s draft changes, in the page's order: the
/// interface, the sample rate, the buffer and the longest loop. The old
/// value of a number is drawn without its unit, as the AudioApply board
/// draws it ("128 → 64 samples").
List<AudioSettingChange> audioSettingChanges(
  AppLocalizations l10n,
  AudioSetupState state,
) {
  final draft = state.draft;
  if (draft == null) return const [];
  final running = AudioDraft.of(state);
  // Each side's own list: an absent pin gets its stand-in only in the list
  // built for its ids, so the running interface keeps its name after it
  // stops being reported.
  String interface(AudioDraft side) =>
      pinnedAudioInterface(
        audioInterfacesOf(
          l10n,
          state,
          playbackId: side.playbackDeviceId,
          captureId: side.captureDeviceId,
        ),
        playbackId: side.playbackDeviceId,
        captureId: side.captureDeviceId,
      )?.name ??
      l10n.systemDefault;
  String loop(int minutes) =>
      minutes <= 0 ? l10n.maxLoopDefault1m : l10n.maxLoopMinutes(minutes);
  String khz(int rate) {
    final value = rate / 1000;
    return value == value.roundToDouble()
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(1);
  }

  return [
    if (draft.playbackDeviceId != running.playbackDeviceId ||
        draft.captureDeviceId != running.captureDeviceId)
      (
        label: l10n.audioApplyInterfaceRow,
        was: interface(running),
        now: interface(draft),
      ),
    if (draft.sampleRate != running.sampleRate)
      (
        label: l10n.deviceSampleRate,
        was: khz(running.sampleRate),
        now: l10n.sampleRateKhzLabel(draft.sampleRate),
      ),
    if (draft.bufferFrames != running.bufferFrames)
      (
        label: l10n.deviceBufferSize,
        was: '${running.bufferFrames}',
        now: l10n.audioApplySamples(draft.bufferFrames),
      ),
    if (draft.maxLoopMinutes != running.maxLoopMinutes)
      (
        label: l10n.audioApplyLoopRow,
        was: loop(running.maxLoopMinutes),
        now: loop(draft.maxLoopMinutes),
      ),
  ];
}

/// "Apply audio settings?" (AudioApply): what changes, and that the audio
/// stops for a moment. True for Stop audio and apply, false for Cancel,
/// where the encoder starts.
Future<bool> showApplyAudioSheet(
  BuildContext context, {
  required List<AudioSettingChange> changes,
}) async {
  final confirmed = await showSystemSheet<bool>(
    context,
    builder: (sheetContext) => ApplyAudioSheet(
      changes: changes,
      onAnswer: (apply) => Navigator.of(sheetContext).pop(apply),
    ),
  );
  return confirmed ?? false;
}

/// The AudioApply sheet's content.
class ApplyAudioSheet extends StatelessWidget {
  /// Creates an [ApplyAudioSheet].
  const new({required this.changes, required this.onAnswer, super.key});

  /// The rows, in order.
  final List<AudioSettingChange> changes;

  /// Called with true to apply, false to keep what runs.
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SystemSheet(
      key: const Key('device_confirm_dialog'),
      width: 1180,
      title: l10n.audioApplyTitle,
      actions: [
        SystemButton(
          key: const Key('device_confirm_cancel'),
          label: l10n.cancel,
          autofocus: true,
          onPressed: () => onAnswer(false),
        ),
        const Spacer(),
        SystemButton(
          key: const Key('device_confirm_confirm'),
          label: l10n.audioApplyConfirm,
          primary: true,
          onPressed: () => onAnswer(true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 28,
        children: [
          if (changes.isNotEmpty)
            Column(
              children: [
                for (final change in changes) _ChangeRow(change: change),
              ],
            ),
          AppText(
            l10n.audioApplyBody,
            style: TextStyle(color: context.stagePalette.muted, fontSize: 26),
          ),
        ],
      ),
    );
  }
}

/// One change: the setting's name, the old value faint, an arrow, and the
/// new value in bold.
class _ChangeRow extends StatelessWidget {
  const new({required this.change});

  final AudioSettingChange change;

  static const _valueWidth = 340.0;

  @override
  Widget build(BuildContext context) {
    final bold = TextStyle(
      color: context.stagePalette.ink,
      fontSize: 26,
      fontWeight: FontWeight.w700,
    );
    return Container(
      height: 76,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.systemPalette.sheetRule, width: 2),
        ),
      ),
      child: Row(
        spacing: 20,
        children: [
          Expanded(
            child: AppText(
              change.label,
              style: bold,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // Each value stops at a third of the row's 1076 px and ends in an
          // ellipsis, so two long interface names cannot push the row past
          // the sheet.
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _valueWidth),
            child: AppText(
              change.was,
              style: TextStyle(
                color: context.systemPalette.faint,
                fontSize: 26,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SystemGlyphIcon(
            SystemGlyph.arrow,
            size: 28,
            color: context.stagePalette.muted,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: 150,
              maxWidth: _valueWidth,
            ),
            child: AppText(
              change.now,
              style: bold,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
