import 'package:equatable/equatable.dart';

/// A MIDI output plugged in now.
class MidiOutputDevice extends Equatable {
  /// Creates a [MidiOutputDevice].
  const new({required this.id, required this.name, this.open = false});

  /// The stable id that finds the same output again after a replug.
  final String id;

  /// The label shown for it.
  final String name;

  /// Whether it is open, so the engine can send on it.
  final bool open;

  /// Whether it is the console's DIN socket, whose input has the same id.
  bool get isDin => id.startsWith('din:');

  @override
  List<Object?> get props => [id, name, open];
}
