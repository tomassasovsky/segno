import 'dart:math' as math;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/theme/companion_slider_look.dart';
import 'package:companion_ui/src/widgets/loop_sound.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Gives what a slider is made of its [SliderMotion]. The ticker of it runs
/// only while something moves, and nothing is built again by it.
class SliderLife extends StatefulWidget {
  /// Creates a [SliderLife].
  const new({
    required this.value,
    required this.held,
    required this.builder,
    this.loop,
    this.isLevel = false,
    super.key,
  });

  /// Where the slider is, 0 to 1.
  final double value;

  /// Whether a finger is on it.
  final bool held;

  /// What it moves with, or null when it has no loop.
  final LoopSound? loop;

  /// Whether it is the level of [loop], which is then heard as loud as the
  /// slider says, and runs through it. Another slider has only its light.
  final bool isLevel;

  /// Draws the slider.
  final Widget Function(BuildContext context, SliderMotion motion) builder;

  @override
  State<SliderLife> createState() => _SliderLifeState();
}

class _SliderLifeState extends State<SliderLife>
    with SingleTickerProviderStateMixin {
  late final SliderMotion _motion = SliderMotion(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(SliderLife oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  void _update() => _motion.update(
    look: context.sliderLook,
    value: widget.value,
    isHeld: widget.held,
    loop: widget.loop,
    isLevel: widget.isLevel,
    isStill: context.isStill,
  );

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _motion);
}

/// How a slider stands in this frame. It tells its listeners when that
/// changes, and only then.
class SliderMotion extends ChangeNotifier {
  /// Creates a [SliderMotion].
  new({required TickerProvider vsync}) {
    _ticker = vsync.createTicker(_tick);
  }

  /// A late frame moves the springs no further than this, in seconds.
  static const double _longest = .032;

  /// Light that nobody sees any more.
  static const double _dark = .003;

  /// The app draws a loop this much larger than it is.
  static const double _gain = 1.15;

  /// The share of the light on a slider that has no level.
  static const double _levelOfOthers = .7;

  late final Ticker _ticker;
  Duration _last = Duration.zero;
  late CompanionSliderLook _look;
  final _Spring _edge = _Spring();
  final _Spring _pressing = _Spring();
  final ValueNotifier<double> _press = ValueNotifier(0);
  LoopSound? _loop;
  double _target = double.nan;
  bool _isHeld = false;
  bool _isLevel = false;
  bool _isMoving = false;

  /// Where the edge is, 0 to 1.
  double get value => _edge.at;

  /// How far a finger has pressed it, from 0 to 1 and a little over it.
  ValueListenable<double> get press => _press;

  /// How loud the loop is heard, 0 to 1.
  double get light => _light;
  double _light = 0;

  /// How strong the light is with that of the finger, 0 to 1.
  double get glow =>
      clampDouble(_light + _look.touchLight * _press.value, 0, 1);

  /// Where in the loop the music is, or was heard last, 0 to 1.
  double get position => _position;
  double _position = 0;

  /// How long each bar of the loop is, 0 to 1. Empty without a loop, and on a
  /// slider that is not its level.
  Float64List get bars => _bars;
  Float64List _bars = Float64List(0);

  /// Whether the loop starts again after its end.
  bool get repeats => _loop?.repeats ?? true;

  /// Says how the slider stands now. With [isStill] nothing moves.
  void update({
    required CompanionSliderLook look,
    required double value,
    required bool isHeld,
    required LoopSound? loop,
    required bool isLevel,
    required bool isStill,
  }) {
    final isNew = _target.isNaN;
    var changed = isNew;
    _look = look;
    if (isHeld != _isHeld || isStill && _pressing.isMoving) {
      changed = true;
      final to = isHeld ? 1.0 : 0.0;
      if (isStill) {
        _pressing.jump(to);
      } else {
        _pressing.go(to, isHeld ? look.press : look.release);
      }
      _press.value = clampDouble(_pressing.at, 0, 1.2);
    }
    if (value != _target || isStill && _edge.isMoving) {
      changed = true;
      // Under a finger it is where the finger is.
      if (isNew || isStill || isHeld) {
        _edge.jump(value);
      } else {
        _edge.go(value, look.settle);
      }
    }
    if (!identical(loop?.peaks, _loop?.peaks) || isLevel != _isLevel) {
      changed = true;
      // A picture that takes the place of another one does not move it.
      if (!isStill || _bars.isEmpty) _position = loop?.position() ?? 0;
      _bars = _barsOf(isLevel ? loop?.peaks : null, look.bars);
    }
    if (isStill && _light > 0) {
      changed = true;
      _light = 0;
    }
    _target = value;
    _isHeld = isHeld;
    _loop = loop;
    _isLevel = isLevel;
    _isMoving = !isStill && (loop?.isPlaying ?? false);
    if (_moves && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!_moves && _ticker.isActive) {
      _ticker.stop();
    }
    if (changed) notifyListeners();
  }

  bool get _moves =>
      _isMoving || _light > 0 || _edge.isMoving || _pressing.isMoving;

  void _tick(Duration elapsed) {
    final dt = math.min(_longest, (elapsed - _last).inMicroseconds / 1e6);
    _last = elapsed;
    _edge.step(dt);
    _pressing.step(dt);
    _press.value = clampDouble(_pressing.at, 0, 1.2);
    var heard = 0.0;
    if (_isMoving) {
      // From the loop itself in every frame, so a late one moves nothing.
      _position = _loop!.position();
      heard = _heard;
    }
    final pace = heard > _light ? _look.lightRise : _look.lightFall;
    _light += (heard - _light) * (1 - math.exp(-dt * pace));
    if (!_isMoving && _light < _dark) _light = 0;
    notifyListeners();
    if (!_moves) _ticker.stop();
  }

  /// How loud the loop is where the music is, with the level of the slider.
  double get _heard {
    final peaks = _loop!.peaks;
    if (peaks.isEmpty) return 0;
    final at = _position * peaks.length;
    final from = at.floor() % peaks.length;
    final to = repeats
        ? (from + 1) % peaks.length
        : math.min(from + 1, peaks.length - 1);
    final peak = peaks[from] + (peaks[to] - peaks[from]) * (at - at.floor());
    // What is half as loud looks more than half as loud.
    return math.sqrt(peak / 255) *
        (.35 + .65 * (_isLevel ? value : _levelOfOthers));
  }

  static Float64List _barsOf(Uint8List? peaks, int count) {
    if (peaks == null || peaks.isEmpty) return Float64List(0);
    final bars = Float64List(count);
    for (var bar = 0; bar < count; bar++) {
      final from = bar * peaks.length ~/ count;
      final to = math.max(from + 1, (bar + 1) * peaks.length ~/ count);
      var loudest = 0;
      for (var at = from; at < to; at++) {
        loudest = math.max(loudest, peaks[at]);
      }
      bars[bar] = math.min(1, loudest / 255 * _gain);
    }
    return bars;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _press.dispose();
    super.dispose();
  }
}

/// Something that goes to its place on a spring.
class _Spring {
  double at = 0;
  double _speed = 0;
  double _time = 0;
  SpringSimulation? _way;

  bool get isMoving => _way != null;

  void jump(double to) {
    at = to;
    _speed = 0;
    _way = null;
  }

  void go(double to, SpringDescription spring) {
    _way = SpringSimulation(spring, at, to, _speed, snapToEnd: true);
    _time = 0;
  }

  void step(double dt) {
    final way = _way;
    if (way == null) return;
    _time += dt;
    at = way.x(_time);
    _speed = way.dx(_time);
    if (!way.isDone(_time)) return;
    _speed = 0;
    _way = null;
  }
}
