import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/model/foot_mixer.dart';

void main() {
  test(
    '18 inputs retain four slots and disable only absent final channels',
    () {
      final projection = projectFootMixer(
        const LooperState(status: EngineStatus(inputChannels: 18)),
        const FootMixerSelection(domain: FootMixerDomain.inputs, page: 4),
        monitors: const {},
      );
      expect(projection.channelCount, 18);
      expect(projection.pageCount, 5);
      expect(projection.channels.map((slot) => slot.channel), [16, 17, 18, 19]);
      expect(projection.channels.map((slot) => slot.available), [
        true,
        true,
        false,
        false,
      ]);
      expect(projection.selected!.channel, 16);
      expect(
        FootMixerProjection.pedalRoles[PedalButton.bank]!.hold,
        FootMixerAction.switchDomain,
      );
      expect(
        FootMixerProjection.pedalRoles[PedalButton.clear]!.press,
        FootMixerAction.increase,
      );
    },
  );

  group('instrument sources (#1197)', () {
    const keys = LiveSource.instrument(
      slot: 0,
      instrument: 'keys',
      name: 'Electric keys',
    );
    const pad = LiveSource.removedInstrument(slot: 2, name: 'Old pad');
    LooperState rig({List<LiveSource> instruments = const []}) => LooperState(
      status: const EngineStatus(inputChannels: 2),
      liveSources: [
        const LiveSource.device(0),
        const LiveSource.device(1),
        ...instruments,
      ],
    );

    test('Inputs list the instruments after the jacks; a removed one is '
        'not mixed', () {
      final projection = projectFootMixer(
        rig(instruments: const [keys, pad]),
        FootMixerSelection(
          domain: FootMixerDomain.inputs,
          channel: keys.source,
        ),
        monitors: {keys.source: InputMonitor(input: keys.source, volume: .4)},
      );
      expect(projection.channelCount, 3);
      expect(projection.channels.map((slot) => slot.channel), [
        0,
        1,
        keys.source,
        3,
      ]);
      expect(projection.channels.map((slot) => slot.available), [
        true,
        true,
        true,
        false,
      ]);
      expect(projection.selected!.channel, keys.source);
      expect(projection.selected!.gain, .4);
      expect(
        footMixerSlotChannel(
          rig(instruments: const [keys]),
          const FootMixerSelection(domain: FootMixerDomain.inputs),
          2,
        ),
        keys.source,
      );
    });

    test('with no instrument Inputs are the jacks alone', () {
      final projection = projectFootMixer(
        rig(),
        const FootMixerSelection(domain: FootMixerDomain.inputs),
        monitors: const {},
      );
      expect(projection.channelCount, 2);
      expect(projection.channels.map((slot) => slot.channel), [0, 1, 2, 3]);
    });

    test('thirty-two jacks and eight instruments reach the last page', () {
      final looper = LooperState(
        status: const EngineStatus(inputChannels: 32),
        liveSources: [
          for (var slot = 0; slot < 8; slot++)
            LiveSource.instrument(
              slot: slot,
              instrument: 'i$slot',
              name: 'Instrument $slot',
            ),
        ],
      );
      final last = projectFootMixer(
        looper,
        const FootMixerSelection(domain: FootMixerDomain.inputs, page: 9),
        monitors: const {},
      );
      expect(last.pageCount, 10);
      expect(last.channels.map((slot) => slot.channel), [
        kInstrumentSourceBase + 4,
        kInstrumentSourceBase + 5,
        kInstrumentSourceBase + 6,
        kInstrumentSourceBase + 7,
      ]);
    });
  });

  test('Auto follows any armed input route while mute remains independent', () {
    const monitors = {
      1: InputMonitor(
        input: 1,
        mode: MonitorMode.auto,
        muted: true,
        volume: .6,
      ),
    };
    const selection = FootMixerSelection(
      domain: FootMixerDomain.inputs,
      channel: 1,
    );
    final live = projectFootMixer(
      const LooperState(
        status: EngineStatus(inputChannels: 2),
        tracks: [
          Track(channel: 5, pending: true, lanes: [Lane(inputChannel: 1)]),
        ],
      ),
      selection,
      monitors: monitors,
    );
    expect(live.selected!.live, isTrue);
    expect(live.selected!.muted, isTrue);
    expect(live.selected!.gain, .6);
    final idle = projectFootMixer(
      const LooperState(status: EngineStatus(inputChannels: 2)),
      selection,
      monitors: monitors,
    );
    expect(idle.selected!.live, isFalse);
    expect(idle.selected!.monitorMode, MonitorMode.auto);
  });

  test('off-grid endpoint hints require a complete five percentage points', () {
    FootMixerProjection at(double gain) => projectFootMixer(
      const LooperState(status: EngineStatus(inputChannels: 1)),
      const FootMixerSelection(domain: FootMixerDomain.inputs),
      monitors: {0: InputMonitor(input: 0, volume: gain)},
    );
    expect(at(.98).canIncrease, isFalse);
    expect(at(.98).canDecrease, isTrue);
    expect(at(.02).canDecrease, isFalse);
    expect(at(.02).canIncrease, isTrue);
  });
}
