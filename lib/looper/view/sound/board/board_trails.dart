import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Where the line of Trails can be touched, under Monitor through track. Its
/// words stand near the top of it.
const Rect boardTrailsPlace = Rect.fromLTRB(1572, 688, 1872, 752);

/// Where the menu of Trails is, its arrow on the line.
const Rect boardTrailsMenuPlace = Rect.fromLTWH(1000, 640, 520, 216);

String _label(AppLocalizations l10n, BoardTrails trails) => switch (trails) {
  BoardTrails.on => l10n.toggleOn,
  BoardTrails.off => l10n.toggleOff,
  BoardTrails.mixed => l10n.boardTrailsMixed,
};

/// Whether the echoes of a track's pedals ring out after Stop: a quiet line
/// that opens its menu. It fades away on a board with no pedals.
class BoardTrailsLine extends StatefulWidget {
  /// Creates a [BoardTrailsLine].
  const new({required this.trails, required this.onTap, super.key});

  /// What the pedals are set to, or null with none.
  final BoardTrails? trails;

  /// Opens the menu.
  final VoidCallback onTap;

  @override
  State<BoardTrailsLine> createState() => _BoardTrailsLineState();
}

class _BoardTrailsLineState extends State<BoardTrailsLine> {
  /// What it says, kept while it fades away.
  late BoardTrails _shown = widget.trails ?? BoardTrails.on;

  @override
  void didUpdateWidget(BoardTrailsLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    _shown = widget.trails ?? _shown;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.soundBoardPalette;
    final gone = widget.trails == null;
    final value = _label(l10n, _shown);
    return Positioned.fromRect(
      rect: boardTrailsPlace,
      child: IgnorePointer(
        ignoring: gone,
        child: ExcludeFocus(
          excluding: gone,
          child: ExcludeSemantics(
            excluding: gone,
            child: AnimatedOpacity(
              opacity: gone ? 0 : 1,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : boardBack,
              curve: boardEase,
              child: Align(
                alignment: Alignment.topCenter,
                child: BoardTap(
                  key: const Key('board_trails'),
                  semanticLabel: '${l10n.boardTrails}, $value',
                  borderRadius: 24,
                  shrink: 0.96,
                  onTap: widget.onTap,
                  child: Container(
                    height: boardTrailsPlace.height,
                    padding: const EdgeInsets.fromLTRB(16, 3, 16, 0),
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      height: 32,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          spacing: 10,
                          children: [
                            AppText(
                              l10n.boardTrails,
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 24,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            AppText(
                              value,
                              style: TextStyle(
                                color: palette.ink,
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The menu of Trails: off or on, and what that means.
class BoardTrailsMenu extends StatelessWidget {
  /// Creates a [BoardTrailsMenu].
  const new({required this.trails, required this.onPick, super.key});

  /// What the pedals are set to, or null with none.
  final BoardTrails? trails;

  /// Told which was tapped.
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(34, 26, 34, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BoardPopoverHead(l10n.boardTrails),
          const SizedBox(height: 10),
          Row(
            spacing: 8,
            children: [
              for (final on in [false, true])
                BoardPopoverKey(
                  key: ValueKey(('board_trails', on)),
                  label: on ? l10n.toggleOn : l10n.toggleOff,
                  on: trails == (on ? BoardTrails.on : BoardTrails.off),
                  width: 222,
                  height: 80,
                  onTap: () => onPick(on),
                ),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 32,
            child: FitText(
              switch (trails) {
                BoardTrails.on || null => l10n.boardTrailsOn,
                BoardTrails.off => l10n.boardTrailsOff,
                BoardTrails.mixed => l10n.boardTrailsSome,
              },
              style: TextStyle(
                color: context.soundBoardPalette.ink,
                fontSize: 24,
                height: 1.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
