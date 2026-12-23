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
/// A `RepaintBoundary` inside [child] would repaint without the picture
/// noticing, so [child] must not have one. What [child] draws outside its own
/// size is cut off.
class StillPicture extends SingleChildRenderObjectWidget {
  /// Creates a [StillPicture].
  const new({required super.child, this.soft = false, super.key});

  /// Whether [child] is all shades and no edges.
  final bool soft;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderStillPicture(soft: soft);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderStillPicture renderObject,
  ) => renderObject.soft = soft;
}

/// Where a picture was taken: the scale and the offset from its own space to
/// the panel's pixels.
typedef _Place = ({double scale, double x, double y});

/// [StillPicture]'s render object.
class RenderStillPicture extends RenderProxyBox {
  /// Creates a [RenderStillPicture].
  new({required this._soft});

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

  @override
  bool get isRepaintBoundary => true;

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
    _drop();
    super.detach();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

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
    _moved = false;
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
    _take(place, bounds);
    context.canvas.drawImageRect(
      _image!,
      Offset.zero & Size(_image!.width.toDouble(), _image!.height.toDouble()),
      _bounds.shift(offset),
      Paint()..filterQuality = FilterQuality.low,
    );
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
    // A few a frame: taking them all at once would hold up the frame.
    var left = 3;
    var moving = false;
    for (final picture in _all) {
      if (picture._settle(mayTake: left > 0)) {
        moving = true;
        if (picture._moved) left--;
      }
    }
    if (moving) SchedulerBinding.instance.scheduleFrame();
  }
}
