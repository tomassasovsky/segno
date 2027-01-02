import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:meta/meta.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart'
    as engine
    show RenameOutcome, StorageIo;
import 'package:storage_repository/src/copy_names.dart';
import 'package:storage_repository/src/drive_export.dart';
import 'package:storage_repository/src/drive_texts.dart';
import 'package:storage_repository/src/models/conflict_policy.dart';
import 'package:storage_repository/src/models/eject_outcome.dart';
import 'package:storage_repository/src/models/removable_volume.dart';
import 'package:storage_repository/src/models/storage_destination.dart';
import 'package:storage_repository/src/models/storage_failure.dart';
import 'package:storage_repository/src/models/storage_volume.dart';
import 'package:storage_repository/src/write_lease.dart';
import 'package:storage_repository/src/yielding_read.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

/// An update package file [StorageRepository.listUpdatePackages] found: the
/// drive it is on, where it is, and its size.
typedef UpdatePackageFile = ({int generation, String path, int sizeBytes});

/// Copies [source] into [part] (created or truncated) and fsyncs it, so the
/// bytes are on the device before the rename publishes the file. Polls
/// [shouldAbort] before every write and throws a [FileSystemException] when it
/// returns true. A failure to open or read the SOURCE is thrown as a
/// [SourceReadFailure], so it is never blamed on the destination. The default
/// is [StorageRepository.copyChunks]; tests inject failures through it.
typedef CopyBytes = Future<void> Function(
  File source,
  File part,
  bool Function() shouldAbort,
);

/// The source of a copy could not be opened or read. Nothing about the
/// destination is implied: the copy reports it as `StorageFailure.io` at
/// once, without waiting to see whether a drive went away.
class SourceReadFailure implements Exception {
  /// Creates a [SourceReadFailure] for [cause].
  const new(this.cause);

  /// What the read met.
  final FileSystemException cause;

  @override
  String toString() => 'cannot read the source: ${cause.message}';
}

/// The one owner of where a write may go: Internal and removable volumes,
/// their capacity, who is writing, whether a drive may be ejected, and a copy
/// that leaves existing content intact on every failure (#1177).
///
/// Nothing here forks the app (#806): volumes come from the USB client's
/// inotify watch, capacity from the engine's `statvfs`, eject from a request
/// file the image's helper serves.
///
/// It is one owner of the app's guard table (accepted behaviour 6.12, #1221):
/// [acquire] and [eject] check the table at their commit, and the leases and
/// the eject in flight are reported to it as [activeOperations], so a session
/// apply, a shutdown or a take sees them at its own commit. A `recording`
/// lease is the exception on both counts: the take's commit is the
/// performance repository's `capture` guard, scoped to the same volume, and
/// reporting the lease as well would make the take refuse itself.
class StorageRepository implements ActiveOperationSource {
  /// Creates a [StorageRepository].
  ///
  /// [_exportsRoot] is the resolver the performance repository is wired with:
  /// Internal is measured there and Internal copies land under it.
  /// [_volumeSpace] is the engine's `statvfs` (synchronous, microseconds on a
  /// local volume; null when the path cannot be measured). [_storageIo] is
  /// the engine's durable-publication primitives (#1198): a rename that never
  /// replaces and a directory sync, both things Dart cannot do itself (see
  /// [copyFile]). The caller passes the engine's own.
  /// [guards] is the app's one guard table; the repository registers itself
  /// with it as a source, so the table sees its leases and eject however the
  /// table was made.
  new({
    required this._client,
    required this._exportsRoot,
    required this._volumeSpace,
    required GuardRegistry guards,
    required this._storageIo,
    this.ejectTimeout = const Duration(seconds: 20),
    this.ejectServedTimeout = const Duration(minutes: 2),
    this.volumeLossGrace = const Duration(seconds: 10),
    this.readerStopTimeout = const Duration(seconds: 5),
    @visibleForTesting CopyBytes? copyBytes,
  }) : _guards = guards,
       _copyBytes = copyBytes ?? copyChunks {
    _subscription = _client.volumes.listen(_onRecords);
    guards.addSource(this);
  }

  /// Space kept free on Internal so the system, the session store and Undo
  /// audio never run out behind a recording: accepted behaviour §6.7's "1 GB
  /// reserve", and the Storage page's "Internal storage · 1.0 GB reserved".
  /// Decimal, like every figure the page prints: a 1 GiB reserve would read
  /// "1.1 GB reserved", and the pen's 64.0 GB free would not come to its
  /// 60 hr 45 min at 48 kHz 24-bit stereo.
  static const int internalReserveBytes = 1000000000;

  /// How long an eject request may wait for the helper to take it. If it is
  /// still waiting then, it is withdrawn and the eject fails with `timeout`.
  final Duration ejectTimeout;

  /// How long an eject the helper has already taken may take to answer. The
  /// helper syncs and unmounts after it takes a request, and on a slow stick,
  /// or behind another drive's work, that can outlast [ejectTimeout]; the
  /// eject stays in flight (the volume reads `ejecting`) rather than being
  /// reported failed while the drive is about to be ejected anyway.
  final Duration ejectServedTimeout;

  /// How long a copy that failed the way a pulled drive fails (EIO, ENOENT,
  /// ENODEV, ENXIO on the destination) waits for the drive's record to go
  /// before calling it an I/O error rather than a lost volume. The write
  /// fails the moment the drive goes; the helper removes the record when its
  /// detach runs, which can queue behind another drive's attach.
  final Duration volumeLossGrace;

  /// How long an eject waits for the [YieldingRead]s on its volume to let
  /// go before it asks the helper to unmount anyway.
  final Duration readerStopTimeout;

  final UsbStorageClient _client;
  final Future<String> Function() _exportsRoot;
  final StorageVolume? Function(String path) _volumeSpace;
  final engine.StorageIo _storageIo;
  final GuardRegistry _guards;
  final CopyBytes _copyBytes;

  late final StreamSubscription<List<RemovableVolumeRecord>> _subscription;
  final _volumeListeners = <StreamController<List<RemovableVolume>>>{};
  final _phaseListeners = <StreamController<EjectPhase>>{};
  final _readerListeners = <StreamController<Map<int, Set<ReadPurpose>>>>{};
  final _exports = StreamController<DriveExportProgress>.broadcast(sync: true);
  final _leases = <HeldLease>[];
  final _readers = <YieldingRead>[];

  /// The volume whose readers an eject is stopping before it files its
  /// request; it reads `ejecting` meanwhile, and the guard table sees an
  /// eject of it.
  int? _quieting;

