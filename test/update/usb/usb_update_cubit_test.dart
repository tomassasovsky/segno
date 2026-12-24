import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

class _MockStorage extends Mock implements StorageRepository;

class _MockUpdates extends Mock implements UpdateRepository;

void main() {
  late Directory root;
  late _MockStorage storage;
  late _MockUpdates updates;
  late StreamController<List<RemovableVolume>> volumes;
  late GuardRegistry guards;
  late bool takeRunning;
  late bool onlineBusy;
  late List<bool> workingLog;
  late int staged;

  RemovableVolume volume({
    int generation = 1,
    RemovableVolumeStatus status = RemovableVolumeStatus.mounted,
  }) {
    final mount = Directory('${root.path}/usb$generation')
      ..createSync(recursive: true);
    return RemovableVolume(
      generation: generation,
      fingerprint: 'fp$generation',
      label: 'SEGNO_USB',
      fsType: 'vfat',
      sizeBytes: 1 << 30,
      status: status,
      mountPoint: mount.path,
    );
  }

  /// The package files the drive listing returns.
  late List<UpdatePackageFile> onDrive;

  /// Puts a package at [path] under the test root on drive [generation].
  void file(String path, {int bytes = 2048, int generation = 1}) => onDrive.add(
    (generation: generation, path: '${root.path}/$path', sizeBytes: bytes),
  );

  setUpAll(() {
    registerFallbackValue(const <RemovableVolume>[]);
    registerFallbackValue(UsbInstallReport.started);
  });

  setUp(() {
    root = Directory.systemTemp.createTempSync('usb_update');
    storage = _MockStorage();
    updates = _MockUpdates();
    volumes = StreamController<List<RemovableVolume>>.broadcast();
    guards = GuardRegistry();
    takeRunning = false;
    onlineBusy = false;
    workingLog = [];
    staged = 0;
    // What the cubit tells the online flow, and what it reads of it.
    when(() => updates.onlineInstallBusy).thenAnswer((_) => onlineBusy);
    when(() => updates.reportUsbInstall(any())).thenAnswer((invocation) {
      switch (invocation.positionalArguments.single as UsbInstallReport) {
        case UsbInstallReport.started:
          workingLog.add(true);
        case UsbInstallReport.ended:
          workingLog.add(false);
        case UsbInstallReport.staged:
          staged++;
      }
    });
    onDrive = [];
    when(() => storage.listUpdatePackages(any()))
        .thenAnswer((_) async => List.of(onDrive));
    when(() => storage.volumes).thenAnswer((_) => volumes.stream);
    when(() => storage.current).thenReturn(const []);
    when(
      () => storage.space(const StorageDestination.internal()),
    ).thenAnswer((_) async => const (totalBytes: 1 << 34, freeBytes: 1 << 33));
    when(() => updates.stagingDirectory).thenReturn('${root.path}/staging');
    when(() => updates.currentVersion())
        .thenAnswer((_) async => Version(1, 0, 0));
  });

  tearDown(() async {
    await volumes.close();
    root.deleteSync(recursive: true);
  });

  UsbUpdateCubit build() {
    final cubit = UsbUpdateCubit(
      storage: storage,
      updates: updates,
      guards: guards,
      takeRunning: () => takeRunning,
      takePollInterval: const Duration(milliseconds: 1),
    );
    addTearDown(cubit.close);
    return cubit;
  }

  /// Waits until [cubit] is in [phase].
  Future<void> waitFor(UsbUpdateCubit cubit, UsbUpdatePhase phase) async {
    if (cubit.state.phase == phase) return;
    await cubit.stream.firstWhere((state) => state.phase == phase);
  }

  /// Waits until [cubit] has read the drive. The drive is read with real
  /// file I/O, which the event queue does not wait for, so a loaded machine
  /// can still be reading after [pumpEventQueue].
  Future<void> read(UsbUpdateCubit cubit) async {
    await pumpEventQueue();
    while (cubit.state.phase == UsbUpdatePhase.reading) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<UsbUpdateCubit> listed(List<RemovableVolume> on) async {
    final cubit = build()..open();
    volumes.add(on);
    await read(cubit);
    return cubit;
  }

  group('listing', () {
    test('no drive asks for one', () async {
      final cubit = await listed(const []);
      expect(cubit.state.phase, UsbUpdatePhase.noDrive);
    });

    test('lists the packages the drive has, with the version a name '
        'carries', () async {
      final usb = volume();
      file('usb1/a-1.1.0.raucb', bytes: 4096);
      file('usb1/segno-updates/b.raucb');
      final cubit = await listed([usb]);
      expect(cubit.state.phase, UsbUpdatePhase.list);
      expect(cubit.state.packages, [
        UsbUpdatePackage(
          generation: 1,
          path: '${root.path}/usb1/a-1.1.0.raucb',
          sizeBytes: 4096,
          version: Version(1, 1, 0),
        ),
        UsbUpdatePackage(
          generation: 1,
          path: '${root.path}/usb1/segno-updates/b.raucb',
          sizeBytes: 2048,
        ),
      ]);
      expect(cubit.state.packages.first.name, 'a-1.1.0.raucb');
      verify(() => storage.listUpdatePackages([usb])).called(1);
    });

    test('a name with no version, or a malformed one, carries none', () async {
      file('usb1/segno-1.2.raucb');
      file('usb1/segno-1.2.3-a..b.raucb');
      final cubit = await listed([volume()]);
      expect(cubit.state.packages.map((p) => p.version), [null, null]);
    });

    test('a drive with no package says so, naming it', () async {
      final cubit = await listed([volume()]);
      expect(cubit.state.phase, UsbUpdatePhase.empty);
      expect(cubit.state.driveLabel, 'SEGNO_USB');
    });

    test('a read-only drive is read like any other', () async {
      final usb = volume(status: RemovableVolumeStatus.readOnly);
      file('usb1/a.raucb');
      final cubit = await listed([usb]);
      expect(cubit.state.packages, hasLength(1));
      verify(() => storage.listUpdatePackages([usb])).called(1);
    });
  });

  group('the page', () {
    test('the drives are followed only while it is open', () async {
      final cubit = build();
      expect(volumes.hasListener, isFalse);
      cubit.open();
      expect(volumes.hasListener, isTrue);
      cubit.leave();
      expect(volumes.hasListener, isFalse);
      expect(cubit.state, const UsbUpdateState());
    });

    test('one on its way out does not end the listing of the next', () async {
      final cubit = await listed([volume()]);
      cubit
        ..open()
        ..leave();
      expect(volumes.hasListener, isTrue);
      expect(cubit.state.phase, UsbUpdatePhase.empty);
    });
  });

  group('installing a package', () {
    late UsbUpdatePackage package;

    Future<UsbUpdateCubit> ready() async {
      final usb = volume();
      file('usb1/segno-1.1.0.raucb');
      final cubit = await listed([usb]);
      package = cubit.state.packages.single;
      return cubit;
    }

    void copies() => when(
      () => storage.copyUpdatePackage(
        generation: any(named: 'generation'),
        sourcePath: any(named: 'sourcePath'),
        stagingDirectory: any(named: 'stagingDirectory'),
        cancelled: any(named: 'cancelled'),
      ),
    ).thenAnswer((_) async => '${root.path}/staging/segno-1.1.0.raucb');

    test('copies into staging, installs it with progress, and lands in '
        'Ready to install', () async {
      final cubit = await ready();
      copies();
      final install = StreamController<double>();
      when(() => updates.installPackage(any()))
          .thenAnswer((_) => install.stream);

      cubit.choose(package);
      await pumpEventQueue();
      verify(
        () => storage.copyUpdatePackage(
          generation: 1,
          sourcePath: package.path,
          stagingDirectory: '${root.path}/staging',
          cancelled: any(named: 'cancelled'),
        ),
      ).called(1);
      verify(
        () => updates.installPackage('${root.path}/staging/segno-1.1.0.raucb'),
      ).called(1);
      expect(cubit.state.phase, UsbUpdatePhase.installing);
      install.add(0.5);
      await pumpEventQueue();
      expect(cubit.state.progress, 0.5);
      await install.close();
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.staged);
      expect(cubit.state.packages, [package]);
      expect(staged, 1);
      verify(() => updates.stagedDrive = 1).called(1);
    });

    test('a second press during the run starts nothing, and the online '
        'flow hears the run start and end', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => copy.future);
      when(() => updates.installPackage(any()))
          .thenAnswer((_) => Stream.fromIterable(const [1.0]));
      cubit
        ..choose(package)
        ..choose(package);
      await pumpEventQueue();
      copy.complete('${root.path}/staging/segno-1.1.0.raucb');
      await pumpEventQueue();
      verify(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).called(1);
      expect(workingLog, [true, false]);
      expect(staged, 1);
    });

    test('leaving the page during the copy stops neither the copy nor the '
        'install (SEG-187)', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      bool Function()? cancelled;
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((invocation) {
        cancelled = invocation.namedArguments[#cancelled] as bool Function()?;
        return copy.future;
      });
      final install = StreamController<double>();
      when(() => updates.installPackage(any()))
          .thenAnswer((_) => install.stream);
      cubit.choose(package);
      await pumpEventQueue();
      cubit.leave();
      expect(cancelled?.call(), isFalse);
      expect(volumes.hasListener, isFalse);
      copy.complete('/staging/segno.raucb');
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.installing);
      await install.close();
      await pumpEventQueue();
      expect(staged, 1);
      expect(workingLog, [true, false]);
      // The next page starts with a list, not this run's end.
      expect(cubit.state.phase, UsbUpdatePhase.closed);
    });

    test('a page opened again during the copy shows it, and Cancel there '
        'stops it', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      bool Function()? cancelled;
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((invocation) {
        cancelled = invocation.namedArguments[#cancelled] as bool Function()?;
        return copy.future;
      });
      cubit.choose(package);
      await pumpEventQueue();
      cubit
        ..leave()
        ..open();
      expect(cubit.state.phase, UsbUpdatePhase.copying);
      expect(cubit.state.chosen, package);
      cubit.cancel();
      expect(cancelled?.call(), isTrue);
      when(() => storage.current).thenReturn([volume()]);
      copy.completeError(const StorageFailure.io('cancelled'));
      await read(cubit);
      expect(cubit.state.phase, UsbUpdatePhase.list);
    });

    test('a run that fails with the page closed is shown when it opens '
        'again, and once', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => copy.future);
      cubit.choose(package);
      await pumpEventQueue();
      cubit.leave();
      copy.completeError(const StorageFailure.volumeLost(1));
      await pumpEventQueue();
      cubit.open();
      // The storage repository gives each new listener the drives there are.
      volumes.add(const []);
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.failed);
      expect(cubit.state.error, UsbUpdateError.removed);
      cubit
        ..leave()
        ..open();
      expect(cubit.state.phase, UsbUpdatePhase.reading);
    });

    test('Back on a failure with the page closed ends it (SEG-253)', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => copy.future);
      cubit.choose(package);
      await pumpEventQueue();
      cubit.leave();
      copy.completeError(const StorageFailure.volumeLost(1));
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.failed);
      cubit.back();
      expect(cubit.state, const UsbUpdateState());
    });

    test('an online download in flight refuses it', () async {
      final cubit = await ready();
      onlineBusy = true;
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.error, UsbUpdateError.busy);
      expect(cubit.state.busyKind, 'other');
    });

    test('an unexpected copy failure says so rather than hanging', () async {
      final cubit = await ready();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenThrow(const FileSystemException('mkdir'));
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.failed);
      expect(cubit.state.error, UsbUpdateError.failed);
    });

    test('a read-only /boot says so', () async {
      final cubit = await ready();
      copies();
      when(() => updates.installPackage(any())).thenAnswer(
        (_) => Stream.error(const BootPartitionReadOnlyException('ro')),
      );
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.error, UsbUpdateError.bootReadOnly);
    });

    test('a take refuses it before anything is copied', () async {
      final cubit = await ready();
      takeRunning = true;
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.failed);
      expect(cubit.state.error, UsbUpdateError.busy);
      expect(cubit.state.busyKind, 'capture');
      verifyNever(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      );
    });

    test('too little room is refused with what it needs, before a byte is '
        'written', () async {
      final cubit = await ready();
      when(
        () => storage.space(const StorageDestination.internal()),
      ).thenAnswer((_) async => const (totalBytes: 1 << 34, freeBytes: 1000));
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.error, UsbUpdateError.noSpace);
      expect(cubit.state.neededBytes, 2048 + kUsbUpdateSpareBytes);
      verifyNever(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      );
    });

    for (final (failure, error) in [
      (const StorageFailure.volumeLost(1), UsbUpdateError.removed),
      (const StorageFailure.full(), UsbUpdateError.noSpace),
      (const StorageFailure.busy(GuardKind.capture), UsbUpdateError.busy),
    ]) {
      test('a copy that fails $failure says ${error.name}', () async {
        final cubit = await ready();
        when(
          () => storage.copyUpdatePackage(
            generation: any(named: 'generation'),
            sourcePath: any(named: 'sourcePath'),
            stagingDirectory: any(named: 'stagingDirectory'),
            cancelled: any(named: 'cancelled'),
          ),
        ).thenThrow(failure);
        cubit.choose(package);
        await pumpEventQueue();
        expect(cubit.state.error, error);
        verifyNever(() => updates.installPackage(any()));
      });
    }

    test('an unverified package says so', () async {
      final cubit = await ready();
      copies();
      when(() => updates.installPackage(any())).thenAnswer(
        (_) => Stream.error(
          const UpdatePackageRefused(UpdatePackageRefusal.unverified),
        ),
      );
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.error, UsbUpdateError.unverified);
      expect(staged, 0);
    });

    test('a package that is not newer names both versions', () async {
      final cubit = await ready();
      copies();
      when(() => updates.installPackage(any())).thenAnswer(
        (_) => Stream.error(
          UpdatePackageRefused(
            UpdatePackageRefusal.notNewer,
            version: Version(0, 9, 0),
          ),
        ),
      );
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.error, UsbUpdateError.notNewer);
      expect(cubit.state.refusedVersion, Version(0, 9, 0));
      expect(cubit.state.installedVersion, Version(1, 0, 0));
    });

    test('a loop recorded during the copy holds the install until it ends '
        '(SEG-187)', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => copy.future);
      when(() => updates.installPackage(any()))
          .thenAnswer((_) => const Stream.empty());
      cubit.choose(package);
      await pumpEventQueue();
      cubit.leave();
      takeRunning = true;
      copy.complete('/staging/segno.raucb');
      await waitFor(cubit, UsbUpdatePhase.waiting);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.phase, UsbUpdatePhase.waiting);
      verifyNever(() => updates.installPackage(any()));

      takeRunning = false;
      await waitFor(cubit, UsbUpdatePhase.closed);
      verify(() => updates.installPackage('/staging/segno.raucb')).called(1);
      expect(staged, 1);
    });

    test('a performance being recorded holds the install too, and Cancel '
        'ends the wait with nothing installed (SEG-187)', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => copy.future);
      cubit.choose(package);
      await pumpEventQueue();
      final take = guards.enter(
        GuardKind.capture,
        const GuardScope.internal(),
        purpose: 'recording',
      );
      copy.complete('/staging/segno.raucb');
      await waitFor(cubit, UsbUpdatePhase.waiting);

      when(() => storage.current).thenReturn([volume()]);
      cubit.cancel();
      await waitFor(cubit, UsbUpdatePhase.list);
      take.release();
      verify(() => updates.discardPackage('/staging/segno.raucb')).called(1);
      verifyNever(() => updates.installPackage(any()));
      expect(workingLog, [true, false]);
    });

    test('Cancel during the copy goes back to the list and installs '
        'nothing', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      bool Function()? cancelled;
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((invocation) {
        cancelled = invocation.namedArguments[#cancelled] as bool Function()?;
        return copy.future;
      });
      cubit.choose(package);
      await pumpEventQueue();
      expect(cubit.state.phase, UsbUpdatePhase.copying);
      cubit.cancel();
      expect(cancelled?.call(), isTrue);
      when(() => storage.current).thenReturn([volume()]);
      copy.completeError(const StorageFailure.io('cancelled'));
      // Back to the list re-reads the drive.
      await read(cubit);
      expect(cubit.state.phase, UsbUpdatePhase.list);
      verifyNever(() => updates.installPackage(any()));
    });

    test('a copy that lands just as Cancel comes is discarded, not '
        'installed', () async {
      final cubit = await ready();
      final copy = Completer<String>();
      when(
        () => storage.copyUpdatePackage(
          generation: any(named: 'generation'),
          sourcePath: any(named: 'sourcePath'),
          stagingDirectory: any(named: 'stagingDirectory'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => copy.future);
      cubit.choose(package);
      await pumpEventQueue();
      cubit.cancel();
      when(() => storage.current).thenReturn([volume()]);
      copy.complete('/staging/segno.raucb');
      await read(cubit);
      expect(cubit.state.phase, UsbUpdatePhase.list);
      verify(() => updates.discardPackage('/staging/segno.raucb')).called(1);
      verifyNever(() => updates.installPackage(any()));
    });
  });
}
