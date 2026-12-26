import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';

Notice _refused() => Notice(
  id: 'rec',
  tone: NoticeTone.warning,
  overline: (_) => 'Rec refused',
  title: (_) => 'Recording did not start',
  body: (_) => 'Press Record again',
);

/// A card's free area: a box with a tap target under the message.
class _Area extends StatelessWidget {
  const new({required this.channel, required this.size, required this.onTap});

  final int channel;
  final Size size;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TrackNoticeRing(
    key: Key('card_$channel'),
    channel: channel,
    child: SizedBox.fromSize(
      key: Key('area_$channel'),
      size: size,
      child: GestureDetector(
        key: Key('control_$channel'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: TrackNotice(
          channel: channel,
          child: const ColoredBox(
            key: Key('content'),
            color: Colors.transparent,
          ),
        ),
      ),
    ),
  );
}

void main() {
  late NoticesCubit notices;

  setUpAll(loadBundledFonts);

  setUp(() => notices = NoticesCubit());
  tearDown(() => notices.close());

  Future<void> pumpCards(WidgetTester tester, {VoidCallback? onTap}) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      Scaffold(
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A Track view column's meter and a Wave view row's waveform.
            _Area(
              channel: 0,
              size: const Size(366, 640),
              onTap: onTap ?? () {},
            ),
            _Area(
              channel: 1,
              size: const Size(1100, 150),
              onTap: onTap ?? () {},
            ),
          ],
        ),
      ),
      notices: notices,
    );
  }

  /// Lets a message's 160 ms fade run its course.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  double ringOpacity(WidgetTester tester, int channel) => tester
      .widget<AnimatedOpacity>(find.byKey(Key('track_notice_ring_$channel')))
      .opacity;

  double fontSizeOf(WidgetTester tester, String key) => tester
      .renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(RichText),
        ),
      )
      .text
      .style!
      .fontSize!;

  testWidgets('nothing over the card while its track has no message', (
    tester,
  ) async {
    await pumpCards(tester);
    expect(find.byKey(const Key('track_notice_0')), findsNothing);
    expect(ringOpacity(tester, 0), 0);
  });

  testWidgets("the message is on its own track's card only, ringed, and "
      'goes by itself', (tester) async {
    await pumpCards(tester);
    notices.showOnTrack(0, _refused());
    await settle(tester);
    expect(find.byKey(const Key('track_notice_0')), findsOneWidget);
    expect(find.byKey(const Key('track_notice_1')), findsNothing);
    expect(find.text('REC REFUSED'), findsOneWidget);
    expect(find.text('Recording did not start'), findsOneWidget);
    expect(find.text('Press Record again'), findsOneWidget);
    expect(find.byKey(const Key('notice_glyph')), findsOneWidget);
    expect(ringOpacity(tester, 0), 1);
    expect(ringOpacity(tester, 1), 0);

    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.byKey(const Key('track_notice_0')), findsNothing);
    expect(ringOpacity(tester, 0), 0);
  });

  testWidgets("a mark over the loop hides while its own track's message is up, "
      'and stays when the message yields', (tester) async {
    await tester.pumpApp(
      const Scaffold(
        body: Row(
          children: [
            TrackNoticeYield(
              channel: 0,
              yields: false,
              child: SizedBox.square(key: Key('covered'), dimension: 40),
            ),
            TrackNoticeYield(
              channel: 0,
              yields: true,
              child: SizedBox.square(key: Key('yielding'), dimension: 40),
            ),
            TrackNoticeYield(
              channel: 1,
              yields: false,
              child: SizedBox.square(key: Key('other'), dimension: 40),
            ),
          ],
        ),
      ),
      notices: notices,
    );
    double opacityOf(String key) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(Key(key)),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;
    expect(opacityOf('covered'), 1);
    notices.showOnTrack(0, _refused());
    await tester.pump();
    expect(opacityOf('covered'), 0);
    expect(opacityOf('yielding'), 1);
    expect(opacityOf('other'), 1);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(opacityOf('covered'), 1);
  });

  testWidgets("a brief confirmation's value shows on its track's column", (
    tester,
  ) async {
    await pumpCards(tester);
    notices.show(
      Notice(
        id: 'pedal',
        tone: NoticeTone.success,
        brief: true,
        title: (_) => '2 targets changed',
        detailRows: [
          NoticeDetailRow(
            label: (_) => 'GUITAR · Volume',
            value: (_) => '−6.0 dB',
            channel: 0,
            short: (_) => 'Volume',
          ),
          NoticeDetailRow(label: (_) => 'Master', value: (_) => '80%'),
        ],
      ),
    );
    await settle(tester);
    expect(find.byKey(const Key('track_notice_values_0')), findsOneWidget);
    expect(find.text('VOLUME'), findsOneWidget);
    expect(find.text('−6.0 dB'), findsOneWidget);
    expect(find.byKey(const Key('track_notice_values_1')), findsNothing);
    expect(find.text('80%'), findsNothing);
    // The meter stays in view under the value.
    expect(find.byKey(const Key('content')).hitTestable(), findsNWidgets(2));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets("the message is centred in the card's free area", (tester) async {
    await pumpCards(tester);
    notices.showOnTrack(0, _refused());
    await settle(tester);
    final area = tester.getRect(find.byKey(const Key('area_0')));
    final top = tester.getRect(find.byKey(const Key('notice_glyph')));
    final bottom = tester.getRect(find.byKey(const Key('track_notice_body_0')));
    final block = Rect.fromLTRB(area.left, top.top, area.right, bottom.bottom);
    expect(block.center.dy, moreOrLessEquals(area.center.dy, epsilon: 0.5));
    for (final key in const [
      'track_notice_overline_0',
      'track_notice_title_0',
      'track_notice_body_0',
    ]) {
      expect(
        tester.getRect(find.byKey(Key(key))).center.dx,
        moreOrLessEquals(area.center.dx, epsilon: 0.5),
        reason: key,
      );
    }
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('every card uses the same type ramp, whatever its size', (
    tester,
  ) async {
    await pumpCards(tester);
    notices
      ..showOnTrack(0, _refused())
      ..showOnTrack(1, _refused());
    await settle(tester);
    for (final part in const ['overline', 'title', 'body']) {
      expect(
        fontSizeOf(tester, 'track_notice_${part}_0'),
        fontSizeOf(tester, 'track_notice_${part}_1'),
        reason: part,
      );
    }
    expect(fontSizeOf(tester, 'track_notice_title_0'), 30);
    // The short Wave row still shows all of its words, without the mark.
    expect(
      clippedTexts(tester, within: find.byKey(const Key('area_1'))),
      isEmpty,
    );
    expect(find.byKey(const Key('notice_glyph')), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  for (final locale in const [Locale('en'), Locale('es')]) {
    testWidgets('a refused Record says why in two lines at most on the '
        'narrowest column (${locale.languageCode})', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // A Track view column's meter, four to a bank.
      await tester.pumpApp(
        Scaffold(
          body: Builder(
            builder: (context) => Localizations.override(
              context: context,
              locale: locale,
              child: const Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 366,
                  height: 640,
                  child: TrackNotice(channel: 0, child: SizedBox.expand()),
                ),
              ),
            ),
          ),
        ),
        notices: notices,
      );
      notices.showOnTrack(
        0,
        Notice(
          id: 'rec',
          tone: NoticeTone.warning,
          overline: (l10n) => l10n.noticeRecRefused,
          title: (l10n) => l10n.recordRefusedTitle,
          body: (l10n) => l10n.recordRefusedBody,
        ),
      );
      await settle(tester);
      // One line of each: the title 30 at 1.2, the body 22 at 1.35.
      for (final (part, line) in const [('title', 36.0), ('body', 29.7)]) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byKey(Key('track_notice_${part}_0')),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse, reason: part);
        expect(paragraph.size.height, lessThan(2.5 * line), reason: part);
      }
      await tester.pump(const Duration(seconds: 8));
    });
  }

  /// A Rings view column's area, its ring 400 square at the centre.
  Future<void> pumpRing(
    WidgetTester tester, {
    Size size = const Size(420, 840),
    Locale locale = const Locale('en'),
    TextScaler textScaler = TextScaler.noScaling,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      Scaffold(
        body: Builder(
          builder: (context) => Localizations.override(
            context: context,
            locale: locale,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox.fromSize(
                  key: const Key('area'),
                  size: size,
                  child: const TrackNotice(
                    channel: 0,
                    under: 400,
                    child: Center(
                      child: SizedBox.square(key: Key('ring'), dimension: 400),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      notices: notices,
    );
  }

  double ringShown(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(const Key('ring')),
          matching: find.byType(AnimatedOpacity),
        ),
      )
      .opacity;

  for (final (locale, scaler) in const [
    (Locale('en'), TextScaler.noScaling),
    (Locale('es'), TextScaler.noScaling),
    (Locale('en'), SmallTextScaler()),
    (Locale('es'), SmallTextScaler()),
  ]) {
    testWidgets('the ring stays whole with the message under it '
        '(${locale.languageCode}, $scaler)', (tester) async {
      await pumpRing(tester, locale: locale, textScaler: scaler);
      final ring = tester.getRect(find.byKey(const Key('ring')));
      // The longest words at the Large text size are 1 px taller than the
      // room: line spacing, over the 10 px the ring leaves blank.
      const slack = 0.5;
      for (final (notice, mark) in [
        (autoLoopDetectedNotice(undoKeepsPress: true), true),
        (
          Notice(
            id: 'rec',
            tone: NoticeTone.warning,
            overline: (l10n) => l10n.noticeRecRefused,
            title: (l10n) => l10n.recordRefusedTitle,
            body: (l10n) => l10n.recordRefusedBody,
          ),
          true,
        ),
        // The longest message there is: its words fill the room.
        (
          Notice(
            id: 'fx',
            tone: NoticeTone.warning,
            overline: (l10n) => l10n.noticeEffectsRecorded,
            title: (l10n) => l10n.fxTakePrintedTitle,
            body: (l10n) => l10n.fxTakePrintedBody,
          ),
          false,
        ),
      ]) {
        notices.showOnTrack(0, notice);
        await settle(tester);
        await settle(tester);
        final area = tester.getRect(find.byKey(const Key('area')));
        expect(ringShown(tester), 1);
        expect(tester.getRect(find.byKey(const Key('ring'))), ring);
        expect(
          find.byKey(const Key('notice_glyph')),
          mark ? findsOneWidget : findsNothing,
          reason: notice.id,
        );
        expect(
          tester.getRect(find.byKey(const Key('track_notice_overline_0'))).top,
          greaterThanOrEqualTo(ring.bottom - slack),
          reason: notice.id,
        );
        expect(
          tester.getRect(find.byKey(const Key('track_notice_body_0'))).bottom,
          lessThanOrEqualTo(area.bottom + slack),
          reason: notice.id,
        );
        notices.clear(notice.id);
        await settle(tester);
      }
      await tester.pump(const Duration(seconds: 8));
    });
  }

  testWidgets('with no room under the ring the message takes its place', (
    tester,
  ) async {
    await pumpRing(tester, size: const Size(420, 640));
    notices.showOnTrack(0, _refused());
    await settle(tester);
    expect(ringShown(tester), 0);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a tap on the card still reaches it', (tester) async {
    var taps = 0;
    await pumpCards(tester, onTap: () => taps++);
    notices.showOnTrack(0, _refused());
    await settle(tester);
    await tester.tap(find.byKey(const Key('area_0')));
    expect(taps, 1);
    await tester.pump(const Duration(seconds: 6));
  });
}
