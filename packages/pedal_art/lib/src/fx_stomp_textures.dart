import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

/// Called for a tile that did not load, with the asset it was read from.
typedef FxStompTileError = void Function(String asset, Object error);

/// The tiles the textured pedal finishes, and the grain over every pedal,
/// are painted with, decoded once.
///
/// Small tiles with the texture in their alpha channel, white except the
/// grain, which is black as the design's grain is; written by
/// `tool/stomp_textures.py`: Flutter has no counterpart of the design's
/// feTurbulence filters, and the appliance's embedder is not known to run
/// fragment shaders. A pedal draws without its texture until they have
/// loaded, then repaints.
class FxStompTextures {
  new _();

  /// The one set of tiles.
  static final FxStompTextures instance = FxStompTextures._();

  /// The tile the grain over every pedal body is painted with.
  static const String grain = 'grain';

  /// The asset each tile is read from, by name: a textured finish's
  /// (`FxStompFinish.name`), and [grain].
  static const Map<String, String> assets = {
    'hammer': 'packages/pedal_art/assets/tiles/hammer.png',
    'flake': 'packages/pedal_art/assets/tiles/flake.png',
    'brush': 'packages/pedal_art/assets/tiles/brush.png',
    'marble': 'packages/pedal_art/assets/tiles/marble.png',
    grain: 'packages/pedal_art/assets/tiles/grain.png',
  };

  /// How many drawing-space units one pixel of a tile covers, where it is
  /// not 1.
  static const Map<String, double> scales = {'marble': 2};

  /// The decoded tiles, by name: empty until they have loaded.
  final ValueNotifier<Map<String, ui.Image>> images = ValueNotifier(const {});

  Future<void>? _loading;

  /// Decodes the tiles from the app bundle, once: the app starts it at launch,
  /// and a screenshot suite awaits it before drawing. A tile that fails to
  /// load is reported to [onError] and left out, and its finish draws plain.
  Future<void> load({required FxStompTileError onError}) =>
      _loading ??= _load(onError);

  Future<void> _load(FxStompTileError onError) async {
    final loaded = await Future.wait([
      for (final MapEntry(key: name, value: asset) in assets.entries)
        _decode(asset, onError).then((image) => (name, image)),
    ]);
    final tiles = {for (final (name, image) in loaded) name: ?image};
    // Nothing loaded is no change: the pedals keep their recordings.
    if (tiles.isNotEmpty) images.value = Map.unmodifiable(tiles);
  }

  /// The tile at [asset], or `null` when it cannot be read: its finish
  /// draws plain for the session, and [onError] hears of it.
  static Future<ui.Image?> _decode(
    String asset,
    FxStompTileError onError,
  ) async {
    try {
      final data = await rootBundle.load(asset);
      return await decodeImageFromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } on Object catch (error) {
      onError(asset, error);
      return null;
    }
  }
}
