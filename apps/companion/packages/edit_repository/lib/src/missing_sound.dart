import 'package:equatable/equatable.dart';

/// A sound that an edit needs and that is not whole on this device.
class MissingSound extends Equatable {
  /// Creates a [MissingSound].
  const new({required this.track, required this.name, required this.pieces});

  /// The index of its track in the edit.
  final int track;

  /// Its name, or null while the console has not said it.
  final String? name;

  /// The numbers of its pieces that are not here.
  final Set<int> pieces;

  @override
  List<Object?> get props => [track, name, pieces];
}

/// An edit cannot be written yet: some of it would sound through its old
/// pedals.
class MissingSoundException implements Exception {
  /// Creates a [MissingSoundException] about [missing].
  const new(this.missing);

  /// What is not here.
  final List<MissingSound> missing;

  @override
  String toString() => 'MissingSoundException: $missing';
}
