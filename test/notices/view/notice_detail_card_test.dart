import 'package:flutter_test/flutter_test.dart';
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
    await notices.close();
  });
}
