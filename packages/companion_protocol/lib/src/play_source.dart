import 'package:companion_protocol/src/wire.dart';
import 'package:equatable/equatable.dart';

/// What a [PlaySource] is.
enum PlaySourceKind {
  /// An input, heard live. An instrument is one too.
  input,

  /// A track.
  track,

  /// The backing track.
  backing,

  /// The click.
  click,
}

/// Something that plays in the outputs.
///
/// Messages carry its [text]: a source the console does not have is a
/// `notFound` there, not a broken message.
class PlaySource extends Equatable {
  /// Input [index], by its id.
  const new input(int this.index) : kind = PlaySourceKind.input;

  /// Track [index], from 0.
  const new track(int this.index) : kind = PlaySourceKind.track;

  /// The backing track.
  const new backing() : kind = PlaySourceKind.backing, index = null;

  /// The click.
  const new click() : kind = PlaySourceKind.click, index = null;

  /// Reads a [text], or returns null when it is none.
  static PlaySource? tryParse(String text) {
    final parts = text.split(':');
    final numbers = [for (final part in parts.skip(1)) parseWireInt(part)];
    return switch ((parts.first, numbers)) {
      ('input', [final int index]) => PlaySource.input(index),
      ('track', [final int index]) => PlaySource.track(index),
      ('backing', []) => const PlaySource.backing(),
      ('click', []) => const PlaySource.click(),
      _ => null,
    };
  }

  /// What it is.
  final PlaySourceKind kind;

  /// The input or the track, else null.
  final int? index;

  /// How messages write it: `input:32`, `track:0`, `backing`, `click`.
  String get text => [kind.name, ?index].join(':');

  @override
  List<Object?> get props => [kind, index];
}