  /// Whether [cancelEject] withdrew the eject while its readers stopped.
  bool _quietCancelled = false;
  final _settledWaiters = <Completer<void>>[];
  final _liveParts = <String>{};
  final _sweptDirectories = <String>{};
  final _unanswered = <int, String>{};
  final _random = Random.secure();
  Map<int, RemovableVolumeRecord> _records = const {};
  _Eject? _eject;

  /// Whether this build can see removable volumes at all (the appliance image
  /// with the helper). When false, [volumes] stays empty and the UI says "USB
  /// unavailable" rather than "no drive".
  bool get isRemovableSupported => _client.isSupported;

  // ---- volumes -------------------------------------------------------------

  /// The removable volumes: the current list for each new listener, then
  /// every change (a plug, an unplug, a probe landing, an eject served).
  /// Sorted by generation. An ejected volume stays listed until it is pulled,
  /// so "Safe to remove" can be drawn.
  Stream<List<RemovableVolume>> get volumes =>
      _replaying(_volumeListeners, () => current);

  /// The volumes as of the last change.
  List<RemovableVolume> get current => [
    for (final record in _records.values)
      RemovableVolume.fromRecord(
        record,
        ejecting: _ejecting(record.generation),
      ),
  ];

  // In flight now, or taken by the helper and still unanswered after the
  // eject gave up waiting: either way the drive may be unmounting.
  bool _ejecting(int generation) =>
      _eject?.generation == generation ||
      _quieting == generation ||
      _unanswered.containsKey(generation);

  /// Whether an eject is in flight: the current phase for each new listener,
  /// then every change.
  Stream<EjectPhase> get ejectPhase => _replaying(_phaseListeners, _phase);

  /// What each volume is being read for by reads that give way
  /// ([beginYieldingRead]), by generation, for the Storage page: the
  /// current map for each new listener, then every read beginning or
  /// ending. A volume nobody reads is absent.
  Stream<Map<int, Set<ReadPurpose>>> get readers =>
      _replaying(_readerListeners, _readPurposes);

  Map<int, Set<ReadPurpose>> _readPurposes() {
    final purposes = <int, Set<ReadPurpose>>{};
    for (final read in _readers) {
      (purposes[read.generation] ??= {}).add(read.purpose);
    }
    return purposes;
  }

  EjectPhase _phase() => _eject == null && _quieting == null
      ? EjectPhase.idle
      : EjectPhase.ejecting;

  // One controller per listener, seeded inside onListen: nothing that
  // happens between subscribing and the first event can be missed.
  static Stream<T> _replaying<T>(
    Set<StreamController<T>> listeners,
    T Function() now,
  ) {
    late final StreamController<T> controller;
    controller = StreamController<T>(
      onListen: () {
        listeners.add(controller);
        controller.add(now());
      },
      onCancel: () {
        listeners.remove(controller);
      },
    );
    return controller.stream;
  }

  void _onRecords(List<RemovableVolumeRecord> records) {
    final next = {for (final record in records) record.generation: record};
    // A lease holds only a volume that can take its writes: one that is gone,
    // and one that has been ejected (its mount point is then a bare directory
    // on the tmpfs until the drive is pulled), both fail it.
    for (final held in List.of(_leases)) {
      final target = held.target;
      if (target is! RemovableDestination) continue;
      final status = next[target.generation]?.status;
      // A read hold needs the volume readable; a read-only one serves it.
      final keeps = held.purpose.reads
          ? status == RemovableVolumeRecordStatus.mounted ||
                status == RemovableVolumeRecordStatus.readOnly
          : status == RemovableVolumeRecordStatus.mounted;
      if (!keeps) {
        held.markLost(StorageFailure.volumeLost(target.generation));
      }
    }
    // A read that gives way stops once its volume cannot be read.
    for (final read in List.of(_readers)) {
      final status = next[read.generation]?.status;
      if (status != RemovableVolumeRecordStatus.mounted &&
          status != RemovableVolumeRecordStatus.readOnly) {
        read.requestStop();
      }
    }
    _records = next;
    // A taken eject that outlived the wait is over once the drive answers
    // (its record names the request, or turns ejected) or goes.
    _unanswered.removeWhere((generation, request) {
      final record = next[generation];
      return record == null ||
          record.eject?.request == request ||
          record.status == RemovableVolumeRecordStatus.ejected;
    });
    _settleEject();
    _publishVolumes();
  }

  void _publishVolumes() {
    final list = current;
    for (final listener in _volumeListeners) {
      listener.add(list);
    }
  }

  void _publishReaders() {
    final purposes = _readPurposes();
    for (final listener in _readerListeners) {
      // A read let go after [dispose] finds its listeners closed.
      if (!listener.isClosed) listener.add(purposes);
    }
  }

  void _publishPhase() {
    final phase = _phase();
    for (final listener in _phaseListeners) {
      listener.add(phase);
    }
  }

  // ---- leases --------------------------------------------------------------

  /// The leases currently held, in the order they were taken.
  List<WriteLease> get leases => [for (final held in _leases) held.lease];

  /// The leases held on [destination].
  List<WriteLease> leasesOn(StorageDestination destination) => [
    for (final held in _leases)
      if (held.target == destination) held.lease,
  ];

  /// Whether a write or an eject is in progress (shutdown's guard, §7.8).
  bool get transferInFlight =>
      _leases.isNotEmpty ||
      _eject != null ||
      _quieting != null ||
      _unanswered.isNotEmpty;

  /// [transferInFlight], leaving out the drive a take is being recorded to:
  /// power off finishes that take first (SEG-275).
  bool get transferBesidesRecording =>
      _leases.any((held) => held.purpose != WritePurpose.recording) ||
      _eject != null ||
      _quieting != null ||
      _unanswered.isNotEmpty;

  /// Completes once no lease is held and no eject is in flight; at once when
  /// none is. Restart and shutdown wait on it before they halt (§7.8).
  Future<void> settled() {
    if (!transferInFlight) return Future<void>.value();
    final waiter = Completer<void>();
    _settledWaiters.add(waiter);
    return waiter.future;
  }

  void _notifySettled() {
    if (transferInFlight || _settledWaiters.isEmpty) return;
    final waiters = List.of(_settledWaiters);
    _settledWaiters.clear();
    for (final waiter in waiters) {
      waiter.complete();
    }
  }

