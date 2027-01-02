import 'package:flutter/widgets.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/notices/model/notice.dart';
import 'package:segno/notices/notice_types.dart';
import 'package:segno/notices/view/notice_palette.dart';
import 'package:segno/theme/theme.dart';

/// The mark a notice leads with on the stage (SEG-230, `Stage notices`).
///
/// The tone shows in the icon and the words, never in a colour the columns
/// use: a confirmation's check and a warning's triangle are white, and
/// every other mark is grey. A brief confirmation shows the pedal that made
/// it; an offer to undo shows its action's icon here, so its button is the
/// word alone. A critical message leads with the red dot instead
/// ([NoticeDot]).
class NoticeGlyph extends StatelessWidget {
  /// Creates a [NoticeGlyph] for [notice], [size] square.
  const new({required this.notice, required this.size, super.key});

  /// The notice whose mark this draws.
  final Notice notice;

  /// The mark's box.
  final double size;

  /// Whether [notice] leads with a mark on the stage.
  static bool shows(Notice notice) => _markOf(notice) != null;

  @override
  Widget build(BuildContext context) {
    final mark = _markOf(notice);
    if (mark == null) return const SizedBox.shrink();
    // The brief board draws its pedal grey, like the neutral marks.
    final color = switch (notice.tone) {
      _ when notice.brief => context.stagePalette.muted,
      NoticeTone.success || NoticeTone.warning => context.stagePalette.ink,
      NoticeTone.neutral || NoticeTone.critical => context.stagePalette.muted,
    };
    return switch (mark) {
      final StageGlyph glyph => StageGlyphView(
        key: const Key('notice_glyph'),
        glyph: glyph,
        color: color,
        size: size,
      ),
      final IconData icon => Icon(
        icon,
        key: const Key('notice_glyph'),
        size: size,
        color: color,
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

/// The board's own glyph for [notice], or the icon font's where the board
/// draws none.
Object? _markOf(Notice notice) {
  if (notice.brief) return StageGlyph.pedal;
  final icon = notice.icon ?? notice.action?.icon;
  return switch (icon) {
    NoticeIcon.check => StageGlyph.check,
    NoticeIcon.undo => StageGlyph.undo,
    NoticeIcon.pedal => StageGlyph.pedal,
    NoticeIcon.plugZap => StageGlyph.plug,
    NoticeIcon.usb => StageGlyph.usb,
    final icon? => noticeIconData(icon),
    null => switch (notice.tone) {
      NoticeTone.success => StageGlyph.check,
      NoticeTone.warning => StageGlyph.warn,
      NoticeTone.neutral || NoticeTone.critical => null,
    },
  };
}

/// A critical message's red dot, 14 across.
class NoticeDot extends StatelessWidget {
  /// Creates a [NoticeDot].
  const new({super.key});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const Key('notice_bar_dot'),
    decoration: BoxDecoration(
      color: context.stagePalette.record,
      shape: BoxShape.circle,
    ),
    child: const SizedBox.square(dimension: 14),
  );
}
