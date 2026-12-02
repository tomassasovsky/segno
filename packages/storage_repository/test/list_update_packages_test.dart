import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/storage_repository.dart';

import 'helpers/harness.dart';

/// `StorageRepository.listUpdatePackages` (#1270 Part 8): the update packages
/// a drive offers, at its root and in `segno-updates`.
void main() {
  late Harness h;
  late StorageRepository repo;

  setUp(() {
    h = Harness();
    repo = h.build();
  });
  tearDown(() async {
    await repo.dispose();
    h.dispose();
  });

  RemovableVolume volume(
    int generation, {
    RemovableVolumeStatus status = RemovableVolumeStatus.mounted,
    bool mounted = true,
  }) {
    final mount = Directory(h.mountPoint(generation))
      ..createSync(recursive: true);
    return RemovableVolume(
      generation: generation,
      fingerprint: 'fp$generation',
      label: 'SEGNO_USB',
      fsType: 'vfat',
      sizeBytes: 1 << 30,
      status: status,
      mountPoint: mounted ? mount.path : null,
    );
  }

  String file(int generation, String path, {int bytes = 2048}) {
    final file = File('${h.mountPoint(generation)}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(bytes, 1));
    return file.path;
  }

  test('finds packages at the root and in segno-updates, by name, and '
      'nothing else', () async {
    final usb = volume(1);
    final b = file(1, 'segno-updates/b.raucb', bytes: 10);
    final a = file(1, 'a-1.1.0.raucb', bytes: 20);
    file(1, 'c.txt');
    file(1, 'other/d.raucb');
    Directory('${h.mountPoint(1)}/e.raucb').createSync();

    expect(await repo.listUpdatePackages([usb]), [
      (generation: 1, path: a, sizeBytes: 20),
      (generation: 1, path: b, sizeBytes: 10),
    ]);
  });

  test('reads a read-only drive, and every readable drive given', () async {
    final first = volume(1, status: RemovableVolumeStatus.readOnly);
    final second = volume(2);
    final a = file(1, 'a.raucb');
    final b = file(2, 'b.raucb');

    expect(await repo.listUpdatePackages([second, first]), [
      (generation: 1, path: a, sizeBytes: 2048),
      (generation: 2, path: b, sizeBytes: 2048),
    ]);
  });

  test('skips a drive that is not readable or not mounted', () async {
    final ejecting = volume(1, status: RemovableVolumeStatus.ejecting);
    final unmounted = volume(2, mounted: false);
    file(1, 'a.raucb');
    file(2, 'b.raucb');

    expect(await repo.listUpdatePackages([ejecting, unmounted]), isEmpty);
  });

  test('a folder that cannot be read lists nothing', () async {
    final usb = volume(1);
    file(1, 'segno-updates/b.raucb');
    final folder = '${h.mountPoint(1)}/segno-updates';
    Process.runSync('chmod', ['a-r', folder]);
    addTearDown(() => Process.runSync('chmod', ['u+r', folder]));

    expect(await repo.listUpdatePackages([usb]), isEmpty);
  });
}
