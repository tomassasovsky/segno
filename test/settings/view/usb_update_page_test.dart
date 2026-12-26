import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart' show LooperState;
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/cubit/performance_recorder_cubit.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/settings/view/usb_update_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/free_drives_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

class _MockUsb extends MockCubit<UsbUpdateState> implements UsbUpdateCubit;

class _MockStorage extends Mock implements StorageRepository;

class _MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

class _MockPowerCubit extends MockCubit<PowerState> implements PowerCubit;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockRecorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

final _newer = UsbUpdatePackage(
  generation: 1,
  path: '/media/1/segno-1.1.0.raucb',
  sizeBytes: 3 * 1024 * 1024 + 1,
  version: Version(1, 1, 0),
);

final _older = UsbUpdatePackage(
  generation: 1,
  path: '/media/1/segno-0.9.0.raucb',
  sizeBytes: 1024,
  version: Version(0, 9, 0),
);

final _newest = UsbUpdatePackage(
  generation: 1,
  path: '/media/1/segno-1.2.0.raucb',
  sizeBytes: 1024,
  version: Version(1, 2, 0),
);

const _unversioned = UsbUpdatePackage(
  generation: 1,
  path: '/media/1/update.raucb',
  sizeBytes: 1024,
);

/// Install from USB (SysUsbUpdate): the drive's packages, one picked, and
/// Install and restart.
void main() {
  late _MockUsb usb;
  late _MockPowerCubit power;
  late GuardRegistry guards;
  late _MockStorage storage;

  setUpAll(() => registerFallbackValue(const PowerSnapshot()));

  setUp(() {
    usb = _MockUsb();
    power = _MockPowerCubit();
    guards = GuardRegistry();
    storage = _MockStorage();
    when(() => storage.current).thenReturn(const [
      RemovableVolume(
        generation: 1,
        fingerprint: 'fp1',
        label: 'SEGNO USB',
        fsType: 'vfat',
        sizeBytes: 1 << 30,
        status: RemovableVolumeStatus.mounted,
        mountPoint: '/media/1',
      ),
    ]);
    whenListen(
      power,
      const Stream<PowerState>.empty(),
      initialState: const PowerState(),
    );
  });

  Future<AppLocalizations> pump(
    WidgetTester tester,
    UsbUpdateState state, {
    Stream<UsbUpdateState> states = const Stream.empty(),
    Widget home = const UsbUpdateView(),
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    whenListen(usb, states, initialState: state);
    final update = _MockUpdateCubit();
    whenListen(
      update,
      const Stream<UpdateState>.empty(),
      initialState: UpdateState(currentVersion: Version(1, 0, 0)),
    );
    final looper = _MockLooperBloc();
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(),
    );
    final recorder = _MockRecorder();
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: const PerformanceRecorderIdle(),
    );
    final session = _MockSessionCubit();
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: const SessionState(
        currentSessionName: 'set',
        currentSessionId: 'set',
        sessions: [SessionSummary(id: 'set', name: 'set')],
      ),
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<UsbUpdateCubit>.value(value: usb),
          BlocProvider<UpdateCubit>.value(value: update),
          BlocProvider<PowerCubit>.value(value: power),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          BlocProvider<SessionCubit>.value(value: session),
          BlocProvider(
            create: (_) => FreeDrivesCubit(storage: storage, guards: guards),
          ),
        ],
        child: MultiRepositoryProvider(
          providers: [
            RepositoryProvider.value(value: guards),
            RepositoryProvider<StorageRepository>.value(value: storage),
          ],
          child: MaterialApp(
            theme: AppTheme.neon,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: home,
          ),
        ),
      ),
    );
    // Not settled: the copy's bar runs until the copy ends.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return AppLocalizations.of(tester.element(find.byWidget(home)));
  }

  testWidgets('no drive, reading and an empty drive each say so', (
    tester,
  ) async {
    var l10n = await pump(
      tester,
      const UsbUpdateState(phase: UsbUpdatePhase.noDrive),
    );
    expect(find.text(l10n.updatesUsbNoDrive), findsOneWidget);
    expect(find.text(l10n.updatesUsbChoose), findsOneWidget);
    l10n = await pump(
      tester,
      const UsbUpdateState(phase: UsbUpdatePhase.reading),
    );
    expect(find.text(l10n.updatesUsbReading), findsOneWidget);
    l10n = await pump(
      tester,
      const UsbUpdateState(phase: UsbUpdatePhase.empty, driveLabel: 'STICK'),
    );
    expect(find.text(l10n.updatesUsbEmpty('STICK')), findsOneWidget);
    expect(find.text(l10n.usbUpdateOnDrive('STICK')), findsOneWidget);
  });

  testWidgets('the newer package is picked and installs; an older one is '
      'dimmed and says why', (tester) async {
    final l10n = await pump(
      tester,
      UsbUpdateState(
        phase: UsbUpdatePhase.list,
        driveLabel: 'SEGNO USB',
        packages: [_newer, _older],
      ),
    );
    expect(find.text(l10n.usbUpdateOnDrive('SEGNO USB')), findsOneWidget);
    expect(find.text('Segno 1.1.0'), findsOneWidget);
    expect(find.text(l10n.updatesUsbMegabytes(4)), findsOneWidget);
    expect(find.text(l10n.usbUpdateOlder('1.0.0')), findsOneWidget);
    expect(find.text(l10n.usbUpdateFoot('1.0.0')), findsOneWidget);

    await tester.tap(find.byKey(const Key('usb_update_package_1')));
    await tester.tap(find.byKey(const Key('usb_update_action')));
    verify(() => usb.choose(_newer)).called(1);
    verifyNever(() => usb.choose(_older));
  });

  testWidgets('the highest version is picked first, then one with none', (
    tester,
  ) async {
    await pump(
      tester,
      UsbUpdateState(
        phase: UsbUpdatePhase.list,
        // File-name order: the oldest that installs comes first.
        packages: [_unversioned, _newer, _newest],
      ),
    );
    await tester.tap(find.byKey(const Key('usb_update_action')));
    verify(() => usb.choose(_newest)).called(1);
    expect(newestUsbPackage([_unversioned, _newer]), _newer);
    expect(newestUsbPackage([_unversioned]), _unversioned);
    expect(newestUsbPackage(const []), isNull);
  });

  testWidgets('the copy shows progress, and the button turns into Cancel', (
    tester,
  ) async {
    final l10n = await pump(
      tester,
      UsbUpdateState(phase: UsbUpdatePhase.copying, packages: [_newer]),
    );
    expect(find.text(l10n.updatesUsbCopying), findsOneWidget);
    expect(find.byKey(const Key('usb_update_progress')), findsOneWidget);
    await tester.tap(find.byKey(const Key('usb_update_action')));
    verify(() => usb.cancel()).called(1);
  });

  testWidgets('an install held for a recording says so, and Cancel ends the '
      'wait (SEG-187)', (tester) async {
    final l10n = await pump(
      tester,
      UsbUpdateState(
        phase: UsbUpdatePhase.waiting,
        packages: [_newer],
        chosen: _newer,
      ),
    );
    expect(find.text(l10n.updatesUsbWaiting), findsOneWidget);
    expect(find.byKey(const Key('usb_update_progress')), findsNothing);
    await tester.tap(find.byKey(const Key('usb_update_action')));
    verify(() => usb.cancel()).called(1);
  });

  testWidgets('a staged package says the drive can come out only once '
      'nothing uses it (SEG-187)', (tester) async {
    final backup = guards.enter(
      GuardKind.transfer,
      const GuardScope.removable(1),
      purpose: 'backup',
    );
    await pump(
      tester,
      UsbUpdateState(
        phase: UsbUpdatePhase.staged,
        packages: [_newer],
        chosen: _newer,
      ),
    );
    expect(find.textContaining('You can remove the drive.'), findsNothing);
    backup.release();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.textContaining('You can remove the drive.'), findsOneWidget);
    // Pulled out: there is nothing left to say.
    when(() => storage.current).thenReturn(const []);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.textContaining('You can remove the drive.'), findsNothing);
  });

  testWidgets('a failure says what happened in amber, and Back lists again', (
    tester,
  ) async {
    final l10n = await pump(
      tester,
      UsbUpdateState(
        phase: UsbUpdatePhase.failed,
        error: UsbUpdateError.notNewer,
        refusedVersion: Version(0, 9, 0),
        installedVersion: Version(1, 0, 0),
        packages: [_newer],
      ),
    );
    expect(
      find.text(l10n.updatesUsbNotNewer('0.9.0', '1.0.0')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('usb_update_action')));
    verify(() => usb.back()).called(1);
  });

  testWidgets("a staged package restarts through the power flow's restart", (
    tester,
  ) async {
    final states = StreamController<UsbUpdateState>();
    addTearDown(states.close);
    await pump(
      tester,
      UsbUpdateState(phase: UsbUpdatePhase.installing, packages: [_newer]),
      states: states.stream,
    );
    verifyNever(() => power.restart(any(), save: any(named: 'save')));
    states.add(
      UsbUpdateState(phase: UsbUpdatePhase.staged, packages: [_newer]),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    verify(
      () => power.restart(
        const PowerSnapshot(currentSessionName: 'set'),
        save: any(named: 'save'),
      ),
    ).called(1);
  });

  testWidgets('a package that lands staged as the page closes restarts '
      'nothing (SEG-187)', (tester) async {
    final states = StreamController<UsbUpdateState>();
    addTearDown(states.close);
    final installing = UsbUpdateState(
      phase: UsbUpdatePhase.installing,
      packages: [_newer],
      chosen: _newer,
    );
    await pump(
      tester,
      installing,
      states: states.stream,
      home: const SizedBox(),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator))
      ..push(MaterialPageRoute<void>(builder: (_) => const UsbUpdatePage()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    verify(() => usb.open()).called(1);

    navigator.pop();
    await tester.pump();
    // Still on its way out.
    expect(find.byType(UsbUpdateView), findsOneWidget);
    states.add(installing.copyWith(phase: UsbUpdatePhase.staged));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(UsbUpdateView), findsNothing);
    verify(() => usb.leave()).called(1);
    verifyNever(() => power.restart(any(), save: any(named: 'save')));
  });

  testWidgets('a restart that did not happen leaves Ready to install, and '
      'Install and restart asks again', (tester) async {
    final l10n = await pump(
      tester,
      UsbUpdateState(
        phase: UsbUpdatePhase.staged,
        packages: [_newer],
        chosen: _newer,
      ),
    );
    expect(
      find.text('Ready to install. You can remove the drive.'),
      findsOneWidget,
    );
    expect(find.text(l10n.updatesPageInstallRestart), findsOneWidget);
    expect(find.text(l10n.updatesUsbReading), findsNothing);
    expect(find.byKey(const Key('usb_update_progress')), findsNothing);
    await tester.tap(find.byKey(const Key('usb_update_action')));
    await tester.pump();
    verify(() => power.restart(any(), save: any(named: 'save'))).called(1);
  });
}
