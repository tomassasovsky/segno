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

A track can have other pedals than it was recorded with (`setPedals`). The
console makes its sound, and `nameSound` of the history says what that is
called. It is stereo, with the lanes at their pans and what the track did in the
take, as the file of what was heard is, and comes in pieces of 20 seconds:

    <take>/remade/track-0/<name>/0000.wav

A piece is there once it is whole. Where the last sound is not here, the one
before it plays, and the take where there is none. The change is a join within
the pieces. `piecesChanged` tells the player that one came. `render` has the
last sound or refuses, and `missingSounds` says what it lacks.

A take of 20 minutes with eight changed tracks has 480 pieces. The player holds
no file open that it does not play, but keeps the first 512 KB of each one that
it was given. All 480 took 240 MB and 0.7 s to open on a Mac (2026-12-31), and
11 ms to look at again for each change; 16 took 8 MB and 30 ms. So only the
pieces that are heard within two seconds are open. `render` has one file open
for each recording that it reads.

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
