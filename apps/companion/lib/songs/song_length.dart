import 'package:companion_protocol/companion_protocol.dart';
import 'package:songs_repository/songs_repository.dart';

/// How many bars [song] has.
int barsOf(Song song) => song.parts.fold(0, (bars, part) => bars + part.bars);

/// How long [song] is with each part played once, or null while its tempo is
/// not known. A bar has the beats that [session] has in it, and four without
/// one.
Duration? lengthOf(Song song, {SessionItem? session}) {
  final bpm = song.bpm;
  if (bpm == null || bpm <= 0) return null;
  final beats = barsOf(song) * (session?.numerator ?? 4);
  return Duration(
    microseconds: (beats * Duration.microsecondsPerMinute / bpm).round(),
  );
}

/// [length] as 2:10.
String lengthText(Duration length) {
  final seconds = (length.inMilliseconds / 1000).round();
  return '${seconds ~/ 60}:${'${seconds % 60}'.padLeft(2, '0')}';
}
