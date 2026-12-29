import 'package:backing_repository/backing_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';

class _MockBackingPlayer extends Mock implements BackingPlayer;

class _FakeAsset extends Fake implements BackingAsset;

/// A [BackingPlayer] holding [state] whose import ends as [import] does and
/// whose load ends with [outcome].
BackingPlayer mockBackingPlayer({
  BackingState state = const BackingState(),
  Future<BackingAsset> Function()? import,
  UseAsBackingOutcome outcome = UseAsBackingOutcome.loaded,
}) {
  registerFallbackValue(_FakeAsset());
  final player = _MockBackingPlayer();
  when(() => player.state).thenReturn(state);
  when(() => player.importFile(any(), name: any(named: 'name'))).thenAnswer(
    (_) =>
        import?.call() ??
        Future.syncValue(
          BackingAsset(
            digest: 'sha256:${'0' * 64}',
            name: 'Evening loop.wav',
            path: '/backing/Evening loop.wav',
          ),
        ),
  );
  when(() => player.useAsBacking(any(), replacing: any(named: 'replacing')))
      .thenAnswer((_) async => outcome);
  when(() => player.addToPrepared(any(), select: any(named: 'select')))
      .thenAnswer((_) async {});
  return player;
}
