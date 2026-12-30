# pedal_art

Segno's effect pedals, drawn in code. `FxStompPedal` draws an `FxStompFace`:
a look (`kFxStompSpecs`, by name), its knobs and its LED. The package knows no
engine and no effect. The console turns a track effect into a face in
`lib/looper/view/fx/stomp/fx_stomp_face.dart`; the companion app turns what
the console sends into one.

`StillPicture` is here too: it draws detailed artwork once and shows the
picture from then on, which is how a pedal costs nothing while it stands
still.

## Usage

An app that draws pedals does three things.

1. Its `pubspec.yaml` declares every typeface the pedals name, under its plain
   family name, from this package's `lib/fonts/`:

   ```yaml
   flutter:
     fonts:
       - family: Rye
         fonts:
           - asset: packages/pedal_art/fonts/Rye-Regular.ttf
   ```

   A family that is missing falls back in silence. Keep a test that
   compares `kFxStompSpecs` with the app's font manifest, as both apps do.
   Fonts declared here instead would be renamed `packages/pedal_art/Rye`.

2. It registers `kPedalArtFontLicenses` with the `LicenseRegistry`.

3. It loads the finish tiles once, at launch:

   ```dart
   unawaited(FxStompTextures.instance.load(onError: logTile));
   ```

   Until they are there a pedal draws plain, then it repaints.

Then:

```dart
FxStompPedal(
  face: FxStompFace(
    spec: kFxStompSpecs['Overdrive']!,
    knobs: const [FxStompKnob(label: 'DRIVE', setting: .7)],
  ),
)
```

## Notes

- The tiles in `assets/tiles/` are written by `tool/stomp_textures.py`.
- The barrel does not export `material_ui`.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE). The typefaces in `lib/fonts/` are
under the SIL Open Font Licence, each with its licence beside it.
