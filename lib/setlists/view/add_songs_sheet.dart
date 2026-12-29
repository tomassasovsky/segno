import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_sheet_route.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/cubit/setlists_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';

/// `+ Add songs`: offers the sessions [setlist] does not have, and adds the
/// ones picked to its end.
Future<void> addSongs(BuildContext context, Setlist setlist) async {
  final setlists = context.read<SetlistsCubit>();
  final sessions = [
    for (final session in context.read<SessionCubit>().state.sessions)
      if (setlist.indexOf(session.id) < 0) session,
  ];
  final picked = await Navigator.of(context).push(
    LibrarySheetRoute<List<SessionId>>(
      barrierLabel: context.l10n.cancel,
      centre: 560,
      builder: (_) => AddSongsSheet(setlist: setlist.name, sessions: sessions),
    ),
  );
  if (picked != null) await setlists.addSongs(setlist.id, picked);
}

/// The sheet: a row for each of [sessions], any number of them picked, and
/// `Add 2 songs`. Pops the ids picked, in the order they were, or null on
/// Cancel.
class AddSongsSheet extends StatefulWidget {
  /// Creates the sheet for the setlist named [setlist].
  const new({required this.setlist, required this.sessions, super.key});

  /// The setlist's name.
  final String setlist;

  /// The sessions offered.
  final List<SessionSummary> sessions;

  @override
  State<AddSongsSheet> createState() => _AddSongsSheetState();
}

class _AddSongsSheetState extends State<AddSongsSheet> {
  final List<SessionId> _picked = [];

  void _toggle(SessionId id) => setState(() {
    if (!_picked.remove(id)) _picked.add(id);
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(
      color: context.stagePalette.muted,
      fontSize: 22,
      height: 1.35,
    );
    return Material(
      type: MaterialType.transparency,
      child: Container(
        key: const Key('add_songs_sheet'),
        width: 1080,
        height: 860,
        padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 40),
        decoration: BoxDecoration(
          color: context.stagePalette.sheet,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: context.libraryPalette.sheetEdge, width: 2),
          boxShadow: [
            BoxShadow(
              color: context.libraryPalette.shadow,
              offset: const Offset(0, 24),
              blurRadius: 80,
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppText(
              l10n.setlistAddTitle,
              style: TextStyle(
                color: context.stagePalette.ink,
                fontSize: 44,
                fontWeight: FontWeight.w800,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 8),
            AppText(l10n.setlistAddBody(widget.setlist), style: muted),
            const SizedBox(height: 20),
            Expanded(
              child: widget.sessions.isEmpty
                  ? AppText(l10n.setlistAddNone, style: muted)
                  : SheetScrollFade(
                      child: ListView.separated(
                        itemCount: widget.sessions.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final session = widget.sessions[i];
                          return _SessionRow(
                            session: session,
                            picked: _picked.contains(session.id),
                            onTap: () => _toggle(session.id),
                          );
                        },
                      ),
                    ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              spacing: 14,
              children: [
                LibraryButton(
                  key: const Key('add_songs_cancel'),
                  label: l10n.cancel,
                  fontSize: 23,
                  padding: 24,
                  onTap: () => Navigator.of(context).pop(),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 210),
                  child: LibraryButton(
                    key: const Key('add_songs_add'),
                    look: LibraryButtonLook.primary,
                    label: l10n.setlistAddCount(_picked.length),
                    fontSize: 23,
                    onTap: _picked.isEmpty
                        ? null
                        : () => Navigator.of(context).pop(_picked),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A session offered: a tick box, its name, its tempo and when it was saved.
class _SessionRow extends StatelessWidget {
  const new({required this.session, required this.picked, required this.onTap});

  final SessionSummary session;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ink = context.stagePalette.ink;
    final tempo = session.tempoBpm > 0
        ? l10n.libraryTempo(tempoFigure(session.tempoBpm))
        : '—';
    return Semantics(
      button: true,
      checked: picked,
      label: session.name,
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 12,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            key: Key('add_songs_row_${session.id}'),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            height: 84,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            decoration: BoxDecoration(
              color: picked
                  ? context.stagePalette.holdRow
                  : context.stagePalette.sheet,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: picked ? ink : context.stagePalette.rowEdge,
                width: 2,
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 60,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: picked ? ink : null,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: picked ? ink : context.libraryPalette.chipEdge,
                          width: 2,
                        ),
                      ),
                      child: picked
                          ? LibraryGlyphView(
                              glyph: LibraryGlyph.tick,
                              color: context.stagePalette.band,
                              size: 22,
                              stroke: 3,
                            )
                          : null,
                    ),
                  ),
                ),
                Expanded(
                  child: AppText(
                    session.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ink,
                      fontSize: 25,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SizedBox(
                  width: 140,
                  child: AppText(
                    tempo,
                    maxLines: 1,
                    style: TextStyle(
                      color: context.libraryPalette.figure,
                      fontSize: 23,
                    ),
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: AppText(
                    dayColumnLabel(context, session.modifiedAt),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 23,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
