import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Opens the keyboard-shortcut legend for the Big Picture performance surface
/// as a sheet (Esc / tap-outside close it). Surfaced by the
/// chrome's help button and by the `?` (Shift+/) key, so the shortcuts in
/// `TracksCommands.handleKey` — otherwise invisible to a new or screen-reader
/// user — become discoverable by pointer, keyboard, and assistive tech alike.
Future<void> showShortcutsHelp(BuildContext context) => showSystemSheet<void>(
  context,
  builder: (_) => const _ShortcutsHelpDialog(),
);

/// A single legend entry: a platform-aware key [chip] and its [description].
/// [id] is a stable, locale/platform-independent handle for the row's key.
class _Shortcut {
  const new(this.id, this.chip, this.description);

  /// Stable identifier used in the row's widget key.
  final String id;

  /// The key(s) shown in the chip (e.g. `Space`, `⌘Z`, `1–8`).
  final String chip;

  /// What the shortcut does.
  final String description;
}

/// The keyboard-shortcut legend, grouped Transport / Tracks / Navigation with
/// platform-correct modifiers (`⌘` on macOS, `Ctrl` elsewhere). Each row is one
/// merged [Semantics] node so a screen reader reads "R: Record or overdub the
/// selected track" as a unit.
class _ShortcutsHelpDialog extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // Segno targets Windows/Linux too, so the modifier must not hardcode ⌘.
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    // On macOS the modifier abuts the key (⌘Z); elsewhere it joins with `+`.
    String combo(String key) => isMac ? '⌘$key' : 'Ctrl+$key';
    final transport = (
      l10n.shortcutGroupTransport,
      [
        _Shortcut('playStop', 'Space', l10n.shortcutPlayStopAll),
        _Shortcut('clear', 'C', l10n.clearAllTooltip),
        _Shortcut('mode', 'M', l10n.shortcutMode),
        _Shortcut('arm', 'A', l10n.shortcutArm),
      ],
    );
    final navigation = (
      l10n.shortcutGroupNavigation,
      [
        _Shortcut('signal', 'G', l10n.signalTooltip),
        _Shortcut('settings', 'S', l10n.settingsTooltip),
        _Shortcut('save', combo('S'), l10n.shortcutSaveSession),
        _Shortcut('focus', 'Tab', l10n.shortcutFocusTraverse),
      ],
    );
    final tracks = (
      l10n.shortcutGroupTracks,
      [
        // One row, all modes: the digit keys always select, and the mode
        // decides what else they do (mute / FX chain).
        _Shortcut('select', '1–8', l10n.shortcutSelectTrack),
        _Shortcut('bank', 'B', l10n.shortcutBank),
        _Shortcut('record', 'R', l10n.shortcutRecord),
        _Shortcut('playPause', 'P', l10n.shortcutPlayPause),
        _Shortcut('undoOverdub', 'U', l10n.shortcutUndoOverdub),
        _Shortcut('undo', combo('Z'), l10n.shortcutUndo),
        _Shortcut('redo', isMac ? '⌘⇧Z' : 'Ctrl+Y', l10n.shortcutRedo),
        _Shortcut(
          'undoClearAll',
          isMac ? '⌘⇧C' : 'Ctrl+Shift+C',
          l10n.shortcutUndoClearAll,
        ),
      ],
    );
    return SystemSheet(
      key: const Key('shortcutsHelp_dialog'),
      width: 1720,
      title: l10n.a11yShortcutsHelp,
      actions: [
        SystemButton(
          key: const Key('shortcutsHelp_close'),
          label: l10n.close,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: _ShortcutTable(
        columns: [
          [transport, navigation],
          [tracks],
        ],
      ),
    );
  }
}

/// A group of the legend: its heading and its rows.
typedef _ShortcutGroup = (String, List<_Shortcut>);

/// The legend's groups in two columns, all readable at once: the key caps
/// all take the widest cap's width (#1590 DLG-1).
class _ShortcutTable extends StatelessWidget {
  const new({required this.columns});

  /// The groups, column by column.
  final List<List<_ShortcutGroup>> columns;

  /// The cap's padding either side of its keys.
  static const double _capPadding = 12;

  /// The narrowest cap.
  static const double _capMinWidth = 64;

  /// The cap text's style.
  static TextStyle capStyle(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 22,
    height: 1.2,
    fontWeight: FontWeight.w700,
  );

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(capStyle(context));
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    var widest = 0.0;
    for (final (_, rows) in columns.expand((groups) => groups)) {
      for (final row in rows) {
        painter
          ..text = TextSpan(text: row.chip, style: style)
          ..layout();
        widest = math.max(widest, painter.width);
      }
    }
    painter.dispose();
    // The border's four pixels, and one to spare so rounding never wraps a
    // cap.
    final capWidth = math.max(
      _capMinWidth,
      (widest + _capPadding * 2 + 5).ceilToDouble(),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 56,
      children: [
        for (final groups in columns)
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 28,
              children: [
                for (final (title, rows) in groups)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      AppText(
                        title,
                        style: TextStyle(
                          color: context.stagePalette.muted,
                          fontSize: 24,
                          height: 1.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      for (final row in rows)
                        _ShortcutRow(row: row, capWidth: capWidth),
                    ],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One legend entry: its key cap, then its description.
class _ShortcutRow extends StatelessWidget {
  const new({required this.row, required this.capWidth});

  final _Shortcut row;

  /// Every cap's width, so the descriptions line up.
  final double capWidth;

  @override
  Widget build(BuildContext context) => Semantics(
    // One merged node reading "<keys>: <description>", excluding the chip and
    // label's own nodes so the pairing is never read as two loose fragments.
    key: Key('shortcutRow_${row.id}'),
    container: true,
    label: '${row.chip}: ${row.description}',
    child: ExcludeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 18,
        children: [
          Container(
            key: Key('shortcutCap_${row.id}'),
            width: capWidth,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.stagePalette.sheet,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: context.stagePalette.edge, width: 2),
            ),
            child: AppText(
              row.chip,
              maxLines: 1,
              style: _ShortcutTable.capStyle(context),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: AppText(
                row.description,
                key: Key('shortcutDescription_${row.id}'),
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 24,
                  height: 1.3,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
