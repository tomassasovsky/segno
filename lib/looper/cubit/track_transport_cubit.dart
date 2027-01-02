import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart'
    show StopInTracks, TrackStart, TrackStop;
import 'package:segno/looper/application/track_transport_settings.dart';

/// Presents how tracks start and stop, and forwards the Loop page's choices.
class TrackTransportCubit({required TrackTransportSettings settings})
    extends Cubit<TrackTransport> {
  /// Borrows [settings]; closing this adapter leaves its owner available.
  this : super(settings.live) {
    _subscription = settings.changes.listen(emit);
  }

  final TrackTransportSettings _settings = settings;
  late final StreamSubscription<TrackTransport> _subscription;

  /// Sets how a stopped track starts again.
  Future<void> setStart(TrackStart start) async {
    await _settings.setStart(start);
  }

  /// Sets when a track that is stopped falls silent.
  Future<void> setStop(TrackStop stop) async {
    await _settings.setStop(stop);
  }

  /// Sets what STOP does in Tracks mode.
  Future<void> setStopInTracks(StopInTracks stopInTracks) async {
    await _settings.setStopInTracks(stopInTracks);
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    await super.close();
  }
}
