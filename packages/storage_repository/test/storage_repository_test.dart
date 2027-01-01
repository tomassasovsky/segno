import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import 'helpers/harness.dart';

void main() {
  late Harness h;
  late StorageRepository repo;
  // A repository built inside fakeAsync is disposed there too: its stream
  // cancels need that zone's microtasks.
  var disposed = false;

  const internal = StorageDestination.internal();
  const usb1 = StorageDestination.removable(1);

  setUp(() {
    h = Harness();
    disposed = false;
  });
  tearDown(() async {
    if (!disposed) await repo.dispose();
    h.dispose();
  });

  group('volumes', () {
    test('replays the current list to each listener, then every change, '
        'sorted by generation', () async {
      repo = h.build(initial: [h.record(2), h.record(1)]);
      await pumpEventQueue();
      final events = <List<RemovableVolume>>[];
      final sub = repo.volumes.listen(events.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();

      h.client.attach(
        h.record(3, status: RemovableVolumeRecordStatus.readOnly),
      );
      await pumpEventQueue();

      expect(events.first.map((v) => v.generation), [1, 2]);
      expect(
        events.first.first,
        RemovableVolume(
          generation: 1,
          fingerprint: 'SanDisk_Ultra_4C530001-1A2B-3C4D',
          label: 'SEGNO USB',
          fsType: 'exfat',
          mountPoint: h.mountPoint(1),
          sizeBytes: 32 * gib,
          status: RemovableVolumeStatus.mounted,
          writeBytesPerSecond: 16777216,
        ),
      );
      expect(events.last.map((v) => v.generation), [1, 2, 3]);
      expect(events.last.last.status, RemovableVolumeStatus.readOnly);
      expect(repo.current, events.last);
      expect(repo.isRemovableSupported, isTrue);

      // A late listener starts from the current list.
      expect((await repo.volumes.first).map((v) => v.generation), [1, 2, 3]);
    });

    test('every helper status maps, and an ejected volume stays listed until '
        'it is pulled', () async {
      repo = h.build(
        initial: [
          h.record(
            1,
            status: RemovableVolumeRecordStatus.unsupported,
            mounted: false,
          ),
          h.record(
            2,
            status: RemovableVolumeRecordStatus.mountFailed,
            mounted: false,
          ),
          h.record(3, status: RemovableVolumeRecordStatus.ejected),
        ],
      );
      await pumpEventQueue();

      expect(repo.current.map((v) => v.status), [
        RemovableVolumeStatus.unsupported,
        RemovableVolumeStatus.mountFailed,
        RemovableVolumeStatus.ejected,
      ]);
      h.client.detach(3);
      await pumpEventQueue();
      expect(repo.current.map((v) => v.generation), [1, 2]);
    });

    test('a cancelled listener hears nothing more; dispose ends the '
        'others', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final cancelled = <List<RemovableVolume>>[];
      final sub = repo.volumes.listen(cancelled.add);
      await pumpEventQueue();
      await sub.cancel();

      final kept = Completer<void>();
      repo.volumes.listen(null, onDone: kept.complete);
      final phase = Completer<void>();
      repo.ejectPhase.listen(null, onDone: phase.complete);
      await pumpEventQueue();

      h.client.detach(1);
      await pumpEventQueue();
      expect(cancelled, hasLength(1));

      await repo.dispose();
      await kept.future;
      await phase.future;
    });
  });

  group('leases', () {
    test('settled completes at once when nothing is held, and otherwise '
        'only when the last lease is released', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      var idle = false;
      await repo.settled();

      final a = repo.acquire(internal, WritePurpose.recording);
      final b = repo.acquire(usb1, WritePurpose.export);
      unawaited(repo.settled().then((_) => idle = true));
      a.release();
      await pumpEventQueue();
      expect(idle, isFalse);

      b.release();
      await pumpEventQueue();
      expect(idle, isTrue);
    });

    test('Internal and a mounted volume lease; release gives them back, '
        'once', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final a = repo.acquire(internal, WritePurpose.recording);
      final b = repo.acquire(usb1, WritePurpose.export);

      expect(repo.leases, [a.lease, b.lease]);
      expect(repo.leasesOn(usb1), [
        const WriteLease(target: usb1, purpose: WritePurpose.export),
      ]);
      expect(repo.transferInFlight, isTrue);
      expect(b.target, usb1);
      expect(b.purpose, WritePurpose.export);
      expect(a.isHeld, isTrue);

      expect(repo.transferBesidesRecording, isTrue);
      b.release();
      expect(repo.transferInFlight, isTrue);
      expect(repo.transferBesidesRecording, isFalse);
      a
        ..release()
        ..release();
      expect(repo.leases, isEmpty);
      expect(repo.transferInFlight, isFalse);
      expect(a.isHeld, isFalse);
      expect(a.isLost, isFalse);
    });

    test('a volume that cannot take a write refuses with the failure the '
        'write would meet', () async {
      const mountedWithoutPath = RemovableVolumeRecord(
        generation: 6,
        kname: 'sdf1',
        fingerprint: 'x',
        label: '',
        fsType: 'vfat',
        sizeBytes: 0,
        status: RemovableVolumeRecordStatus.mounted,
        readOnly: false,
      );
      repo = h.build(
        initial: [
          h.record(1, status: RemovableVolumeRecordStatus.readOnly),
          h.record(
            2,
            status: RemovableVolumeRecordStatus.unsupported,
            mounted: false,
          ),
          h.record(
            3,
            status: RemovableVolumeRecordStatus.mountFailed,
            mounted: false,
          ),
          h.record(4, status: RemovableVolumeRecordStatus.ejected),
          mountedWithoutPath,
        ],
      );
      await pumpEventQueue();

      void refused(int generation, StorageFailure failure) => expect(
        () => repo.acquire(
          StorageDestination.removable(generation),
          WritePurpose.copy,
        ),
        throwsA(failure),
      );

      refused(1, const StorageFailure.readOnly());
      refused(2, const StorageFailure.unsupported());
      refused(3, const StorageFailure.unsupported());
      refused(4, const StorageFailure.volumeLost(4));
      refused(5, const StorageFailure.volumeLost(5));
      refused(6, const StorageFailure.unsupported());
      expect(repo.leases, isEmpty);

      // A restore only reads: a read-only volume serves it.
      final reading = repo.acquire(
        const StorageDestination.removable(1),
        WritePurpose.restore,
      );
      expect(repo.transferInFlight, isTrue);
      reading.release();
      expect(repo.transferInFlight, isFalse);
    });

    test('a pulled drive completes every lease on it with volumeLost; a later '
        'acquire is refused the same way; the replug is generation + 1 and '
        'leases normally', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final recording = repo.acquire(usb1, WritePurpose.recording);
      final export = repo.acquire(usb1, WritePurpose.export);
      final onInternal = repo.acquire(internal, WritePurpose.backup);

      h.client.detach(1);
      await pumpEventQueue();

      expect(await recording.lost, const StorageFailure.volumeLost(1));
      expect(await export.lost, const StorageFailure.volumeLost(1));
      expect(recording.isHeld, isFalse);
      expect(onInternal.isLost, isFalse);
      expect(repo.leases, [onInternal.lease]);
      expect(
        () => repo.acquire(usb1, WritePurpose.export),
        throwsA(const StorageFailure.volumeLost(1)),
      );

      h.client.attach(h.record(2));
      await pumpEventQueue();
      expect(
        repo
            .acquire(const StorageDestination.removable(2), WritePurpose.export)
            .isHeld,
        isTrue,
      );
    });

    test('a volume that turns ejected (by anyone) fails every lease on it, '
        'not only one that vanishes', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final export = repo.acquire(usb1, WritePurpose.export);

      h.client.update(h.record(1, status: RemovableVolumeRecordStatus.ejected));
      await pumpEventQueue();

      expect(await export.lost, const StorageFailure.volumeLost(1));
      expect(export.isHeld, isFalse);
      expect(repo.transferInFlight, isFalse);
      expect(
        () => repo.acquire(usb1, WritePurpose.export),
        throwsA(const StorageFailure.volumeLost(1)),
      );
    });

    test('withWriteLease runs the body under a lease with the destination '
        'root and returns its value', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final roots = <String>[];
      final held = <List<WritePurpose>>[];
      Future<int> body(String root) async {
        roots.add(root);
        held.add([for (final lease in repo.leases) lease.purpose]);
        return roots.length;
      }

      expect(await repo.withWriteLease(internal, WritePurpose.backup, body), 1);
      expect(await repo.withWriteLease(usb1, WritePurpose.export, body), 2);

      expect(roots, [h.exports, h.mountPoint(1)]);
      expect(held, [
        [WritePurpose.backup],
        [WritePurpose.export],
      ]);
      expect(repo.leases, isEmpty);
    });

    test('withWriteLease fails with volumeLost as soon as the drive is '
        'pulled, while the body is still running', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final never = Completer<void>();

      final result = repo.withWriteLease(
        usb1,
        WritePurpose.export,
        (_) => never.future,
      );
      await pumpEventQueue();
      expect(repo.leasesOn(usb1), hasLength(1));
      h.client.detach(1);

      await expectLater(result, throwsA(const StorageFailure.volumeLost(1)));
      expect(repo.leases, isEmpty);
    });
  });

  group('a read that gives way to an eject (SEG-109)', () {
    test('the readers stream names what each volume is read for, as reads '
        'begin and end; the volumes stream says nothing', () async {
      repo = h.build(initial: [h.record(1), h.record(2)]);
      final volumes = <List<RemovableVolume>>[];
      final readers = <Map<int, Set<ReadPurpose>>>[];
      final volumeSub = repo.volumes.listen(volumes.add);
      final readerSub = repo.readers.listen(readers.add);
      await pumpEventQueue();
      final before = volumes.length;
      expect(readers, [<int, Set<ReadPurpose>>{}]);

      final first = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      final second = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      final other = repo.beginYieldingRead(2, ReadPurpose.presetScan)!;
      await pumpEventQueue();
      expect(readers.last, {
        1: {ReadPurpose.presetScan},
        2: {ReadPurpose.presetScan},
      });
      first.release();
      other.release();
      await pumpEventQueue();
      expect(readers.last, {
        1: {ReadPurpose.presetScan},
      });
      second.release();
      await pumpEventQueue();
      expect(readers.last, isEmpty);
      expect(volumes, hasLength(before));
      await volumeSub.cancel();
      await readerSub.cancel();
    });

    test('one let go after dispose tells nobody', () async {
      repo = h.build(initial: [h.record(1)]);
      final sub = repo.readers.listen((_) {});
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      await repo.dispose();
      read.release();
      expect(read.isHeld, isFalse);
      await sub.cancel();
    });

    test('never refuses an eject: the eject asks it to stop, waits for it '
        'to let go, and only then files its request', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      expect(repo.readersOn(1), [read]);
      expect(repo.leasesOn(usb1), isEmpty);
      expect(repo.transferInFlight, isFalse);

      final outcome = repo.eject(1);
      await read.stopRequested;
      await pumpEventQueue();
      expect(read.isStopRequested, isTrue);
      expect(h.client.pendingRequests, isEmpty, reason: 'still reading');
      expect(repo.current.single.status, RemovableVolumeStatus.ejecting);
      expect(repo.beginYieldingRead(1, ReadPurpose.presetScan), isNull);
      expect(() => repo.eject(1), throwsStateError);

      read.release();
      await pumpEventQueue();
      expect(repo.readersOn(1), isEmpty);
      expect(h.client.pendingRequests, {'req-1': 1});
      h.client.settleEject('req-1', ok: true);
      expect(await outcome, const EjectOutcome.safeToRemove());
    });

    test('the wait never reads as finished: the volume stays ejecting and '
        'the phase busy until the request is filed', () async {
      repo = h.build(initial: [h.record(1)]);
      final phases = <EjectPhase>[];
      final statuses = <RemovableVolumeStatus>[];
      final phaseSub = repo.ejectPhase.listen(phases.add);
      final volumeSub = repo.volumes.listen(
        (volumes) => statuses.addAll(volumes.map((v) => v.status)),
      );
      addTearDown(phaseSub.cancel);
      addTearDown(volumeSub.cancel);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      phases.clear();
      statuses.clear();

      final outcome = repo.eject(1);
      await pumpEventQueue();
      read.release();
      await pumpEventQueue();
      expect(h.client.pendingRequests, {'req-1': 1});
      expect(phases, everyElement(EjectPhase.ejecting));
      expect(statuses, everyElement(RemovableVolumeStatus.ejecting));
      h.client.settleEject('req-1', ok: true);
      expect(await outcome, const EjectOutcome.safeToRemove());
    });

    test('the wait is a transfer in flight: settled completes only once the '
        'eject has ended', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      final outcome = repo.eject(1);
      await pumpEventQueue();
      expect(h.client.pendingRequests, isEmpty, reason: 'still reading');

      expect(repo.transferInFlight, isTrue);
      expect(repo.transferBesidesRecording, isTrue);
      var idle = false;
      unawaited(repo.settled().then((_) => idle = true));
      await pumpEventQueue();
      expect(idle, isFalse);

      read.release();
      await pumpEventQueue();
      expect(idle, isFalse, reason: 'the helper has not answered');
      h.client.settleEject('req-1', ok: true);
      await outcome;
      await pumpEventQueue();
      expect(idle, isTrue);
      expect(repo.transferInFlight, isFalse);
    });

    test('a cancel while the readers stop withdraws the eject: nothing is '
        'filed and the drive is readable again', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      final outcome = repo.eject(1);
      await pumpEventQueue();
      expect(await repo.cancelEject(), isTrue);
      read.release();
      expect(await outcome, const EjectOutcome.cancelled());
      await pumpEventQueue();
      expect(h.client.pendingRequests, isEmpty);
      expect(repo.current.single.status, RemovableVolumeStatus.mounted);
      expect(repo.transferInFlight, isFalse);
      final again = repo.beginYieldingRead(1, ReadPurpose.presetScan);
      expect(again, isNotNull);
      again!.release();
    });

    test('a drive pulled while the readers stop fails the eject as removed, '
        'and files nothing', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      final outcome = repo.eject(1);
      await pumpEventQueue();
      h.client.detach(1);
      await pumpEventQueue();
      read.release();
      expect(await outcome, const EjectOutcome.failed('removed'));
      expect(h.client.pendingRequests, isEmpty);
      expect(repo.transferInFlight, isFalse);
    });

    test('the guard table sees the wait as an eject: a shutdown is refused '
        'meanwhile', () async {
      final guards = GuardRegistry();
      repo = h.build(initial: [h.record(1)], guards: guards);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      final outcome = repo.eject(1);
      await pumpEventQueue();
      expect(
        guards.active,
        contains(
          const ActiveOperation(
            kind: GuardKind.eject,
            scope: GuardScope.removable(1),
            purpose: StorageRepository.ejectPurpose,
          ),
        ),
      );
      expect(
        () => guards.enter(
          GuardKind.restart,
          const GuardScope.internal(),
          purpose: 'power off',
        ),
        throwsA(isA<GuardRefused>()),
      );
      read.release();
      await pumpEventQueue();
      h.client.settleEject('req-1', ok: true);
      await outcome;
    });

    test('a reader that does not let go holds the eject for the timeout '
        'at most', () {
      fakeAsync((async) {
        repo = h.build(initial: [h.record(1)]);
        async.flushMicrotasks();
        final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
        EjectOutcome? outcome;
        unawaited(repo.eject(1).then((o) => outcome = o));
        async.elapse(const Duration(seconds: 4));
        expect(h.client.pendingRequests, isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(h.client.pendingRequests, {'req-1': 1});
        h.client.settleEject('req-1', ok: true);
        async.flushMicrotasks();
        expect(outcome, const EjectOutcome.safeToRemove());
        read.release();
        unawaited(repo.dispose());
        disposed = true;
        async.flushMicrotasks();
      });
    });

    test('is asked to stop when its volume goes, and none begins on a '
        'volume that cannot be read', () async {
      repo = h.build(initial: [h.record(1), h.record(2)]);
      await pumpEventQueue();
      final read = repo.beginYieldingRead(1, ReadPurpose.presetScan)!;
      h.client.detach(1);
      await pumpEventQueue();
      expect(read.isStopRequested, isTrue);
      read.release();
      expect(read.isHeld, isFalse);
      expect(repo.beginYieldingRead(1, ReadPurpose.presetScan), isNull);
      expect(repo.beginYieldingRead(9, ReadPurpose.presetScan), isNull);
      final other = repo.beginYieldingRead(2, ReadPurpose.presetScan)!;
      expect(other.isStopRequested, isFalse);
      other
        ..release()
        ..release();
      expect(repo.readersOn(2), isEmpty);
    });
  });

  group('eject', () {
    test('is refused while a lease holds the volume, naming the purpose, and '
        'files no request', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      final lease = repo.acquire(usb1, WritePurpose.recording);

      await expectLater(
        repo.eject(1),
        throwsA(
          isA<EjectRefused>()
              .having((e) => e.holders, 'holders', [lease.lease])
              .having((e) => '$e', 'toString', 'EjectRefused(recording)'),
        ),
      );
      expect(h.client.pendingRequests, isEmpty);
      expect(repo.current.single.status, RemovableVolumeStatus.mounted);
    });

    test('after release: one request, the ejecting phase, then safe to '
        'remove when the helper reports the volume ejected', () async {
      repo = h.build(initial: [h.record(1)]);
      final phases = <EjectPhase>[];
      final phaseSub = repo.ejectPhase.listen(phases.add);
      addTearDown(phaseSub.cancel);
      await pumpEventQueue();
      repo.acquire(usb1, WritePurpose.recording).release();

      final outcome = repo.eject(1);
      await pumpEventQueue();

      expect(h.client.pendingRequests, {'req-1': 1});
      expect(phases, [EjectPhase.idle, EjectPhase.ejecting]);
      expect(repo.current.single.status, RemovableVolumeStatus.ejecting);
      expect(repo.transferInFlight, isTrue);
      expect(
        () => repo.acquire(usb1, WritePurpose.export),
        throwsA(const StorageFailure.volumeLost(1)),
        reason: 'no new writer may start on a volume being ejected',
      );
      expect(() => repo.eject(1), throwsStateError);

      h.client.settleEject('req-1', ok: true);

      expect(await outcome, const EjectOutcome.safeToRemove());
      await pumpEventQueue();
      expect(phases.last, EjectPhase.idle);
      expect(repo.current.single.status, RemovableVolumeStatus.ejected);
      expect(repo.transferInFlight, isFalse);
    });

    test('a refusal from the kernel fails with its reason and leaves the '
        'volume mounted', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final busy = repo.eject(1);
      await pumpEventQueue();
      h.client.settleEject('req-1', ok: false, reason: 'busy');
      expect(await busy, const EjectOutcome.failed('busy'));

      final silent = repo.eject(1);
      await pumpEventQueue();
      h.client.settleEject('req-2', ok: false);
      expect(await silent, const EjectOutcome.failed('error'));
      expect(repo.current.single.status, RemovableVolumeStatus.mounted);
    });

    test('an answer to an older request does not settle this one', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      var settled = false;

      final outcome = repo.eject(1);
      unawaited(outcome.then((_) => settled = true));
      await pumpEventQueue();
      h.client.update(
        h.record(1, eject: const EjectOutcomeRecord(request: 'old', ok: false)),
      );
      await pumpEventQueue();
      expect(settled, isFalse);

      h.client.settleEject('req-1', ok: true);
      expect(await outcome, const EjectOutcome.safeToRemove());
    });

    test('20 s without an answer fails with timeout and withdraws the '
        'request', () {
      fakeAsync((async) {
        repo = h.build(initial: [h.record(1)]);
        async.flushMicrotasks();
        EjectOutcome? outcome;
        unawaited(repo.eject(1).then((o) => outcome = o));
        async.flushMicrotasks();
        expect(h.client.pendingRequests, hasLength(1));

        async.elapse(const Duration(seconds: 19));
        expect(outcome, isNull);
        async.elapse(const Duration(seconds: 1));

        expect(outcome, const EjectOutcome.failed('timeout'));
        expect(h.client.pendingRequests, isEmpty);
        expect(repo.transferInFlight, isFalse);

        unawaited(repo.dispose());
        async.flushMicrotasks();
        disposed = true;
      });
    });

    test(
      'cancel before the helper answers withdraws the request and '
      'completes cancelled; with nothing in flight it does nothing',
      () async {
        repo = h.build(initial: [h.record(1)]);
        await pumpEventQueue();
        expect(await repo.cancelEject(), isFalse);

        final outcome = repo.eject(1);
        expect(await repo.cancelEject(), isTrue);

        expect(await outcome, const EjectOutcome.cancelled());
        expect(h.client.pendingRequests, isEmpty);
        expect(repo.current.single.status, RemovableVolumeStatus.mounted);
      },
    );

    test('20 s after the helper TOOK the request is not a failure: the '
        "eject stays in flight and ends with the helper's answer", () {
      fakeAsync((async) {
        repo = h.build(initial: [h.record(1)]);
        async.flushMicrotasks();
        EjectOutcome? outcome;
        unawaited(repo.eject(1).then((o) => outcome = o));
        async.flushMicrotasks();
        // The helper deletes the request, then syncs and unmounts.
        h.client.take('req-1');

        async.elapse(const Duration(seconds: 30));
        expect(outcome, isNull, reason: 'not "timeout": it is ejecting');
        expect(repo.current.single.status, RemovableVolumeStatus.ejecting);
        expect(repo.transferInFlight, isTrue);
        expect(
          () => repo.acquire(usb1, WritePurpose.export),
          throwsA(const StorageFailure.volumeLost(1)),
          reason: 'no writer may start on a drive being unmounted',
        );

        h.client.settleEject('req-1', ok: true);
        async.flushMicrotasks();
        expect(outcome, const EjectOutcome.safeToRemove());
        expect(repo.current.single.status, RemovableVolumeStatus.ejected);

        unawaited(repo.dispose());
        async.flushMicrotasks();
        disposed = true;
      });
    });

    test('a taken request with no answer after the longer bound fails with '
        'stillEjecting, and the drive stays ejecting: it may still be '
        'unmounting, so nothing may write to it', () {
      fakeAsync((async) {
        repo = h.build(initial: [h.record(1)]);
        async.flushMicrotasks();
        EjectOutcome? outcome;
        unawaited(repo.eject(1).then((o) => outcome = o));
        async.flushMicrotasks();
        h.client.take('req-1');

        async.elapse(
          const Duration(seconds: 20) + const Duration(seconds: 119),
        );
        expect(outcome, isNull);
        async.elapse(const Duration(seconds: 1));
        expect(
          outcome,
          const EjectOutcome.failed(StorageRepository.stillEjecting),
        );
        expect(repo.current.single.status, RemovableVolumeStatus.ejecting);
        expect(repo.transferInFlight, isTrue);
        expect(
          () => repo.acquire(usb1, WritePurpose.export),
          throwsA(const StorageFailure.volumeLost(1)),
        );
        EjectOutcome? again;
        unawaited(repo.eject(1).then((o) => again = o));
        async.flushMicrotasks();
        expect(
          again,
          const EjectOutcome.failed(StorageRepository.stillEjecting),
        );
        expect(h.client.pendingRequests, isEmpty, reason: 'nothing re-filed');

        // The helper answers at last: the drive reads what it says.
        h.client.settleEject('req-1', ok: true);
        async.flushMicrotasks();
        expect(repo.current.single.status, RemovableVolumeStatus.ejected);
        expect(repo.transferInFlight, isFalse);

        unawaited(repo.dispose());
        async.flushMicrotasks();
        disposed = true;
      });
    });

    test('an unanswered eject ends when the helper refuses or the drive is '
        'pulled', () {
      fakeAsync((async) {
        repo = h.build(initial: [h.record(1), h.record(2)]);
        async.flushMicrotasks();
        for (final generation in [1, 2]) {
          unawaited(repo.eject(generation));
          async.flushMicrotasks();
          h.client.take('req-$generation');
          async.elapse(const Duration(minutes: 3));
        }
        expect(
          repo.current.map((v) => v.status),
          everyElement(RemovableVolumeStatus.ejecting),
        );

        h.client.settleEject('req-1', ok: false, reason: 'busy');
        h.client.detach(2);
        async.flushMicrotasks();

        expect(repo.current.single.generation, 1);
        expect(repo.current.single.status, RemovableVolumeStatus.mounted);
        expect(repo.transferInFlight, isFalse);
        expect(repo.acquire(usb1, WritePurpose.export).isLost, isFalse);

        unawaited(repo.dispose());
        async.flushMicrotasks();
        disposed = true;
      });
    });

    test('a cancel after the helper TOOK the request does not claim it was '
        "cancelled: the eject ends with the helper's answer", () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final outcome = repo.eject(1);
      await pumpEventQueue();
      h.client.take('req-1');
      expect(await repo.cancelEject(), isFalse, reason: 'not withdrawn');
      await pumpEventQueue();
      expect(repo.current.single.status, RemovableVolumeStatus.ejecting);

      h.client.settleEject('req-1', ok: true);
      expect(await outcome, const EjectOutcome.safeToRemove());
    });

    test('a request that cannot be filed fails with error; cancelling it '
        'meanwhile is harmless', () async {
      repo = h.build(usb: _UnfileableClient(initial: [h.record(1)]));
      await pumpEventQueue();

      final outcome = repo.eject(1);
      await repo.cancelEject();

      expect(await outcome, const EjectOutcome.failed('error'));
      expect(repo.transferInFlight, isFalse);
      expect(repo.current.single.status, RemovableVolumeStatus.mounted);
    });

    test('cancel after the helper answered leaves its outcome', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final outcome = repo.eject(1);
      await pumpEventQueue();
      h.client.settleEject('req-1', ok: true);
      await pumpEventQueue();
      await repo.cancelEject();

      expect(await outcome, const EjectOutcome.safeToRemove());
    });

    test('a drive pulled before the helper answers fails with removed, and '
        'so does an eject of a volume that is not there', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();

      final outcome = repo.eject(1);
      await pumpEventQueue();
      h.client.detach(1);

      expect(await outcome, const EjectOutcome.failed('removed'));
      expect(await repo.eject(1), const EjectOutcome.failed('removed'));
    });
  });

  group('space', () {
    test('Internal is measured at the exports root, or its nearest existing '
        'parent before the first capture', () async {
      repo = h.build(createExports: false);
      h.spaces[h.root.path] = const (
        totalBytes: 128 * gib,
        freeBytes: 64 * gib,
      );

      expect(await repo.space(internal), const (
        totalBytes: 128 * gib,
        freeBytes: 64 * gib,
      ));
    });

    test('a removable volume is measured at its mount point only while it is '
        'mounted', () async {
      repo = h.build(
        initial: [
          h.record(1),
          h.record(2, status: RemovableVolumeRecordStatus.readOnly),
          h.record(3, status: RemovableVolumeRecordStatus.ejected),
          h.record(
            4,
            status: RemovableVolumeRecordStatus.unsupported,
            mounted: false,
          ),
        ],
      );
      await pumpEventQueue();
      for (final g in [1, 2, 3]) {
        h.spaces[h.mountPoint(g)] = (totalBytes: 32 * gib, freeBytes: g * gib);
      }

      expect((await repo.space(usb1))?.freeBytes, 1 * gib);
      expect(
        (await repo.space(const StorageDestination.removable(2)))?.freeBytes,
        2 * gib,
      );
      // An ejected volume's mount point is an empty directory on tmpfs:
      // measuring it would report the tmpfs.
      expect(await repo.space(const StorageDestination.removable(3)), isNull);
      expect(await repo.space(const StorageDestination.removable(4)), isNull);
      expect(await repo.space(const StorageDestination.removable(9)), isNull);
    });

    test('recording time on Internal keeps the 1 GB reserve back: the '
        "pen's 64.0 GB free at 48 kHz 24-bit stereo is 60 hr 45 min", () async {
      repo = h.build();
      h.spaces[h.exports] = const (
        totalBytes: 128000000000,
        freeBytes: 64000000000,
      );

      final time = await repo.recordingTimeRemaining(internal, 288000);

      expect(time, const Duration(seconds: 63000000000 ~/ 288000));
      expect(time, const Duration(hours: 60, minutes: 45, seconds: 50));
    });

    test('a removable volume that cannot take a recording offers no '
        'recording time, read-only or being ejected', () async {
      repo = h.build(
        initial: [
          h.record(1, status: RemovableVolumeRecordStatus.readOnly),
          h.record(2),
        ],
      );
      await pumpEventQueue();
      for (final g in [1, 2]) {
        h.spaces[h.mountPoint(g)] = const (
          totalBytes: 32 * gib,
          freeBytes: 24 * gib,
        );
      }

      expect(await repo.recordingTimeRemaining(usb1, 288000), isNull);
      // Its capacity is still a fact the Storage page draws.
      expect((await repo.space(usb1))?.freeBytes, 24 * gib);

      const usb2 = StorageDestination.removable(2);
      expect(await repo.recordingTimeRemaining(usb2, 288000), isNotNull);
      final ejecting = repo.eject(2);
      await pumpEventQueue();
      expect(await repo.recordingTimeRemaining(usb2, 288000), isNull);
      h.client.settleEject('req-1', ok: true);
      await ejecting;
      expect(await repo.recordingTimeRemaining(usb2, 288000), isNull);
    });

    test('recording time on a removable volume applies no reserve', () async {
      repo = h.build(initial: [h.record(1)]);
      await pumpEventQueue();
      h.spaces[h.mountPoint(1)] = const (
        totalBytes: 32 * gib,
        freeBytes: 24 * gib,
      );

      expect(
        await repo.recordingTimeRemaining(usb1, 288000),
        const Duration(seconds: 24 * gib ~/ 288000),
      );
    });

    test('unknown space claims no time; less than the reserve is zero; a '
        'rate that is not positive is a caller error', () async {
      repo = h.build();
      expect(await repo.recordingTimeRemaining(internal, 288000), isNull);

      h.spaces[h.exports] = const (
        totalBytes: 128 * gib,
        freeBytes: StorageRepository.internalReserveBytes ~/ 2,
      );
      expect(
        await repo.recordingTimeRemaining(internal, 288000),
        Duration.zero,
      );
      expect(
        () => repo.recordingTimeRemaining(internal, 0),
        throwsArgumentError,
      );
    });

    test('low internal space is free below the reserve; unknown is not '
        'low', () async {
      repo = h.build();
      expect(await repo.lowInternalSpace(), isFalse);

      h.spaces[h.exports] = const (
        totalBytes: 128 * gib,
        freeBytes: StorageRepository.internalReserveBytes - 1,
      );
      expect(await repo.lowInternalSpace(), isTrue);

      h.spaces[h.exports] = const (
        totalBytes: 128 * gib,
        freeBytes: StorageRepository.internalReserveBytes,
      );
      expect(await repo.lowInternalSpace(), isFalse);
    });
  });

  group('the guard table', () {
    late GuardRegistry guards;

    StorageRepository buildGuarded({int drives = 1}) {
      guards = GuardRegistry();
      return h.build(
        initial: [for (var g = 1; g <= drives; g++) h.record(g)],
        guards: guards,
      );
    }

    test('leases and the eject in flight are reported; a recording lease is '
        'not (the take reports itself as capture)', () async {
      repo = buildGuarded();
      await pumpEventQueue();
      final copy = repo.acquire(internal, WritePurpose.copy);
      final export = repo.acquire(usb1, WritePurpose.export);
      final recording = repo.acquire(usb1, WritePurpose.recording);

      expect(repo.activeOperations, [
        const ActiveOperation(
          kind: GuardKind.transfer,
          scope: GuardScope.internal(),
          purpose: 'copy',
        ),
        const ActiveOperation(
          kind: GuardKind.transfer,
          scope: GuardScope.removable(1),
          purpose: 'export',
        ),
      ]);
      copy.release();
      export.release();
      recording.release();

      final outcome = repo.eject(1);
      await pumpEventQueue();
      expect(guards.active, [
        const ActiveOperation(
          kind: GuardKind.eject,
          scope: GuardScope.removable(1),
          purpose: StorageRepository.ejectPurpose,
        ),
      ]);
      // A take on the drive being ejected is refused at its commit.
      expect(
        guards.blockers(GuardKind.capture, const GuardScope.removable(1)),
        hasLength(1),
      );
      h.client.settleEject('req-1', ok: true);
      await outcome;
      expect(guards.active, isEmpty);
    });

    test('a copy is refused at its commit while a take records on that '
        'volume; a recording lease is not checked', () async {
      repo = buildGuarded();
      await pumpEventQueue();
      final take = guards.enter(
        GuardKind.capture,
        const GuardScope.removable(1),
        purpose: 'recording',
      );

      expect(
        () => repo.acquire(usb1, WritePurpose.copy),
        throwsA(const StorageFailure.busy(GuardKind.capture)),
      );
      // A copy says so too, typed, before writing anything.
      final source = h.source('take.wav', 100);
      await expectLater(
        repo.copyFile(
          source.path,
          usb1,
          'take.wav',
          onConflict: ConflictPolicy.ask,
        ),
        throwsA(const StorageFailure.busy(GuardKind.capture)),
      );
      expect(repo.leases, isEmpty);
      // Internal is another volume.
      repo.acquire(internal, WritePurpose.copy).release();
      // The take's own lease.
      repo.acquire(usb1, WritePurpose.recording).release();
      take.release();
      repo.acquire(usb1, WritePurpose.copy).release();
    });

    test('an eject left unanswered on one drive does not hold an eject of '
        'another', () {
      fakeAsync((async) {
        repo = buildGuarded(drives: 2);
        async.flushMicrotasks();
        unawaited(repo.eject(1));
        async.flushMicrotasks();
        h.client.take('req-1');
        async.elapse(const Duration(minutes: 3));
        expect(repo.current.first.status, RemovableVolumeStatus.ejecting);

        EjectOutcome? second;
        unawaited(repo.eject(2).then((o) => second = o));
        async.flushMicrotasks();
        expect(h.client.pendingRequests, {'req-2': 2});
        h.client.settleEject('req-2', ok: true);
        async.flushMicrotasks();
        expect(second, const EjectOutcome.safeToRemove());

        unawaited(repo.dispose());
        async.flushMicrotasks();
        disposed = true;
      });
    });

    test(
      'the repository registers itself with the table it is given',
      () async {
        repo = buildGuarded();
        await pumpEventQueue();
        final copy = repo.acquire(usb1, WritePurpose.copy);
        expect(guards.active, [
          const ActiveOperation(
            kind: GuardKind.transfer,
            scope: GuardScope.removable(1),
            purpose: 'copy',
          ),
        ]);
        copy.release();
      },
    );

    test('an eject is refused at its commit by a take on that volume or a '
        'shutdown, and files no request', () async {
      repo = buildGuarded();
      await pumpEventQueue();
      for (final (kind, scope) in [
        (GuardKind.capture, const GuardScope.removable(1)),
        (GuardKind.restart, const GuardScope.internal()),
      ]) {
        final other = guards.enter(kind, scope, purpose: kind.name);
        await expectLater(
          repo.eject(1),
          throwsA(
            isA<GuardRefused>().having(
              (e) => e.wants,
              'wants',
              GuardKind.eject,
            ),
          ),
        );
        expect(h.client.pendingRequests, isEmpty);
        expect(repo.current.single.status, RemovableVolumeStatus.mounted);
        other.release();
      }
    });
  });
}

/// A client whose eject requests cannot be written (a read-only run dir).
class _UnfileableClient extends FakeUsbStorageClient {
  new({super.initial});

  @override
  Future<String> requestEject(int generation) async =>
      throw const FileSystemException('Read-only file system');
}
