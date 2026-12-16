import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_art/instrument_art.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/ableton_section.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/theme/theme.dart';

/// Shows the sound dialog the cubit has open (pen `hSy26`, and `hRKQL` for
/// an instrument whose sound this build lacks) over the page, on the pen's
/// canvas. Dismissing it is Cancel.
Future<void> showSoundDialog(BuildContext context) async {
  final cubit = context.read<InstrumentsCubit>();
  if (cubit.state.dialog == null) return;
  await showDialog<void>(
    context: context,
    barrierColor: context.surface.scrim.withValues(alpha: 0.79),
    builder: (_) =>
        BlocProvider.value(value: cubit, child: const SoundDialogView()),
  );
  if (!cubit.isClosed && cubit.state.dialog != null) cubit.cancelDialog();
}

/// The sound dialog: the families, the chosen family's sounds with their
/// art (or the Ableton section's Live presets, SEG-109 P6), the audition
/// row with Listen, and Cancel with Add instrument or Use sound. Picking a
/// sound only picks it.
class SoundDialogView extends StatelessWidget {
  /// Creates a [SoundDialogView].
  const new({super.key});

  /// The pen's size.
  static const Size size = Size(1200, 900);

  /// The pen's place on the canvas.
  static const Offset origin = Offset(360, 90);

  /// The dialog's inner margin.
  static const double pad = 41;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final state = context.watch<InstrumentsCubit>().state;
    final dialog = state.dialog;
    if (dialog == null) return const SizedBox.shrink();
    final cubit = context.read<InstrumentsCubit>();
    final group = state.library.where((g) => g.family == dialog.family);
    final choice = dialog.choice;
    final ableton = dialog.ableton;
    final library = state.ableton;
    final picked = state.pickedPreset;
    final unavailable =
        choice == null &&
        dialog.targetId != null &&
        state.runtime.unavailable.contains(dialog.targetId);
    final status = ableton != null && library != null
        ? l10n.instrumentsAbletonStatus(
            abletonStatus(
              l10n,
              library,
              ableton,
              picked,
              listening: dialog.listening,
            ),
          )
        : l10n.instrumentsLibraryStatus(
            unavailable
                ? l10n.instrumentsLibraryUnavailable
                : dialog.listening && choice != null
                ? l10n.instrumentsLibraryAuditioning(soundName(l10n, choice))
                : l10n.instrumentsLibraryChoose,
          );
    final confirmLabel = dialog.adding
        ? l10n.instrumentsAdd
        : l10n.instrumentsUseSound;
    final playable = state.dialogSound != null;
    void confirm() {
      final name = ableton != null
          ? picked?.name ?? ''
          : soundName(l10n, dialog.choice ?? '');
      unawaited(cubit.confirmDialog(name: name));
      Navigator.of(context).pop();
    }

    void cancel() {
      cubit.cancelDialog();
      Navigator.of(context).pop();
    }

