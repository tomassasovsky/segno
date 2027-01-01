import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:segno/library/view/library_backup_view.dart';
import 'package:segno/library/view/library_drive_sheet.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:storage_repository/storage_repository.dart';

/// Asks the question [export] is, and hands the answer to the Audio cubit:
/// which drive, what to copy, a name that is taken, or a drive to connect.
/// Dismissing it is `Cancel`.
Future<void> askLibraryExport(
  BuildContext context,
  LibraryAudioExport export,
) async {
  final cubit = context.read<LibraryAudioCubit>();
  final l10n = context.l10n;
  switch (export) {
    case LibraryExportChoosingDrive():
      final drive = await askLibraryDrive(context);
      if (cubit.isClosed) return;
      if (drive == null) return cubit.cancelExport();
      await cubit.chooseDrive(drive);
    case LibraryExportChoosing(:final drive):
      final item = cubit.state.selected;
      if (item is! LibraryRecording) return cubit.cancelExport();
      final kind = await Navigator.of(context).push(
        LibrarySheetRoute<LibraryAudioExportKind>(
          barrierLabel: l10n.cancel,
          scrim: context.libraryPalette.audioScrim,
          centre: (112 + 1080) / 2,
          builder: (_) => LibraryCopySheet(
            drive: libraryDriveName(l10n, drive),
            parts: item.capture.masterParts.length,
          ),
        ),
      );
      if (cubit.isClosed) return;
      if (kind == null) return cubit.cancelExport();
      await cubit.export(kind, purpose: l10n.libraryAudioPurpose(item.name));
    case LibraryExportConflict(:final name):
      final policy = await showSystemSheet<ConflictPolicy>(
        context,
        builder: (_) => LibraryBackupClashSheet(
          title: l10n.libraryAudioConflictTitle,
          name: name,
          cancelKey: const Key('library_export_dialog_cancel'),
          replaceKey: const Key('library_export_replace'),
          keepBothKey: const Key('library_export_keep_both'),
        ),
      );
      if (cubit.isClosed) return;
      if (policy == null) return cubit.cancelExport();
      await cubit.resolveConflict(policy);
    case LibraryExportNeedsDrive():
      final again = await showSystemSheet<bool>(
        context,
        builder: (_) => const LibraryConnectSheet(),
      );
      if (cubit.isClosed) return;
      if (again != true) return cubit.cancelExport();
      await cubit.retryExport();
    case LibraryExportRunning():
    case LibraryExportDone():
    case LibraryExportFailed():
      break;
  }
}

/// The drive's [label], or `USB drive` when it has none.
String libraryDriveName(AppLocalizations l10n, String label) =>
    label.isEmpty ? l10n.libraryUsbDrive : label;

/// The copy sheet's frame (`LibAudioCopy`): [width] wide, its [title] in 44
/// over its [subtitle], what it asks, then its [foot], 28 apart.
class LibraryAudioSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({
    required this.title,
    required this.foot,
    required this.child,
    this.subtitle,
    this.width = 1100,
    super.key,
  });

  /// The question.
  final String title;

  /// What it is about, such as the file; or null.
  final String? subtitle;

  /// The sheet's width.
  final double width;

  /// What stands between the title and the foot.
  final Widget child;

  /// The answers.
  final List<Widget> foot;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 44),
      decoration: BoxDecoration(
        color: context.libraryPalette.sheet,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: context.stagePalette.edge, width: 2),
        boxShadow: [
          BoxShadow(
            color: context.libraryPalette.audioShadow,
            offset: const Offset(0, 30),
            blurRadius: 80,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 28,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              AppText(
                title,
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 44,
                  fontWeight: FontWeight.w700,
                  height: 1.1,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
                // The board's line box, its leading over the first line too.
                textHeightBehavior: const TextHeightBehavior(),
              ),
              if (subtitle case final subtitle?)
                AppText(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 24,
                    height: 1.4,
                    leadingDistribution: TextLeadingDistribution.even,
                  ),
                  textHeightBehavior: const TextHeightBehavior(),
                ),
            ],
          ),
          child,
          Row(children: foot),
        ],
      ),
    ),
  );
}

