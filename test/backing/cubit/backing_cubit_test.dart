import 'package:flutter_test/flutter_test.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';

import '../../helpers/backing_fixture.dart';

void main() {
  group(BackingCubit, () {
    late BackingFixture f;
    late BackingCubit cubit;
    setUp(() async {
      f = BackingFixture();
      await f.start();
      cubit = BackingCubit(player: f.player);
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
  });
}
