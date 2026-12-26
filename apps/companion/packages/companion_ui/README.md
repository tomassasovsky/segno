# companion_ui

The look of the companion app: the colours, sizes, icons and widgets of the
approved drawing. It holds no text and knows no song: each widget is given its
words and its values.

The app wraps its navigator in three widgets, from the outside in:

- `CompanionScaled` gives everything below it the theme at the scale of the
  screen.
- `CompanionGround` paints the ground that every page lies on.
- `CompanionToasts` shows the messages. A page calls
  `CompanionToasts.of(context).show(...)`.

A widget reads the look from its context: `context.colors`, `context.type`,
`context.spacing`, `context.scale` and `context.isWide`.

What is turned with a finger (`LevelFader`, `LevelSlider`, `PanSlider`,
`CompanionKnob`) is made of `CompanionDrag`. It reports the start of a gesture,
each value and the end, and draws only the value it is given. A double tap, an
arrow key and a screen reader go through the same three calls, so each is one
step to undo.

The app's font, Inter, is in here with its licence. A style gets it from the
theme, so none names it.

## Testing

```sh
flutter test
```

The gallery in `test/gallery` builds pages of the drawing from the widgets. This
renders it at every size the app is checked at, into `test/screenshots/goldens`:

```sh
flutter test --tags screenshots --update-goldens test/screenshots
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).
