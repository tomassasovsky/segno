import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';

/// Where a pedal is and how it shows.
typedef BoardPose = ({double x, double y, double scale, double opacity});

/// Puts a picture's corner at ([x], [y]), [scale] times its size.
Matrix4 boardTransform(double x, double y, double scale) => Matrix4.identity()
  ..translateByDouble(x, y, 0, 1)
  ..scaleByDouble(scale, scale, 1, 1);

/// One pedal on the board, on its way from where it is to where it belongs.
class BoardMote {
  /// Creates a [BoardMote] standing at [pose].
  new({required this.id, required this.kind, required BoardPose pose})
    : target = pose,
      _x = pose.x,
      _y = pose.y,
      _scale = pose.scale,
      _opacity = pose.opacity;

  /// The pedal.
  final String id;

  /// Its face.
  final FxStompFaceKind kind;

  /// Where it belongs.
  BoardPose target;

  /// Whether it is leaving the board: gone once it has faded.
  bool leaving = false;

  /// Its row in its section.
  int row = 0;

  double _x;
  double _y;
  double _scale;
  double _opacity;

  /// The left of its picture now.
  double get x => _x;

  /// The top of its picture now.
  double get y => _y;

  /// Its size now.
  double get scale => _scale;

  /// How much of it shows now.
  double get opacity => _opacity;

  /// How far it is from where it belongs.
  Offset get astray => Offset(_x - target.x, _y - target.y);

  /// Its picture's place now.
  Rect get rect => Rect.fromLTWH(
    _x,
    _y,
    kind.size.width * _scale,
    kind.size.height * _scale,
  );

  /// The outside of its left socket.
  Offset get jackIn => Offset(
    _x + kind.size.width * _scale * boardEdge(kind),
    _y + boardJackY(kind) * _scale,
  );

  /// The outside of its right socket.
  Offset get jackOut => Offset(
    _x + kind.size.width * _scale * (1 - boardEdge(kind)),
    _y + boardJackY(kind) * _scale,
  );

  /// Puts it at [x], [y] at once.
  void place(double x, double y) {
    target = (x: x, y: y, scale: target.scale, opacity: target.opacity);
    _x = x;
    _y = y;
  }

  bool _step(double share) {
    var moving = false;
    double toward(double now, double to, double near, double share) {
      final left = to - now;
      if (left.abs() <= near) return to;
      moving = true;
      return now + left * share;
    }

    _x = toward(_x, target.x, 0.3, share);
    _y = toward(_y, target.y, 0.3, share);
    _scale = toward(_scale, target.scale, 0.002, share);
    _opacity = toward(
      _opacity,
      target.opacity,
      0.002,
      math.min(1, share * 1.5),
    );
    return moving;
  }
}

/// The slack of one cable: its middle hangs from a spring, so it swings when
/// an end moves.
class _Slack {
  new(this.x, this.y);

  double x;
  double y;
  double vx = 0;
  double vy = 0;
  bool used = true;
}

/// Moves the pedals and the cables of a board, a frame at a time.
///
/// It notifies its listeners on every frame something moved on, and never
/// otherwise, so a still board is not drawn again.
class BoardMotion extends ChangeNotifier {
  /// The pedals, by identity, in no order.
  final Map<String, BoardMote> motes = {};

  final Map<String, _Slack> _slack = {};

  final Map<String, ({double now, double to})> _eased = {};

  /// Sends the value [key] to [to], or puts it there when it is new or
  /// [jump]s.
  void send(String key, double to, {bool jump = false}) {
    final at = _eased[key]?.now;
    _eased[key] = (now: jump || at == null ? to : at, to: to);
  }

  /// Forgets the value [key].
  void drop(String key) => _eased.remove(key);

  /// The value [key] now, or [or] before it is sent anywhere.
  double value(String key, {double or = 0}) => _eased[key]?.now ?? or;

  /// Sends the button that adds to section [index] to where [section] has it.
  /// With no section, it stands still wherever it is.
  void sendAdd(int index, BoardSection? section, {bool jump = false}) {
    if (section == null) {
      drop('add x$index');
      drop('add size$index');
      drop('add y$index');
    } else {
      send('add x$index', section.addX, jump: jump);
      send('add size$index', section.addSize, jump: jump);
      send('add y$index', section.addY, jump: jump);
    }
  }

