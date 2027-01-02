import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:performance_repository/performance_repository.dart'
    show performanceCaptureSlug;
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:segno/library/view/library_audio_sheets.dart';
import 'package:segno/library/view/library_eject.dart';
import 'package:segno/library/view/library_list.dart';
import 'package:segno/library/view/library_preview_card.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/library/view/use_in_loop_sheet.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';

/// Library > Audio (`LibAudio`, SEG-244): the finished performances or the
/// saved sessions' mixdowns in the Sessions list's layout, and the selected
/// one beside them.
///
/// A copy's questions open as sheets; its progress and its end stand in the
/// selected item's own foot, so the list stays usable.
class LibraryAudioTab extends StatefulWidget {
  /// Creates the Audio tab.
  const new({super.key});

  @override
  State<LibraryAudioTab> createState() => _LibraryAudioTabState();
}

class _LibraryAudioTabState extends State<LibraryAudioTab> {
  /// The file the side showed last.
  String? _shown;

  @override
  void initState() {
    super.initState();
    // A copy can come to a question while Sessions shows; it is asked when
    // Audio shows again.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final audio = context.read<LibraryAudioCubit>().state;
      _shown = audio.selectedKey;
      final export = audio.export;
      if (export != null) unawaited(askLibraryExport(context, export));
    });
  }

  @override
  Widget build(BuildContext context) => MultiBlocListener(
    listeners: [
      BlocListener<LibraryAudioCubit, LibraryAudioState>(
        listenWhen: (previous, current) =>
            previous.selectedKey != current.selectedKey,
        listener: (context, state) {
          // Gone with its drive: the side says how its copy ended.
          if (state.unlisted is LibraryDriveGone) return;
          context.read<LibraryBackingCubit>().dismiss(_shown);
          context.read<LibraryLoopCubit>().dismiss(_shown);
          _shown = state.selectedKey;
        },
      ),
      // What a pulled drive left undone is read, or the drive is in again.
      BlocListener<LibraryAudioCubit, LibraryAudioState>(
        listenWhen: (previous, current) =>
            current.unlisted is! LibraryDriveGone &&
            (previous.folder != current.folder ||
                previous.drives.length < current.drives.length),
        listener: (context, _) {
          context.read<LibraryBackingCubit>().dismiss(null);
          context.read<LibraryLoopCubit>().dismiss(null);
        },
      ),
      // Each has copied a drive's file in, perhaps with the drive gone since.
      BlocListener<LibraryLoopCubit, LibraryLoopState>(
        listenWhen: (previous, current) =>
            previous is LibraryLoopLoading &&
            previous.drive != null &&
            (current is! LibraryLoopLoading || current.drive == null),
        listener: (context, _) =>
            unawaited(context.read<LibraryAudioCubit>().refreshImported()),
      ),
      BlocListener<LibraryBackingCubit, LibraryBackingState>(
        listenWhen: (previous, current) =>
            previous is LibraryBackingRunning &&
            current is! LibraryBackingRunning,
        listener: (context, _) =>
            unawaited(context.read<LibraryAudioCubit>().refreshImported()),
      ),
      BlocListener<LibraryAudioCubit, LibraryAudioState>(
        listenWhen: (previous, current) =>
            previous.export.runtimeType != current.export.runtimeType &&
            current.export != null,
        listener: (context, state) {
          if (state.export case LibraryExportRunning(:final generation?)) {
            // New files go to it: why it did not eject before is old.
            context.read<StorageCubit>().forgetEjectFailure(generation);
          }
          unawaited(askLibraryExport(context, state.export!));
        },
      ),
    ],
    child: const Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LibraryListFrame(
          chips: LibraryAudioChips(),
          headings: LibraryAudioHeadings(),
          rows: LibraryAudioRows(),
        ),
        Expanded(child: LibraryAudioSide()),
      ],
    ),
  );
}

/// The header's `Search audio`.
class LibraryAudioSearch extends StatelessWidget {
  /// Creates the field.
  const new({super.key});

  @override
  Widget build(BuildContext context) => LibrarySearchField(
    key: const Key('library_audio_search'),
    label: context.l10n.librarySearchAudio,
    query: context.select<LibraryAudioCubit, String>((c) => c.state.query),
    onSearch: context.read<LibraryAudioCubit>().search,
  );
}

/// `Performances`, `Session exports`, `Saved audio`, `Imported` once it holds a
/// file or a drive is in, and `USB` while a drive is in. Large text can need
/// more than the width, so they scroll.
class LibraryAudioChips extends StatelessWidget {
  /// Creates the chips.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final folder = context.select<LibraryAudioCubit, LibraryAudioFolder>(
      (c) => c.state.folder,
    );
    final hasDrive = context.select<LibraryAudioCubit, bool>(
      (c) => c.state.drives.isNotEmpty,
    );
    final hasImported = context.select<LibraryAudioCubit, bool>(
      (c) => c.state.imported.isNotEmpty,
    );
    final cubit = context.read<LibraryAudioCubit>();
    return SizedBox(
      height: LibraryChip.height,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 10,
          children: [
            for (final (value, label) in [
              (LibraryAudioFolder.performances, l10n.libraryAudioPerformances),
              (LibraryAudioFolder.sessions, l10n.libraryAudioSessionExports),
              (LibraryAudioFolder.saved, l10n.librarySavedAudio),
              // An open list keeps its chip.
              if (hasImported ||
                  hasDrive ||
                  folder == LibraryAudioFolder.imported)
                (LibraryAudioFolder.imported, l10n.libraryImported),
              if (hasDrive) (LibraryAudioFolder.drive, l10n.libraryAudioUsb),
            ])
              LibraryChip(
                key: Key('library_audio_folder_${value.name}'),
                label: label,
                selected: value == folder,
                onTap: () => cubit.openFolder(value),
              ),
          ],
        ),
      ),
    );
  }
}

const double _lengthWidth = 120;
const double _whenWidth = 220;

