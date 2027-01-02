import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:segno/notices/notices.dart';

void main() {
  group('noticeIconData', () {
    test('draws each NoticeIcon as its Lucide glyph', () {
      const glyphs = {
        NoticeIcon.bluetoothOff: LucideIcons.bluetoothOff,
        NoticeIcon.check: LucideIcons.circleCheck,
        NoticeIcon.download: LucideIcons.download,
        NoticeIcon.hourglass: LucideIcons.hourglass,
        NoticeIcon.info: LucideIcons.info,
        NoticeIcon.layers: LucideIcons.layers2,
        NoticeIcon.pedal: LucideIcons.footprints,
        NoticeIcon.plugZap: LucideIcons.plugZap,
        NoticeIcon.undo: LucideIcons.undo2,
        NoticeIcon.usb: LucideIcons.usb,
      };
      expect(glyphs.keys, unorderedEquals(NoticeIcon.values));
      for (final icon in NoticeIcon.values) {
        expect(noticeIconData(icon), glyphs[icon], reason: '$icon');
      }
    });
  });

  group('noticeIcon', () {
    Notice notice({NoticeTone tone = NoticeTone.neutral, NoticeIcon? icon}) =>
        Notice(id: 'n', title: (_) => '', tone: tone, icon: icon);

    test("prefers the notice's own icon over its tone's", () {
      expect(
        noticeIcon(notice(tone: NoticeTone.success, icon: NoticeIcon.info)),
        LucideIcons.info,
      );
      expect(
        noticeIcon(notice(tone: NoticeTone.warning, icon: NoticeIcon.undo)),
        LucideIcons.undo2,
      );
    });

    test("falls back to the tone's icon, or none", () {
      expect(
        noticeIcon(notice(tone: NoticeTone.success)),
        LucideIcons.circleCheck,
      );
      expect(
        noticeIcon(notice(tone: NoticeTone.warning)),
        LucideIcons.triangleAlert,
      );
      expect(noticeIcon(notice()), isNull);
      expect(noticeIcon(notice(tone: NoticeTone.critical)), isNull);
    });
  });
}
