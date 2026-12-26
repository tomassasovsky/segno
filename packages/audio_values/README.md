# audio_values

The values Segno's audio repositories share, so the app reads one
`TrackState` or `EngineResult` whichever repository answered:

- `EngineResult`, the answer to an engine command;
- `TrackState` and the track history (`TrackHistory`, `HistoryEntry`,
  `HistoryKind`);
- the looper's modes: `LooperMode`, `RecordTiming`, `GridDivision`,
  `ClickMode`, `PitchMode`, `SpeedFactor` and `TempoSource`;
- `BackingEnd`, what the backing player does at the end of its file;
- `AuditionStart`, a session audition's start;
- `mixerGainAt` and `mixerTravelFor`, the travel of a level fader.

The companion app draws its faders with the same travel, so a level stands at
the same height on both screens.

The persisted codes (`ClickMode.code`, `LooperMode.code`, `RecordTiming.code`,
`GridDivision.code`) are part of the values, because settings store them.

## Who re-exports them

App code imports this package for the fader's travel only, which no
repository's API uses. Each audio repository re-exports the values its own API
uses, from its main library:

| Repository               | Re-exports                                                          |
| ------------------------ | ------------------------------------------------------------------- |
| `looper_repository`      | `EngineResult`, `TrackState`, the track history, the looper's modes  |
| `session_repository`     | `EngineResult`, `AuditionStart`, `BackingEnd`, the history, the modes |
| `performance_repository` | `EngineResult`, `TrackState`, `AuditionStart`                        |
| `backing_repository`     | `EngineResult`, `BackingEnd`                                         |
| `instrument_repository`  | `EngineResult`                                                       |

## Mapping to the engine

The package does not depend on `segno_engine`, and the engine's own enums of
the same names stay inside the repositories. The values more than one audio
repository maps (`EngineResult`, `TrackState`, `LooperMode`, `TempoSource`,
`AuditionStart` and the track history) are mapped once, in
`audio_values_engine`, which only the audio repositories depend on. A value
only one repository maps is mapped in that repository's
`lib/src/engine_contract.dart` (`looper_repository`, `session_repository`,
`performance_repository` and `backing_repository`), which it does not export.
Each of those packages has an engine contract test that checks every engine
value maps to the value of the same name, and that the mapping reaches every
value here. `instrument_repository` answers with `EngineResult` values of its
own and maps none.

A value added here is added to the engine's enum and to its mapping in the
same change; the contract tests fail until it is.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