  /// Takes a hold on [destination] for [purpose]. Throws the
  /// [StorageFailure] a write there would meet: `readOnly`, `unsupported`, or
  /// `volumeLost` for a generation that is not present, is being ejected or
  /// has been ejected; or `busy` naming what holds it when the guard table
  /// forbids a `transfer` there now (a take on that volume, a shutdown).
  ///
  /// The table is checked here, at the commit, and the lease itself is then
  /// reported through [activeOperations] for as long as it is held. A
  /// `recording` lease is not checked or reported (see the class note).
  /// [item] narrows the hold to one path there, so that an operation on
  /// another item, such as a session save, is not refused.
  HeldLease acquire(
    StorageDestination destination,
    WritePurpose purpose, {
    String? item,
  }) {
    if (destination is RemovableDestination) {
      if (purpose.reads) {
        _checkReadable(destination.generation);
      } else {
        _checkWritable(destination.generation);
      }
    }
    if (purpose != WritePurpose.recording) {
      try {
        _guards
            .enter(
              GuardKind.transfer,
              _scopeOf(destination, item),
              purpose: purpose.name,
            )
            .release();
      } on GuardRefused catch (refusal) {
        throw StorageFailure.busy(refusal.blockers.first.kind);
      }
    }
    final held = HeldLease(
      WriteLease(target: destination, purpose: purpose, item: item),
      onRelease: (released) {
        _leases.remove(released);
        _notifySettled();
      },
    );
    _leases.add(held);
    return held;
  }

  // ---- reads that give way ------------------------------------------------

  /// The reads that give way held on volume [generation], for the Storage
  /// page to name beside Eject (they never disable it).
  List<YieldingRead> readersOn(int generation) => [
    for (final read in _readers)
      if (read.generation == generation) read,
  ];

  /// Begins a read of volume [generation] for [purpose] that gives way to
  /// its eject ([YieldingRead]): no eject is refused for it. Null when the
  /// volume cannot be read now: it is gone, not mounted or being ejected.
  /// The reader must stop when [YieldingRead.stopRequested] completes and
  /// [YieldingRead.release] it in every case.
  YieldingRead? beginYieldingRead(int generation, ReadPurpose purpose) {
    if (_ejecting(generation) || _mountedPath(generation) == null) {
      return null;
    }
    final read = YieldingRead(
      generation: generation,
      purpose: purpose,
      onRelease: (read) {
        _readers.remove(read);
        _publishReaders();
      },
    );
    _readers.add(read);
    _publishReaders();
    return read;
  }

  /// Asks every reader on [generation] to stop and waits for them to let
  /// go, for [readerStopTimeout] at most.
  Future<void> _stopReaders(int generation) async {
    final readers = readersOn(generation);
    for (final read in readers) {
      read.requestStop();
    }
    await Future.wait([for (final read in readers) read.released])
        .timeout(readerStopTimeout, onTimeout: () => const []);
  }

  /// Runs [body] under a lease on [target] for [purpose], with the
  /// destination's root (the exports root for Internal, the mount point for a
  /// volume), and releases the lease afterwards. Completes with
  /// [StorageFailure.volumeLost] as soon as the volume goes away, even if
  /// [body] is still running; [body]'s own writes then fail on their own, so
  /// a body must stop at its first failure rather than recreate directories.
  /// With a purpose that only reads ([WritePurpose.reads]) a read-only volume
  /// serves it too.
  Future<T> withWriteLease<T>(
    StorageDestination target,
    WritePurpose purpose,
    Future<T> Function(String root) body,
  ) async {
    final held = acquire(target, purpose);
    try {
      final root = await _writeRoot(target);
      return await Future.any([
        body(root),
        held.lost.then<T>((failure) => throw failure),
      ]);
    } finally {
      held.release();
    }
  }

  void _checkWritable(int generation) {
    final record = _records[generation];
    if (record == null || _ejecting(generation)) {
      throw StorageFailure.volumeLost(generation);
    }
    switch (record.status) {
      case RemovableVolumeRecordStatus.mounted:
        if (record.mountPoint != null) return;
        throw const StorageFailure.unsupported();
      case RemovableVolumeRecordStatus.readOnly:
        throw const StorageFailure.readOnly();
      case RemovableVolumeRecordStatus.unsupported:
      case RemovableVolumeRecordStatus.mountFailed:
        throw const StorageFailure.unsupported();
      case RemovableVolumeRecordStatus.ejected:
        throw StorageFailure.volumeLost(generation);
    }
  }

  void _checkReadable(int generation) {
    if (_ejecting(generation) || _mountedPath(generation) == null) {
      throw StorageFailure.volumeLost(generation);
    }
  }

  bool _writable(int generation) {
    try {
      _checkWritable(generation);
      return true;
    } on StorageFailure {
      return false;
    }
  }

  /// Where writes to [destination] go; only called once a lease holds it.
  Future<String> _writeRoot(StorageDestination destination) async {
    return switch (destination) {
      InternalDestination() => await _exportsRoot(),
      RemovableDestination(:final generation) =>
        _records[generation]!.mountPoint!,
    };
  }

  // ---- eject ---------------------------------------------------------------

  /// Ejects [generation].
  ///
  /// Refused with [EjectRefused] while any lease holds the volume, before any
  /// request is written, and with a [StateError] while another eject is in
  /// flight. A [YieldingRead] on the volume never refuses it: the eject
  /// reports [EjectPhase.ejecting], asks the read to stop and waits for it
  /// to let go ([readerStopTimeout] at most) before it files the request.
  /// Otherwise files the request, reports [EjectPhase.ejecting], and
  /// completes with the outcome: safe to remove once the helper reports the
  /// volume ejected; failed with the helper's reason (`busy`, `error`), with
  /// `removed` if the drive is pulled first, with `error` if the request
  /// could not be filed, or with `timeout`; cancelled through [cancelEject].
  ///
  /// `timeout` is reported only when nothing is ejecting the drive: after
  /// [ejectTimeout] a request the helper has not taken is withdrawn and the
  /// eject fails. One the helper has taken cannot be withdrawn (it is already
  /// syncing and unmounting), so the eject stays in flight until the helper
  /// answers, for [ejectServedTimeout] at most. Past that it completes
  /// [stillEjecting], and the drive goes on reading `ejecting` (no lease can
  /// start on it, shutdown waits) until the helper answers or the drive is
  /// pulled: the unmount may still finish, and a writer let in meanwhile
  /// would write into the bare mount point. Ejecting it again before then
  /// also answers [stillEjecting].
  ///
  /// Throws [GuardRefused] when the guard table forbids an eject of this
  /// volume now (a take or a copy on it that holds no lease here, a
  /// shutdown); the eject in flight is then reported through
  /// [activeOperations].
  Future<EjectOutcome> eject(int generation) async {
    if (_refusedEject(generation) case final refused?) return refused;
    if (readersOn(generation).isNotEmpty) {
      _quieting = generation;
      _quietCancelled = false;
      _publishPhase();
      _publishVolumes();
      await _stopReaders(generation);
      // From here to `_eject` below runs in one step, so no listener sees
      // the eject end between the wait and the request.
      _quieting = null;
      void ended() {
        _publishPhase();
        _publishVolumes();
        _notifySettled();
      }

      if (_quietCancelled) {
        // Withdrawn while the readers stopped: nothing was filed, and the
        // drive is readable again.
        ended();
        return const EjectOutcome.cancelled();
      }
      // The drive may have been pulled while the readers stopped. Nothing
      // else can begin on it meanwhile: it reads `ejecting`, so a lease or
      // a guard that conflicts with an eject is refused.
      if (!_records.containsKey(generation)) {
        ended();
        return const EjectOutcome.failed('removed');
      }
    }
    final eject = _Eject(generation, _client.requestEject(generation));
    _eject = eject;
    _publishPhase();
    _publishVolumes();
    try {
      try {
        eject.requestId = await eject.request;
      } on FileSystemException {
        return const EjectOutcome.failed('error');
      }
      _settleEject();
      final answer = eject.outcome.future;
      return await answer.timeout(
        ejectTimeout,
        onTimeout: () async {
          if (await _client.cancelEject(eject.requestId!)) {
            return const EjectOutcome.failed('timeout');
          }
          // Taken: the helper is syncing and unmounting, and its answer is
          // coming. Saying "failed" now would be followed by the drive being
          // ejected anyway.
          return await answer.timeout(
            ejectServedTimeout,
            onTimeout: () {
              _unanswered[generation] = eject.requestId!;
              return const EjectOutcome.failed(stillEjecting);
            },
          );
        },
      );
    } finally {
      _eject = null;
      _publishPhase();
      _publishVolumes();
      _notifySettled();
    }
  }

