# fx_catalogue_repository

The factory effects catalogue as the app reads it: the whole catalogue for
the Effects surfaces, and a few presets read on their own for Ed's setup in
the New session sheet. It sits over `fx_catalogue`, which holds the bundled
presets and artwork and their loader.

`FxCatalogueRepository` takes an `FxCatalogueSource`, the interface that
lists the bundled keys and reads a file's text. The app's source is
`AssetBundleFxCatalogueSource` in `lib/app/fx_catalogue_bundle.dart`, over
Flutter's root asset bundle, and `lib/app/run_segno.dart` builds the
repository with it. `FxCatalogueCubit` reads the whole catalogue for the
Effects page, and `NewLoopCubit` reads Ed's setup's presets.

The barrel re-exports the `fx_catalogue` types the app reads (`FxCatalogue`,
`FxFamily`, `FxPreset`, `FxCatalogueSource`, `FxCatalogueLoader` for its
asset package name, and the artwork helpers), so the app imports this
package and not the data package.

## Usage

```dart
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';

Future<void> printFamilies(FxCatalogueSource source) async {
  final repository = FxCatalogueRepository(source: source);
  final catalogue = await repository.catalogue();
  for (final family in catalogue.families) {
    print('${family.name}: ${family.presets.length} presets');
  }

  final eds = await repository.presets("Ed's Rack", ['Boom Dry']);
  print(eds == null ? 'missing' : eds.single.name);
}
```

## Notes

- `catalogue()` reads on its first call and keeps the result for the life of
  the process. A read that fails is kept too, and every later call answers
  the same error.
- `presets()` reads only the files it is asked for. It answers null when the
  source cannot list its keys, or when one of the presets is missing or does
  not parse.

## Testing

Pure Dart package:

```sh
dart test
```

The tests read `fx_catalogue`'s bundled files from the sibling
`packages/fx_catalogue` directory, through a source over the file system.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
