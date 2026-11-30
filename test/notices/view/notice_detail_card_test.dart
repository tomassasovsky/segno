import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/pump_app.dart';

void main() {
  testWidgets('shows three results and a localized overflow row', (
    tester,
  ) async {
    final notices = NoticesCubit()
      ..show(
        Notice(
          id: 'external-control',
          title: (_) => '4 targets changed',
          brief: true,
          detailRows: [
            NoticeDetailRow(label: (_) => 'Target 1', value: (_) => 'On'),
            NoticeDetailRow(label: (_) => 'Target 2', value: (_) => 'Off'),
            NoticeDetailRow(label: (_) => 'Target 3', value: (_) => '0.5'),
            NoticeDetailRow(label: (_) => 'Target 4', value: (_) => 'On'),
          ],
        ),
      );
    final state = notices.state;
    expect(state.passing(includeDetailCards: false), isNull);
    expect(state.passing()?.shown.notice.detailRows, hasLength(4));

    await tester.pumpApp(const NoticeDetailCard(), notices: notices);

    expect(find.text('4 targets changed'), findsOneWidget);
    expect(find.text('Target 1'), findsOneWidget);
    expect(find.text('Target 2'), findsOneWidget);
    expect(find.text('Target 3'), findsOneWidget);
    expect(find.text('Target 4'), findsNothing);
    expect(find.text('+1 more'), findsOneWidget);

    final card = tester.getRect(find.byKey(const Key('notice_detail_card')));
    final stage = tester.getRect(find.byType(NoticeDetailCard));
    expect(stage.bottom - card.bottom, NoticeDetailCard.bottomInset);

    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      1,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      closeTo(0.75, 0.05),
    );
    await notices.close();
  });
}