  /// Withdraws the eject in flight if the helper has not taken it yet, and
  /// says whether it did; the eject then completes cancelled. An eject still
  /// waiting for its volume's readers to stop has filed nothing, so it is
  /// always withdrawn: it completes cancelled once they have. `false` when
  /// nothing is in flight, and when the helper has already taken the request:
  /// it is syncing and unmounting, the eject carries on and completes with
  /// the helper's answer, and a caller should say so rather than look as if
  /// the cancel worked.
  Future<bool> cancelEject() async {
    if (_eject == null && _quieting != null) {
      _quietCancelled = true;
      return true;
    }
    final eject = _eject;
    if (eject == null) return false;
    final String requestId;
    try {
      requestId = await eject.request;
    } on FileSystemException {
      return false; // never filed: eject() reports that itself
    }
    final withdrawn = await _client.cancelEject(requestId);
    if (withdrawn && !eject.outcome.isCompleted) {
      eject.outcome.complete(const EjectOutcome.cancelled());
    }
    return withdrawn;
  }

  /// The reason an eject fails with when the helper took the request and has
  /// not answered: the drive may still be unmounting.
  static const String stillEjecting = 'stillEjecting';

  /// What an eject is called in the guard table.
  static const String ejectPurpose = 'eject';

  /// Why [eject] cannot go ahead for [generation] now, as it answers:
  /// thrown when a lease, another eject or the guard table refuses it, an
  /// outcome when the drive is gone or still ejecting; null when it may.
  EjectOutcome? _refusedEject(int generation) {
    final holders = leasesOn(StorageDestination.removable(generation));
    if (holders.isNotEmpty) throw EjectRefused(holders);
    if (_eject != null || _quieting != null) {
      throw StateError('an eject is already in flight');
    }
    if (!_records.containsKey(generation)) {
      return const EjectOutcome.failed('removed');
    }
    if (_unanswered.containsKey(generation)) {
      return const EjectOutcome.failed(stillEjecting);
    }
    _guards
        .enter(
          GuardKind.eject,
          GuardScope.removable(generation),
          purpose: ejectPurpose,
        )
        .release();
    return null;
  }

  /// The leases (as `transfer`) and the eject in flight, waiting for its
  /// volume's readers, or still unanswered (as `eject`), for the guard
  /// table. Recording leases are left out: the
  /// take reports itself as `capture`.
  @override
  Iterable<ActiveOperation> get activeOperations => [
    for (final held in _leases)
      if (held.purpose != WritePurpose.recording)
        ActiveOperation(
          kind: GuardKind.transfer,
          scope: _scopeOf(held.target, held.lease.item),
          purpose: held.purpose.name,
        ),
    for (final generation in {
      ?_eject?.generation,
      ?_quieting,
      ..._unanswered.keys,
    })
      ActiveOperation(
        kind: GuardKind.eject,
        scope: GuardScope.removable(generation),
        purpose: ejectPurpose,
      ),
  ];

  static GuardScope _scopeOf(StorageDestination destination, String? item) =>
      switch (destination) {
        InternalDestination() => GuardScope.internal(item: item),
        RemovableDestination(:final generation) => GuardScope.removable(
          generation,
          item: item,
        ),
      };

  void _settleEject() {
    final eject = _eject;
    if (eject == null || eject.requestId == null) return;
    if (eject.outcome.isCompleted) return;
    final record = _records[eject.generation];
    if (record == null) {
      eject.outcome.complete(const EjectOutcome.failed('removed'));
      return;
    }
    final answer = record.eject;
    if (answer == null || answer.request != eject.requestId) return;
    eject.outcome.complete(
      answer.ok
          ? const EjectOutcome.safeToRemove()
          : EjectOutcome.failed(answer.reason ?? 'error'),
    );
  }

  // ---- capacity ------------------------------------------------------------

  /// Total and free bytes of [destination]'s volume, or null when it cannot
  /// be measured: a removable volume that is not mounted (absent, ejected,
  /// unsupported) or a path the engine cannot answer for.
  ///
  /// `freeBytes` is the filesystem's available figure, with NO reserve taken
  /// off: the Internal reserve ([internalReserveBytes]) applies only to
  /// [recordingTimeRemaining] and [lowInternalSpace].
  Future<StorageVolume?> space(StorageDestination destination) async {
    final path = switch (destination) {
      InternalDestination() => _nearestExisting(await _exportsRoot()),
      RemovableDestination(:final generation) => _mountedPath(generation),
    };
    return path == null ? null : _volumeSpace(path);
  }

  /// How long a recording at [bytesPerSecond] fits on [destination]: free
  /// space less [internalReserveBytes] on Internal, free space as is on a
  /// removable volume, never below zero. Null when the space is unknown
  /// (unknown capacity cannot claim available time, §6.7), and null for a
  /// removable volume that cannot take a recording (read-only, being
  /// ejected, ejected, unsupported): it has no recording time to offer.
  Future<Duration?> recordingTimeRemaining(
    StorageDestination destination,
    int bytesPerSecond,
  ) async {
    if (bytesPerSecond <= 0) {
      throw ArgumentError.value(bytesPerSecond, 'bytesPerSecond');
    }
    if (destination is RemovableDestination &&
        !_writable(destination.generation)) {
      return null;
    }
    final measured = await space(destination);
    if (measured == null) return null;
    final reserve = destination is InternalDestination
        ? internalReserveBytes
        : 0;
    final usable = measured.freeBytes - reserve;
    return Duration(seconds: usable < 0 ? 0 : usable ~/ bytesPerSecond);
  }

