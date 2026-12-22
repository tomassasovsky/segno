import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:segno/performance/view/connect_usb_sheet.dart';
import 'package:storage_repository/storage_repository.dart';

import '../../helpers/helpers.dart';
import '../../storage/helpers/storage_rig.dart';

void main() {
  group('showConnectUsbSheet', () {
    late StorageRig rig;
    late RecordingDestinationCubit destination;

    Future<AppLocalizations> pump(WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      rig = StorageRig();
      destination = RecordingDestinationCubit(
        repository: rig.repository,
        looper: _looperAt(() => 48000),
      );
      // unawaited: awaiting a close inside a testWidgets body deadlocks on the
      // binding's stream cancellation (flutter/flutter#139870).
      addTearDown(() => unawaited(destination.close()));
      addTearDown(() => unawaited(rig.dispose()));
      await tester.pumpApp(
        BlocProvider.value(
          value: destination,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: const Key('open'),
                onPressed: () => unawaited(showConnectUsbSheet(context)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return AppLocalizations.of(tester.element(find.byType(Scaffold)));
    }

    testWidgets('Cancel closes it and the take stays on Internal', (
      tester,
    ) async {
      final l10n = await pump(tester);

      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.connectUsbTitle), findsOneWidget);
      expect(find.text(l10n.connectUsbBody), findsOneWidget);

      await tester.tap(find.byKey(const Key('connect_usb_cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('connect_usb_sheet')), findsNothing);
      expect(
        destination.state.destination,
        const StorageDestination.internal(),
      );
      expect(destination.state.awaitingDrive, isFalse);
    });

    testWidgets('a drive plugged while the sheet is up closes it and is '
        'chosen', (tester) async {
      await pump(tester);

      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      // Try again with nothing plugged keeps waiting.
      await tester.tap(find.byKey(const Key('connect_usb_try_again')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('connect_usb_sheet')), findsOneWidget);

      rig.client.attach(usbRecord(1));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('connect_usb_sheet')), findsNothing);
      expect(
        destination.state.destination,
        const StorageDestination.removable(1),
      );
    });
  });
}

class _MockLooper extends Mock implements LooperRepository;

/// A looper whose engine runs at the rate [rate] reads.
LooperRepository _looperAt(int Function() rate) {
  final looper = _MockLooper();
  when(() => looper.state)
      .thenAnswer((_) => LooperState(status: EngineStatus(sampleRate: rate())));
  return looper;
}
