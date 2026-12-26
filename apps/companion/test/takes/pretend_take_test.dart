import 'dart:io';

import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

import '../helpers/helpers.dart';

/// Opens whatever file is there.
class _Player extends FakeTakePlayer {
  @override
  Future<PlayerSource> load(String path) async => File(path).existsSync()
      ? PlayerSource(path: path, length: const Duration(seconds: 20))
      : throw TakePlayerException(path);
}

void main() {
  test('a take of the pretend console comes to this device and plays there, '
      'with its picture', () async {
    final root = Directory.systemTemp.createTempSync('takes');
    addTearDown(() => root.deleteSync(recursive: true));
    final documents = FakeDocumentStore(root: root.path);
    final player = _Player();
    final console = pretendConsole();
    addTearDown(console.close);
    final takes = TakesRepository(
      link: PretendConsoleLinkClient(),
      documents: documents,
      player: player,
      sharing: FakeShareClient(),
    );
    final edits = EditRepository(documents: documents, player: player);
    final online = console.states.firstWhere(
      (state) => state.link == ConsoleLinkStatus.online,
    );
    await console.connect(ConsoleAddress.pretend);
    await online;

    final list = TakesCubit(console: console, takes: takes, edits: edits);
    addTearDown(list.close);
    await pumpEventQueue();
    final take = list.state.takes.first;
    expect(take.here, isNull);

    final listening = ListeningCubit(
      console: console,
      takes: takes,
      edits: edits,
      takeId: take.id,
    );
    final known = listening.stream.firstWhere(
      (state) => state.picture != null && state.bytes != null,
    );
    expect((await known).picture, hasLength(kPeakCount));

    final playing = listening.stream.firstWhere((state) => state.isPlaying);
    await listening.listen(name: take.name, at: take.at);
    await playing;
    while (player.voices.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(list.state.takes.first.here, TakeFiles.mix);
    expect(list.state.takes.first.name, take.name);

    await listening.close();
    expect(player.voices, isEmpty);
  });
}
