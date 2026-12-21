import 'package:looper_repository/looper_repository.dart' show AudioDevice;

/// An interface that has just appeared, by the name the host gives it, with
/// the ids of its playback and capture halves.
typedef PluggedInterface = ({
  String name,
  String playbackDeviceId,
  String captureDeviceId,
});

/// The interface [current] lists that [previous] did not, and that is not
/// the one [playbackDeviceId] already plays through (`Audio / another
/// interface plugged in`, SEG-230); `null` when none appeared.
///
/// The host lists an interface's playback and capture halves apart, under
/// one name: a new playback half is a box plugged in, and its capture half
/// is the input of that name. An interface with no playback half cannot be
/// the rig's interface, so it is not offered. A first listing (an empty
/// [previous]) reports nothing: that is the catalogue being read, not a
/// box being plugged in.
PluggedInterface? pluggedInterface(
  List<AudioDevice> previous,
  List<AudioDevice> current, {
  required String playbackDeviceId,
}) {
  if (previous.isEmpty) return null;
  final known = {for (final device in previous) device.id};
  for (final device in current) {
    if (device.isInput ||
        known.contains(device.id) ||
        device.id == playbackDeviceId) {
      continue;
    }
    final capture = current.where(
      (other) =>
          other.isInput &&
          other.name == device.name &&
          !known.contains(other.id),
    );
    return (
      name: device.name,
      playbackDeviceId: device.id,
      captureDeviceId: capture.isEmpty ? '' : capture.first.id,
    );
  }
  return null;
}
