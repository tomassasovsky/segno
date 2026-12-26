import 'dart:io';

import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group(FileDocumentStore, () {
    test('has no document and takes none for now', () async {
      final store = FileDocumentStore();

      expect(await store.read('songs'), isNull);
      for (final call in [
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

    test('makes a folder in its root', () async {
      final root = await Directory.systemTemp.createTemp('documents');
      addTearDown(() => root.delete(recursive: true));
      final store = FakeDocumentStore(root: root.path);

      final folder = await store.folder('takes');

      expect(folder, startsWith(root.path));
      expect(Directory(folder).existsSync(), isTrue);
    });
  });
}