/// What a recording's `Copy to USB` copies (`LibAudioCopy`): the recording
/// alone, or with its tracks and DAW project. Pops the kind on `Copy` and
/// null on `Cancel`.
class LibraryCopySheet extends StatefulWidget {
  /// Creates the sheet for a recording of [parts] files going to [drive].
  const new({required this.drive, required this.parts, super.key});

  /// The drive's name.
  final String drive;

  /// How many files the recording is.
  final int parts;

  @override
  State<LibraryCopySheet> createState() => _LibraryCopySheetState();
}

class _LibraryCopySheetState extends State<LibraryCopySheet> {
  LibraryAudioExportKind _kind = LibraryAudioExportKind.recording;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryAudioSheet(
      key: const Key('library_copy_sheet'),
      title: l10n.libraryAudioCopyTitle(widget.drive),
      foot: [
        SetupButton(
          key: const Key('library_copy_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SetupButton(
          key: const Key('library_copy_start'),
          primary: true,
          label: l10n.libraryAudioCopy,
          onTap: () => Navigator.of(context).pop(_kind),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          for (final (kind, title, body) in [
            (
              LibraryAudioExportKind.recording,
              l10n.libraryAudioChooseRecording,
              l10n.libraryAudioChooseRecordingBody(widget.parts),
            ),
            (
              LibraryAudioExportKind.dawPackage,
              l10n.libraryAudioChooseDaw,
              l10n.libraryAudioChooseDawBody,
            ),
          ])
            LibraryCopyOption(
              key: Key('library_copy_${kind.name}'),
              title: title,
              body: body,
              selected: kind == _kind,
              onTap: () => setState(() => _kind = kind),
            ),
        ],
      ),
    );
  }
}

/// One choice of the copy sheet, 112 high: its [title] in 28 bold over its
/// [body]. The chosen one has a 3 px ink edge, a lighter fill and a tick in
/// a disc at its end, and eases into that in 160 ms.
class LibraryCopyOption extends StatelessWidget {
  /// Creates the choice.
  const new({
    required this.title,
    required this.body,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// What is copied.
  final String title;

  /// Which files that is.
  final String body;

  /// Whether it is chosen.
  final bool selected;

  /// Chooses it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return Semantics(
      button: true,
      selected: selected,
      label: '$title. $body',
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 14,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOut,
            height: 112,
            // The chosen edge takes its extra pixel from the padding, so the
            // words stay where they are.
            padding: EdgeInsets.symmetric(horizontal: selected ? 28 : 29),
            decoration: BoxDecoration(
              color: selected
                  ? context.stagePalette.toast
                  : context.stagePalette.sheet,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected
                    ? context.stagePalette.ink
                    : context.stagePalette.edge,
                width: selected ? 3 : 2,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 6,
                    children: [
                      AppText(
                        title,
                        style: TextStyle(
                          color: context.stagePalette.ink,
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      AppText(
                        body,
                        style: TextStyle(
                          color: context.stagePalette.muted,
                          fontSize: 22,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                AnimatedOpacity(
                  duration: duration,
                  opacity: selected ? 1 : 0,
                  child: const LibraryTickDisc(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The boards' tick disc: a chosen option, a finished copy.
class LibraryTickDisc extends StatelessWidget {
  /// Creates the disc.
  const new({this.size = 36, super.key});

  /// Its width; the tick in it is the same in each.
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: context.stagePalette.ink,
      shape: BoxShape.circle,
    ),
    child: LibraryGlyphView(
      glyph: LibraryGlyph.tick,
      color: context.stagePalette.band,
      size: 20,
      stroke: 3,
    ),
  );
}

/// No drive to copy to: pops true on `Try again`, null on `Cancel`.
class LibraryConnectSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return QuestionSheet(
      key: const Key('library_export_connect'),
      title: l10n.libraryConnectUsb,
      body: l10n.libraryAudioConnectBody,
      cancelKey: const Key('library_export_dialog_cancel'),
      answers: [
        SystemButton(
          key: const Key('library_export_try_again'),
          primary: true,
          label: l10n.libraryAudioTryAgain,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
