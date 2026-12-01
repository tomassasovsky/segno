import 'dart:async';
import 'dart:io';
import 'dart:math' show max;

/// Where the console's screen captures land (#1555).
const screenCaptureDirectory = '/data/capture';

/// How many captures of each screen are kept. Older ones are deleted as a new
/// one lands, so repeated captures cannot fill `/data`.
const screenCapturesKept = 5;

/// What asks for a capture: SIGUSR1 on the console ([appliance]), which
/// `segno-capture` sends, and nothing anywhere else.
///
/// Both of the console's Flutter engines run in one process, and the Dart VM
/// delivers a watched signal to every isolate that watches it, so one SIGUSR1
/// reaches both screens.
///
/// Watching SIGUSR1 replaces its default action, which ends the process, for
/// the whole process.
Stream<void> screenCaptureRequests({required bool appliance}) =>
    appliance ? ProcessSignal.sigusr1.watch() : const Stream<void>.empty();

/// The file name of [screen]'s capture taken at [at]:
/// `<screen>-<UTC time>.png`, for example `main-20261103T142233.123Z.png`.
/// Names of one screen sort by time.
String screenCaptureName(String screen, DateTime at) {
  final t = at.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = t.millisecond.toString().padLeft(3, '0');
  return '$screen-${t.year}${two(t.month)}${two(t.day)}'
      'T${two(t.hour)}${two(t.minute)}${two(t.second)}.${ms}Z.png';
}

/// Writes [png] as [screen]'s capture taken at [at] into [directory], creating
/// it, and keeps it and the newest [kept] - 1 other captures of that screen.
///
/// The PNG is written under a `.part` name and renamed, so a reader that
/// waits for `<screen>-*.png` never sees a half-written file. A `.part` left
/// by a failed write or a capture cut short is deleted. Callers write one
/// capture of a screen at a time. Returns the capture's path.
Future<String> saveScreenCapture({
  required String screen,
  required DateTime at,
  required List<int> png,
  String directory = screenCaptureDirectory,
  int kept = screenCapturesKept,
}) async {
  final dir = await Directory(directory).create(recursive: true);
  final path = '${dir.path}/${screenCaptureName(screen, at)}';
  final part = File('$path.part');
  try {
    await part.writeAsBytes(png, flush: true);
    await part.rename(path);
  } on Object {
    await _deleteQuietly(part);
    rethrow;
  }

  // The new capture is kept whatever its name: a clock set back since the
  // older ones were taken would otherwise sort it first and delete it.
  final prefix = '$screen-';
  final older = <File>[];
  final leftovers = <File>[];
  await for (final entry in dir.list()) {
    final name = entry.uri.pathSegments.last;
    if (entry is! File || !name.startsWith(prefix) || entry.path == path) {
      continue;
    }
    if (name.endsWith('.png')) older.add(entry);
    if (name.endsWith('.png.part')) leftovers.add(entry);
  }
  older.sort((a, b) => a.path.compareTo(b.path));
  for (final file in [
    ...leftovers,
    ...older.take(max(0, older.length - (kept - 1))),
  ]) {
    await _deleteQuietly(file);
  }
  return path;
}

Future<void> _deleteQuietly(File file) async {
  try {
    await file.delete();
  } on FileSystemException {
    // Already gone; the next capture prunes again.
  }
}