  /// Whether Internal has less free space than [internalReserveBytes]. False
  /// when Internal cannot be measured: unknown is not full.
  Future<bool> lowInternalSpace() async =>
      isLowInternalSpace(await space(const StorageDestination.internal()));

  /// The rule [lowInternalSpace] applies, for a reading of Internal a caller
  /// already holds (the Storage page reads it every few seconds and must not
  /// measure twice, or keep its own copy of the rule).
  static bool isLowInternalSpace(StorageVolume? internal) =>
      internal != null && internal.freeBytes < internalReserveBytes;

  /// Refuses a write to [destination] of files of [fileBytes] when one is
  /// larger than its filesystem holds (#1794): a FAT32 stick holds no file
  /// of 4 GiB or more ([RemovableVolume.maxFileBytes]). Throws
  /// [StorageFileTooLarge] naming the largest such file, so a writer that
  /// calls it before its first write refuses with nothing written. Internal
  /// has no such limit, and a volume that is not listed is left to the
  /// write's own checks.
  void checkFileSizes(StorageDestination destination, Iterable<int> fileBytes) {
    if (destination is! RemovableDestination) return;
    final record = _records[destination.generation];
    if (record == null) return;
    final limit = RemovableVolume.maxFileBytesOf(record.fsType);
    if (limit == null) return;
    final largest = fileBytes.fold<int>(0, max);
    if (largest > limit) {
      throw StorageFailure.fileTooLarge(
        fsType: record.fsType,
        maxFileBytes: limit,
        fileBytes: largest,
      );
    }
  }

  String? _mountedPath(int generation) {
    final record = _records[generation];
    return switch (record?.status) {
      RemovableVolumeRecordStatus.mounted ||
      RemovableVolumeRecordStatus.readOnly => record!.mountPoint,
      _ => null,
    };
  }

  // statvfs needs a path that exists, and the exports root does not exist
  // before the first capture; the volume is the same one level up.
  static String _nearestExisting(String path) {
    var dir = Directory(path);
    while (!dir.existsSync() && dir.parent.path != dir.path) {
      dir = dir.parent;
    }
    return dir.path;
  }

  // ---- copy ----------------------------------------------------------------

  /// Copies the file at [sourcePath] to `<root>/<relativePath>` on
  /// [destination], where the root is the exports root for Internal and the
  /// mount point for a removable volume, and returns the path written.
  ///
  /// The bytes go to a part file of the copy's own (`.<name>.<random>.part`,
  /// hidden, so neither the Library nor a computer lists it, and never shared
  /// with another copy in flight), are fsynced, and are renamed to the final
  /// name; then the whole volume is synced (`syncfs`, then a flush of the
  /// device's cache, on the appliance's Linux: see `StorageIo.syncVolume`
  /// for elsewhere), so the rename, every directory the copy created and
  /// the file's size in its new entry are on the device before the copy
  /// returns. A directory sync would not do: on vfat a rename writes the new
  /// entry with size 0, and only the file's inode, written back later, fills
  /// it in (#1797). A sync the device refuses fails the copy as `io`: the
  /// file is in place but not known to be durable, and "copied" is not
  /// claimed. The destination never holds a half-written file under its final
  /// name, and on any failure the part is deleted and the source is not
  /// touched. Parts a crash left behind are swept by the first copy into each
  /// directory.
  ///
  /// A name already there (a file or a directory) is handled per
  /// [onConflict]: `ask` throws [NameConflict] before writing anything,
  /// `keepBoth` writes `name (2).ext` (then ` (3)`, ...), `replace` renames
  /// over it. For `ask` and `keepBoth` the part is published with a rename
  /// that never replaces (`renameat2(RENAME_NOREPLACE)` through the engine),
  /// so a file that appears under the name while the bytes are copied is
  /// never overwritten: `ask` then throws [NameConflict] after all, and
  /// `keepBoth` takes the next suffix. Where the filesystem cannot refuse a
  /// replacement, the name is claimed with an exclusive create first and the
  /// part renamed over the empty claim.
  ///
  /// Failures are typed [StorageFailure]s: `full` (ENOSPC), `readOnly` (EROFS,
  /// or a read-only volume), `volumeLost` when the volume goes away before or
  /// during the copy, `unsupported` for a volume that cannot be written,
  /// `fileTooLarge` before anything is written for a source larger than the
  /// destination's filesystem holds ([checkFileSizes]), `io` for the rest, a
  /// source that cannot be read included. A lease with
  /// purpose `copy` is held throughout, so eject and shutdown wait for it.
  ///
  /// [relativePath] must stay inside the root: not empty, not absolute, and
  /// with no empty, `.` or `..` segment.
  ///
  /// [onWritten] is told how many of the source's bytes are in the part so
  /// far, before every write after the first. When [cancelled] turns true the
  /// copy stops at its next write, deletes its part and throws
  /// [DriveExportCancelled].
  Future<String> copyFile(
    String sourcePath,
    StorageDestination destination,
    String relativePath, {
    required ConflictPolicy onConflict,
    void Function(int bytes)? onWritten,
    bool Function()? cancelled,
  }) async {
    final segments = segmentsInsideRoot(relativePath);
    final held = acquire(destination, WritePurpose.copy);
    try {
      checkFileSizes(destination, [_lengthOf(sourcePath)]);
      final root = await _writeRoot(destination);
      final wanted = '$root/$relativePath';
      if (onConflict == ConflictPolicy.ask && _taken(wanted)) {
        throw NameConflict(wanted);
      }
      final directory = File(wanted).parent;
      final part = File(
        '${directory.path}/.${segments.last}.${_partId()}.part',
      );
      _liveParts.add(part.path);
      try {
        directory.createSync(recursive: true);
        _sweepStaleParts(directory);
        // Polled before every write, when the part holds what was written.
        bool stop() {
          if (held.isLost || (cancelled?.call() ?? false)) return true;
          if (onWritten != null) {
            final written = _lengthOf(part.path);
            if (written > 0) onWritten(written);
          }
          return false;
        }

        await _copyBytes(File(sourcePath), part, stop);
        if (held.isLost) throw const FileSystemException('volume lost');
        final target = _publish(part, wanted, onConflict);
        try {
          _storageIo.syncVolume(root);
        } on FileSystemException catch (e) {
          // The file is in place and complete; only its durability is in
          // doubt. A pulled drive is still a lost volume (the sync carries
          // the errno); anything else says where the file is.
          final failure = await _classify(e, destination, held);
          throw failure is StorageIo
              ? StorageFailure.io(failure.reason, writtenTo: target)
              : failure;
        }
        return target;
      } on SourceReadFailure catch (e) {
        _discard(part);
        throw StorageFailure.io(e.cause.osError?.message ?? e.cause.message);
      } on NameConflict {
        _discard(part);
        rethrow;
      } on FileSystemException catch (e) {
        _discard(part);
        if (!held.isLost && (cancelled?.call() ?? false)) {
          throw const DriveExportCancelled();
        }
        throw await _classify(e, destination, held);
      } finally {
        _liveParts.remove(part.path);
      }
    } finally {
      held.release();
    }
  }

