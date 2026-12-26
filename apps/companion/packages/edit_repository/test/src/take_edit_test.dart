import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

const _source = EditSource(takeId: 'take-1', folder: '/takes/take-1');

const _lanes = [
  EditLane(files: ['wet.wav'], dry: 'dry.wav'),
];

TakeEdit _edit({EditCell cell = const EditCell(on: true, from: 0)}) => TakeEdit(
  source: _source,
  sampleRate: 48000,
  frames: 96000,
  tracks: const [EditTrack(name: 'Drums', lanes: _lanes, channel: 0)],
  columns: [
    EditColumn(part: 1, name: 'A', start: 0, length: 96000, cells: [cell]),
  ],
);

void main() {
  group(TakeEdit, () {
    test('is another one when one square differs', () {
      expect(_edit(), _edit());
      for (final cell in const [
        EditCell(on: false, from: 0),
        EditCell(on: true, from: 0, fadeTo: 0),
        EditCell(on: true, from: 0, barMap: [0, -1]),
        EditCell(on: true, from: 0, dry: true),
        EditCell(on: true, from: 0, ringing: true),
      ]) {
        expect(_edit(), isNot(_edit(cell: cell)));
      }
    });
  });

  group(EditTrack, () {
    test('is another one when it is nudged', () {
      const track = EditTrack(name: 'Drums', lanes: _lanes);

      expect(
        const EditTrack(name: 'Drums', lanes: _lanes, late: 480),
        isNot(track),
      );
    });
  });

  group(EditLane, () {
    test('is another one when it is beside its track', () {
      expect(
        const EditLane(files: ['wet.wav'], dry: 'dry.wav', pan: 0.5),
        isNot(_lanes.single),
      );
    });
  });

  group(EditSource, () {
    test('is another one for another take', () {
      expect(
        const EditSource(takeId: 'take-2', folder: '/takes/take-1'),
        isNot(_source),
      );
    });
  });

  group(EditSourceException, () {
    test('says which take it is of', () {
      expect('${const EditSourceException('take-1')}', contains('take-1'));
    });
  });

  group(EditDocumentException, () {
    test('says which take it is of', () {
      expect('${const EditDocumentException('take-1')}', contains('take-1'));
    });
  });

  group(MixdownException, () {
    test('says which file it is about', () {
      expect(
        '${const MixdownException('/out/Paper Lanterns.wav')}',
        contains('/out/Paper Lanterns.wav'),
      );
    });
  });

  group(EditPart, () {
    test('is another one when it is longer', () {
      EditPart part(int length) =>
          EditPart(id: 0, name: 'A', label: 'A', from: 0, length: length);

      expect(part(1), part(1));
      expect(part(2), isNot(part(1)));
    });
  });

  group(EditLoop, () {
    test('is another one when it ends elsewhere', () {
      expect(
        const EditLoop(from: 0, to: 2),
        isNot(const EditLoop(from: 0, to: 1)),
      );
    });
  });

  group(EditRun, () {
    test('is another one when it starts elsewhere in the recording', () {
      EditRun run({int from = 0, bool dry = false}) => EditRun(
        at: 0,
        from: from,
        length: 480,
        levels: const [(at: 0, gain: 1)],
        dry: dry,
      );

      expect(run(), run());
      expect(run(), isNot(run(from: 1)));
      expect(run(), isNot(run(dry: true)));
    });
  });

  group(EditPicture, () {
    test('is another one when its peaks differ', () {
      EditPicture picture(List<int> peaks) =>
          EditPicture(framesPerPeak: 480, peaks: peaks);

      expect(picture([0, 255]), picture([0, 255]));
      expect(picture([0, 255]), isNot(picture([0, 128])));
    });
  });

  group(Mixdown, () {
    test('is another one once its files are there', () {
      expect(
        const Mixdown(progress: 1, files: ['/out/Paper Lanterns.wav']),
        isNot(const Mixdown(progress: 1)),
      );
    });
  });

  group(MixdownExistsException, () {
    test('says which file is there', () {
      expect(
        '${const MixdownExistsException('/out/Paper Lanterns.wav')}',
        contains('/out/Paper Lanterns.wav'),
      );
    });
  });
}
