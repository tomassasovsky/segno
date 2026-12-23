import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/performance/cubit/recording_destination_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/storage_settings_page.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import '../../helpers/helpers.dart';
import '../../storage/helpers/storage_rig.dart';

class _MockRecorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockLooper extends Mock implements LooperRepository;

/// The fake, except that the housekeeping write is refused.
class _FailingDeleteFactsClient implements ConsoleFactsClient {
  final _inner = FakeConsoleFactsClient(latency: Duration.zero);

  @override
  Future<int> retiredBluetoothPairings() async => 0;

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() => _inner.storage();

  @override
  Future<ConsoleFactsReading> facts() => _inner.facts();

  @override
  bool get canRemoveCaptures => true;

  @override
  Future<int> removeCaptures(int days) async => throw StateError('read-only');
}

/// The console: it reads its disk and cannot delete captures.
class _NoDeleteFactsClient extends FakeConsoleFactsClient {
  new() : super(latency: Duration.zero);

  @override
  bool get canRemoveCaptures => false;
}

/// A client whose reads hang until [release] is called.
class _SlowFactsClient implements ConsoleFactsClient {
  final _gate = Completer<void>();
  final _inner = FakeConsoleFactsClient(latency: Duration.zero);

  void release() => _gate.complete();

  @override
  Future<int> retiredBluetoothPairings() async => 0;

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() async {
    await _gate.future;
    return await _inner.storage();
  }

  @override
  Future<ConsoleFactsReading> facts() async {
    await _gate.future;
    return await _inner.facts();
  }

  @override
  bool get canRemoveCaptures => true;

  @override
  Future<int> removeCaptures(int days) async => 0;
}

/// A client that throws every read, for the "cannot read the disk" face.
class _FailingFactsClient implements ConsoleFactsClient {
  @override
  Future<int> retiredBluetoothPairings() async => 0;

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() async => throw StateError('no disk');

  @override
  Future<ConsoleFactsReading> facts() async => throw StateError('no disk');

  @override
  bool get canRemoveCaptures => true;

  @override
  Future<int> removeCaptures(int days) async => 0;
}

/// The drive's one button while it reads [label].
Finder _driveButton(String label) => find.byWidgetPredicate(
  (widget) => widget is SetupMorphButton && widget.label == label,
);

/// Eject.
Finder ejectButton() => _driveButton('Eject');

/// Cancel, the same button while an eject can still be stopped.
Finder cancelButton() => _driveButton('Cancel');

