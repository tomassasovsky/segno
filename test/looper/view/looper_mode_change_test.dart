import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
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
  late LooperModeBlock block;
  late RecordLengthOutcome outcome;
  late RecordOptionsCubit record;
  late NoticesCubit notices;
  late NoticeLog said;

  setUpAll(() => registerFallbackValue(LooperMode.multi));

  setUp(() {
    settings = _MockSettings();
    block = const LooperModeBlock(LooperModeGate.open);
    outcome = const RecordLengthOutcome(RecordLengthStatus.applied);
    when(() => settings.state).thenReturn(const RecordOptions());
    when(() => settings.stream)
        .thenAnswer((_) => const Stream<RecordOptions>.empty());
    when(() => settings.looperModeBlock(any())).thenAnswer((_) => block);
    // The engine refuses the clear: the block is what it was.
    when(() => settings.clearLooperModeBlock(any())).thenAnswer((_) => block);
    when(() => settings.setLooperMode(any())).thenAnswer((_) async => outcome);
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

  testWidgets('a blocked mode opens its panel and raises no notice', (
    tester,
  ) async {
    block = const LooperModeBlock(LooperModeGate.capturing, channels: [0]);
    await pump(tester);

    record.chooseLooperMode(LooperMode.band);
    await tester.pumpAndSettle();

    expect(said.shown, isEmpty);
    verifyNever(() => settings.setLooperMode(any()));
  });

  testWidgets('a clear the engine refuses names the mode and its reason', (
    tester,
  ) async {
    block = const LooperModeBlock(LooperModeGate.spans, channels: [1]);
    await pump(tester);

    record
      ..chooseLooperMode(LooperMode.band)
      ..resolveLooperMode();
    await tester.pumpAndSettle();

    expect(said.shown.map((notice) => notice.id), [AppNoticeId.looperMode]);
    expect(said.titles, ['Band: the recorded loop lengths do not fit.']);
    verifyNever(() => settings.setLooperMode(any()));
    // The notice passes by itself.
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a switch the engine rejects names the mode (SEG-158)', (
    tester,
  ) async {
    outcome = const RecordLengthOutcome(RecordLengthStatus.rejected);
    await pump(tester);

    record.chooseLooperMode(LooperMode.band);
    await tester.pumpAndSettle();

    expect(said.shown.map((notice) => notice.id), [AppNoticeId.looperMode]);
    expect(said.titles, ['Band: the switch was refused. Try again.']);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the mode notice takes the place of the Loop settings length '
      'advice', (tester) async {
    outcome = const RecordLengthOutcome(RecordLengthStatus.rejected);
    await pump(tester);
    notices.show(
      Notice(
        id: AppNoticeId.loopSettings,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.loopSettingsRefused,
        body: (l10n) => l10n.loopSettingsRefusedBody,
      ),
    );

    record.chooseLooperMode(LooperMode.band);
    await tester.pumpAndSettle();

    expect(notices.state.message?.notice.id, AppNoticeId.looperMode);
    await tester.pump(const Duration(seconds: 12));
    expect(notices.state.message, isNull);
  });

  test('every refusal names its mode', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    for (final gate in LooperModeGate.values) {
      expect(
        looperModeRefusal(l10n, LooperMode.multi, gate),
        startsWith('Multi: '),
      );
    }
  });

  testWidgets('a switch shows no notice', (tester) async {
    await pump(tester);

    record.chooseLooperMode(LooperMode.band);
    await tester.pumpAndSettle();

    expect(said.shown, isEmpty);
    verify(() => settings.setLooperMode(LooperMode.band)).called(1);
  });
}
