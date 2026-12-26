import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/audio_setup/audio_setup.dart';

AudioDevice _out(String id, String name) =>
    AudioDevice(id: id, name: name, isDefault: false, isInput: false);

AudioDevice _in(String id, String name) =>
    AudioDevice(id: id, name: name, isDefault: false, isInput: true);

void main() {
  group('pluggedInterface (SEG-230)', () {
    final scarlett = [
      _out('hw:1', 'Scarlett 2i2'),
      _in('hw:1c', 'Scarlett 2i2'),
    ];

    test('names a new interface with both of its halves', () {
      expect(
        pluggedInterface(scarlett, [
          ...scarlett,
          _out('hw:2', 'Babyface Pro'),
          _in('hw:2c', 'Babyface Pro'),
        ], playbackDeviceId: 'hw:1'),
        (
          name: 'Babyface Pro',
          playbackDeviceId: 'hw:2',
          captureDeviceId: 'hw:2c',
        ),
      );
    });

    test('a first listing is the catalogue, not a box plugged in', () {
      expect(
        pluggedInterface(const [], scarlett, playbackDeviceId: 'hw:1'),
        isNull,
      );
    });

    test('a second unit of the same model is offered', () {
      expect(
        pluggedInterface(scarlett, [
          ...scarlett,
          _out('hw:4', 'Scarlett 2i2'),
          _in('hw:4c', 'Scarlett 2i2'),
        ], playbackDeviceId: 'hw:1'),
        (
          name: 'Scarlett 2i2',
          playbackDeviceId: 'hw:4',
          captureDeviceId: 'hw:4c',
        ),
      );
    });

    test('the interface in use coming back is not offered', () {
      expect(
        pluggedInterface(
          [_out('hw:0', 'Built-in')],
          [_out('hw:0', 'Built-in'), ...scarlett],
          playbackDeviceId: 'hw:1',
        ),
        isNull,
      );
    });

    test('an input alone is not an interface to play through', () {
      expect(
        pluggedInterface(scarlett, [
          ...scarlett,
          _in('hw:3c', 'USB Mic'),
        ], playbackDeviceId: 'hw:1'),
        isNull,
      );
    });

    test('nothing new, nothing said', () {
      expect(
        pluggedInterface(scarlett, scarlett, playbackDeviceId: 'hw:1'),
        isNull,
      );
    });
  });

  group('pluggedCaptureId', () {
    const outputOnly = (
      name: 'Output box',
      playbackDeviceId: 'hw:2',
      captureDeviceId: '',
    );
    final devices = [_out('hw:2', 'Output box')];

    test("takes the box's own input", () {
      expect(
        pluggedCaptureId((
          name: 'Babyface Pro',
          playbackDeviceId: 'hw:3',
          captureDeviceId: 'hw:3c',
        ), const AudioSetupState(captureDeviceId: 'hw:1c')),
        'hw:3c',
      );
    });

    test('a box with no input keeps the one in use while audio runs', () {
      expect(
        pluggedCaptureId(
          outputOnly,
          AudioSetupState(
            status: AudioSetupStatus.running,
            captureDeviceId: 'hw:1c',
            devices: devices,
          ),
        ),
        'hw:1c',
      );
    });

    test('and keeps one that is there while audio does not run', () {
      expect(
        pluggedCaptureId(
          outputOnly,
          AudioSetupState(
            captureDeviceId: 'hw:1c',
            devices: [...devices, _in('hw:1c', 'Scarlett 2i2')],
          ),
        ),
        'hw:1c',
      );
    });

    test('but not one that is absent (SEG-315)', () {
      expect(
        pluggedCaptureId(
          outputOnly,
          AudioSetupState(captureDeviceId: 'hw:1c', devices: devices),
        ),
        '',
      );
    });
  });
}
