import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

class _FullDocumentStore extends FakeDocumentStore {
  @override
  Future<void> write(String name, Map<String, Object?> json) async =>
      throw DocumentStoreException(name);
}

void main() {
  const board = TakeBoard(
    board: BoardInfo(sound: BoardSound(changed: false), runs: []),
    knobs: KnobsInfo({}),
  );
  const other = TakeBoard(
    board: BoardInfo(sound: BoardSound(changed: false), runs: []),
    knobs: KnobsInfo({}),
    sound: RemadeNames(played: 'a1', unmuted: 'a2'),
  );
  const known = KnownPedals(
    taken: {'track:0': board, 'track:1': board},
    changed: {
      'track:1': ChangedBoard(
        ask: PedalsAsk({
          'track:1': [
            TakePedal('delay', on: false, values: {0: .5}),
          ],
        }),
        board: other,
      ),
    },
  );

  group(KnownPedals, () {
    test('is the same after a way through JSON', () {
      expect(KnownPedals.fromJson(known.toJson()), known);
      expect(
        KnownPedals.fromJson(const KnownPedals().toJson()),
        const KnownPedals(),
      );
    });

    for (final (field, changed) in [
      ('changed', null),
      ('track:1', {'track:1': 3}),
      (
        'ask',
        {
          'track:1': {'ask': 3},
        },
      ),
      (
        'board',
        {
          'track:1': {'ask': const PedalsAsk({}).toJson(), 'board': 3},
        },
      ),
    ]) {
      test('is not read when $field is something else', () {
        expect(
          () => KnownPedals.fromJson({...known.toJson(), 'changed': changed}),
          throwsA(isA<CompanionFormatException>()),
        );
      });
    }
  });

  group(TakesRepository, () {
    TakesRepository over(FakeDocumentStore documents) => TakesRepository(
      link: PretendConsoleLinkClient(),
      documents: documents,
      player: FakeTakePlayer(),
      sharing: FakeShareClient(),
    );

    test('keeps the pedals of each take', () async {
      final documents = FakeDocumentStore();
      await over(documents).keepPedals('take-1', known);
      expect(await over(documents).knownPedals('take-1'), known);
      expect(await over(documents).knownPedals('take-2'), const KnownPedals());
    });

    for (final text in ['{', '{}']) {
      test('knows none when "$text" is what was kept', () async {
        final documents = FakeDocumentStore();
        await over(documents).keepPedals('take-1', known);
        documents.documents.updateAll((_, _) => text);
        expect(
          await over(documents).knownPedals('take-1'),
          const KnownPedals(),
        );
      });
    }

    test('goes on when they cannot be written', () {
      expect(over(_FullDocumentStore()).keepPedals('take-1', known), completes);
    });
  });
}