  /// Makes everything written to [destination] durable, as [copyFile] does
  /// after its own rename: the whole volume is synced and the device's cache
  /// flushed. For a writer that renames or deletes on the volume after its
  /// copies (the Library's export swap and its clean-up), so it reports
  /// nothing as written before it would survive a pulled drive. A `copy`
  /// lease is held for the sync, as for a copy.
  ///
  /// Fails as [copyFile] does: `volumeLost` when the volume is gone or goes
  /// with the sync, `readOnly` or `unsupported` for a volume that cannot be
  /// written, `io` when the device refuses the sync or lost an earlier
  /// write.
  Future<void> syncVolume(StorageDestination destination) async {
    final held = acquire(destination, WritePurpose.copy);
    try {
      final root = await _writeRoot(destination);
      try {
        _storageIo.syncVolume(root);
      } on FileSystemException catch (e) {
        throw await _classify(e, destination, held);
      }
    } finally {
      held.release();
    }
  }

  /// The prefix of every hidden entry an [exportToDrive] keeps in a folder:
  /// its staging directory `<prefix><name>` and its aside
  /// `<prefix><name>.old`.
  static const String exportStagingPrefix = '.segno-export-';

  /// Exports [plan] to the drive [generation] under [policy], all or nothing
  /// ([DriveExport]), under a lease whose [purpose] the Storage page names
  /// beside a disabled Eject. [onProgress] gets the share of bytes copied
  /// after every file, and inside a file each time it has grown by a whole
  /// percent; [cancelled] is asked before every write and before the swap.
  /// Returns the export's path on the drive, relative to its root: the
  /// package directory, or the first file.
  ///
  /// Throws [NameConflict] (only under [ConflictPolicy.ask]), a
  /// [StorageFailure], or [DriveExportCancelled]. A file larger than the
  /// drive's filesystem holds is refused ([StorageFileTooLarge]) before
  /// anything on the drive is touched.
  ///
  /// [onSwapStep] is called at each step of the swap (`aside <entry>` before
  /// each move aside, `aside` once they are all aside, `placed <entry>` per
  /// entry, then `committed`), so a test can fail one or see the disk then.
  Future<String> exportToDrive(
    DriveExportPlan plan, {
    required int generation,
    required ConflictPolicy policy,
    required WritePurpose purpose,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
    @visibleForTesting void Function(String step)? onSwapStep,
  }) async {
    final title = plan.title;
    void report(double fraction, {bool ended = false}) {
      if (title == null || _exports.isClosed) return;
      _exports.add(
        DriveExportProgress(
          title: title,
          purpose: purpose,
          fraction: fraction,
          ended: ended,
        ),
      );
    }

    var last = 0.0;
    report(0);
    try {
      return await DriveExport(this, _storageIo).run(
        plan,
        generation: generation,
        policy: policy,
        purpose: purpose,
        onProgress: (fraction) {
          last = fraction;
          report(fraction);
          onProgress?.call(fraction);
        },
        cancelled: cancelled,
        onSwapStep: onSwapStep,
      );
    } finally {
      report(last, ended: true);
    }
  }

  /// Every titled export to a drive ([DriveExportPlan.title]) as it goes,
  /// whoever started it: the stage's band says a backup that outlives the
  /// page that started it (SEG-230).
  Stream<DriveExportProgress> get exports => _exports.stream;

  /// The text files in [folder] on the readable drive [generation] whose
  /// names end in [extension], by their name without it ([DriveTexts.read]).
  Future<Map<String, String>> readDriveTexts(
    int generation,
    String folder, {
    required String extension,
  }) => DriveTexts(this).read(generation, folder, extension: extension);

  /// Writes [texts] into [folder] on drive [generation], each under its name
  /// with [extension], replacing files of the same names, through
  /// [exportToDrive] ([DriveTexts.write]).
  Future<void> writeDriveTexts(
    int generation,
    String folder,
    Map<String, String> texts, {
    required String extension,
  }) => DriveTexts(this).write(generation, folder, texts, extension: extension);

  /// The paths [plan] takes on a drive under [name], relative to its root:
  /// the package directory, or each file.
  static List<String> targetsOf(DriveExportPlan plan, String name) =>
      plan.package
      ? ['${plan.folder}/$name']
      : [
          for (final f in plan.files)
            '${plan.folder}/${f.target.replaceAll('{name}', name)}',
        ];

  /// Where on a drive [listUpdatePackages] looks for update packages, besides
  /// its root.
  static const updatePackageFolder = 'segno-updates';

  /// The update packages on [volumes] that can be read (#1270 Part 8): every
  /// `*.raucb` file at a drive's root and in its [updatePackageFolder],
  /// sorted by file name. A volume that is not readable, or a folder that
  /// cannot be read, lists nothing.
  Future<List<UpdatePackageFile>> listUpdatePackages(
    List<RemovableVolume> volumes,
  ) async {
    final found = <UpdatePackageFile>[];
    for (final volume in volumes) {
      final mount = volume.mountPoint;
      if (!volume.readable || mount == null) continue;
      for (final folder in [mount, '$mount/$updatePackageFolder']) {
        final directory = Directory(folder);
        try {
          if (!directory.existsSync()) continue;
          await for (final entity in directory.list(followLinks: false)) {
            if (entity is! File || !entity.path.endsWith('.raucb')) continue;
            found.add((
              generation: volume.generation,
              path: entity.path,
              sizeBytes: await entity.length(),
            ));
          }
        } on FileSystemException {
          continue;
        }
      }
    }
    String name(UpdatePackageFile file) =>
        file.path.substring(file.path.lastIndexOf('/') + 1);
    found.sort((a, b) => name(a).compareTo(name(b)));
    return found;
  }

  /// Folders a computer keeps on a drive for itself: what the player deleted
  /// there is not offered.
  static const _systemFolders = {r'$recycle.bin', 'system volume information'};

