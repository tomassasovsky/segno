import 'package:mocktail/mocktail.dart';
import 'package:storage_repository/storage_repository.dart';

/// The storage a `PowerCubit` test powers off over: [transfer] says whether
/// a write or an eject holds a lease, and [settled] is the wait for the
/// leases to go (at once unless a test passes its own).
class PowerStorage extends Mock implements StorageRepository {
  /// Creates a [PowerStorage].
  new({
    Future<void> Function()? settled,
    this.transfer = false,
    this.recording = false,
  }) {
    when(this.settled).thenAnswer((_) => settled?.call() ?? Future.value());
    when(() => transferBesidesRecording).thenAnswer((_) => transfer);
    when(() => transferInFlight).thenAnswer((_) => transfer || recording);
  }

  /// Whether a write or an eject holds a lease right now.
  bool transfer;

  /// Whether a performance holds its USB drive right now.
  bool recording;
}
