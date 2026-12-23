import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Draws [child] once into a picture and shows the picture from then on, until
/// [child] itself repaints (SEG-251).
///
/// Impeller keeps no raster cache: whatever a frame shows is drawn from its
/// shapes again on every frame, a `RepaintBoundary` included. Detailed artwork
/// beside anything that moves then costs its full price sixty times a second,
/// which the console's Raspberry Pi 5 cannot pay.
///
/// The picture is taken for the exact place on the panel [child] is at, so its
/// pixels fall on the panel's own, and at twice the size, because a picture
/// taken on the console has no antialiasing of its own. A [soft] one, with no
/// edges in it to smooth, is taken at the panel's size. While [child] is moved
/// or scaled the picture moves with it; once it rests it is taken again.
///
/// With a [look], the picture outlives this: it is kept when this leaves the
/// screen, and the next [StillPicture] of the same look and size starts from
/// it. A page of artwork that opens again then draws none of it.
///
/// A `RepaintBoundary` inside [child] would repaint without the picture
/// noticing, so [child] must not have one. What [child] draws outside its own
/// size is cut off.
class StillPicture extends SingleChildRenderObjectWidget {
  /// Creates a [StillPicture].
  const new({required super.child, this.look, this.soft = false, super.key});

  /// Everything that decides how [child] looks, compared by value, or null to
  /// keep no picture past this one's time on screen.
  final Object? look;

  /// Whether [child] is all shades and no edges.
  final bool soft;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderStillPicture(
    look: look,
    soft: soft,
    waits: context.getInheritedWidgetOfExactType<StillPicturesInTurn>() != null,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderStillPicture renderObject,
  ) => renderObject
    ..look = look
    ..soft = soft;

  /// Drops every kept picture: something their looks do not name, such as a
  /// typeface, has changed.
  static void forget() => _Kept.instance.clear();
}

/// Has every [StillPicture] in [child] drawn nothing until its picture is
/// taken, one a frame: for artwork laid out unseen, ahead of its page.
class StillPicturesInTurn extends InheritedWidget {
  /// Creates a [StillPicturesInTurn].
  const new({required super.child, super.key});

  @override
  bool updateShouldNotify(StillPicturesInTurn oldWidget) => false;
}

/// Where a picture was taken: the scale and the offset from its own space to
/// the panel's pixels.
typedef _Place = ({double scale, double x, double y});

/// [StillPicture]'s render object.
class RenderStillPicture extends RenderProxyBox {
  /// Creates a [RenderStillPicture].
  new({required this._look, required this._soft, this._waits = false});

  /// Whether it draws nothing until its turn to be taken.
  final bool _waits;

  Object? _look;

  /// What the child looks like, or null to keep no picture of it.
  Object? get look => _look;
  set look(Object? value) {
    if (value == _look) return;
    _look = value;
    markNeedsPaint();
  }

  bool _soft;

  /// Whether the child is all shades and no edges.
  bool get soft => _soft;
  set soft(bool value) {
    if (value == _soft) return;
    _soft = value;
    markNeedsPaint();
  }

  /// How many picture pixels a panel pixel is averaged from, each way.
  double get _oversampling => _soft ? 1 : 2;

  /// The widest picture taken, in pixels: what every GPU the app runs on
  /// takes as a texture.
  static const double _widest = 4096;

  ui.Image? _image;
  Rect _bounds = Rect.zero;

  /// Where the picture was taken, or null while [child] is drawn directly.
  _Place? _taken;

  /// Where it was on the frame before.
  _Place? _last;

  /// Whether [child] is drawn directly for now, because of how it is placed.
  bool _direct = false;

  /// Whether the picture is about to be taken again for a new place.
  bool _moved = false;

  /// Whether the child has changed since it was last painted.
  bool _stale = true;

  @override
  bool get isRepaintBoundary => true;

  @override
  void markNeedsPaint() {
    _stale = true;
    super.markNeedsPaint();
  }

