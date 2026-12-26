import 'dart:io';

import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:test/test.dart';

/// The bundled files on disk, counting what is read.
class _CountingSource implements FxCatalogueSource {
  new(this.root, this.keys);

  final Directory root;
  final Set<String> keys;
  int listings = 0;
  final reads = <String>[];

  @override
  Future<Set<String>> listKeys() async {
    listings++;
    return keys;
  }

  @override
  Future<String> loadString(String key) async {
    reads.add(key);
    return await File(
      '${root.path}/${key.substring('packages/fx_catalogue/'.length)}',
    ).readAsString();
  }
}

/// A source whose key listing cannot be read.
class _Unlistable implements FxCatalogueSource {
  @override
  Future<Set<String>> listKeys() => Future.error(const FormatException());

  @override
  Future<String> loadString(String key) => Future.error(StateError(key));
}

/// A source holding [texts] by key, whose reads after the listing fail
/// when [failReads] is set.
class _Texts implements FxCatalogueSource {
  new(this.texts, {this.failReads = false});

  final Map<String, String> texts;
  bool failReads;
  int reads = 0;

  @override
  Future<Set<String>> listKeys() async => texts.keys.toSet();

  @override
  Future<String> loadString(String key) async {
    reads++;
    if (failReads) throw StateError('unreadable $key');
    return texts[key]!;
  }
}

void main() {
  // The bundled files are fx_catalogue's own, beside this package.
  final root = Directory('${Directory.current.parent.path}/fx_catalogue');
  final assets = Directory('${root.path}/assets');
  const prefix = 'packages/fx_catalogue/assets/';
  final onDisk = {
    for (final file in assets.listSync(recursive: true).whereType<File>())
      '$prefix${file.path.substring(assets.path.length + 1)}',
  };

  group(FxCatalogueRepository, () {
    test('reads the catalogue once and keeps it', () async {
      final source = _CountingSource(root, onDisk);
      final repository = FxCatalogueRepository(source: source);
      final first = await repository.catalogue();
      final reads = source.reads.length;
      expect(first.isEmpty, isFalse);
      expect(await repository.catalogue(), same(first));
      expect(source.reads, hasLength(reads));
      expect(source.listings, 1);
    });

    test('reads the presets it is asked for, alone and in order', () async {
      final source = _CountingSource(root, onDisk);
      final presets = await FxCatalogueRepository(source: source)
          .presets("Ed's Rack", const ['Vocal Close', 'Boom Dry']);
      expect([for (final p in presets!) p.name], ['Vocal Close', 'Boom Dry']);
      expect(source.reads, hasLength(2));
    });

    test('a preset it does not hold is none of them', () async {
      final presets = await FxCatalogueRepository(
        source: _CountingSource(root, onDisk),
      ).presets("Ed's Rack", const ['Boom Dry', 'Not A Preset']);
      expect(presets, isNull);
    });

    test('a preset whose text does not parse is none of them', () async {
      final key = FxCatalogueLoader.assetKey(
        "assets/presets/Ed's Rack/Boom Dry.fxpreset",
      );
      final presets = await FxCatalogueRepository(
        source: _Texts({key: 'not a preset'}),
      ).presets("Ed's Rack", const ['Boom Dry']);
      expect(presets, isNull);
    });

    test('a catalogue read that fails is dropped, and the next call reads '
        'again', () async {
      final source = _Texts({
        FxCatalogueLoader.assetKey('assets/manifest.json'): '[]',
      }, failReads: true);
      final repository = FxCatalogueRepository(source: source);
      await expectLater(repository.catalogue(), throwsStateError);
      await expectLater(repository.catalogue(), throwsStateError);
      expect(source.reads, 2);

      source.failReads = false;
      final read = await repository.catalogue();
      expect(await repository.catalogue(), same(read));
      expect(source.reads, 3);
    });

    test('a source it cannot list holds none', () async {
      expect(
        await FxCatalogueRepository(source: _Unlistable())
            .presets("Ed's Rack", const ['Boom Dry']),
        isNull,
      );
    });
  });
}