  /// The paths of the audio files on removable volume [generation], in any
  /// folder, whose names end in one of [extensions] (lowercase, with the
  /// dot), sorted by file name.
  ///
  /// It reads under a [YieldingRead], so it never refuses an eject. A volume
  /// that cannot be read, or that is ejected or pulled meanwhile, lists
  /// nothing; a folder that cannot be read is left out. Names that start with
  /// a dot, such as the `._` files macOS leaves beside each file, are skipped.
  Future<List<String>> listAudioFiles(
    int generation, {
    required Set<String> extensions,
  }) async {
    final read = beginYieldingRead(generation, ReadPurpose.audioList);
    if (read == null) return const [];
    String name(String path) => path.substring(path.lastIndexOf('/') + 1);
    final found = <String>[];
    var mayBePulled = false;
    try {
      final folders = [Directory(_mountedPath(generation)!)];
      while (folders.isNotEmpty && !read.isStopRequested) {
        try {
          final entries = folders.removeLast().list(followLinks: false);
          await for (final entity in entries) {
            if (read.isStopRequested) return const [];
            final entry = name(entity.path).toLowerCase();
            if (entry.startsWith('.')) continue;
            if (entity is Directory && !_systemFolders.contains(entry)) {
              folders.add(entity);
            } else if (entity is File && extensions.any(entry.endsWith)) {
              found.add(entity.path);
            }
          }
        } on FileSystemException catch (e) {
          mayBePulled |= _pulledDriveErrors.contains(e.osError?.errorCode);
        }
      }
      // A pulled drive fails its reads before its record goes.
      if (mayBePulled) {
        await read.stopRequested.timeout(volumeLossGrace, onTimeout: () {});
      }
      if (read.isStopRequested) return const [];
    } finally {
      read.release();
    }
    return found..sort((a, b) {
      final byName = name(a).toLowerCase().compareTo(name(b).toLowerCase());
      return byName != 0 ? byName : a.compareTo(b);
    });
  }

  /// Copies the update package at [sourcePath], on removable volume
  /// [generation], into [stagingDirectory] on Internal, and returns the path
  /// written (#1270 Part 8).
  ///
  /// A read hold (`update`) is kept on the volume for the copy, so eject is
  /// refused and shutdown waits; a read-only volume serves it. The copy also
  /// takes a `copy` lease on Internal, so a take recording to Internal
  /// refuses it, and it refuses such a take, through the guard table. That
  /// lease names [stagingDirectory], so a session still saves meanwhile. The
  /// bytes go to a hidden part of the copy's own, are fsynced, and are
  /// renamed into place; the directory is then synced. On any failure the
  /// part is deleted: `volumeLost` when the volume goes away during the
  /// copy, `full` (ENOSPC), `busy` when the guard table refuses it, `io` for
  /// the rest. Parts a crash left are swept by the first copy into the
  /// directory. When [cancelled] turns true the copy stops at its next write,
  /// deletes its part and fails `io`.
  Future<String> copyUpdatePackage({
    required int generation,
    required String sourcePath,
    required String stagingDirectory,
    bool Function()? cancelled,
  }) async {
    final name = sourcePath.substring(sourcePath.lastIndexOf('/') + 1);
    try {
      return await _copyOff(
        generation,
        WritePurpose.update,
        sourcePath,
        stagingDirectory,
        partName: name,
        cancelled: cancelled,
        finish: (part) {
          final written = '$stagingDirectory/$name';
          part.renameSync(written);
          _storageIo.syncDirectory(stagingDirectory);
          return written;
        },
      );
    } on DriveExportCancelled {
      throw const StorageFailure.io('cancelled');
    }
  }

  /// Copies the audio file at [sourcePath], on removable volume [generation],
  /// into [stagingDirectory] on Internal, for the caller to move into its
  /// place or delete, and returns the path written (SEG-225).
  ///
  /// The same holds and failures as [copyUpdatePackage], the drive's hold
  /// being [WritePurpose.audioImport]. The file returned keeps a part's name,
  /// so one that a crash leaves before the caller has moved it is swept like a
  /// part. [onProgress] hears the share copied, 0 to 1. When [cancelled] turns
  /// true the copy stops at its next write, deletes its part and throws
  /// [DriveExportCancelled].
  Future<String> copyAudioFile({
    required int generation,
    required String sourcePath,
    required String stagingDirectory,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
  }) => _copyOff(
    generation,
    WritePurpose.audioImport,
    sourcePath,
    stagingDirectory,
    partName: 'audio',
    onProgress: onProgress,
    cancelled: cancelled,
    finish: (part) => part.path,
  );

  /// Copies [sourcePath] off volume [generation], held for [purpose], into a
  /// part in [stagingDirectory] on Internal; [finish] puts the whole part in
  /// its place. See [copyUpdatePackage].
  Future<String> _copyOff(
    int generation,
    WritePurpose purpose,
    String sourcePath,
    String stagingDirectory, {
    required String partName,
    required String Function(File part) finish,
    void Function(double fraction)? onProgress,
    bool Function()? cancelled,
  }) async {
    final source = acquire(StorageDestination.removable(generation), purpose);
    try {
      final target = acquire(
        const StorageDestination.internal(),
        WritePurpose.copy,
        item: stagingDirectory,
      );
      try {
        final directory = Directory(stagingDirectory);
        final part = File('$stagingDirectory/.$partName.${_partId()}.part');
        final bytes = onProgress == null ? 0 : _lengthOf(sourcePath);
        _liveParts.add(part.path);
        try {
          directory.createSync(recursive: true);
          _sweepStaleParts(directory);
          // Polled before every write, when the part holds what was written.
          bool stop() {
            if (source.isLost || (cancelled?.call() ?? false)) return true;
            if (bytes > 0) onProgress!(_lengthOf(part.path) / bytes);
            return false;
          }

          await _copyBytes(File(sourcePath), part, stop);
          if (source.isLost) throw StorageFailure.volumeLost(generation);
          if (stop()) throw const DriveExportCancelled();
          return finish(part);
        } on StorageFailure {
          _discard(part);
          rethrow;
        } on DriveExportCancelled {
          _discard(part);
          rethrow;
        } on SourceReadFailure catch (e) {
          _discard(part);
          final code = e.cause.osError?.errorCode;
          if (source.isLost ||
              (_pulledDriveErrors.contains(code) && await _lostSoon(source))) {
            throw StorageFailure.volumeLost(generation);
          }
          throw StorageFailure.io(e.cause.osError?.message ?? e.cause.message);
        } on FileSystemException catch (e) {
          _discard(part);
          if (source.isLost) throw StorageFailure.volumeLost(generation);
          if (cancelled?.call() ?? false) throw const DriveExportCancelled();
          throw await _classify(e, const StorageDestination.internal(), target);
        } finally {
          _liveParts.remove(part.path);
        }
      } finally {
        target.release();
      }
    } finally {
      source.release();
    }
  }

