import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/instrument_card.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/instrument_side_panels.dart';
import 'package:segno/instruments/view/sound_dialog.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// The Instruments page (pen `gGTXF`), shown in the Audio routing frame:
/// the instrument strip and Add instrument in the title row, the selected
/// instrument's card, and its `Played by` and `Live sound` panels.
class InstrumentsPage extends StatelessWidget {
  /// Creates an [InstrumentsPage].
  const new({
    required this.onOutputs,
    required this.onRecordingInputs,
    super.key,
  });

  /// Opens Output routing.
  final VoidCallback onOutputs;

  /// Opens Recording inputs.
  final VoidCallback onRecordingInputs;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => InstrumentsCubit(
      settings: context.read<InstrumentSettings>(),
      midi: context.read<MidiDeviceRepository>(),
      ableton: context.read<AbletonLibraryRepository?>(),
    ),
    child: _ReleaseOnPause(
      child: InstrumentsView(
        onOutputs: onOutputs,
        onRecordingInputs: onRecordingInputs,
      ),
    ),
  );
}

/// Stops the page's notes and audition when the app goes to the
/// background ([InstrumentsCubit.pause]).
class _ReleaseOnPause extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_ReleaseOnPause> createState() => _ReleaseOnPauseState();
}

class _ReleaseOnPauseState extends State<_ReleaseOnPause> {
  late final InstrumentsCubit _cubit = context.read<InstrumentsCubit>();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Hidden is what a desktop window reaches when minimised (the
    // appliance and macOS); paused is the phones' background.
    _lifecycle = AppLifecycleListener(
      onHide: () => _cubit.pause(),
      onPause: () => _cubit.pause(),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The page's content, positioned in the frame's content box (pen x less
/// 32, pen y less 96).
class InstrumentsView extends StatelessWidget {
  /// Creates an [InstrumentsView].
  const new({
    required this.onOutputs,
    required this.onRecordingInputs,
    super.key,
  });

  /// Opens Output routing.
  final VoidCallback onOutputs;

  /// Opens Recording inputs.
  final VoidCallback onRecordingInputs;

  /// The card's left edge in the content box.
  static const double cardLeft = 4;

  /// The panels' top in the content box.
  static const double panelsTop = 147;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<InstrumentsCubit>().state;
    final selected = state.selected;
    return BlocListener<InstrumentsCubit, InstrumentsPageState>(
      listenWhen: (a, b) => a.noticeSerial != b.noticeSerial,
      listener: (context, state) {
        final notice = state.notice;
        if (notice == null) return;
        if (notice == InstrumentsNotice.saveFailed) {
          showStorageFailed(context, AppNoticeId.instruments);
          return;
        }
        context.read<NoticesCubit>().show(
          Notice(
            id: AppNoticeId.instruments,
            tone: switch (notice) {
              InstrumentsNotice.removedKeepsLabel => NoticeTone.neutral,
              _ => NoticeTone.warning,
            },
            title: (l10n) => switch (notice) {
              InstrumentsNotice.full => l10n.instrumentsNoticeFull,
              InstrumentsNotice.tombstoned => l10n.instrumentsNoticeTombstoned,
              InstrumentsNotice.capturing => l10n.instrumentsNoticeCapturing,
              InstrumentsNotice.removedKeepsLabel =>
                l10n.instrumentsNoticeKeepsLabel,
              InstrumentsNotice.notCleared => l10n.instrumentsNoticeNotCleared,
              InstrumentsNotice.auditionFailed =>
                l10n.instrumentsNoticeAuditionFailed,
              InstrumentsNotice.saveFailed => l10n.storageActionFailed,
            },
          ),
        );
      },
      child: Stack(
        children: [
          Positioned(
            left: 263,
            top: 33,
            width: 1317,
            height: 76,
            child: _InstrumentStrip(
              instruments: state.instruments,
              selectedId: selected?.id,
              sounds: state.library,
            ),
          ),
          const Positioned(right: 3, top: 44, child: _AddButton()),
          if (selected == null)
            const Positioned(
              left: cardLeft,
              top: panelsTop,
              child: _EmptyInstruments(),
            )
          else ...[
            Positioned(
              left: cardLeft,
              top: panelsTop,
              child: InstrumentCard(
                key: ValueKey(selected.id),
                instrument: selected,
              ),
            ),
            Positioned(
              left: 1312,
              top: panelsTop,
              child: PlayedByPanel(
                instrument: selected,
                computerKeys: !context.read<ApplianceHost>().isConsole,
              ),
            ),
            Positioned(
              left: 1312,
              top: 498,
              child: LiveSoundPanel(
                instrument: selected,
                onOutputs: onOutputs,
                onRecordingInputs: onRecordingInputs,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The instruments as chips, the selected one filled.
class _InstrumentStrip extends StatelessWidget {
  const new({
    required this.instruments,
    required this.selectedId,
    required this.sounds,
  });

  final List<Instrument> instruments;
  final String? selectedId;
  final List<SoundGroup> sounds;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<InstrumentsCubit>();
    SoundFamily? familyOf(String? soundId) {
      for (final group in sounds) {
        if (group.sounds.any((s) => s.id == soundId)) return group.family;
      }
      return null;
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (i, instrument) in instruments.indexed)
            Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 14),
              child: PanelButton(
                key: Key('instruments_chip_${instrument.id}'),
                height: 76,
                padding: 23,
                radius: 8,
                fontSize: 25,
                selected: instrument.id == selectedId,
                tone: instrument.id == selectedId
                    ? PanelButtonTone.selected
                    : PanelButtonTone.chip,
                leadingIcon: familyIcon(familyOf(instrument.soundId)),
                label: instrument.name,
                onTap: () => cubit.select(instrument.id),
              ),
            ),
        ],
      ),
    );
  }
}

/// Add instrument: opens the sound dialog to add one.
class _AddButton extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => PanelButton(
    key: const Key('instruments_add'),
    width: 252,
    radius: 7,
    tone: PanelButtonTone.selected,
    leadingIcon: LucideIcons.plus,
    label: context.l10n.instrumentsAdd,
    // One add at a time: the button waits while the last one is saved.
    onTap: context.select<InstrumentsCubit, bool>((c) => c.state.saving)
        ? null
        : () {
            context.read<InstrumentsCubit>().openAdd();
            unawaited(showSoundDialog(context));
          },
  );
}

/// The page with no instrument: what Add instrument is for.
class _EmptyInstruments extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return PanelBox(
      width: 1852,
      height: 813,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.piano, size: 56, color: surface.panelQuiet),
            const SizedBox(height: 24),
            PanelText(
              l10n.instrumentsEmptyTitle,
              key: const Key('instruments_empty'),
              size: 30,
            ),
            const SizedBox(height: 12),
            PanelText(
              l10n.instrumentsEmptyBody,
              size: 22,
              color: surface.panelQuiet,
            ),
          ],
        ),
      ),
    );
  }
}