/// Name, Length, and Recorded over performances, Imported over the files that
/// came from a drive, Type over a drive's own, or Saved over the others.
class LibraryAudioHeadings extends StatelessWidget {
  /// Creates the headings.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final folder = context.select<LibraryAudioCubit, LibraryAudioFolder>(
      (c) => c.state.folder,
    );
    return LibraryListHeadings(
      name: l10n.libraryColumnName,
      columns: [
        (_lengthWidth, l10n.libraryAudioColumnLength),
        (
          _whenWidth,
          switch (folder) {
            LibraryAudioFolder.performances => l10n.libraryAudioColumnRecorded,
            LibraryAudioFolder.sessions ||
            LibraryAudioFolder.saved => l10n.libraryColumnSaved,
            LibraryAudioFolder.imported => l10n.libraryColumnImported,
            LibraryAudioFolder.drive => l10n.libraryAudioColumnType,
          },
        ),
      ],
    );
  }
}

/// Each row's height, its gap included.
const double _rowExtent = 92;

/// The list's rows, or one line when it has none to show. A file that is
/// selected is scrolled into view.
class LibraryAudioRows extends StatefulWidget {
  /// Creates the rows.
  const new({super.key});

  @override
  State<LibraryAudioRows> createState() => _LibraryAudioRowsState();
}

class _LibraryAudioRowsState extends State<LibraryAudioRows> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // The Library can open on a recording that is selected already.
    _reveal();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Brings the selected row into view, once the list that holds it is laid
  /// out.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients) return;
    final state = context.read<LibraryAudioCubit>().state;
    final at = state.items.indexWhere((i) => i.key == state.selectedKey);
    if (at < 0) return;
    final position = _scroll.position;
    final top = at * _rowExtent;
    final bottom = top + _rowExtent - position.viewportDimension;
    if (position.pixels > top) {
      _scroll.jumpTo(top);
    } else if (position.pixels < bottom) {
      _scroll.jumpTo(bottom);
    }
  });

  @override
  Widget build(BuildContext context) =>
      BlocListener<LibraryAudioCubit, LibraryAudioState>(
        listenWhen: (previous, current) =>
            previous.selectedKey != current.selectedKey &&
            current.selectedKey != null,
        listener: (_, _) => _reveal(),
        child: LibraryAudioRowList(controller: _scroll),
      );
}

/// The rows of [LibraryAudioRows], scrolled by [controller].
class LibraryAudioRowList extends StatelessWidget {
  /// Creates the list.
  const new({required this.controller, super.key});

  /// Scrolls the rows.
  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LibraryAudioCubit>().state;
    if (state.loadFailed) return const LibraryAudioLoadFailed();
    final items = state.items;
    if (items.isEmpty) {
      final drives = [
        for (final drive in state.drives) libraryDriveName(l10n, drive.label),
      ].join(', ');
      return LibraryListNotice(switch (state.folder) {
        LibraryAudioFolder.drive when state.readingDrives =>
          l10n.libraryDriveAudioReading(drives),
        _ when state.query.trim().isNotEmpty => l10n.libraryAudioNoMatches,
        LibraryAudioFolder.drive => l10n.libraryDriveAudioEmpty(drives),
        _ => l10n.libraryAudioEmpty,
      }, textKey: const Key('library_audio_empty'));
    }
    final cubit = context.read<LibraryAudioCubit>();
    return ListView.builder(
      key: Key('library_audio_rows_${state.folder.name}'),
      controller: controller,
      padding: EdgeInsets.zero,
      itemExtent: _rowExtent,
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: switch (item) {
            LibraryDriveAudio() => LibraryDriveRow(
              key: Key('library_audio_row_${item.key}'),
              item: item,
              selected: item.key == state.selectedKey,
            ),
            _ => LibraryAudioRow(
              key: Key('library_audio_row_${item.key}'),
              item: item,
              selected: item.key == state.selectedKey,
              onTap: () => unawaited(cubit.select(item)),
            ),
          },
        );
      },
    );
  }
}

/// The lists could not be read: says so, and `Try again` reads them again.
class LibraryAudioLoadFailed extends StatelessWidget {
  /// Creates the notice.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: LibraryListNotice(
            l10n.libraryAudioLoadFailed,
            textKey: const Key('library_audio_load_failed'),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          child: SetupButton(
            key: const Key('library_audio_load_again'),
            label: l10n.libraryAudioTryAgain,
            onTap: () => unawaited(context.read<LibraryAudioCubit>().load()),
          ),
        ),
      ],
    );
  }
}

/// One file's row: its name, `RECOVERED` on a take saved after a crash, its
/// length and its day. A tap selects it.
class LibraryAudioRow extends StatelessWidget {
  /// Creates the row of [item].
  const new({
    required this.item,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The file.
  final LibraryAudioItem item;

  /// Whether it is the one shown beside the list.
  final bool selected;

  /// Selects it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    final (recovered, at) = switch (item) {
      LibraryRecording(:final capture) => (
        capture.recovered,
        capture.startedAt,
      ),
      LibraryMixdown(:final session) => (false, session.modifiedAt),
      LibrarySavedAudio(:final file) => (false, file.savedAt),
      LibraryImported(:final asset) => (false, asset.importedAt),
      LibraryDriveAudio() => (false, null),
    };
    final tag = recovered ? context.l10n.libraryAudioRecovered : null;
    final length = audioClock(item.duration);
    final day = dayColumnLabel(context, at);
    return LibraryListRow(
      name: item.name,
      tag: tag,
      selected: selected,
      onTap: onTap,
      value: [?tag, length, day].join(', '),
      columns: [
        (_lengthWidth, LibraryFigure(length)),
        (_whenWidth, LibraryWhen(day)),
      ],
    );
  }
}

/// The row of a file on a drive: its name, its length and its type, or why it
/// cannot be used. Its length is read once the row shows.
class LibraryDriveRow extends StatefulWidget {
  /// Creates the row of [item].
  const new({required this.item, required this.selected, super.key});

