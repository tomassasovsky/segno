# songs_repository

Repository for the songs on this device: `SongBook` is all of them and the set,
`PlayingPlace` is where the player is. `SongsRepository` keeps both in one JSON
document, 250 ms after the last change, and undoes the last 40 changes. The
console is told nothing of them.

A document that cannot be read is set aside, never written over.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
