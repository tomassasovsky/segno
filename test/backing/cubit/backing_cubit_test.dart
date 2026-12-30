import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';

import '../../helpers/backing_fixture.dart';

void main() {
  group(BackingCubit, () {
    late BackingFixture f;
    late BackingCubit cubit;
    late bool sessionChanging;
    setUp(() async {
      f = BackingFixture();
      await f.start();
      sessionChanging = false;
      cubit = BackingCubit(
        player: f.player,
        sessionBlocked: () => sessionChanging,
      );
    });
    tearDown(() async {
      await cubit.close();
      await f.dispose();
    });

    test('presents the player and drives it', () async {
      final a = await f.asset('a.wav');
      final b = await f.asset('b.wav');
      cubit
        ..addToPrepared(a)
        ..addToPrepared(b);
      await pumpQueue();
      expect(cubit.state.backing.prepared.map((i) => i.name), [
        'a.wav',
        'b.wav',
      ]);
      cubit
        ..move(b.digest, 0)
        ..select(a.digest)
        ..play();
      await pumpQueue();
      expect(cubit.state.backing.loaded?.digest, a.digest);
      expect(cubit.state.backing.player.playing, isTrue);
      cubit.pause();
      expect(cubit.state.backing.player.playing, isFalse);
      cubit
        ..seek(const Duration(milliseconds: 2))
        ..stop()
        ..remove(b.digest);
      await pumpQueue();
      expect(cubit.state.backing.prepared.map((i) => i.name), ['a.wav']);
      cubit.restart();
      await pumpQueue();
      expect(cubit.state.backing.player.playing, isTrue);
      cubit.clear();
      expect(cubit.state.backing.loaded, isNull);
    });

    test('refuses every command while a session opens, so the file it loads '
        'arrives', () async {
      final a = await f.asset('a.wav');
      final b = await f.asset('b.wav');
      await f.player.addToPrepared(a);
      await f.player.addToPrepared(b);
      await f.player.play();
      final saved = f.player.capture(f.settings.mix);
      f.player.clear();

      final gate = Completer<void>();
      f.decoder.beforeDecode = () => gate.future;
      sessionChanging = true;
      final recall = f.player.recall(saved);
      await pumpQueue();
      cubit
        ..clear()
        ..remove(a.digest)
        ..move(b.digest, 0)
        ..select(a.digest)
        ..play()
        ..pause()
        ..restart()
        ..stop();
      gate.complete();
      await recall;

      final backing = cubit.state.backing;
      expect(backing.prepared.map((i) => i.name), ['a.wav', 'b.wav']);
      expect(backing.selected, b.digest);
      expect(backing.player.loaded, b.digest);
      expect(backing.player.playing, isFalse);
      expect(backing.missing, isEmpty);
    });
  });
}