  /// The file.
  final LibraryDriveAudio item;

  /// Whether it is the one shown beside the list.
  final bool selected;

  @override
  State<LibraryDriveRow> createState() => _LibraryDriveRowState();
}

class _LibraryDriveRowState extends State<LibraryDriveRow> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<LibraryAudioCubit>().measure(widget.item));
  }

  @override
  void didUpdateWidget(LibraryDriveRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The same name, on a drive that was put in again.
    if (widget.item != oldWidget.item) {
      unawaited(context.read<LibraryAudioCubit>().measure(widget.item));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final item = widget.item;
    final refusal = switch (item.problem) {
      LibraryFileProblem.unreadable => l10n.libraryDriveAudioUnreadable,
      LibraryFileProblem.format => l10n.libraryDriveAudioFormat,
      LibraryFileProblem.tooLong => l10n.libraryDriveAudioTooLong,
      null => null,
    };
    final length = item.unmeasured ? '' : audioClock(item.duration);
    return LibraryListRow(
      name: item.name,
      selected: widget.selected,
      refusal: refusal,
      onTap: refusal == null
          ? () => unawaited(context.read<LibraryAudioCubit>().select(item))
          : null,
      value: refusal ?? [if (!item.unmeasured) length, item.format].join(', '),
      columns: [
        (_lengthWidth, LibraryFigure(length)),
        (_whenWidth, LibraryWhen(item.format)),
      ],
    );
  }
}

/// `m:ss`, or `h:mm:ss` from an hour.
String audioClock(Duration d) {
  final s = d.inSeconds;
  final hours = s ~/ 3600;
  final mm = (s % 3600 ~/ 60).toString();
  final ss = (s % 60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:${mm.padLeft(2, '0')}:$ss' : '$mm:$ss';
}

/// The selected file, beside the list; or a line asking to choose one.
class LibraryAudioSide extends StatelessWidget {
  /// Creates the side.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final item = context.select<LibraryAudioCubit, LibraryAudioItem?>(
      (c) => c.state.selected,
    );
    final folder = context.select<LibraryAudioCubit, LibraryAudioFolder>(
      (c) => c.state.folder,
    );
    final unlisted = context.select<LibraryAudioCubit, LibraryUnlisted?>(
      (c) => c.state.unlisted,
    );
    final lostByLoop = context.select<LibraryLoopCubit, String?>(
      (c) => c.state.lostDrive,
    );
    final lostByBacking = context.select<LibraryBackingCubit, String?>(
      (c) => c.state.lostDrive,
    );
    final gone = switch (unlisted) {
      LibraryDriveGone() => unlisted,
      null => switch (lostByLoop ?? lostByBacking) {
        final drive? => LibraryDriveGone(drive),
        null => null,
      },
      _ => null,
    };
    final l10n = context.l10n;
    return Padding(
      key: const Key('library_audio_side'),
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 32),
      child: item == null && gone != null
          ? LibraryDriveGoneNotice(gone: gone)
          : item == null
          ? LibraryPreviewNotice(switch (unlisted) {
              LibraryRecordingOnDrive(:final drive?) =>
                l10n.libraryRecordingOnDrive(libraryDriveName(l10n, drive)),
              LibraryRecordingOnDrive() => l10n.libraryRecordingDriveGone,
              LibraryRecordingGone() => l10n.libraryRecordingGone,
              _ => switch (folder) {
                LibraryAudioFolder.performances ||
                LibraryAudioFolder.sessions => l10n.libraryAudioNoSelection,
                LibraryAudioFolder.saved ||
                LibraryAudioFolder.imported ||
                LibraryAudioFolder.drive => l10n.librarySavedAudioNoSelection,
              },
            }, textKey: const Key('library_audio_no_selection'))
          // One file's foot does not turn into another's.
          : LibraryAudioDetail(key: ValueKey(item.key), item: item),
    );
  }
}

/// Beside the list once the drive whose files showed is gone: that it is, and
/// how the load or the copy of its file goes on or ended, which has no foot
/// to say it in any more.
class LibraryDriveGoneNotice extends StatelessWidget {
  /// Creates the notice for [gone].
  const new({required this.gone, super.key});

  /// The drive, and the files that went with it.
  final LibraryDriveGone gone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.select<TracksCubit, List<String>>(
      (c) => c.state.names,
    );
    final loop = switch (context.watch<LibraryLoopCubit>().state) {
      LibraryLoopLoading(:final key, drive: null, :final track)
          when gone.files.contains(key) =>
        l10n.useInLoopLoading(l10n.trackName(names, track)),
      LibraryLoopLoaded(:final key, :final track)
          when gone.files.contains(key) =>
        l10n.useInLoopLoaded(l10n.trackName(names, track)),
      LibraryLoopFailed(:final key, :final track, :final lostDrive)
          when lostDrive == gone.drive || gone.files.contains(key) =>
        l10n.useInLoopFailed(l10n.trackName(names, track)),
      _ => null,
    };
    final backing = switch (context.watch<LibraryBackingCubit>().state) {
      LibraryBackingDone(:final key, :final loaded)
          when gone.files.contains(key) =>
        loaded ? l10n.libraryBackingLoaded : l10n.libraryBackingAdded,
      LibraryBackingFailed(:final key, :final lostDrive, added: false)
          when lostDrive == gone.drive || gone.files.contains(key) =>
        l10n.libraryBackingNotCopied,
      _ => null,
    };
    return Semantics(
      liveRegion: true,
      child: LibraryPreviewNotice(
        [
          l10n.libraryDriveAudioGone(libraryDriveName(l10n, gone.drive)),
          ?loop,
          ?backing,
        ].join('\n'),
        textKey: const Key('library_audio_no_selection'),
      ),
    );
  }
}

/// The selected file: its name, its facts with Listen, its waveform, that
/// it stays on the console, and its foot.
class LibraryAudioDetail extends StatelessWidget {
  /// Creates the side of [item].
  const new({required this.item, super.key});

