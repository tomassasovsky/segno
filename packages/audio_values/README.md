# audio_values

The values Segno's audio repositories share, so the app reads one
`TrackState` or `EngineResult` whichever repository answered:

- `EngineResult`, the answer to an engine command;
- `TrackState` and the track history (`TrackHistory`, `HistoryEntry`,
  `HistoryKind`);
- the looper's modes: `LooperMode`, `RecordTiming`, `GridDivision`,
  `ClickMode`, `PitchMode` and `TempoSource`;
- `BackingEnd`, what the backing player does at the end of its file;
- `AuditionStart` and `kAuditionMaxSeconds`, a session audition's start.

The persisted codes (`ClickMode.code`, `LooperMode.code`, `RecordTiming.code`,
`GridDivision.code`) are part of the values, because settings store them.

## Who re-exports them

No app code imports this package. Each audio repository re-exports the values
its own API uses, from its main library:

| Repository               | Re-exports                                                          |
| ------------------------ | ------------------------------------------------------------------- |
| `looper_repository`      | `EngineResult`, `TrackState`, the track history, the looper's modes  |
| `session_repository`     | `EngineResult`, `AuditionStart`, `BackingEnd`, the history, the modes |
| `performance_repository` | `EngineResult`, `TrackState`, `AuditionStart`                        |
| `backing_repository`     | `EngineResult`, `BackingEnd`                                         |
| `instrument_repository`  | `EngineResult`                                                       |

## Mapping to the engine

The package does not depend on `segno_engine`, and the engine's own enums of
the same names stay inside the repositories. Each repository that calls the
engine maps these values to the engine's and back in its own
`lib/src/engine_contract.dart` (`looper_repository`, `session_repository`,
`performance_repository` and `backing_repository`), which it does not export.
Each of those has an `engine_contract_test.dart` that checks every engine
value maps to the value of the same name, and that the mapping reaches every
value here. `instrument_repository` answers with `EngineResult` values of its
own and maps none.

A value added here is added to the engine's enum and to each repository's
mapping in the same change; the contract tests fail until it is.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
