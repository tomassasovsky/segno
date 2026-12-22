import 'dart:async';

import 'package:screen_link_client/screen_link_client.dart';

/// What the Track display sends back, as controllers a test's
/// [MainScreenLink] sends on: [ready] when the readout announces itself,
/// [activity] for a touch and [taps] during calibration. Each delivers
/// synchronously, as the real link does, and `hasListener` says whether the
/// app is listening.
mixin LinkStreams implements MainScreenLink {
  final ready = StreamController<void>.broadcast(sync: true);
  final activity = StreamController<void>.broadcast(sync: true);
  final areas = StreamController<PanelInsets>.broadcast(sync: true);
  final answers = StreamController<bool>.broadcast(sync: true);
  final taps = StreamController<({double x, double y})>.broadcast(sync: true);

  @override
  Stream<void> get windowReady => ready.stream;

  @override
  Stream<void> get windowActivity => activity.stream;

  @override
  Stream<PanelInsets> get calibrationAreas => areas.stream;

  @override
  Stream<bool> get calibrationAnswers => answers.stream;

  @override
  Stream<({double x, double y})> get calibrationTaps => taps.stream;
}
