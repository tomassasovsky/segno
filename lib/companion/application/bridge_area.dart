import 'package:companion_protocol/companion_protocol.dart';
import 'package:segno/l10n/gen/app_localizations.dart';

/// What one link asks to see: the open boards, the language of the texts and
/// whether the shelf is wanted.
typedef ViewAsk = ({Set<String> boards, AppLocalizations l10n, bool shelf});

/// One part of the console behind the `CompanionBridge`: its part of the
/// view, and a method for each command it runs.
abstract class BridgeArea {
  /// Creates a [BridgeArea].
  const new();

  /// Each event here may have changed what [addTo] writes.
  Iterable<Stream<Object?>> get wakes => const [];

  /// Adds this area's keys to [view].
  void addTo(Map<String, StateValue> view, ViewAsk ask) {}

  /// Ends what this area listens to and answers what still waits.
  Future<void> close() async {}
}
