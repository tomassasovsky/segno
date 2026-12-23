import 'dart:io';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:test/test.dart';

void main() {
  group(LibraryIndex, () {
    late Directory root;
    late LibraryIndex index;

    setUp(() {
      root = Directory.systemTemp.createTempSync('library-index-');
      addTearDown(() => root.deleteSync(recursive: true));
      File('${root.path}/Bass/One.adv')
        ..createSync(recursive: true)
        ..writeAsStringSync('one');
      index = LibraryIndex(path: '${root.path}/.kept/index.json', version: '1');
    });

    List<String> stamp() => LibraryIndex.stamp(root)!;

    test('gives back what was saved while no preset has changed', () {
      expect(index.read(stamp()), isNull);
      index.write(stamp(), ['a']);
      File('${root.path}/Bass/notes.txt').writeAsStringSync('no preset');
      File('${root.path}/Bass/._One.adv').writeAsStringSync('hidden');
      expect(index.read(stamp()), ['a']);
    });

    test('gives nothing back once a preset is added, changed or gone', () {
      index.write(stamp(), ['a']);
      final added = File('${root.path}/Two.ADG')..writeAsStringSync('two');
      expect(index.read(stamp()), isNull);
      added.deleteSync();
      expect(index.read(stamp()), ['a']);

      final one = File('${root.path}/Bass/One.adv');
      final at = one.lastModifiedSync();
      one.setLastModifiedSync(at.add(const Duration(seconds: 2)));
      expect(index.read(stamp()), isNull);
      one.deleteSync();
      expect(index.read(stamp()), isNull);
    });

    test("does not use another version's, or a damaged one", () {
      index.write(stamp(), ['a']);
      expect(
        LibraryIndex(path: index.path, version: '2').read(stamp()),
        isNull,
      );
      File(index.path).writeAsStringSync('{"version":"1","fil');
      expect(index.read(stamp()), isNull);
    });

    test('goes without when it cannot be written', () {
      final blocked = LibraryIndex(
        path: '${root.path}/Bass/One.adv/index.json',
        version: '1',
      )..write(stamp(), ['a']);
      expect(blocked.read(stamp()), isNull);
    });

    test('has no stamp for a folder that is not there', () {
      expect(LibraryIndex.stamp(Directory('${root.path}/none')), isNull);
    });
  });
}
