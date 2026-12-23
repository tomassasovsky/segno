part of 'console_facts_cubit.dart';

/// Where the read of the console's own facts has got to.
enum ConsoleFactsStatus {
  /// Nothing read yet.
  initial,

  /// A read is in flight.
  loading,

  /// The last read came back.
  ready,

  /// The last read threw. Distinct from a build that cannot read at all: a
  /// desktop is [ConsoleFactsState.supported] `false` and never reaches here.
  failed,
}

/// What the app knows about the box it is running on.
class ConsoleFactsState extends Equatable {
  /// Creates a [ConsoleFactsState].
  const new({
    required this.supported,
    required this.canDeleteCaptures,
    this.status = ConsoleFactsStatus.initial,
    this.storage = const StorageUsage.unknown(),
    this.facts = ConsoleFacts.unknown,
    this.givenName = '',
    this.busy = false,
    this.actionFailed = false,
    this.deletedCaptures,
  });

  /// Whether this build can read any of it.
  final bool supported;

  /// Whether this build can delete captures. The Storage face draws the
  /// button only where it can.
  final bool canDeleteCaptures;

  /// Where the last read got to.
  final ConsoleFactsStatus status;

  /// What the disk holds.
  final StorageUsage storage;

  /// What the box is.
  final ConsoleFacts facts;

  /// The name the user gave this box, or empty while it still answers to the
  /// one the appliance shipped with.
  final String givenName;

  /// What the About face calls this console.
  String get consoleName => givenName.isEmpty ? facts.name : givenName;

  /// Whether a housekeeping action is running.
  final bool busy;

  /// Whether the last housekeeping action failed.
  ///
  /// Separate from [status], and that separation is the whole point: a write
  /// that fails says nothing about whether the READ was good. Folding the two
  /// together made a refused export claim the disk was unreadable and take
  /// five correct figures off the screen with it.
  final bool actionFailed;

  /// How many captures the last delete removed, 0 when none was old enough;
  /// null until a delete lands, and again once the next one starts or the
  /// facts are loaded afresh.
  final int? deletedCaptures;

  /// Whether the Storage face can draw figures at all.
  ///
  /// A supported build whose READ threw is not usable: zeroes drawn as facts
  /// would be worse than saying nothing, so the face replaces the whole card
  /// with one that says it cannot read the disk. A failed housekeeping WRITE
  /// is not that — see [actionFailed].
  bool get hasStorage => storage.known && status != ConsoleFactsStatus.failed;

  /// Whether the read has come back at all, either way.
  ///
  /// The face draws nothing while a read is in flight rather than the "cannot
  /// read the disk" card: an answer that has not arrived is not an answer of
  /// no.
  bool get settled =>
      status == ConsoleFactsStatus.ready || status == ConsoleFactsStatus.failed;

  /// Returns a copy with the given fields replaced.
  ConsoleFactsState copyWith({
    bool? supported,
    ConsoleFactsStatus? status,
    StorageUsage? storage,
    ConsoleFacts? facts,
    String? givenName,
    bool? busy,
    bool? actionFailed,
    int? deletedCaptures,
    bool clearDeletedCaptures = false,
  }) => ConsoleFactsState(
    supported: supported ?? this.supported,
    canDeleteCaptures: canDeleteCaptures,
    status: status ?? this.status,
    storage: storage ?? this.storage,
    facts: facts ?? this.facts,
    givenName: givenName ?? this.givenName,
    busy: busy ?? this.busy,
    actionFailed: actionFailed ?? this.actionFailed,
    deletedCaptures: clearDeletedCaptures
        ? null
        : (deletedCaptures ?? this.deletedCaptures),
  );

  @override
  List<Object?> get props => [
    supported,
    canDeleteCaptures,
    status,
    storage,
    facts,
    givenName,
    busy,
    actionFailed,
    deletedCaptures,
  ];
}