  /// How many pictures this has taken.
  @visibleForTesting
  int taken = 0;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    markNeedsPaint();
    _StillPictures.instance.add(this);
  }

  @override
  void detach() {
    _StillPictures.instance.remove(this);
    _keep();
    _drop();
    super.detach();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  /// Leaves the picture for the next one of the same look, if it shows the
  /// child as it is now.
  void _keep() {
    final (key, image, place) = (_key, _image, _taken);
    if (key == null || image == null || place == null || _stale) return;
    _Kept.instance.put(key, (image: image.clone(), bounds: _bounds, at: place));
  }

  _KeptKey? get _key => switch (_look) {
    null => null,
    final look => (look: look, size: size, soft: _soft),
  };

  void _drop() {
    _image?.dispose();
    _image = null;
    _taken = null;
    _last = null;
  }

  /// Where this is on the panel, or null when it is turned, skewed or
  /// stretched, or too small to see.
  _Place? get _place {
    final m = getTransformTo(null).storage;
    const flat = 1e-6;
    final upright =
        m[1].abs() < flat &&
        m[4].abs() < flat &&
        m[3] == 0 &&
        m[7] == 0 &&
        m[15] == 1 &&
        m[0] > 0.01 &&
        (m[0] - m[5]).abs() < 1e-4 * m[0];
    return upright ? (scale: m[0], x: m[12], y: m[13]) : null;
  }

  /// Takes the picture again if this has come to rest somewhere it was not
  /// taken for. Returns whether it is still moving.
  bool _settle({required bool mayTake}) {
    final taken = _taken;
    if (_moved || !_direct && taken == null) return false;
    final now = _place;
    final before = _last;
    _last = now;
    if (now == null || now == taken) return false;
    final rests = now == before;
    if (rests || taken != null && now.scale > taken.scale * 2) {
      if (!mayTake) return true;
      _moved = true;
      markNeedsPaint();
    }
    return true;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    final place = _place;
    final resting = _moved;
    _moved = false;
    _stale = false;
    _direct = place == null;
    if (place == null) {
      _drop();
      super.paint(context, offset);
      return;
    }
    // The panel pixels it touches, in its own space.
    final left = place.x.floorToDouble();
    final top = place.y.floorToDouble();
    final wide = (place.x + size.width * place.scale).ceilToDouble() - left;
    final high = (place.y + size.height * place.scale).ceilToDouble() - top;
    if (math.max(wide, high) * _oversampling > _widest) {
      _drop();
      super.paint(context, offset);
      return;
    }
    final bounds = Rect.fromLTWH(
      (left - place.x) / place.scale,
      (top - place.y) / place.scale,
      wide / place.scale,
      high / place.scale,
    );
    if (!_reuse(place, resting: resting)) {
      if (_waits && !resting) {
        // Watched as if it were drawn directly, and taken once at rest.
        _drop();
        _direct = true;
        return;
      }
      _take(place, bounds);
    }
    context.canvas.drawImageRect(
      _image!,
      Offset.zero & Size(_image!.width.toDouble(), _image!.height.toDouble()),
      _bounds.shift(offset),
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  /// Shows a kept picture of the same look. One taken for another place will
  /// do until this is at rest ([resting]). Returns whether there was one.
  bool _reuse(_Place place, {required bool resting}) {
    final key = _key;
    if (key == null) return false;
    final kept = _Kept.instance.find(key, place, exact: resting);
    if (kept == null) return false;
    _image?.dispose();
    _image = kept.image.clone();
    _bounds = kept.bounds;
    _taken = kept.at;
    // Not at rest until a later frame finds it here again: on this one it may
    // be at the start of its page's way in.
    _last = null;
    return true;
  }

  void _take(_Place place, Rect bounds) {
    final layer = OffsetLayer();
    final recording = PaintingContext(layer, bounds);
    super.paint(recording, Offset.zero);
    // The framework's own SnapshotWidget ends its recording the same way.
    // ignore: invalid_use_of_protected_member
    recording.stopRecordingIfNeeded();
    // A hair under, so rounding never adds a row of pixels.
    final image = layer.toImageSync(
      Rect.fromLTWH(
        bounds.left,
        bounds.top,
        bounds.width - 1e-3 / place.scale,
        bounds.height - 1e-3 / place.scale,
      ),
      pixelRatio: place.scale * _oversampling,
    );
    layer.dispose();
    _image?.dispose();
    _image = image;
    _bounds = bounds;
    _taken = place;
    _last = place;
    taken++;
  }
}

/// Every [RenderStillPicture] on screen, looked at after each frame for the
/// ones that have moved and come to rest.
final class _StillPictures {
  new _() {
    SchedulerBinding.instance.addPersistentFrameCallback((_) => _look());
  }

  static final _StillPictures instance = _StillPictures._();

  final Set<RenderStillPicture> _all = {};

  void add(RenderStillPicture picture) => _all.add(picture);

  void remove(RenderStillPicture picture) => _all.remove(picture);

  void _look() {
    // One a frame: a large one can take most of a frame's time.
    var mayTake = true;
    var moving = false;
    for (final picture in _all) {
      if (picture._settle(mayTake: mayTake)) {
        moving = true;
        if (picture._moved) mayTake = false;
      }
    }
    if (moving) SchedulerBinding.instance.scheduleFrame();
  }
}

/// What a kept picture is of.
typedef _KeptKey = ({Object look, Size size, bool soft});

/// A kept picture, and where it was taken.
typedef _KeptPicture = ({ui.Image image, Rect bounds, _Place at});

/// The pictures of artwork that has left the screen, the latest last.
final class _Kept {
  new _();

  static final _Kept instance = _Kept._();

  /// The most kept, in pixels: 64 MB of them.
  static const int _most = 16 << 20;

  /// The most kept of one look and size, each taken somewhere else.
  static const int _places = 8;

  final Map<_KeptKey, List<_KeptPicture>> _pictures = {};
  int _pixels = 0;

  static int _sizeOf(_KeptPicture kept) => kept.image.width * kept.image.height;

  void put(_KeptKey key, _KeptPicture kept) {
    // Out and in again, so the key is the latest.
    final places = _pictures.remove(key) ?? [];
    _pictures[key] = places;
    places
        .where((each) => each.at == kept.at)
        .toList()
        .forEach((each) => _remove(places, each));
    if (places.length == _places) _remove(places, places.first);
    places.add(kept);
    _pixels += _sizeOf(kept);
    while (_pixels > _most) {
      final oldest = _pictures.keys.first;
      final from = _pictures[oldest]!;
      _remove(from, from.first);
      if (from.isEmpty) _pictures.remove(oldest);
    }
  }

  /// The picture of [key] taken at [place], or without [exact] the latest
  /// taken anywhere, unless it is so small there that its pixels would show.
  _KeptPicture? find(_KeptKey key, _Place place, {required bool exact}) {
    final places = _pictures[key] ?? const [];
    for (final kept in places) {
      if (kept.at == place) return kept;
    }
    if (exact) return null;
    return places.reversed
        .where((kept) => place.scale <= kept.at.scale * 2)
        .firstOrNull;
  }

  void clear() {
    for (final kept in _pictures.values.expand((places) => places)) {
      kept.image.dispose();
    }
    _pictures.clear();
    _pixels = 0;
  }

  void _remove(List<_KeptPicture> places, _KeptPicture kept) {
    places.remove(kept);
    _pixels -= _sizeOf(kept);
    kept.image.dispose();
  }
}
