part of 'library_sounds_cubit.dart';

/// Where `Copy N to USB` stands.
enum LibrarySoundsCopy {
  /// Nothing has been copied yet.
  idle,

  /// The sounds are being written.
  copying,

  /// They are on the drive.
  copied,

  /// Another write holds the drive.
  busy,

  /// The drive refused the write.
  failed,
}

/// The drive's saved sounds and the copy in hand.
class LibrarySoundsState extends Equatable {
  /// Creates the state.
  const new({
    this.drive,
    this.writable = false,
    this.onDrive = const [],
    this.copy = LibrarySoundsCopy.idle,
    this.copied = 0,
  });

  /// The readable drive's generation, or null without one.
  final int? drive;

  /// Whether the drive takes writes (mounted read-write).
  final bool writable;

  /// The saved sounds on the drive, by name.
  final List<FxUserPreset> onDrive;

  /// Where the last copy stands.
  final LibrarySoundsCopy copy;

  /// How many sounds the last finished copy wrote.
  final int copied;

  /// A copy with the given fields replaced.
  LibrarySoundsState copyWith({
    int? drive,
    bool? writable,
    List<FxUserPreset>? onDrive,
    LibrarySoundsCopy? copy,
    int? copied,
  }) => LibrarySoundsState(
    drive: drive ?? this.drive,
    writable: writable ?? this.writable,
    onDrive: onDrive ?? this.onDrive,
    copy: copy ?? this.copy,
    copied: copied ?? this.copied,
  );

  @override
  List<Object?> get props => [drive, writable, onDrive, copy, copied];
}
