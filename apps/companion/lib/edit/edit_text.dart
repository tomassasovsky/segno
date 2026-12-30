import 'package:companion/l10n/l10n.dart';
import 'package:edit_repository/edit_repository.dart';

/// A length or a place in time, such as `2:10`.
String timeText(double seconds) {
  final whole = seconds.floor();
  return '${whole ~/ 60}:${'${whole % 60}'.padLeft(2, '0')}';
}

/// The [frames] of [edit] as time.
String framesText(TakeEdit edit, int frames) =>
    timeText(frames / edit.sampleRate);

/// What a part is called. A stretch where no loop plays has no name.
String partText(AppLocalizations l10n, EditPart part) =>
    part.label.isEmpty ? l10n.editNoLoops : part.label;
