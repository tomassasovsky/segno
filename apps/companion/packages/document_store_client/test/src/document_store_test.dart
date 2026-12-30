import 'dart:io';

import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(FileDocumentStore, () {
    late Directory root;
    late FileDocumentStore store;

    File file(String name) => File('${root.path}/documents/$name');

    setUp(() async {
      root = await Directory.systemTemp.createTemp('documents');
      store = FileDocumentStore(root: () async => root);
    });

    tearDown(() => root.delete(recursive: true));

    test('has no document that nobody wrote', () async {
      expect(await store.read('songs'), isNull);
    });

    test('gives back what was written, also after a new start', () async {
      await store.write('songs', const {'name': 'Años'});

      final again = FileDocumentStore(root: () async => root);
      expect(await again.read('songs'), {'name': 'Años'});
      expect(await again.read('takes'), isNull);
    });

    test('keeps the last of many writes at once', () async {
      final json = <String, Object?>{'text': 'long ' * 10000};
      final writes = [
        store.write('songs', json),
        for (var i = 0; i < 20; i++) store.write('songs', {'i': i}),
      ];
      json['text'] = 'changed after it was handed over';

      expect(await store.read('songs'), {'i': 19});
      await Future.wait(writes);
    });

    test('keeps the old document when a write is cut short', () async {
      await store.write('songs', const {'name': 'old'});
      // What is left when the app dies in the middle of it.
      await file('songs.json.part').writeAsString('{"name": "ne');

      expect(await store.read('songs'), {'name': 'old'});
      await store.write('songs', const {'name': 'new'});
      expect(await store.read('songs'), {'name': 'new'});
    });

    test('keeps the old document when the device is full', () async {
      await store.write('songs', const {'name': 'old'});
      await Link(file('songs.json.part').path).create('/dev/full');

      await expectLater(
        store.write('songs', const {'name': 'new'}),
        throwsA(isA<DocumentStoreException>()),
      );

      expect(await store.read('songs'), {'name': 'old'});
    }, skip: !File('/dev/full').existsSync());

    test('sets each document that it cannot read aside', () async {
      for (final broken in ['{"order":', '[1, 2]']) {
        await store.write('songs', const {});
        await file('songs.json').writeAsString(broken);
        await expectLater(
          store.read('songs'),
          throwsA(isA<DocumentStoreException>()),
        );

        await store.setAside('songs');
        await store.setAside('songs');

        expect(await store.read('songs'), isNull);
      }

      final kept = [
        await for (final entry in file('songs.json').parent.list())
          await File(entry.path).readAsString(),
      ];
      expect(kept, unorderedEquals(['{"order":', '[1, 2]']));
    });

    test('makes a folder once and keeps what is in it', () async {
      final folder = await store.folder('takes');
      await File('$folder/a').writeAsString('a');

      expect(await store.folder('takes'), folder);
      expect(folder, startsWith(root.path));
      expect(File('$folder/a').existsSync(), isTrue);
    });

    test('fails as itself when the system has no place for it', () async {
      // Without the plugin of a device there is none.
      final store = FileDocumentStore();

      for (final call in [
        () => store.read('songs'),
        () => store.write('songs', const {}),
        () => store.setAside('songs'),
        () => store.folder('takes'),
      ]) {
        await expectLater(call(), throwsA(isA<DocumentStoreException>()));
      }
    });
  });

  group(DocumentStoreException, () {
    test('prints which document it is about', () {
      expect('${const DocumentStoreException('songs')}', contains('songs'));
    });
  });

  group(FakeDocumentStore, () {
    test('gives back what was written', () async {
      final store = FakeDocumentStore();
      await store.write('songs', const {
        'order': ['a', 'b'],
      });

      expect(await store.read('songs'), {
        'order': ['a', 'b'],
      });
      expect(await store.read('takes'), isNull);
    });

    test('sets a broken document aside and frees its name', () async {
      final store = FakeDocumentStore()..documents['songs'] = '{"order":';
      await expectLater(
        store.read('songs'),
        throwsA(isA<DocumentStoreException>()),
      );

      await store.setAside('songs');
      await store.setAside('songs');

      expect(await store.read('songs'), isNull);
      expect(store.aside, {'songs': '{"order":'});
    });

    test('cannot read what is no object, like the real one', () async {
      final store = FakeDocumentStore()..documents['songs'] = '[]';

      await expectLater(
        store.read('songs'),
        throwsA(isA<DocumentStoreException>()),
      );
    });

    test('makes a folder in its root', () async {
      final root = await Directory.systemTemp.createTemp('documents');
      addTearDown(() => root.delete(recursive: true));
      final store = FakeDocumentStore(root: root.path);

      final folder = await store.folder('takes');

      expect(folder, startsWith(root.path));
      expect(Directory(folder).existsSync(), isTrue);
    });

    test('has a temporary root of its own without one', () async {
      final store = FakeDocumentStore();
      addTearDown(() => Directory(store.root).delete(recursive: true));

      final folder = await store.folder('takes');

      expect(folder, startsWith(Directory.systemTemp.path));
      expect(Directory(folder).existsSync(), isTrue);
    });
  });
}