  /// The file.
  final LibraryAudioItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppText(
          item.name,
          key: const Key('library_audio_name'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.stagePalette.ink,
            fontSize: 48,
            fontWeight: FontWeight.w800,
            height: 1.1,
            leadingDistribution: TextLeadingDistribution.even,
          ),
          // The board's line box, its leading over the first line too.
          textHeightBehavior: const TextHeightBehavior(),
        ),
        const SizedBox(height: 24),
        LibraryAudioFacts(item: item),
        const SizedBox(height: 24),
        const LibraryAudioWave(),
        const SizedBox(height: 24),
        AppText(switch (item) {
          LibraryRecording() => l10n.libraryAudioRecordingKept,
          LibraryMixdown() => l10n.libraryAudioSessionKept,
          LibrarySavedAudio() => l10n.librarySavedAudioKept,
          LibraryImported() => l10n.libraryImportedKept,
          LibraryDriveAudio(:final drive) => l10n.libraryDriveAudioKept(
            libraryDriveName(l10n, drive),
          ),
        }, style: _line(context)),
        const LibraryAudioListenLine(),
        const Spacer(),
        LibraryAudioFoot(item: item),
      ],
    );
  }
}

TextStyle _line(BuildContext context) =>
    TextStyle(color: context.stagePalette.muted, fontSize: 22, height: 1.4);

/// `1:23 long`, `WAV file` and Listen. The length of a file on a drive comes
/// once it is read.
class LibraryAudioFacts extends StatelessWidget {
  /// Creates the facts of [item].
  const new({required this.item, super.key});

  /// The file.
  final LibraryAudioItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final item = this.item;
    final length = audioClock(item.duration);
    final parts = item is LibraryRecording
        ? item.capture.masterParts.length
        : 1;
    final style = TextStyle(
      color: context.stagePalette.muted,
      fontSize: 24,
      height: 1.2,
    );
    return Row(
      children: [
        if (item is! LibraryDriveAudio || !item.unmeasured) ...[
          LibraryStrongText(
            key: const Key('library_audio_duration'),
            text: l10n.libraryAudioLong(length),
            strong: length,
            style: style,
          ),
          const SizedBox(width: 32),
        ],
        Expanded(
          child: LibraryStrongText(
            key: const Key('library_audio_kind'),
            text: parts > 1
                ? l10n.libraryAudioWavFiles(item.format, parts)
                : l10n.libraryAudioWavFile(item.format),
            strong: item.format,
            style: style,
          ),
        ),
        const SizedBox(width: 16),
        LibraryAudioListen(item: item),
      ],
    );
  }
}

/// Listen, and Stop while it plays, with how far it has played before it.
class LibraryAudioListen extends StatelessWidget {
  /// Creates the control for [item].
  const new({required this.item, super.key});

  /// The file.
  final LibraryAudioItem item;

  static String _at(int frames, int rate) =>
      audioClock(Duration(seconds: rate > 0 ? frames ~/ rate : 0));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final preview = context.select<LibraryAudioCubit, LibraryAudioPreview?>(
      (c) => c.state.preview,
    );
    final playing = preview != null && preview.key == item.key;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (playing && !preview.starting) ...[
          AppText(
            l10n.libraryListenProgress(
              _at(preview.position, preview.sampleRate),
              _at(preview.frames, preview.sampleRate),
            ),
            key: const Key('library_audio_progress'),
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 24,
              height: 1.2,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 20),
        ],
        LibraryListenButton(
          key: const Key('library_audio_preview'),
          playing: playing,
          onTap: () => unawaited(context.read<LibraryAudioCubit>().preview()),
        ),
      ],
    );
  }
}

/// The outlined Listen button: a triangle and `Listen`, which fade into a
/// square and `Stop` while it plays. It is as wide as the longer of the two.
class LibraryListenButton extends StatelessWidget {
  /// Creates the button.
  const new({required this.playing, required this.onTap, super.key});

  /// Whether it stops rather than plays.
  final bool playing;