  /// [path]'s length, or 0 when it cannot be read (the copy then reports
  /// the source as unreadable).
  static int _lengthOf(String path) {
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return 0;
    }
  }

  /// Whether anything (a file, a directory, a link) is at [path].
  static bool _taken(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.notFound;

  // 64 random bits: two copies in flight never share a part.
  String _partId() => [
    for (var i = 0; i < 8; i++)
      _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  static final _partName = RegExp(r'^\..+\.[0-9a-f]{16}\.part$');

  /// Deletes the part files a crash left in [directory]; never one a copy in
  /// flight is writing. Once per directory per run: a crash leaves its parts
  /// before this run starts, and a stick's root can hold thousands of files
  /// to list.
  void _sweepStaleParts(Directory directory) {
    if (!_sweptDirectories.add(directory.path)) return;
    for (final entity in directory.listSync(followLinks: false)) {
      final name = entity.path.substring(entity.path.lastIndexOf('/') + 1);
      if (entity is File &&
          _partName.hasMatch(name) &&
          !_liveParts.contains(entity.path)) {
        _discard(entity);
      }
    }
  }

  /// Renames [part] to its final name under [onConflict] and returns it.
  String _publish(File part, String wanted, ConflictPolicy onConflict) {
    switch (onConflict) {
      case ConflictPolicy.replace:
        part.renameSync(wanted);
        return wanted;
      case ConflictPolicy.ask:
        if (!_publishWithoutReplacing(part, wanted)) {
          throw NameConflict(wanted);
        }
        return wanted;
      case ConflictPolicy.keepBoth:
        for (var n = 1; ; n++) {
          final candidate = keepBothName(wanted, n);
          if (_publishWithoutReplacing(part, candidate)) return candidate;
        }
    }
  }

  /// Renames [part] to [path] unless something is there, and says whether it
  /// did. Through the engine's no-replace rename; where the filesystem cannot
  /// refuse a replacement, through an exclusive-create claim instead.
  bool _publishWithoutReplacing(File part, String path) {
    switch (_storageIo.renameWithoutReplacing(part.path, path)) {
      case engine.RenameOutcome.renamed:
        return true;
      case engine.RenameOutcome.nameTaken:
        return false;
      case engine.RenameOutcome.unsupported:
        if (!_claim(path)) return false;
        _renameOntoClaim(part, path);
        return true;
    }
  }

  /// Takes [path] for this copy by creating it exclusively (O_EXCL), so no
  /// other writer can get it between this check and the rename onto it.
  /// False when something (a file, a directory, a link) is already there:
  /// O_EXCL refuses all three with EEXIST. The fallback for filesystems that
  /// cannot rename without replacing: for the rename's window an empty file
  /// stands at the final name.
  static bool _claim(String path) {
    try {
      File(path).createSync(exclusive: true);
      return true;
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode == _eexist) return false;
      rethrow;
    }
  }

  static const _eexist = 17;

  /// Renames [part] over the empty file [_claim] made at [path]; if the
  /// rename fails, the claim goes too, so no empty file is left under the
  /// final name.
  static void _renameOntoClaim(File part, String path) {
    try {
      part.renameSync(path);
    } on FileSystemException {
      _discard(File(path));
      rethrow;
    }
  }

  // The errors a read or a write meets when the drive under it is pulled.
  static const _pulledDriveErrors = {
    2, // ENOENT: the mount point is gone
    5, // EIO
    6, // ENXIO
    19, // ENODEV
  };

  Future<StorageFailure> _classify(
    FileSystemException e,
    StorageDestination destination,
    HeldLease held,
  ) async {
    final code = e.osError?.errorCode;
    if (destination is RemovableDestination &&
        (held.isLost ||
            (_pulledDriveErrors.contains(code) && await _lostSoon(held)))) {
      return StorageFailure.volumeLost(destination.generation);
    }
    return switch (code) {
      28 => const StorageFailure.full(), // ENOSPC
      30 => const StorageFailure.readOnly(), // EROFS
      _ => StorageFailure.io(e.osError?.message ?? e.message),
    };
  }

  // Waits for the lease to be failed by the volume's record going (or
  // leaving `mounted`), up to [volumeLossGrace]: answered by the record, not
  // by the clock, whenever the record goes in time.
  Future<bool> _lostSoon(HeldLease held) => held.lost
      .then((_) => true)
      .timeout(volumeLossGrace, onTimeout: () => false);

  static void _discard(File part) {
    try {
      part.deleteSync();
    } on FileSystemException {
      // Never created, or gone with the drive: nothing partial is left.
    }
  }

  /// The default [CopyBytes]: [chunkSize] at a time from [source] into
  /// [part], [shouldAbort] polled before every write, then [sync] (fsync(2)
  /// through `RandomAccessFile.flush`) before the part is closed. Source
  /// errors are thrown as [SourceReadFailure].
  @visibleForTesting
  static Future<void> copyChunks(
    File source,
    File part,
    bool Function() shouldAbort, {
    int chunkSize = 1 << 20,
    Future<void> Function(RandomAccessFile file)? sync,
  }) async {
    final input = await _fromSource(source.open);
    try {
      final out = await part.open(mode: FileMode.writeOnly);
      try {
        while (true) {
          final chunk = await _fromSource(() => input.read(chunkSize));
          if (chunk.isEmpty) break;
          if (shouldAbort()) throw const FileSystemException('volume lost');
          await out.writeFrom(chunk);
        }
        await (sync ?? _fsync)(out);
      } finally {
        await out.close();
      }
    } finally {
      await input.close();
    }
  }

  static Future<void> _fsync(RandomAccessFile file) => file.flush();

  // Every operation on the source goes through here, so a source failure is
  // never mistaken for the destination's.
  static Future<T> _fromSource<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on FileSystemException catch (e) {
      throw SourceReadFailure(e);
    }
  }

  // ---- lifetime ------------------------------------------------------------

  /// Stops listening to the client and ends every stream. Held leases are
  /// left to their holders.
  Future<void> dispose() async {
    await _subscription.cancel();
    await _exports.close();
    for (final listener in [
      ..._volumeListeners,
      ..._phaseListeners,
      ..._readerListeners,
    ]) {
      await listener.close();
    }
  }
}

/// One eject in flight.
class _Eject {
  new(this.generation, this.request);

  final int generation;

  /// The request being filed; its id, once known, is [requestId].
  final Future<String> request;
  String? requestId;
  final outcome = Completer<EjectOutcome>();
}
