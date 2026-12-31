# takes_repository

Repository for the takes on this device: `LocalTake` is one, `TakeFolder` its
files, and `TakeDownload` the one that is coming. The console's own list is in
`console_repository`, and a cubit joins the two.

What is known of the takes is in one document, `takes`, with the tag of every
file that came whole and the download that was not over. The files of a take are
in a folder of its own, with the names that the console gives them, and nothing
here deletes them: a take that the console deletes stays.

One download goes on at a time. It gets what is not here yet, one file after the
other, and starts again by itself only after a recording. After anything else it
waits for `resume`, also when the app was closed since.

A track whose pedals were changed has remade sounds. The console makes them, and
`fetchRemade` brings them in pieces of 20 seconds, the one being heard first:
`remade/<track>/<name>/<piece>.wav` in the take's folder, where the track is a
`BoardPlace.text` with `-` for `:`, and the piece has four digits. A piece is
there only when it is whole. `keepRemade` removes those that no edit uses.

A take plays as the mix came out of the console, until its balance is changed:
then its tracks and inputs play, each with its own gain.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