  /// Plays or stops.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : SetupMorphButton.duration;
    return Semantics(
      button: true,
      label: playing ? l10n.libraryListenStop : l10n.libraryListen,
      excludeSemantics: true,
      child: SetupFocusable(
        onActivate: onTap,
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: context.stagePalette.edge, width: 2),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              for (final stop in [false, true])
                AnimatedOpacity(
                  duration: duration,
                  // One word is gone before the other comes.
                  curve: stop == playing
                      ? const Interval(0.5, 1)
                      : const Interval(0, 0.5),
                  opacity: stop == playing ? 1 : 0,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 13,
                    children: [
                      CustomPaint(
                        size: const Size(15, 16),
                        painter: LibraryListenGlyph(
                          stop: stop,
                          libraryPalette: context.libraryPalette,
                        ),
                      ),
                      AppText(
                        stop ? l10n.libraryListenStop : l10n.libraryListen,
                        maxLines: 1,
                        style: TextStyle(
                          color: context.libraryPalette.figure,
                          fontSize: 23,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The outlined triangle of Listen, or the square of Stop.
class LibraryListenGlyph extends CustomPainter {
  /// Creates the painter.
  const new({required this.stop, required this.libraryPalette});

  final LibraryPalette libraryPalette;

  /// Whether it is the square.
  final bool stop;

  @override
  void paint(Canvas canvas, Size size) {
    final box = (Offset.zero & size).deflate(1);
    final path = stop
        ? (Path()..addRect(
            Rect.fromCenter(center: box.center, width: 13, height: 13),
          ))
        : (Path()
            ..moveTo(box.left, box.top)
            ..lineTo(box.right, box.center.dy)
            ..lineTo(box.left, box.bottom)
            ..close());
    canvas.drawPath(
      path,
      Paint()
        ..color = libraryPalette.figure
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(LibraryListenGlyph oldDelegate) =>
      oldDelegate.stop != stop || oldDelegate.libraryPalette != libraryPalette;
}

/// The waveform's card, 300 high: the selected file's peaks as rounded bars.
class LibraryAudioWave extends StatelessWidget {
  /// Creates the card.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final peaks = context.select<LibraryAudioCubit, List<double>?>(
      (c) => c.state.peaks,
    );
    return Container(
      height: 300,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 26),
      decoration: BoxDecoration(
        color: context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.libraryPalette.cardEdge, width: 2),
      ),
      child: peaks == null
          ? null
          : Center(
              child: SizedBox(
                width: LibraryAudioCubit.peakCount * LibraryWavePainter.step,
                height: 240,
                child: CustomPaint(
                  key: const Key('library_audio_peaks'),
                  painter: LibraryWavePainter(
                    peaks,
                    libraryPalette: context.libraryPalette,
                  ),
                ),
              ),
            ),
    );
  }
}

/// Paints peaks (0 to 1) as bars 5 wide and 8 apart, mirrored about the
/// middle.
class LibraryWavePainter extends CustomPainter {
  /// Creates the painter for [peaks].
  const new(this.peaks, {required this.libraryPalette});

  final LibraryPalette libraryPalette;

  /// Absolute peaks across the file, left to right.
  final List<double> peaks;

  /// From one bar to the next.
  static const double step = 8;

  static const double _bar = 5;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = libraryPalette.wave;
    final middle = size.height / 2;
    for (final (i, peak) in peaks.indexed) {
      final height = peak.clamp(0.0, 1.0) * size.height;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(i * step + 1 + _bar / 2, middle),
            width: _bar,
            // Silence is a dot.
            height: height < _bar ? _bar : height,
          ),
          const Radius.circular(_bar / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(LibraryWavePainter oldDelegate) =>
      !identical(oldDelegate.peaks, peaks) ||
      oldDelegate.libraryPalette != libraryPalette;
}

/// Why Listen did not start.
String listenRefusal(AppLocalizations l10n, LibraryListenRefusal refusal) =>
    switch (refusal) {
      LibraryListenRefusal.unplayable => l10n.libraryListenFailed,
      LibraryListenRefusal.noDevice => l10n.libraryListenNoDevice,
      LibraryListenRefusal.performanceArmed => l10n.libraryListenRecording,
      LibraryListenRefusal.busy => l10n.libraryListenBusy,
    };

/// Why Listen did not start, or that it plays only the first minutes.
class LibraryAudioListenLine extends StatelessWidget {
  /// Creates the line.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (refusal, truncated) = context
        .select<LibraryAudioCubit, (LibraryListenRefusal?, bool)>(
          (c) => (c.state.previewRefusal, c.state.preview?.truncated ?? false),
        );
    final failure = refusal == null ? null : listenRefusal(l10n, refusal);
    final text = failure ?? (truncated ? l10n.libraryListenTruncated : null);
    if (text == null) return const SizedBox.shrink();
    return Semantics(
      liveRegion: true,
      child: AppText(
        text,
        key: const Key('library_audio_listen_line'),
        style: failure == null
            ? _line(context)
            : _line(context).copyWith(color: context.libraryPalette.failure),
      ),
    );
  }
}

/// The foot of the selected file: its actions; while it is copied, the
/// progress and Cancel (`LibAudioCopying`); then where the copy is, Done and
/// Eject (`LibAudioCopied`). A load into a track shows the same way
/// (`LibUseLoading`, `LibUseLoaded`).
///
/// `Copy to USB`, `Cancel` and `Done` are one button that turns into the
/// next. What stands over it and beside it fades out and in around that,
/// anchored at the bottom, so nothing above the foot moves.
class LibraryAudioFoot extends StatelessWidget {
  /// Creates the foot of [item].
  const new({required this.item, super.key});

  /// The file.
  final LibraryAudioItem item;

  void _copy(BuildContext context, LibraryAudioExportKind kind) => unawaited(
    context.read<LibraryAudioCubit>().export(
      kind,
      purpose: context.l10n.libraryAudioPurpose(item.name),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LibraryAudioCubit>();
    final state = context.watch<LibraryAudioCubit>().state;
    final export = state.selectedExport;
    final busy = state.otherRunning != null;
    final adding = context.select<LibraryBackingCubit, bool>(
      (c) => c.state.holds(item.key),
    );
    final loop = context.watch<LibraryLoopCubit>().state;
    final trackNames = context.select<TracksCubit, List<String>>(
      (c) => c.state.names,
    );
    final (key, status, side) = switch ((export, loop)) {
      (_, LibraryLoopLoading(:final track, :final drive, :final fraction))
          when loop.holds(item.key) =>
        (
          'loading',
          LibraryCopyProgress(
            text: drive == null
                ? l10n.useInLoopLoading(l10n.trackName(trackNames, track))
                : l10n.libraryDriveAudioCopying(libraryDriveName(l10n, drive)),
            fraction: fraction,
          ),
          const SizedBox.shrink(),
        ),
      (_, LibraryLoopLoaded(:final key, :final track)) when key == item.key => (
        'loaded',
        LibraryDoneLine(
          key: const Key('library_loop_loaded'),
          child: Semantics(
            liveRegion: true,
            child: AppText(
              l10n.useInLoopLoaded(l10n.trackName(trackNames, track)),
              style: _status(context),
            ),
          ),
        ),
        const SizedBox.shrink(),
      ),
      (final LibraryExportRunning export, _) => (
        'copying',
        LibraryCopyProgress(
          text: switch (export.drive) {
            final drive? => l10n.libraryAudioCopying(
              libraryDriveName(l10n, drive),
            ),
            null => l10n.libraryAudioRenderingStems,
          },
          fraction: export.fraction,
        ),
        const SizedBox.shrink(),
      ),
      (final LibraryExportDone export, _) => (
        'copied',
        LibraryCopyDone(export: export),
        Align(
          alignment: Alignment.centerLeft,
          child: LibraryEjectButton(generation: export.generation),
        ),
      ),
      _ => (
        'actions',
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!item.fromDrive) LibraryAudioLine(item: item),
            LibraryBackingLine(item: item),
            LibraryLoopLine(item: item),
            if (!item.fromDrive) LibraryAudioUseActions(item: item),
          ],
        ),
        item.fromDrive
            ? Align(
                alignment: Alignment.centerLeft,
                child: LibraryUseAsBackingButton(item: item),
              )
            : LibraryAudioSideActions(
                item: item,
                onDawProject: busy || adding
                    ? null
                    : () => unawaited(cubit.writeProject()),
                onCopyStems: busy
                    ? null
                    : () => _copy(context, LibraryAudioExportKind.stems),
              ),
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LibraryFootSwitcher(
          child: KeyedSubtree(key: ValueKey('status_$key'), child: status),
        ),
        Row(
          children: [
            switch ((export, loop)) {
              (_, LibraryLoopLoading(:final cancelling))
                  when loop.holds(item.key) =>
                SetupMorphButton(
                  key: const Key('library_audio_main'),
                  label: l10n.cancel,
                  onTap: cancelling
                      ? null
                      : context.read<LibraryLoopCubit>().cancel,
                ),
              (_, LibraryLoopLoaded(:final key)) when key == item.key =>
                SetupMorphButton(
                  key: const Key('library_audio_main'),
                  primary: true,
                  label: l10n.libraryAudioDone,
                  onTap: () => context.read<LibraryLoopCubit>().dismiss(key),
                ),
              (LibraryExportRunning(:final cancelling), _) => SetupMorphButton(
                key: const Key('library_audio_main'),
                label: l10n.cancel,
                onTap: cancelling ? null : cubit.cancelExport,
              ),
              (LibraryExportDone(), _) => SetupMorphButton(
                key: const Key('library_audio_main'),
                primary: true,
                label: l10n.libraryAudioDone,
                onTap: cubit.dismissExport,
              ),
              _ when item.fromDrive => SetupMorphButton(
                key: const Key('library_audio_main'),
                primary: true,
                label: l10n.useInLoop,
                onTap:
                    loop is LibraryLoopLoading || adding || item.sampleRate <= 0
                    ? null
                    : () => unawaited(useInLoop(context, item)),
              ),
              _ => SetupMorphButton(
                key: const Key('library_audio_main'),
                primary: true,
                label: l10n.libraryAudioExportUsb,
                onTap: busy
                    ? null
                    : switch (item) {
                        LibraryRecording() => cubit.askWhatToCopy,
                        LibraryMixdown() => () => _copy(
                          context,
                          LibraryAudioExportKind.mixdown,
                        ),
                        LibrarySavedAudio() => () => _copy(
                          context,
                          LibraryAudioExportKind.savedAudio,
                        ),
                        LibraryImported() || LibraryDriveAudio() => null,
                      },
              ),
            },
            const SizedBox(width: 12),
            Expanded(
              child: LibraryFootSwitcher(
                child: KeyedSubtree(key: ValueKey('side_$key'), child: side),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Swaps what stands in the foot over the main button's 160 ms: the old
/// fades out in the first half, the new in over the second. At once with
/// reduced motion.
class LibraryFootSwitcher extends StatelessWidget {
  /// Creates the switcher showing [child].
  const new({required this.child, super.key});

  /// What stands there now, keyed by what it is.
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : SetupMorphButton.duration,
    switchInCurve: const Interval(0.5, 1),
    switchOutCurve: const Interval(0.5, 1),
    layoutBuilder: (current, previous) => Stack(
      alignment: Alignment.bottomLeft,
      children: [
        for (final old in previous) IgnorePointer(child: old),
        ?current,
      ],
    ),
    child: child,
  );
}

/// The row over `Copy to USB`: `Use as backing`, `Use in loop`, and a
/// recording's `Rename`.
class LibraryAudioUseActions extends StatelessWidget {
  /// Creates the row of [item].
  const new({required this.item, super.key});

  /// The file.
  final LibraryAudioItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // What holds the take from Delete holds it from a rename.
    final held = context.select<LibraryAudioCubit, bool>(
      (c) => c.state.deleteBlockedBy != null,
    );
    final adding = context.select<LibraryBackingCubit, bool>(
      (c) => c.state.holds(item.key),
    );
    final loading = context.select<LibraryLoopCubit, bool>(
      (c) => c.state is LibraryLoopLoading,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        spacing: 12,
        children: [
          LibraryUseAsBackingButton(item: item, held: held),
          SetupButton(
            key: const Key('library_audio_use_in_loop'),
            label: l10n.useInLoop,
            // A take whose manifest gives no sample rate has no known length.
            onTap: held || loading || adding || item.sampleRate <= 0
                ? null
                : () => unawaited(useInLoop(context, item)),
          ),
          if (item is LibraryRecording)
            SetupButton(
              key: const Key('library_audio_rename'),
              label: l10n.sessionRename,
              onTap: held || adding
                  ? null
                  : () => unawaited(renameLibraryRecording(context)),
            ),
        ],
      ),
    );
  }
}

/// `Use as backing` on [item].
class LibraryUseAsBackingButton extends StatelessWidget {
  /// Creates the button for [item].
  const new({required this.item, this.held = false, super.key});

  /// The file.
  final LibraryAudioItem item;

  /// Whether something else holds the file.
  final bool held;

  /// Asks before it stops a backing file that plays.
  Future<void> _useAsBacking(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<LibraryBackingCubit>();
    final playing = cubit.playing;
    if (playing != null &&
        !await showConfirmSheet(
          context,
          title: l10n.libraryBackingReplaceTitle,
          body: l10n.libraryBackingReplaceBody(playing.name, item.name),
          confirmLabel: l10n.libraryBackingReplace,
        )) {
      return;
    }
    await cubit.use(item, replacing: playing?.digest);
  }

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    final running = context.select<LibraryBackingCubit, bool>(
      (c) => c.state is LibraryBackingRunning,
    );
    final loading = context.select<LibraryLoopCubit, bool>(
      (c) => c.state.holds(item.key),
    );
    return SetupButton(
      key: const Key('library_audio_use_as_backing'),
      label: context.l10n.libraryUseAsBacking,
      onTap:
          held ||
              running ||
              loading ||
              (item is LibraryDriveAudio && item.unmeasured)
          ? null
          : () => unawaited(_useAsBacking(context)),
    );
  }
}

/// The line over the actions about `Use as backing`: that a file is being
/// added, that this one is loaded, or why it is not.
class LibraryBackingLine extends StatelessWidget {
  /// Creates the line for [item].
  const new({required this.item, super.key});

  /// The selected file.
  final LibraryAudioItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LibraryBackingCubit>().state;
    final (text, failed) = switch (state) {
      LibraryBackingRunning(:final name) => (
        l10n.libraryBackingAdding(name),
        false,
      ),
      LibraryBackingDone(:final key, :final loaded) when key == item.key => (
        loaded ? l10n.libraryBackingLoaded : l10n.libraryBackingAdded,
        false,
      ),
      LibraryBackingFailed(:final key, :final reason, added: true)
          when key == item.key =>
        (
          switch (reason) {
            BackingFailureReason.notRunning => l10n.libraryBackingAddedNoDevice,
            BackingFailureReason.noMemory => l10n.libraryBackingAddedNoMemory,
            _ => l10n.libraryBackingAddedNotLoaded,
          },
          true,
        ),
      LibraryBackingFailed(:final key, :final reason) when key == item.key => (
        switch (reason) {
          BackingFailureReason.tooLong => l10n.libraryBackingTooLong,
          BackingFailureReason.storage => l10n.libraryBackingNotCopied,
          BackingFailureReason.busy => l10n.libraryAudioExportBusy,
          _ => l10n.libraryBackingFailed,
        },
        true,
      ),
      LibraryBackingFailed(:final lostDrive?) => (
        '${l10n.libraryDriveAudioGone(libraryDriveName(l10n, lostDrive))} '
            '${l10n.libraryBackingNotCopied}',
        true,
      ),
      _ => (null, false),
    };
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Semantics(
        liveRegion: true,
        child: AppText(
          text,
          key: const Key('library_backing_line'),
          style: failed
              ? _line(context).copyWith(color: context.libraryPalette.failure)
              : _line(context),
        ),
      ),
    );
  }
}

/// The line over the actions about `Use in loop`: that this file did not load
/// (`LibUseFailed`), or that another one is being loaded.
class LibraryLoopLine extends StatelessWidget {
  /// Creates the line for [item].
  const new({required this.item, super.key});

  /// The selected file.
  final LibraryAudioItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LibraryLoopCubit>().state;
    final names = context.select<TracksCubit, List<String>>(
      (c) => c.state.names,
    );
    final (text, failed) = switch (state) {
      // This file's own load shows in the foot, which fades in over this.
      LibraryLoopLoading(:final key, :final name, :final track)
          when key != item.key =>
        (l10n.useInLoopOtherLoading(name, l10n.trackName(names, track)), false),
      LibraryLoopFailed(:final key, noSpace: true) when key == item.key => (
        l10n.libraryAudioNotEnoughSpace,
        true,
      ),
      LibraryLoopFailed(:final key, :final track, :final trackTaken)
          when key == item.key =>
        (
          trackTaken
              ? l10n.useInLoopTaken(l10n.trackName(names, track))
              : l10n.useInLoopFailed(l10n.trackName(names, track)),
          true,
        ),
      LibraryLoopFailed(:final lostDrive?, :final track) => (
        '${l10n.libraryDriveAudioGone(libraryDriveName(l10n, lostDrive))} '
            '${l10n.useInLoopFailed(l10n.trackName(names, track))}',
        true,
      ),
      _ => (null, false),
    };
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Semantics(
        liveRegion: true,
        child: AppText(
          text,
          key: const Key('library_loop_line'),
          style: failed
              ? _line(context).copyWith(color: context.libraryPalette.failure)
              : _line(context),
        ),
      ),
    );
  }
}

/// Asks for the selected recording's new name on the keyboard sheet, which
/// stays open and says why when it cannot have it.
Future<void> renameLibraryRecording(BuildContext context) async {
  final l10n = context.l10n;
  final cubit = context.read<LibraryAudioCubit>();
  final item = cubit.state.selected;
  if (item is! LibraryRecording) return;
  await showConsoleRenameSheet(
    context,
    title: l10n.libraryAudioName,
    subtitle: item.name,
    current: item.name,
    fieldLabel: l10n.libraryAudioName,
    onSave: (raw) async {
      await cubit.renameRecording(item, raw);
      return switch (cubit.state.renameProblem) {
        null => null,
        LibraryRenameProblem.invalid => l10n.libraryAudioNameInvalid,
        LibraryRenameProblem.taken => l10n.libraryAudioNameTaken(
          performanceCaptureSlug(raw) ?? raw,
        ),
        LibraryRenameProblem.busy => l10n.libraryAudioDeleteBusy,
        LibraryRenameProblem.failed => l10n.libraryAudioRenameFailed,
      };
    },
  );
}

/// The actions beside `Copy to USB`: a recording's `Make DAW project` and
/// `Delete…`, a session's `Copy stems`, a saved file's `Delete…`.
class LibraryAudioSideActions extends StatelessWidget {
  /// Creates the actions of [item].
  const new({
    required this.item,
    required this.onDawProject,
    required this.onCopyStems,
    super.key,
  });

  /// The file.
  final LibraryAudioItem item;

  /// Makes a recording's DAW project; null while a copy runs, whose place its
  /// progress would take.
  final VoidCallback? onDawProject;

  /// Copies a session's stems; null while another copy runs.
  final VoidCallback? onCopyStems;

  Future<void> _delete(BuildContext context) async {
    final cubit = context.read<LibraryAudioCubit>();
    final l10n = context.l10n;
    final confirmed = await showConfirmSheet(
      context,
      title: l10n.libraryAudioDeleteTitle(item.name),
      body: item is LibrarySavedAudio
          ? l10n.librarySavedAudioDeleteBody
          : l10n.libraryAudioDeleteBody,
      confirmLabel: l10n.libraryAudioDelete,
      destructive: true,
    );
    if (confirmed) await cubit.deleteSelected();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A copy of this take holds it; the line names the copy.
    final copied = context.select<LibraryAudioCubit, bool>(
      (c) => c.state.deleteBlockedBy != null,
    );
    final adding = context.select<LibraryBackingCubit, bool>(
      (c) => c.state.holds(item.key),
    );
    final delete = SetupButton(
      key: const Key('library_audio_delete'),
      label: l10n.libraryDeleteSession,
      onTap: copied || adding ? null : () => unawaited(_delete(context)),
    );
    return Row(
      children: switch (item) {
        LibraryRecording() => [
          SetupButton(
            key: const Key('library_audio_daw_project'),
            label: l10n.libraryAudioDawProject,
            onTap: onDawProject,
          ),
          const Spacer(),
          delete,
        ],
        LibrarySavedAudio() => [const Spacer(), delete],
        LibraryImported() || LibraryDriveAudio() => const [],
        LibraryMixdown() => [
          SetupButton(
            key: const Key('library_audio_export_stems'),
            label: l10n.libraryAudioExportStems,
            onTap: onCopyStems,
          ),
        ],
      },
    );
  }
}

/// The line over the actions: why the last one did not go through, that the
/// DAW project was written, or what a dimmed action waits for.
class LibraryAudioLine extends StatelessWidget {
  /// Creates the line for [item].
  const new({required this.item, super.key});

  /// The selected file.
  final LibraryAudioItem item;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LibraryAudioCubit>().state;
    final error = switch (state.selectedExport) {
      LibraryExportFailed(:final error) => error,
      _ => state.error,
    };
    final failure = switch (error) {
      LibraryAudioError.notEnoughSpace => l10n.libraryAudioNotEnoughSpace,
      LibraryAudioError.readOnly => l10n.libraryAudioReadOnly,
      LibraryAudioError.tooLargeForDrive => l10n.libraryAudioTooLargeForDrive,
      LibraryAudioError.exportFailed => l10n.libraryAudioExportFailed,
      LibraryAudioError.dawProjectFailed => l10n.libraryAudioDawProjectFailed,
      LibraryAudioError.deleteBusy => l10n.libraryAudioDeleteBusy,
      LibraryAudioError.deleteFailed =>
        item is LibrarySavedAudio
            ? l10n.librarySavedAudioDeleteFailed
            : l10n.libraryAudioDeleteFailed,
      LibraryAudioError.stillRendering => l10n.libraryAudioStillRendering,
      LibraryAudioError.exportBusy => l10n.libraryAudioExportBusy,
      null => null,
    };
    final note = state.dawProjectWritten
        ? l10n.libraryAudioDawProjectWritten
        : state.otherRunning != null
        ? state.otherRunning!.drive == null
              ? l10n.libraryAudioOtherRendering(state.otherRunning!.name)
              : l10n.libraryAudioOtherCopying(state.otherRunning!.name)
        : state.deleteBlockedBy != null
        ? l10n.libraryAudioDeleteWaits(state.deleteBlockedBy!)
        : null;
    final text = failure ?? note;
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Semantics(
        liveRegion: true,
        child: AppText(
          text,
          key: const Key('library_audio_line'),
          style: failure == null
              ? _line(context)
              : _line(context).copyWith(color: context.libraryPalette.failure),
        ),
      ),
    );
  }
}

