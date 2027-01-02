import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show StopInTracks, TrackStart, TrackStop;
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/track_transport_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';

/// Refuses writes while [fail] is set.
class _Store extends FakeKeyValueStore {
  bool fail = false;

  @override
  Future<void> setString(String key, String value) async {
    if (fail) {
      await pumpEventQueue();
      throw StateError('disk full');
    }
    return await super.setString(key, value);
  }
}

void main() {
  late _Store store;
  late TrackTransportSettings settings;

  setUp(() {
    store = _Store();
    settings = TrackTransportSettings(
      settings: SettingsRepository(store: store),
    );
  });

  tearDown(() => settings.close());

  test('defaults keep how tracks started and stopped before', () async {
    await settings.load();
    expect(settings.live.start, TrackStart.immediate);
    expect(settings.live.stop, TrackStop.now);
    expect(settings.live.stopInTracks, StopInTracks.mute);
  });

  test('a choice survives a restart', () async {
    await settings.setStart(TrackStart.aligned);
    await settings.setStop(TrackStop.fade);
    await settings.setStopInTracks(StopInTracks.stop);
    final next = TrackTransportSettings(
      settings: SettingsRepository(store: store),
    );
    addTearDown(next.close);
    await next.load();
    expect(
      next.live,
      const TrackTransport(
        start: TrackStart.aligned,
        stop: TrackStop.fade,
        stopInTracks: StopInTracks.stop,
      ),
    );
  });

  test('an unknown stored name reads as the default', () async {
    store.values['transport.track_stop'] = 'whenever';
    await settings.load();
    expect(settings.live, const TrackTransport());
  });

  test('a failed write restores the previous value', () async {
    await settings.setStop(TrackStop.end);
    store.fail = true;
    expect(await settings.setStop(TrackStop.fade), isFalse);
    expect(settings.live.stop, TrackStop.end);
  });

  test('a failed write leaves the other settings alone', () async {
    store.fail = true;
    final stop = settings.setStop(TrackStop.fade);
    store.fail = false;
    expect(await settings.setStart(TrackStart.aligned), isTrue);
    expect(await stop, isFalse);
    expect(settings.live, const TrackTransport(start: TrackStart.aligned));
  });

  test('the cubit shows each change and leaves the owner open', () async {
    final cubit = TrackTransportCubit(settings: settings);
    await cubit.setStart(TrackStart.aligned);
    expect(cubit.state.start, TrackStart.aligned);
    await cubit.setStop(TrackStop.end);
    expect(cubit.state.stop, TrackStop.end);
    await cubit.setStopInTracks(StopInTracks.stop);
    expect(cubit.state.stopInTracks, StopInTracks.stop);
    await cubit.close();
    expect(await settings.setStart(TrackStart.immediate), isTrue);
  });
}
