import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/choose_sound_page.dart';
import 'package:segno/instruments/view/instrument_card.dart';
import 'package:segno/instruments/view/instrument_side_panels.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// The Instruments page (SEG-238, board `Instruments`): a full page under
/// its own header, with the instruments as chips beside the title, then the
/// selected instrument's Sound, Played by, Records into track and Live sound
/// blocks over its Keyboard.
class InstrumentsPage extends StatelessWidget {
  /// Creates an [InstrumentsPage].
  const new({required this.onClose, required this.onOutputs, super.key});

  /// Closes the page.
  final VoidCallback onClose;

  /// Opens Output routing (Sends to).
  final VoidCallback onOutputs;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => InstrumentsCubit(
      settings: context.read<InstrumentSettings>(),
      midi: context.read<MidiDeviceRepository>(),
      ableton: context.read<AbletonLibraryRepository?>(),
    ),
    child: _ReleaseOnPause(
      child: InstrumentsView(onClose: onClose, onOutputs: onOutputs),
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

/// The page: the header with the instruments, then the blocks.
class InstrumentsView extends StatelessWidget {
  /// Creates an [InstrumentsView].
  const new({required this.onClose, required this.onOutputs, super.key});

  /// Closes the page.
  final VoidCallback onClose;

  /// Opens Output routing.
  final VoidCallback onOutputs;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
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
      child: ColoredBox(
        color: StagePalette.band,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BoardHeader(
              title: l10n.instrumentsTitle,
              leading: BoardGlyph.close,
              leadingLabel: l10n.instrumentsClose,
              onLeading: onClose,
              middle: _InstrumentStrip(
                instruments: state.instruments,
                selectedId: selected?.id,
                sounds: state.library,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                child: selected == null
                    ? const _EmptyInstruments()
                    : _Blocks(
                        key: ValueKey(selected.id),
                        instrument: selected,
                        onOutputs: onOutputs,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The selected instrument's blocks: Sound (the widest), Played by over
/// Records into track, and Live sound, over the Keyboard.
class _Blocks extends StatelessWidget {
  const new({required this.instrument, required this.onOutputs, super.key});

  final Instrument instrument;
  final VoidCallback onOutputs;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      Expanded(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            // The board's columns, 1.25 : 1 : 1.
            Expanded(flex: 5, child: SoundBlock(instrument: instrument)),
            Expanded(
              flex: 4,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  PlayedByBlock(instrument: instrument),
                  RecordsIntoBlock(instrument: instrument),
                ],
              ),
            ),
            Expanded(
              flex: 4,
              child: LiveSoundBlock(
                instrument: instrument,
                onOutputs: onOutputs,
              ),
            ),
          ],
        ),
      ),
      KeyboardBlock(instrument: instrument),
    ],
  );
}

/// The instruments as chips, the selected one outlined white, then Add
/// instrument with a dashed outline.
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
        spacing: 10,
        children: [
          for (final instrument in instruments)
            _InstrumentChip(
              key: Key('instruments_chip_${instrument.id}'),
              name: instrument.name,
              glyph: familyOf(instrument.soundId) == SoundFamily.drums
                  ? BoardGlyph.grid
                  : BoardGlyph.wave,
              selected: instrument.id == selectedId,
              onTap: () => cubit.select(instrument.id),
            ),
          const _AddButton(),
        ],
      ),
    );
  }
}

/// One instrument's chip: its family's glyph and its name.
class _InstrumentChip extends StatelessWidget {
  const new({
    required this.name,
    required this.glyph,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String name;
  final BoardGlyph glyph;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: name,
    selected: selected,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: pressed || MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: selected
            ? StagePalette.toast
            : pressed
            ? StagePalette.buttonPressed
            : StagePalette.sheet,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? StagePalette.ink : StagePalette.edge,
          width: selected ? 3 : 2,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          BoardGlyphView(
            glyph: glyph,
            color: StagePalette.ink,
            size: 26,
            stroke: 2.2,
          ),
          BoardText(name, size: 22, weight: FontWeight.w700),
        ],
      ),
    ),
  );
}

/// Add instrument: opens Choose a sound to add one.
class _AddButton extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => BoardButton(
    key: const Key('instruments_add'),
    dashed: true,
    glyph: BoardGlyph.plus,
    label: context.l10n.instrumentsAdd,
    // One add at a time: the button waits while the last one is saved.
    onTap: context.select<InstrumentsCubit, bool>((c) => c.state.saving)
        ? null
        : () {
            context.read<InstrumentsCubit>().openAdd();
            unawaited(showChooseSound(context));
          },
  );
}

/// The page with no instrument: what Add instrument is for.
class _EmptyInstruments extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BoardBlock(
      title: l10n.instrumentsEmptyTitle,
      help: l10n.instrumentsEmptyBody,
      child: const SizedBox(key: Key('instruments_empty'), height: 0),
    );
  }
}
