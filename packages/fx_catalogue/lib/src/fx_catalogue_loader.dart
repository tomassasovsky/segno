import 'dart:convert';

import 'package:fx_catalogue/src/fx_family.dart';
import 'package:fx_catalogue/src/fx_preset.dart';

/// The loaded factory catalogue: the rack families, in the order the library
/// lists them.
class FxCatalogue {
  /// Creates an [FxCatalogue].
  const new({required this.families});

  /// An empty catalogue — what a build with no bundled assets loads.
  static const FxCatalogue empty = FxCatalogue(families: []);

  /// The families, name-ordered.
  final List<FxFamily> families;

  /// Whether anything was loaded.
  bool get isEmpty => families.isEmpty;

  /// Every preset across every family, in family then name order.
  List<FxPreset> get presets => [
    for (final family in families) ...family.presets,
  ];

  /// The family called [name], or `null`.
  FxFamily? family(String name) {
    for (final family in families) {
      if (family.name == name) return family;
    }
    return null;
  }
}

/// Where the catalogue's files are read from.
///
/// The package does not know about an asset bundle. The app supplies the
/// Flutter bundle; tests supply the files on disk.
abstract interface class FxCatalogueSource {
  /// The keys this source holds.
  ///
  /// An [Exception] means the listing cannot be read. [FxCatalogueLoader]
  /// turns that into [FxCatalogue.empty]. An [Error] is left to the caller:
  /// a missing key is a programming failure, not an empty catalogue.
  Future<Set<String>> listKeys();

  /// The text stored at [key].
  Future<String> loadString(String key);
}

/// Reads the factory catalogue from an [FxCatalogueSource].
///
/// Driven by the caller's key listing rather than by a directory walk: a
/// Flutter bundle has no directory listing at runtime, and the manifest is
/// the source import's own record of what it copied, verified byte for byte
/// when it was written.
///
/// What the source actually holds is checked against that listing before any
/// read, so a build that ships without these assets loads an empty catalogue
/// rather than throwing.
class FxCatalogueLoader {
  /// Creates an [FxCatalogueLoader] reading through [source].
  const new({required this.source});

  /// Where the catalogue's files are read from.
  final FxCatalogueSource source;

  /// The package the assets are bundled under.
  static const String package = 'fx_catalogue';

  /// Resolves an in-package [asset] path to the key the bundle knows it by.
  static String assetKey(String asset) => 'packages/$package/$asset';

  /// Loads the catalogue. Returns [FxCatalogue.empty] when the key listing
  /// is missing or unreadable.
  Future<FxCatalogue> load() async {
    final Set<String> present;
    try {
      present = await source.listKeys();
    } on Exception {
      return FxCatalogue.empty;
    }
    final manifestKey = assetKey('assets/manifest.json');
    if (!present.contains(manifestKey)) return FxCatalogue.empty;
    final manifestText = await source.loadString(manifestKey);
    final Object? raw;
    try {
      raw = jsonDecode(manifestText);
    } on FormatException {
      return FxCatalogue.empty;
    }
    if (raw is! List) return FxCatalogue.empty;

    final byFamily = <String, List<String>>{};
    for (final entry in raw) {
      if (entry is! Map<String, dynamic>) continue;
      final dest = entry['destination'];
      if (dest is! String || !dest.startsWith('presets/')) continue;
      final parts = dest.split('/');
      if (parts.length != 3) continue;
      byFamily.putIfAbsent(parts[1], () => []).add(dest);
    }

    final families = <FxFamily>[];
    for (final name in byFamily.keys.toList()..sort()) {
      final slug = kFxFamilySlugs[name];
      // A family with no artwork slug is one this build does not know how to
      // draw. Skipped rather than shown blank: the library's whole shape is
      // its artwork.
      if (slug == null) continue;
      final presets = <FxPreset>[];
      for (final dest in byFamily[name]!) {
        final key = assetKey('assets/$dest');
        // A file the import manifest names but this source does not hold is
        // skipped, so a partial source loads the presets it DOES have rather
        // than failing whole.
        if (!present.contains(key)) continue;
        final preset = FxPreset.tryParse(name, await source.loadString(key));
        if (preset != null) presets.add(preset);
      }
      presets.sort((a, b) => a.name.compareTo(b.name));
      families.add(FxFamily(name: name, slug: slug, presets: presets));
    }
    return FxCatalogue(families: families);
  }
}
