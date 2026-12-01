# audio_values_engine

The one mapping between `audio_values` and `segno_engine` for the values more
than one audio repository maps: `EngineResult`, `TrackState`, `LooperMode`,
`TempoSource`, `AuditionStart` and the track history (`HistoryKind`,
`HistoryEntry`, `TrackHistory`, with the engine's checks of a history).
Values with the same names on both sides map by name.

It is not a repository. Only the audio repositories (`looper_repository`,
`session_repository`, `performance_repository`, `backing_repository`) depend
on it, from their own `engine_contract.dart`; the app never imports it. A
type that only one repository maps keeps its mapper in that repository.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