void main() {
  group(StorageSettingsPage, () {
    late StorageRig rig;
    late StorageCubit storage;
    late ConsoleFactsCubit facts;
    late RecordingDestinationCubit destination;
    late _MockRecorder recorder;

    Future<AppLocalizations> pump(
      WidgetTester tester, {
      List<RemovableVolumeRecord> volumes = const [],
      void Function(StorageRig rig)? arrange,
      bool page = true,
      GuardRegistry? guards,
      ConsoleFactsClient? client,
      PerformanceRecorderState recording = const PerformanceRecorderIdle(),
    }) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      rig = StorageRig(volumes: volumes, guards: guards);
      for (final record in volumes) {
        rig.spaces[mountPoint(record.generation)] = const (
          totalBytes: usbTotal,
          freeBytes: usbFree,
        );
      }
      arrange?.call(rig);
      storage = StorageCubit(
        repository: rig.repository,
        sampleRate: () => 48000,
      );
      facts = ConsoleFactsCubit(
        // Zero latency: even `Future.delayed(Duration.zero)` schedules a
        // timer a testWidgets body would wait on forever.
        facts: ConsoleFactsRepository(
          client: client ?? FakeConsoleFactsClient(latency: Duration.zero),
        ),
        settings: SettingsRepository(store: FakeKeyValueStore()),
      );
      final looper = _MockLooper();
      when(
        () => looper.state,
      ).thenReturn(const LooperState(status: EngineStatus(sampleRate: 48000)));
      destination = RecordingDestinationCubit(
        repository: rig.repository,
        looper: looper,
      );
      recorder = _MockRecorder();
      whenListen(
        recorder,
        const Stream<PerformanceRecorderState>.empty(),
        initialState: recording,
      );
      // unawaited: awaiting a close inside a testWidgets body deadlocks on the
      // binding's stream cancellation (flutter/flutter#139870).
      addTearDown(() => unawaited(storage.close()));
      addTearDown(() => unawaited(facts.close()));
      addTearDown(() => unawaited(destination.close()));
      addTearDown(() => unawaited(rig.dispose()));
      await tester.pumpApp(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: storage),
            BlocProvider.value(value: facts),
            BlocProvider.value(value: destination),
            BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          ],
          child: Scaffold(
            body: page ? const StorageSettingsPage() : const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return AppLocalizations.of(tester.element(find.byType(Scaffold).first));
    }

    Finder inDrive(int generation, Finder finder) => find.descendant(
      of: find.byKey(Key('storage_drive_$generation')),
      matching: finder,
    );

    SetupButton button(WidgetTester tester, String key) =>
        tester.widget<SetupButton>(find.byKey(Key(key)));

    group('Internal storage', () {
      testWidgets('the free figure, the disk, and the recording estimate: '
          '64 GB free of 128 GB, about 60 hours', (tester) async {
        final l10n = await pump(tester);

        expect(find.text(l10n.setupStorageInternal), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('storage_internal_free')))
              .data,
          '64 GB',
        );
        expect(
          find.text('free of 128 GB. About 60 hours of stereo recording.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('storage_low_space_banner')), findsNothing);
      });

      testWidgets('the legend names every part of the disk, and Free is the '
          "capacity read's, not the breakdown's", (tester) async {
        final l10n = await pump(tester);

        for (final (name, figure) in [
          (l10n.storageSessionsTitle, 41.6),
          (l10n.storageCapturesTitle, 6.2),
          (l10n.setupStoragePlugins, 1.1),
          (l10n.storageSystemTitle, 4.7),
        ]) {
          expect(find.text(name), findsWidgets, reason: name);
          expect(
            find.text(l10n.storageGigabytes(figure)),
            findsWidgets,
            reason: '$name reads $figure GB',
          );
        }
        expect(
          find.descendant(
            of: find.byKey(const Key('storage_legend_free')),
            matching: find.text('64 GB'),
          ),
          findsOneWidget,
        );
        // The breakdown's own free figure, read once on open, would
        // disagree with the capacity read every few seconds.
        expect(find.text(l10n.storageGigabytes(12.4)), findsNothing);
        expect(find.byKey(const Key('storage_internal_bar')), findsOneWidget);
      });

      testWidgets('0.2 GB free: one decimal, no room to record, and the '
          'warning', (tester) async {
        final l10n = await pump(
          tester,
          arrange: (rig) => rig.internal(free: 200000000),
        );

        expect(
          tester
              .widget<Text>(find.byKey(const Key('storage_internal_free')))
              .data,
          '0.2 GB',
        );
        expect(
          find.text('free of 128 GB. ${l10n.setupStorageNoRecording}'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('storage_low_space_banner')),
          findsOneWidget,
        );
        expect(find.text(l10n.storageLowInternal), findsOneWidget);
      });

      testWidgets('under an hour left: the estimate in minutes', (
        tester,
      ) async {
        // 1 GB reserve, then 288 kB/s: 0.5 GB is about 28 minutes.
        await pump(tester, arrange: (rig) => rig.internal(free: 1500000000));

        expect(
          find.textContaining('minutes of stereo recording.'),
          findsOneWidget,
        );
      });

      testWidgets('Internal unmeasured: the breakdown gives the figures and '
          'no estimate is claimed', (tester) async {
        await pump(tester, arrange: (rig) => rig.internal());

        expect(
          tester
              .widget<Text>(find.byKey(const Key('storage_internal_free')))
              .data,
          '12 GB',
        );
        expect(find.text('free of 66 GB.'), findsOneWidget);
      });

      testWidgets('neither read: Capacity unavailable and no legend '
          'figures', (tester) async {
        final l10n = await pump(
          tester,
          arrange: (rig) => rig.internal(),
          client: _FailingFactsClient(),
        );

        expect(find.text(l10n.storageCapacityUnavailable), findsOneWidget);
        expect(find.byKey(const Key('storage_internal_free')), findsNothing);
        expect(find.byKey(const Key('storage_legend_free')), findsNothing);
        expect(find.text(l10n.storageGigabytes(0)), findsNothing);
      });

      testWidgets('capacity is read on open and every 5 s while the page is '
          'up, and the timer goes with the page', (tester) async {
        await pump(tester, page: false);
        final closed = rig.reads;
        await tester.pump(const Duration(seconds: 30));
        expect(rig.reads, closed, reason: 'no page, no periodic read');

        await tester.pumpApp(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: storage),
              BlocProvider.value(value: facts),
              BlocProvider.value(value: destination),
              BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
            ],
            child: const Scaffold(body: StorageSettingsPage()),
          ),
        );
        await tester.pump();
        final opened = rig.reads;
        expect(opened, greaterThan(closed), reason: 'a read on open');

        await tester.pump(const Duration(seconds: 5));
        expect(rig.reads, greaterThan(opened), reason: 'a read at 5 s');

        await tester.pumpApp(const SizedBox.shrink());
        final gone = rig.reads;
        await tester.pump(const Duration(seconds: 30));
        expect(rig.reads, gone, reason: 'the timer left with the page');
      });
    });

    group('USB drive', () {
      testWidgets('no drive: the empty stick and what a drive is for', (
        tester,
      ) async {
        final l10n = await pump(tester);

        expect(find.byKey(const Key('storage_drive_none')), findsOneWidget);
        expect(find.text(l10n.setupStorageNoDrive), findsOneWidget);
        expect(find.text(l10n.setupStorageNoDriveBody), findsOneWidget);
        expect(find.text(l10n.setupStorageUsbHelp), findsOneWidget);
        expect(ejectButton(), findsNothing);
      });

      testWidgets('a mounted 32 GB SEGNO USB: 24.2 GB free of 32 GB, and '
          'Eject; a read-only one can be ejected too', (tester) async {
        await pump(
          tester,
          volumes: [
            usbRecord(1),
            usbRecord(2, status: RemovableVolumeRecordStatus.readOnly),
          ],
        );

        expect(inDrive(1, find.text('SEGNO USB')), findsOneWidget);
        expect(inDrive(1, find.text('24.2 GB free of 32 GB')), findsOneWidget);
        expect(inDrive(1, ejectButton()), findsOneWidget);
        expect(inDrive(2, ejectButton()), findsOneWidget);
      });

      testWidgets('Eject: Ejecting… with Cancel, then Safe to remove and the '
          'reassurance', (tester) async {
        final l10n = await pump(tester, volumes: [usbRecord(1)]);

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();

        expect(inDrive(1, find.text(l10n.storageUsbEjecting)), findsOneWidget);
        expect(inDrive(1, cancelButton()), findsOneWidget);
        expect(ejectButton(), findsNothing);
        expect(rig.client.pendingRequests, {'req-1': 1});

        rig.client.settleEject('req-1', ok: true);
        await tester.pumpAndSettle();

        expect(
          inDrive(1, find.text(l10n.storageUsbSafeToRemove)),
          findsOneWidget,
        );
        expect(
          inDrive(1, find.text(l10n.storageUsbSafeToRemoveBody)),
          findsOneWidget,
        );
        expect(cancelButton(), findsNothing);
      });

      testWidgets('Eject turns into Cancel as one button: the old word goes '
          'before the new one comes, and the width eases', (tester) async {
        await pump(tester, volumes: [usbRecord(1)]);
        final action = find.byKey(const Key('storage_drive_action'));
        Finder words(String label) =>
            find.descendant(of: action, matching: find.text(label));
        double width() => tester
            .getSize(
              find.descendant(of: action, matching: find.byType(Container)),
            )
            .width;
        final start = width();

        await tester.tap(action);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(words('Eject'), findsOneWidget);
        expect(words('Cancel'), findsNothing);
        final middle = width();
        await tester.pump(const Duration(milliseconds: 60));
        expect(words('Eject'), findsNothing);
        expect(words('Cancel'), findsOneWidget);
        await tester.pumpAndSettle();
        final end = width();
        expect(end, greaterThan(start), reason: 'Cancel is the longer word');
        expect(middle, inExclusiveRange(start, end), reason: 'it eases');

        await tester.tap(action);
        await tester.pumpAndSettle();
      });

      testWidgets('a refused eject says so under the drive, and Eject is '
          'there to try again', (tester) async {
        final l10n = await pump(tester, volumes: [usbRecord(1)]);

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();
        rig.client.settleEject('req-1', ok: false, reason: 'busy');
        await tester.pumpAndSettle();

        expect(
          inDrive(1, find.byKey(const Key('storage_eject_failed'))),
          findsOneWidget,
        );
        expect(find.text(l10n.storageEjectFailed), findsOneWidget);

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();
        expect(rig.client.pendingRequests, {'req-2': 1});
        expect(find.byKey(const Key('storage_eject_failed')), findsNothing);
        rig.client.settleEject('req-2', ok: true);
        await tester.pumpAndSettle();
      });

      testWidgets('Cancel withdraws the request and the drive stays', (
        tester,
      ) async {
        await pump(tester, volumes: [usbRecord(1)]);

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();
        await tester.tap(cancelButton());
        await tester.pumpAndSettle();

        expect(rig.client.pendingRequests, isEmpty);
        expect(inDrive(1, find.text('SEGNO USB')), findsOneWidget);
        expect(ejectButton(), findsOneWidget);
      });

      testWidgets('an eject the guard table refuses says what holds the '
          'drive in its own words', (tester) async {
        final guards = GuardRegistry();
        final shutdown = guards.enter(
          GuardKind.restart,
          const GuardScope.internal(),
          purpose: 'power off',
        );
        addTearDown(shutdown.release);
        final l10n = await pump(
          tester,
          volumes: [usbRecord(1)],
          guards: guards,
        );

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();

        expect(find.text(l10n.operationBusy('restart')), findsOneWidget);
        expect(find.text(l10n.storageEjectFailed), findsNothing);
      });

      testWidgets('an eject the helper took and never answered says how to '
          'get out: unplug the drive', (tester) async {
        final l10n = await pump(tester, volumes: [usbRecord(1)]);

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();
        rig.client.take('req-1');
        await tester.pump(const Duration(minutes: 3));
        await tester.pumpAndSettle();

        expect(inDrive(1, find.text(l10n.storageUsbEjecting)), findsOneWidget);
        expect(find.text(l10n.storageEjectStuck), findsOneWidget);

        rig.client.detach(1);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('storage_eject_stuck')), findsNothing);
        expect(find.byKey(const Key('storage_drive_none')), findsOneWidget);
      });

      testWidgets('a Cancel after the helper took the eject drops Cancel and '
          'says the eject cannot be stopped', (tester) async {
        final l10n = await pump(tester, volumes: [usbRecord(1)]);

        await tester.tap(ejectButton());
        await tester.pumpAndSettle();
        rig.client.take('req-1');
        await tester.tap(cancelButton());
        await tester.pumpAndSettle();

        expect(cancelButton(), findsNothing);
        expect(find.text(l10n.storageEjectUnderway), findsOneWidget);

        rig.client.settleEject('req-1', ok: true);
        await tester.pumpAndSettle();
        expect(
          inDrive(1, find.text(l10n.storageUsbSafeToRemove)),
          findsOneWidget,
        );
        expect(find.byKey(const Key('storage_eject_underway')), findsNothing);
      });

      testWidgets('while a lease holds the drive Eject is disabled and the '
          'drive names the work; a tap files nothing', (tester) async {
        final l10n = await pump(tester, volumes: [usbRecord(1)]);
        rig.repository
          ..acquire(const StorageDestination.removable(1), WritePurpose.copy)
          ..acquire(
            const StorageDestination.removable(1),
            WritePurpose.recording,
          );
        // Leases have no event of their own; the next read (at most 5 s away
        // while the page is open) shows it.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        expect(
          inDrive(
            1,
            find.text(
              l10n.storageUsbInUse(
                'SEGNO USB',
                '${l10n.storagePurposeCopy}, ${l10n.storagePurposeRecording}',
              ),
            ),
          ),
          findsOneWidget,
        );
        expect(tester.widget<SetupMorphButton>(ejectButton()).onTap, isNull);

        await tester.tap(ejectButton(), warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(rig.client.pendingRequests, isEmpty);
      });

      testWidgets('a preset scan is named under the drive, and Eject stays', (
        tester,
      ) async {
        final l10n = await pump(tester, volumes: [usbRecord(1)]);
        final read = rig.repository.beginYieldingRead(
          1,
          ReadPurpose.presetScan,
        )!;
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(
          inDrive(
            1,
            find.text(
              l10n.storageUsbReading(
                'SEGNO USB',
                l10n.storagePurposePresetScan,
              ),
            ),
          ),
          findsOneWidget,
        );
        expect(tester.widget<SetupMorphButton>(ejectButton()).onTap, isNotNull);
        read.release();
      });

      testWidgets('unsupported, unformatted and failed drives say what they '
          'are, with nothing to eject', (tester) async {
        final l10n = await pump(
          tester,
          volumes: [
            usbRecord(
              2,
              label: '',
              fsType: 'hfsplus',
              status: RemovableVolumeRecordStatus.unsupported,
              mounted: false,
            ),
            usbRecord(
              3,
              fsType: 'none',
              status: RemovableVolumeRecordStatus.unsupported,
              mounted: false,
            ),
            usbRecord(
              4,
              status: RemovableVolumeRecordStatus.mountFailed,
              mounted: false,
            ),
            usbRecord(
              6,
              fsType: 'zfs',
              status: RemovableVolumeRecordStatus.unsupported,
              mounted: false,
            ),
          ],
        );

        expect(inDrive(2, find.text(l10n.storageUsbUnnamed)), findsOneWidget);
        expect(
          inDrive(2, find.text(l10n.storageUsbUnsupported('HFS+'))),
          findsOneWidget,
        );
        expect(
          inDrive(3, find.text(l10n.storageUsbUnformatted)),
          findsOneWidget,
        );
        expect(
          inDrive(4, find.text(l10n.storageUsbMountFailed)),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('storage_drive_6')),
          100,
          scrollable: find.descendant(
            of: find.byKey(const Key('storage_usb_drives')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          inDrive(6, find.text(l10n.storageUsbUnsupported('ZFS'))),
          findsOneWidget,
        );
        expect(find.byType(SetupMorphButton), findsNothing);
        expect(find.byType(SetupButton), findsOneWidget);
      });

      testWidgets('a mounted drive that cannot be measured says so', (
        tester,
      ) async {
        final l10n = await pump(
          tester,
          volumes: [usbRecord(1)],
          arrange: (rig) => rig.spaces.remove(mountPoint(1)),
        );
        expect(
          inDrive(1, find.text(l10n.storageCapacityUnavailable)),
          findsOneWidget,
        );
      });
    });

    group('Performance recordings save to', () {
      testWidgets('no drive: USB drive opens Connect a USB drive, and Cancel '
          'leaves the take on Internal', (tester) async {
        final l10n = await pump(tester);

        expect(find.text(l10n.setupStorageSaveTo), findsOneWidget);
        expect(
          tester
              .widget<SetupOption>(
                find.byKey(const Key('storage_save_to_internal')),
              )
              .selected,
          isTrue,
        );
        await tester.tap(find.byKey(const Key('storage_save_to_connect_usb')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.connectUsbTitle), findsOneWidget);

        await tester.tap(find.byKey(const Key('connect_usb_cancel')));
        await tester.pumpAndSettle();
        expect(
          destination.state.destination,
          const StorageDestination.internal(),
        );
      });

      testWidgets('a drive is offered by name and chosen', (tester) async {
        await pump(tester, volumes: [usbRecord(1)]);

        expect(
          find.descendant(
            of: find.byKey(const Key('storage_save_to_usb_1')),
            matching: find.text('SEGNO USB'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('storage_save_to_usb_1')));
        await tester.pumpAndSettle();
        expect(
          destination.state.destination,
          const StorageDestination.removable(1),
        );
      });

      testWidgets('a drive too slow to keep up cannot be chosen, and says '
          'why', (tester) async {
        final l10n = await pump(
          tester,
          volumes: [usbRecord(1, writeBytesPerSecond: 1000)],
        );

        expect(
          tester
              .widget<SetupOption>(
                find.byKey(const Key('storage_save_to_usb_1')),
              )
              .onTap,
          isNull,
        );
        expect(find.text(l10n.saveToTooSlow('SEGNO USB')), findsOneWidget);
      });

      testWidgets('while a take records the choice is locked', (tester) async {
        await pump(
          tester,
          recording: const PerformanceRecorderArmed(
            elapsed: Duration(seconds: 5),
            overrun: false,
          ),
        );

        expect(
          tester
              .widget<SetupOption>(
                find.byKey(const Key('storage_save_to_connect_usb')),
              )
              .onTap,
          isNull,
        );
      });
    });

    group('Free up space', () {
      testWidgets('deleting captures asks first, and the figure afterwards '
          'comes from a re-read', (tester) async {
        final l10n = await pump(tester);
        String sentence() => tester
            .widget<Text>(find.byKey(const Key('storage_captures_sentence')))
            .data!;

        expect(
          sentence(),
          l10n.setupStorageCaptures(l10n.storageGigabytes(6.2)),
        );
        expect(find.text(l10n.setupStorageDeleteCaptures(30)), findsOneWidget);

        await tester.tap(find.byKey(const Key('storage_delete_captures')));
        await tester.pumpAndSettle();
        // Backing out changes nothing.
        await tester.tap(find.byKey(const Key('console_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(
          sentence(),
          l10n.setupStorageCaptures(l10n.storageGigabytes(6.2)),
        );

        await tester.tap(find.byKey(const Key('storage_delete_captures')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('console_confirm_confirm')));
        await tester.pumpAndSettle();

        // The fake mutates its own figures, so this number could not have
        // been guessed from anything the page already held.
        expect(
          sentence(),
          l10n.setupStorageCaptures(l10n.storageGigabytes(2.1)),
        );
      });

      testWidgets('a delete says how many went under its button, then that '
          'none is old enough; the next visit starts clean', (tester) async {
        final l10n = await pump(tester);
        final result = find.byKey(const Key('storage_deleted_captures'));
        Future<void> delete() async {
          await tester.tap(find.byKey(const Key('storage_delete_captures')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('console_confirm_confirm')));
          await tester.pumpAndSettle();
        }

        expect(result, findsNothing);

        await delete();
        expect(tester.widget<Text>(result).data, 'Deleted 14 captures');
        expect(
          tester.getTopLeft(result).dy,
          greaterThan(
            tester
                .getBottomLeft(find.byKey(const Key('storage_delete_captures')))
                .dy,
          ),
        );

        await delete();
        expect(
          tester.widget<Text>(result).data,
          l10n.setupStorageNoOldCaptures(30),
        );

        // What opening the page does.
        await facts.load();
        await tester.pumpAndSettle();
        expect(result, findsNothing);
      });

      testWidgets('a refused write says so beside its button, and the '
          'figures stay', (tester) async {
        final l10n = await pump(tester, client: _FailingDeleteFactsClient());

        await tester.tap(find.byKey(const Key('storage_delete_captures')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('console_confirm_confirm')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('storage_action_failed')), findsOneWidget);
        expect(find.byKey(const Key('storage_deleted_captures')), findsNothing);
        expect(find.text(l10n.storageUnknown), findsNothing);
        expect(facts.state.hasStorage, isTrue);
        expect(facts.state.busy, isFalse);
      });

      testWidgets('a build that cannot delete captures draws no button, and '
          'keeps the size and the way to the Library', (tester) async {
        final l10n = await pump(tester, client: _NoDeleteFactsClient());

        expect(find.byKey(const Key('storage_delete_captures')), findsNothing);
        expect(
          find.text(l10n.setupStorageCaptures(l10n.storageGigabytes(6.2))),
          findsOneWidget,
        );
        expect(find.byKey(const Key('storage_open_library')), findsOneWidget);
      });

      testWidgets('nothing is claimed while the read is in flight', (
        tester,
      ) async {
        final client = _SlowFactsClient();
        final l10n = await pump(tester, client: client);

        expect(find.text(l10n.storageUnknown), findsNothing);
        expect(find.text(l10n.setupStorageCapturesPlain), findsOneWidget);
        expect(button(tester, 'storage_delete_captures').onTap, isNull);

        client.release();
        await tester.pumpAndSettle();
        expect(button(tester, 'storage_delete_captures').onTap, isNotNull);
      });

      testWidgets('a build that cannot read the disk says so, and there is '
          'nothing to delete', (tester) async {
        final l10n = await pump(tester, client: _FailingFactsClient());

        expect(find.text(l10n.storageUnknown), findsOneWidget);
        expect(button(tester, 'storage_delete_captures').onTap, isNull);
      });

      testWidgets('Sessions and takes leads to the Library', (tester) async {
        final l10n = await pump(tester);

        final row = tester.widget<SetupLinkRow>(
          find.byKey(const Key('storage_open_library')),
        );
        expect(row.label, l10n.storageSessionsTitle);
        expect(row.sub, l10n.setupStorageSessionsSub);
        expect(row.onTap, isNotNull);
      });
    });
  });
}
