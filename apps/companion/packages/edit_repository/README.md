# edit_repository

Repository for the edits of a take: `TakeEdit` says what sounds when, over files
that never change. `EditTake` is what those files are, and `asPlayed` and
`mixOf` make an edit of it.

Every move is a function that gives another `TakeEdit`: those of a square, a
part, a track and the beat each have an extension. `EditHistory` takes the last
60 back. All places are in frames of the take.

`runsOf` says what of a recording a track sounds, and when. A track that nobody
changed is one run, so it comes out as it was recorded, sample for sample. What
was cut is joined in 5 ms. Playback and `render` both go by those runs.

`render` works in an isolate of its own and reads a little at a time, so a long
take needs no more memory than a short one. It writes 24-bit WAV files at the
rate of the take, all of them quieter by the same factor when the loudest sample
would not fit. Without a listener any more it stops, and leaves nothing behind.

The player is the one that takes are listened to with, and it plays one thing at
a time: whoever listens to a take calls `stop` first.

An edit is in a document of its own, `edit-` and the id of its take. One that
cannot be read is set aside, and `open` says so once.

Its tests get a take to edit from `writePretendTake` of `console_link_client`.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
