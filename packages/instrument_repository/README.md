# instrument_repository

Repository for Segno's instruments. It holds the instrument definitions
(`InstrumentsWorkingCopy`: each `Instrument` has a stable id, a fixed engine
slot, a sound, three parameters, MIDI input and computer key settings) and
keeps the engine's synth slots, voice limit and MIDI routing table matching
them. It also handles sound auditions, unsaved parameter drafts, notes played
from Dart (`notes`), and sending everything again after an engine
reset. It depends on `segno_engine`. The app creates it in
`lib/app/run_segno.dart` over the looper's engine snapshots, and the
instruments feature reads it.

## Usage

```dart
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno_engine/segno_engine.dart' show AudioEngine, EngineSnapshot;

void addPiano(AudioEngine engine, Stream<EngineSnapshot> snapshots) {
  final instruments = InstrumentRepository(engine: engine, snapshots: snapshots);
  final defaults = instruments.soundDefaults('piano');
  if (defaults == null) return; // the engine has no such sound

  final added = instruments.workingCopy.add(
    id: 'piano-1',
    name: 'Piano',
    soundId: 'piano',
    params: defaults,
  );
  final copy = added.copy;
  if (copy == null) return; // added.refusal says why
  instruments.apply(copy);

  final token = instruments.notes.press('piano-1', [60, 64, 67]);
  if (token != null) instruments.notes.release(token);
}
```

## Notes

- Persistence belongs to the caller: the app's instruments settings write the
  copy (`toJson` / `InstrumentsWorkingCopy.fromJson`) and then call `apply`.
- Nothing the engine refuses is dropped. A slot, voice limit or routing table
  the engine cannot take yet is sent again on the next snapshot, and the
  latest value wins. A note release the engine cannot take yet is retried
  the same way.
- When the engine's synth epoch changes (a reset), auditions, drafts, held
  notes and latches end, the voice limit returns to its default, and every
  slot and the table are sent again.
- While an instrument is sounding, a new late audio period lowers the voice
  limit to three quarters (never below 8) and emits the new limit on
  `polyphonyReductions`. `restoreVoiceLimit` puts it back.
- The routing table compiler reports what the engine's table cannot hold as
  `RouteProblem`s in `state.problems` instead of dropping it silently.

## Testing

```sh
flutter test
```

`test/instrument_native_test.dart` runs against the real engine library,
which `segno_engine`'s build hook builds for the test run.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
