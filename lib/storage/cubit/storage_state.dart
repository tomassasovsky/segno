import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:storage_repository/storage_repository.dart';

/// What the Storage page draws: Internal and each removable volume, their
/// capacity, the recording time Internal still holds, and the eject state.
class StorageState extends Equatable {
  /// Creates a [StorageState].
  const new({
    this.removableSupported = false,
    this.volumes = const [],
    this.internalSpace,
    this.volumeSpace = const {},
    this.sampleRate = 0,
    this.recordingTime,
    this.lowInternalSpace = false,
    this.holders = const {},
    this.readers = const {},
    this.ejectFailed,
    this.ejectTaken = false,
    this.ejectStuck,
    this.ejectBlockedBy,
  });

  /// Whether this build can see removable volumes at all.
  final bool removableSupported;

  /// The removable volumes, sorted by generation.
  final List<RemovableVolume> volumes;

  /// Internal's capacity, or null while unknown.
  final StorageVolume? internalSpace;

  /// Each mounted volume's capacity by generation; a volume missing here has
  /// not been measured (or cannot be).
  final Map<int, StorageVolume> volumeSpace;

  /// The applied sample rate, in Hz, the recording estimate is made at; 0
  /// while the engine has none.
  final int sampleRate;

  /// How long a recording at the frozen format still fits on Internal after
  /// the reserve, or null when that cannot be known (no capacity, no rate).
  final Duration? recordingTime;

  /// Whether Internal has less free space than its reserve.
  final bool lowInternalSpace;

  /// What the leases holding each removable volume are for, by generation,
  /// each purpose once. A volume listed here cannot be ejected.
  final Map<int, Set<WritePurpose>> holders;

  /// What reads each drive without holding it, by generation (the Ableton
  /// library looking for presets): named under the drive, Eject stays
  /// available and stops it.
  final Map<int, Set<ReadPurpose>> readers;

  /// The generation whose last eject failed, while it is still connected and
  /// not ejected after all.
  final int? ejectFailed;

  /// Whether a Cancel arrived after the helper had taken the eject: it is
  /// syncing and unmounting and cannot be stopped, so the page says so in
  /// place of offering Cancel again. Cleared when no drive is ejecting.
  final bool ejectTaken;

  /// The generation whose eject the helper took and has not answered after
  /// the repository's cap: it may finish, or the helper may have died with
  /// it, and pulling the drive is the way out. Cleared when the drive
  /// answers or goes.
  final int? ejectStuck;

  /// What the guard table said holds the drive when the last eject was
  /// refused (a take on it, a shutdown), shown in place of "Could not
  /// eject"; null when the eject was tried and failed on its own.
  final GuardKind? ejectBlockedBy;

  /// Returns a copy with the given fields replaced. The nullable fields take
  /// a function, so null can be set rather than meaning "keep".
  StorageState copyWith({
    bool? removableSupported,
    List<RemovableVolume>? volumes,
    StorageVolume? Function()? internalSpace,
    Map<int, StorageVolume>? volumeSpace,
    int? sampleRate,
    Duration? Function()? recordingTime,
    bool? lowInternalSpace,
    Map<int, Set<WritePurpose>>? holders,
    Map<int, Set<ReadPurpose>>? readers,
    int? Function()? ejectFailed,
    bool? ejectTaken,
    int? Function()? ejectStuck,
    GuardKind? Function()? ejectBlockedBy,
  }) => StorageState(
    removableSupported: removableSupported ?? this.removableSupported,
    volumes: volumes ?? this.volumes,
    internalSpace: internalSpace != null ? internalSpace() : this.internalSpace,
    volumeSpace: volumeSpace ?? this.volumeSpace,
    sampleRate: sampleRate ?? this.sampleRate,
    recordingTime: recordingTime != null ? recordingTime() : this.recordingTime,
    lowInternalSpace: lowInternalSpace ?? this.lowInternalSpace,
    holders: holders ?? this.holders,
    readers: readers ?? this.readers,
    ejectFailed: ejectFailed != null ? ejectFailed() : this.ejectFailed,
    ejectTaken: ejectTaken ?? this.ejectTaken,
    ejectStuck: ejectStuck != null ? ejectStuck() : this.ejectStuck,
    ejectBlockedBy: ejectBlockedBy != null
        ? ejectBlockedBy()
        : this.ejectBlockedBy,
  );

  @override
  List<Object?> get props => [
    removableSupported,
    volumes,
    internalSpace,
    volumeSpace,
    sampleRate,
    recordingTime,
    lowInternalSpace,
    holders,
    readers,
    ejectFailed,
    ejectTaken,
    ejectStuck,
    ejectBlockedBy,
  ];
}