    return _PenOverlay(
      child: Stack(
        children: [
          Positioned(
            left: origin.dx,
            top: origin.dy,
            child: Material(
              type: MaterialType.transparency,
              child: Container(
                key: const Key('instruments_sound_dialog'),
                width: size.width,
                height: size.height,
                decoration: BoxDecoration(
                  color: surface.frameControlFill,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: surface.panelDialogLine),
                ),
                child: Stack(
                  children: [
                    Positioned(
                      left: pad,
                      top: pad,
                      child: PanelText(
                        dialog.adding
                            ? l10n.instrumentsAdd
                            : l10n.instrumentsChooseSound,
                        size: 34,
                      ),
                    ),
                    Positioned(
                      left: pad,
                      top: 104,
                      child: Column(
                        children: [
                          for (final (i, g) in state.library.indexed)
                            Padding(
                              padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
                              child: PanelButton(
                                key: Key('instruments_family_${g.family.name}'),
                                width: 240,
                                padding: 25,
                                alignStart: true,
                                autofocus: i == 0 && ableton == null,
                                selected:
                                    ableton == null &&
                                    g.family == dialog.family,
                                tone:
                                    ableton == null && g.family == dialog.family
                                    ? PanelButtonTone.selected
                                    : PanelButtonTone.plain,
                                label: familyName(l10n, g.family),
                                onTap: () => cubit.pickFamily(g.family),
                              ),
                            ),
                          if (library != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: PanelButton(
                                key: const Key('instruments_family_ableton'),
                                width: 240,
                                padding: 25,
                                alignStart: true,
                                selected: ableton != null,
                                tone: ableton != null
                                    ? PanelButtonTone.selected
                                    : PanelButtonTone.plain,
                                label: l10n.instrumentsAbletonFamily,
                                onTap: cubit.openAbleton,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (ableton != null && library != null)
                      Positioned(
                        left: 305,
                        top: 104,
                        child: AbletonSection(library: library, at: ableton),
                      )
                    else
                      Positioned(
                        left: 305,
                        top: 104,
                        width: 2 * 417 + 20,
                        child: Wrap(
                          spacing: 20,
                          runSpacing: 20,
                          children: [
                            for (final sound
                                in group.firstOrNull?.sounds ??
                                    const <InstrumentSound>[])
                              _SoundCard(
                                sound: sound,
                                selected: sound.id == choice,
                                onTap: () => cubit.pickSound(sound.id),
                              ),
                          ],
                        ),
                      ),
                    Positioned(
                      left: pad,
                      right: pad,
                      top: 716,
                      height: 84,
                      child: Row(
                        children: [
                          Expanded(
                            child: PanelText(
                              status,
                              key: const Key('instruments_library_status'),
                              size: 22,
                            ),
                          ),
                          PanelButton(
                            key: const Key('instruments_listen'),
                            padding: 24,
                            tone: PanelButtonTone.quiet,
                            label: dialog.listening
                                ? l10n.instrumentsStopListening
                                : l10n.instrumentsListen,
                            onTap: playable || dialog.listening
                                ? cubit.toggleListen
                                : null,
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      right: pad,
                      top: 824,
                      child: Row(
                        children: [
                          PanelButton(
                            key: const Key('instruments_dialog_cancel'),
                            padding: 24,
                            tone: PanelButtonTone.quiet,
                            label: l10n.cancel,
                            onTap: cancel,
                          ),
                          const SizedBox(width: 16),
                          PanelButton(
                            key: const Key('instruments_dialog_confirm'),
                            padding: 24,
                            tone: PanelButtonTone.selected,
                            label: confirmLabel,
                            onTap: state.dialogConfirms ? confirm : null,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One sound: its art over its name. Picking it only picks it.
class _SoundCard extends StatelessWidget {
  const new({required this.sound, required this.selected, required this.onTap});

  final InstrumentSound sound;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return PanelButton(
      key: Key('instruments_sound_${sound.id}'),
      width: 417,
      height: 258,
      radius: 10,
      selected: selected,
      semanticLabel: soundName(l10n, sound.id),
      tone: selected ? PanelButtonTone.selected : PanelButtonTone.plain,
      lineColor: selected ? null : surface.frameControlLine,
      onTap: onTap,
      child: Column(
        children: [
          const SizedBox(height: 21),
          SizedBox(
            width: 375,
            height: 152,
            child: Image.asset(
              instrumentArtAsset(sound.id),
              package: instrumentArtPackage,
              // The pen stretches each picture to fill its art box.
              fit: BoxFit.fill,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
          const SizedBox(height: 14),
          PanelText(soundName(l10n, sound.id), size: 26),
        ],
      ),
    );
  }
}

/// Lays [child] out on the pen's canvas over the page, scaled the way the
/// page is ([LoopPenCanvas]), with nothing drawn behind it.
class _PenOverlay extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox.fromSize(size: kLoopPenSize, child: child),
    ),
  );
}
