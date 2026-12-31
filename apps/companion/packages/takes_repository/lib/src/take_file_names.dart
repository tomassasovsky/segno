import 'package:companion_protocol/companion_protocol.dart';

/// Tells the files of a take apart by their names, which are the same in every
/// take (`docs/formats/performance-manifest-format.md`).
///
/// A name comes from the console and becomes a path on this device, so only
/// these are taken.
abstract final class TakeFileNames {
  /// Says which stems there are. It is written last, so without it they are
  /// still to come.
  static const String stemIndex = 'stems/stems.json';

  static const Set<String> _about = {
    'performance.json',
    'events.log',
    stemIndex,
  };

  static final _mix = RegExp(r'^master(-\d+)?\.wav$');
  static final _input = RegExp(r'^(live-)?input-(\d+)(-\d+)?\.wav$');
  static final _stem = RegExp(r'^stems/(wet|dry)/track(\d+)-lane\d+\.wav$');
  static final _heard = RegExp(r'^stems/heard/track(\d+)\.wav$');

  /// Whether [name] is a part of the mix, or says something of the take.
  static bool isMix(String name) => _about.contains(name) || isMixAudio(name);

  /// Whether [name] is a part of the mix.
  static bool isMixAudio(String name) => _mix.hasMatch(name);

  /// The input whose sound [name] has, or null.
  static int? inputOf(String name) => switch (_input.firstMatch(name)) {
    final match? => int.parse(match[2]!),
    null => null,
  };

  /// The channel of the track that [name] has as it was heard, all its lanes
  /// together, or null. Only a track with pedals of its own has one.
  static int? heardChannelOf(String name) => switch (_heard.firstMatch(name)) {
    final match? => int.parse(match[1]!),
    null => null,
  };

  /// The channel of the track that has [name] as one of its lanes with its
  /// pedals, or null.
  static int? wetChannelOf(String name) => switch (_stem.firstMatch(name)) {
    final match? when match[1] == 'wet' => int.parse(match[2]!),
    _ => null,
  };

  /// The channel of the track whose dry stem [name] is, or null.
  static int? dryChannelOf(String name) => switch (_stem.firstMatch(name)) {
    final match? when match[1] == 'dry' => int.parse(match[2]!),
    _ => null,
  };

  /// The frames of the mix in [files].
  static int framesOf(List<TakeFileInfo> files) => files
      .where((file) => isMixAudio(file.name))
      .fold(0, (frames, file) => frames + (file.frames ?? 0));
}
