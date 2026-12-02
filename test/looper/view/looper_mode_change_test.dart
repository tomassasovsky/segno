import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_options.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/helpers.dart';

class _MockSettings extends Mock implements RecordSettings;

void main() {
  late _MockSettings settings;
  late LooperModeGate gate;
  late RecordOptionsCubit record;
  late NoticesCubit notices;
  late NoticeLog said;

  setUpAll(() => registerFallbackValue(LooperMode.multi));

  setUp(() {
    settings = _MockSettings();
    gate = LooperModeGate.open;
    when(() => settings.state).thenReturn(const RecordOptions());
    when(() => settings.stream)
        .thenAnswer((_) => const Stream<RecordOptions>.empty());
    when(() => settings.looperModeGate(any())).thenAnswer((_) => gate);
    when(() => settings.setLooperMode(any())).thenAnswer(
      (_) async => const RecordLengthOutcome(RecordLengthStatus.applied),
    );
    record = RecordOptionsCubit(settings: settings);
    notices = NoticesCubit();
    said = NoticeLog(notices);
    addTearDown(() async {
      await said.close();
      await notices.close();
      await record.close();
    });
  });

  Future<void> pump(WidgetTester tester) => tester.pumpApp(
    BlocProvider.value(
      value: record,
      child: const LooperModeRequests(child: SizedBox.shrink()),
    ),
    notices: notices,
  );

  testWidgets('a refused request names its reason in the looper mode notice', (
    tester,
  ) async {
    gate = LooperModeGate.capturing;
    await pump(tester);

    record.requestLooperMode(LooperMode.band);
    await tester.pumpAndSettle();

    expect(said.shown.map((notice) => notice.id), [AppNoticeId.looperMode]);
    expect(said.titles, ['Finish the take first.']);
    verifyNever(() => settings.setLooperMode(any()));
    // The notice passes by itself.
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a switch shows no notice', (tester) async {
    await pump(tester);

    record.requestLooperMode(LooperMode.band);
    await tester.pumpAndSettle();

    expect(said.shown, isEmpty);
    verify(() => settings.setLooperMode(LooperMode.band)).called(1);
  });
}
