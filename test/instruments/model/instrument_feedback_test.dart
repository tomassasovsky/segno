import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart'
    show InputMonitor, MonitorMode;
import 'package:segno/instruments/model/instrument_feedback.dart';

void main() {
  const keys = Instrument(
    id: 'k',
    slot: 0,
    name: 'Keys',
    sound: PatchSound(id: 'keys', params: [52, 60, 45]),
    midi: MidiNoteInput(enabled: true, deviceId: 'usb'),
  );
  const open = InputMonitor(input: 32, mode: MonitorMode.on, volume: 0.75);

  List<SilentReason> reasons({
    Instrument instrument = keys,
    InstrumentsState runtime = const InstrumentsState(),
    InputMonitor monitor = open,
    bool autoOpen = false,
    bool computerKeys = true,
  }) => silentReasons(
    instrument: instrument,
    runtime: runtime,
    monitor: monitor,
    autoOpen: autoOpen,
    computerKeys: computerKeys,
  );

  test('a playable instrument heard live has no reason', () {
    expect(reasons(), isEmpty);
  });

  test('each cause has its reason', () {
    expect(reasons(runtime: const InstrumentsState(audioFailed: {'k'})), [
      SilentReason.audioFailed,
    ]);
    expect(reasons(runtime: const InstrumentsState(unavailable: {'k'})), [
      SilentReason.soundUnavailable,
    ]);
    expect(reasons(monitor: open.copyWith(mode: MonitorMode.off)), [
      SilentReason.monitoringOff,
    ]);
    expect(reasons(monitor: open.copyWith(muted: true)), [SilentReason.muted]);
    expect(reasons(monitor: open.copyWith(outputMask: 0)), [
      SilentReason.noOutput,
    ]);
    expect(reasons(monitor: open.copyWith(mode: MonitorMode.auto)), [
      SilentReason.monitoringWaiting,
    ]);
    expect(
      reasons(monitor: open.copyWith(mode: MonitorMode.auto), autoOpen: true),
      isEmpty,
    );
    expect(reasons(instrument: keys.copyWith(midi: const MidiNoteInput())), [
      SilentReason.noController,
    ]);
    expect(reasons(runtime: const InstrumentsState(disconnected: {'k'})), [
      SilentReason.disconnected,
    ]);
  });

  test('every reason together comes in the reference order', () {
    expect(
      reasons(
        runtime: const InstrumentsState(
          audioFailed: {'k'},
          unavailable: {'k'},
          disconnected: {'k'},
        ),
        monitor: open.copyWith(mode: MonitorMode.off, muted: true),
      ),
      [
        SilentReason.audioFailed,
        SilentReason.soundUnavailable,
        SilentReason.monitoringOff,
        SilentReason.disconnected,
      ],
    );
    // One live monitor reason at most: Off, else muted, else no output.
    expect(reasons(monitor: open.copyWith(muted: true, outputMask: 0)), [
      SilentReason.muted,
    ]);
    expect(
      reasons(
        instrument: keys.copyWith(midi: const MidiNoteInput()),
        monitor: open.copyWith(outputMask: 0),
      ),
      [SilentReason.noOutput, SilentReason.noController],
    );
  });

  test('computer keys count as a controller only where the build has them', () {
    final onKeys = keys.copyWith(
      midi: const MidiNoteInput(),
      keys: const ComputerKeys(enabled: true),
    );
    expect(reasons(instrument: onKeys), isEmpty);
    expect(reasons(instrument: onKeys, computerKeys: false), [
      SilentReason.noController,
    ]);
  });

  test('a disconnected device without MIDI enabled is no reason', () {
    expect(
      reasons(
        instrument: keys.copyWith(
          midi: const MidiNoteInput(),
          keys: const ComputerKeys(enabled: true),
        ),
        runtime: const InstrumentsState(disconnected: {'k'}),
      ),
      isEmpty,
    );
  });
}