  /// The side of the button that adds to section [index] now.
  double addSizeAt(int index, BoardSection section) =>
      value('add size$index', or: section.addSize);

  /// Where the left end of the button that adds to section [index] is now.
  Offset addAt(int index, BoardSection section) => Offset(
    value('add x$index', or: section.addX),
    value('add y$index', or: section.addY),
  );

  /// Sends the marks of the empty places of section [index] to where [section]
  /// has them.
  void sendEmpty(int index, BoardSection section, {bool jump = false}) {
    final empty = section.empty;
    send('empty$index', empty == null ? 0 : 100, jump: jump);
    if (empty == null) return;
    final fresh = jump || value('empty$index') < 1;
    send('empty l$index', empty.left, jump: fresh);
    send('empty t$index', empty.top, jump: fresh);
    send('empty r$index', empty.right, jump: fresh);
    send('empty b$index', empty.bottom, jump: fresh);
  }

  /// Where the empty places of section [index] are marked now, and how
  /// clearly, from 0 to 1.
  ({Rect rect, double shown}) emptyAt(int index) => (
    rect: Rect.fromLTRB(
      value('empty l$index'),
      value('empty t$index'),
      value('empty r$index'),
      value('empty b$index'),
    ),
    shown: value('empty$index') / 100,
  );

  /// Whether motion is reduced: everything is at once where it belongs.
  bool reduced = false;

  double _dt = 0;
  bool _swinging = false;
  bool _settling = false;

  /// Puts everything where it is going at once, the cables hanging still.
  void settle(void Function() lay) {
    _settling = true;
    step(0, lay);
    _settling = false;
  }

  /// Moves everything [seconds] on, and answers whether anything still moves.
  ///
  /// The cables are laid by [lay], which reads their slack from [swing].
  bool step(double seconds, void Function() lay) {
    _dt = math.min(0.05, seconds);
    final share = reduced || _settling ? 1.0 : 1 - math.exp(-_dt * 13);
    var moving = false;
    for (final mote in motes.values.toList()) {
      moving = mote._step(share) || moving;
      if (mote.leaving && mote.opacity < 0.02) motes.remove(mote.id);
    }
    for (final MapEntry(:key, :value) in _eased.entries.toList()) {
      final left = value.to - value.now;
      if (left == 0) continue;
      final there = left.abs() <= 0.3 || reduced;
      _eased[key] = (
        now: there ? value.to : value.now + left * share,
        to: value.to,
      );
      if (!there) moving = true;
    }
    _swinging = false;
    for (final slack in _slack.values) {
      slack.used = false;
    }
    lay();
    _slack.removeWhere((_, slack) => !slack.used);
    notifyListeners();
    return moving || _swinging;
  }

  /// How far the middle of the cable [key] hangs from the middle of [a] and
  /// [b], a frame on.
  Offset swing(String key, Offset a, Offset b) {
    final middle = (a + b) / 2;
    if (reduced) return Offset.zero;
    final slack = _slack.putIfAbsent(
      key,
      () => _Slack(middle.dx, middle.dy - (_settling ? 0 : 46)),
    )..used = true;
    final steps = math.max(1, (_dt / 0.008).ceil());
    final h = _dt / steps;
    for (var i = 0; i < steps; i++) {
      slack
        ..vx += ((middle.dx - slack.x) * 230 - slack.vx * 13) * h
        ..vy += ((middle.dy - slack.y) * 230 - slack.vy * 13) * h
        ..x += slack.vx * h
        ..y += slack.vy * h;
    }
    final hang = Offset(
      (slack.x - middle.dx).clamp(-60.0, 60.0),
      (slack.y - middle.dy).clamp(-60.0, 60.0),
    );
    if (hang.dx.abs() +
            hang.dy.abs() +
            (slack.vx.abs() + slack.vy.abs()) * 0.02 >
        0.4) {
      _swinging = true;
    }
    return hang;
  }
}
