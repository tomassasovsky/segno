import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/top_bar_layout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/notice_copies.dart';
import '../helpers/text_fit.dart';

/// The stage's top bar at 1920 x 1080: its side groups are 296 and 312
/// wide, which leaves the centre 1128. A message too long for one line goes
/// to two smaller ones, as on the stage band and in the Library's bar.
class _StageBar extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        height: 96,
        child: NoticeBar(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 60),
            child: TopBarLayout(
              leading: SizedBox(width: 296, height: 60),
              centre: NoticeBarMessage(twoLines: true),
              trailing: SizedBox(width: 312, height: 60),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Every message is said whole in the stage's top bar at 1920 x 1080, in
/// every language the console ships: the title is never cut, and the body
/// and the buttons all show (#1562).
void main() {
  setUpAll(loadBundledFonts);

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('every message fits the stage bar whole '
        '(${locale.languageCode})', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final notices = NoticesCubit();
      addTearDown(notices.close);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BlocProvider.value(value: notices, child: const _StageBar()),
        ),
      );
      final l10n = lookupAppLocalizations(locale);
      final cut = <String>[];
      for (final (index, copy) in noticeCopies.indexed) {
        final notice = Notice(
          id: 'copy_$index',
          tone: copy.tone,
          title: copy.title,
          body: copy.body,
          shortBody: copy.shortBody,
          action: copy.action == null
              ? null
              : NoticeAction(label: copy.action!, onPressed: () {}),
          secondary: copy.secondary == null
              ? null
              : NoticeAction(label: copy.secondary!, onPressed: () {}),
        );
        if (copy.tone == NoticeTone.critical) {
          notices.raise(notice);
        } else {
          notices.show(notice);
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final row = find.byKey(Key('notice_bar_copy_$index'));
        // The whole sentence when it takes two lines, else its parts.
        final wrapped = find.descendant(
          of: row,
          matching: find.byKey(const Key('notice_sentence_wrapped')),
        );
        final wraps = wrapped.evaluate().isNotEmpty;
        final words = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: wraps
                ? wrapped
                : find.descendant(
                    of: row,
                    matching: find.byKey(const Key('notice_sentence_title')),
                  ),
            matching: find.byType(RichText),
          ),
        );
        final said = words.text.toPlainText();
        final saysBody = wraps
            ? [
                copy.body,
                copy.shortBody,
              ].nonNulls.any((body) => said.endsWith(body(l10n)))
            : find
                  .descendant(
                    of: row,
                    matching: find.byKey(const Key('notice_sentence_body')),
                  )
                  .evaluate()
                  .isNotEmpty;
        final problems = [
          if (words.didExceedMaxLines) 'title cut',
          if (copy.body != null && !saysBody) 'body left out',
          if (copy.action != null &&
              find
                  .descendant(of: row, matching: find.text(copy.action!(l10n)))
                  .evaluate()
                  .isEmpty)
            'action left out',
        ];
        if (problems.isNotEmpty) {
          cut.add('${copy.name}: "${copy.title(l10n)}" ${problems.join(', ')}');
        }
        notices.clear(notice.id);
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(cut, isEmpty, reason: cut.join('\n'));
    });
  }
}