TextStyle _status(BuildContext context) => TextStyle(
  color: context.stagePalette.ink,
  fontSize: 26,
  fontWeight: FontWeight.w700,
  height: 1.2,
);

/// [text] (`Copying to SEGNO USB`, `Rendering stems for the DAW project`),
/// the share done and its bar (`LibAudioCopying`).
class LibraryCopyProgress extends StatelessWidget {
  /// Creates the progress at [fraction].
  const new({required this.text, required this.fraction, super.key});

  /// What is being done.
  final String text;

  /// The share done, 0 to 1.
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final percent = l10n.libraryAudioCopyingPercent((fraction * 100).floor());
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Semantics(
        key: const Key('library_export_progress'),
        label: text,
        value: percent,
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 18,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: AppText(text, style: _status(context))),
                const SizedBox(width: 16),
                AppText(
                  percent,
                  style: _status(context).copyWith(
                    fontSize: 24,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            Container(
              height: 10,
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: context.stagePalette.meterTrack,
                borderRadius: BorderRadius.circular(5),
              ),
              child: FractionallySizedBox(
                widthFactor: fraction.clamp(0, 1),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.stagePalette.ink,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The tick and `On SEGNO USB, in Performances` (`LibAudioCopied`).
class LibraryCopyDone extends StatelessWidget {
  /// Creates the line of [export].
  const new({required this.export, super.key});

  /// The finished copy.
  final LibraryExportDone export;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryDoneLine(
      key: const Key('library_export_done'),
      child: LibraryEjectLine(
        generation: export.generation,
        done: l10n.libraryAudioCopied(
          libraryDriveName(l10n, export.drive),
          export.folder,
        ),
        style: _status(context),
      ),
    );
  }
}

/// The tick and what is done, over the foot's `Done`.
class LibraryDoneLine extends StatelessWidget {
  /// Creates the line around [child], its words.
  const new({required this.child, super.key});

  /// What is done.
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Row(
      children: [
        const LibraryTickDisc(),
        const SizedBox(width: 14),
        Expanded(child: child),
      ],
    ),
  );
}
