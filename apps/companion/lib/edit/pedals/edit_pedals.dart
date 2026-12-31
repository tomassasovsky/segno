import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

/// The pedals of the tracks of an edit, and what comes of their new sounds.
class const EditPedals({
  /// What the console said of them.
  final KnownPedals known = const KnownPedals(),

  /// Whether the console has the take, so that they can be changed.
  final bool isConnected = false,

  /// Whether the console is about to say that.
  final bool isLoading = false,

  /// The pedals that there are, or null while the console did not say them.
  final ShelfInfo? shelf,

  /// What each track waits for whose new sound is not whole here, by its index.
  final Map<int, ComingSound> coming = const {},
}) extends Equatable {
  @override
  List<Object?> get props => [known, isConnected, isLoading, shelf, coming];
}

/// The new sound of a track while it comes.
class const ComingSound({
  /// The pieces that are not here, by their numbers.
  required final Set<int> played,

  /// How many pieces all of it has.
  required final int total,

  /// The pieces that are not here of its sound without mutes, which counts too
  /// when a square needs it.
  final Set<int> unmuted = const {},

  /// Whether nothing comes at the moment: the console records, or is not there.
  final bool isWaiting = false,
}) extends Equatable {
  /// How much of it is here, 0 to 1.
  double get progress => 1 - (played.length + unmuted.length) / total;

  @override
  List<Object?> get props => [played, unmuted, total, isWaiting];
}
