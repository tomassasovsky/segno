import 'package:meta/meta.dart';

/// A view the 7" readout can show, as Setup › Displays › Readout views
/// stores it (SEG-237).
enum ReadoutViewChoice {
  /// The selected track, its state and its wave. Always on.
  selectedTrack,

  /// Every track's state at once.
  tracks,

  /// Bar and beat, large.
  time,

  /// Song mode's sections.
  song,

  /// What each pedal does now.
  pedals,

  /// Input and output meters.
  levels,
}

/// Which readout views are on, their order, and the one the readout starts
/// on.
@immutable
class ReadoutViewSetup {
  /// Creates a [ReadoutViewSetup]. [order] holds every view once; the
  /// selected track is always on.
  const new({
    this.order = ReadoutViewChoice.values,
    this.enabled = const {ReadoutViewChoice.selectedTrack},
    this.startsOn = ReadoutViewChoice.selectedTrack,
    this.follow = false,
  });

  /// Decodes a stored record. Anything unknown or missing falls back to the
  /// defaults, view by view: a view this build does not know is dropped and
  /// one the record lacks goes at the end.
  factory fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return defaults;
    final names = ReadoutViewChoice.values.asNameMap();
    final order = <ReadoutViewChoice>[
      if (value['order'] case final List<dynamic> stored)
        for (final name in stored) ?names[name],
    ];
    for (final view in ReadoutViewChoice.values) {
      if (!order.contains(view)) order.add(view);
    }
    final enabled = <ReadoutViewChoice>{
      ReadoutViewChoice.selectedTrack,
      if (value['enabled'] case final List<dynamic> stored)
        for (final name in stored) ?names[name],
    };
    final start = names[value['startsOn']];
    return ReadoutViewSetup(
      order: List.unmodifiable(order.toSet()),
      enabled: Set.unmodifiable(enabled),
      startsOn: start != null && enabled.contains(start)
          ? start
          : ReadoutViewChoice.selectedTrack,
      follow: value['follow'] == true,
    );
  }

  /// Only the selected track, as the readout was before it had views.
  static const defaults = ReadoutViewSetup();

  /// Every view, in the order a swipe goes through the ones that are on.
  final List<ReadoutViewChoice> order;

  /// The views that are on.
  final Set<ReadoutViewChoice> enabled;

  /// The view shown when the console starts and after a take-over ends.
  final ReadoutViewChoice startsOn;

  /// Whether the readout follows the foot mode: Pedals in any foot mode but
  /// Tracks, the tuner in Tuner mode.
  final bool follow;

  /// The views that are on, in their order.
  List<ReadoutViewChoice> get shown => [
    for (final view in order)
      if (enabled.contains(view)) view,
  ];

  /// This setup with [view] turned [on]. The selected track stays on, and
  /// turning off the view it starts on starts it on the selected track.
  ReadoutViewSetup withView(ReadoutViewChoice view, {required bool on}) {
    if (view == ReadoutViewChoice.selectedTrack) return this;
    final next = {...enabled};
    on ? next.add(view) : next.remove(view);
    return ReadoutViewSetup(
      order: order,
      enabled: Set.unmodifiable(next),
      startsOn: next.contains(startsOn)
          ? startsOn
          : ReadoutViewChoice.selectedTrack,
      follow: follow,
    );
  }

  /// This setup with the view at [from] in [order] moved to index [to].
  ReadoutViewSetup moved(int from, int to) {
    final next = [...order];
    final view = next.removeAt(from);
    next.insert(to.clamp(0, next.length), view);
    return ReadoutViewSetup(
      order: List.unmodifiable(next),
      enabled: enabled,
      startsOn: startsOn,
      follow: follow,
    );
  }

  /// This setup starting on [view], when it is on.
  ReadoutViewSetup startingOn(ReadoutViewChoice view) => enabled.contains(view)
      ? ReadoutViewSetup(
          order: order,
          enabled: enabled,
          startsOn: view,
          follow: follow,
        )
      : this;

  /// This setup following the foot mode, or not.
  ReadoutViewSetup following({required bool on}) => ReadoutViewSetup(
    order: order,
    enabled: enabled,
    startsOn: startsOn,
    follow: on,
  );

  /// The stored record.
  Map<String, dynamic> toJson() => {
    'order': [for (final view in order) view.name],
    'enabled': [
      for (final view in order)
        if (enabled.contains(view)) view.name,
    ],
    'startsOn': startsOn.name,
    'follow': follow,
  };

  @override
  bool operator ==(Object other) =>
      other is ReadoutViewSetup &&
      _sameList(other.order, order) &&
      other.enabled.length == enabled.length &&
      other.enabled.containsAll(enabled) &&
      other.startsOn == startsOn &&
      other.follow == follow;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(order),
    Object.hashAllUnordered(enabled),
    startsOn,
    follow,
  );
}

bool _sameList<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
