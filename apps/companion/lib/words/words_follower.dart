import 'dart:math' as math;

import 'package:companion/words/words_place.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:songs_repository/songs_repository.dart';

/// Moves the words of a song with the shared loop.
///
/// The console says where in the loop it is, and never which bar of the song
/// that is. So the bars are counted here, from one anchor to the next: a new
/// anchor may move the count by less than a bar, and never starts it over.
/// Every time is on the clock of the anchors, in µs.
class WordsFollower {
  /// The words of [_parts], which has at least one, at [part].
  new(this._parts, {int part = 0}) : _part = part.clamp(0, _parts.length - 1);

  /// An anchor of a loop that just started is this part of a bar late at most.
  static const double _late = .1;

  /// A tap this short after a bar line, in bars, is meant for that line.
  static const double _tapLate = .05;

  /// A jump this short before a bar line, in bars, comes too late for it.
  static const double _jumpEarly = .03;

  /// The length of a loop and its bars come in two messages. A bar that is
  /// this much longer or shorter all at once is one without the other.
  static const double _doubtful = 1.4;

  /// How long the other message is waited for, in µs.
  static const int _patience = 500000;

  List<SongPart> _parts;
  int _part;
  bool _isOn = false;
  bool _isStaying = false;
  ({String boot, int revision})? _epoch;

  /// Bars that have passed, at one moment. Null while the loops stand still
  /// or have no bars. Whole numbers of it are bar lines.
  ({int at, double bars, double barMicros})? _count;
  int? _doubtSince;

  /// The bar line where the part began, or will.
  int _began = 0;
  ({int to, int at})? _jump;

  bool get isOn => _isOn;

  /// Whether there are bars to go with now.
  bool get isCounting => _count != null;

  int get part => _part;

  /// The player wrote something else in the song.
  void rewrite(List<SongPart> parts) {
    _parts = parts;
    _part = math.min(_part, parts.length - 1);
    if (_jump case (:final to, at: _) when to >= parts.length) _jump = null;
  }

  /// Takes in where the shared [loop] of [bars] bars is. With 0 bars nothing
  /// can be followed. The words end when the loops become those of another
  /// [epoch]: they have nothing to do with the song any more.
  void follow(
    LoopAnchor? loop, {
    required int bars,
    required ({String boot, int revision})? epoch,
    required int now,
  }) {
    if (epoch != null) {
      if (_epoch != null && epoch != _epoch) {
        stop();
        _count = null;
      }
      _epoch = epoch;
    }
    // The news of a stop can be old, and the words went no further than that.
    _advance(loop != null && !loop.running ? math.min(now, loop.at) : now);
    if (loop == null || !loop.running || loop.lapMicros <= 0 || bars <= 0) {
      return _hold();
    }
    final barMicros = loop.lapMicros / bars;
    final passed = loop.position * bars;
    final count = _count;
    if (count == null) {
      _count = (at: loop.at, bars: passed, barMicros: barMicros);
      // The part that waited starts with the loops, or at the next bar line
      // when they have run for a while.
      _began = now - loop.at < barMicros
          ? (passed - _late).ceil()
          : (_barsAt(now) - _late).ceil();
      return;
    }
    final change = barMicros / count.barMicros;
    if (change > _doubtful || change < 1 / _doubtful) {
      if (now - (_doubtSince ??= now) < _patience) return;
    }
    _doubtSince = null;
    // Of all the places in the song with this bar line, the one that was
    // expected.
    final expected = _barsAt(loop.at);
    _count = (
      at: loop.at,
      bars: passed + (expected - passed).round(),
      barMicros: barMicros,
    );
  }

  /// Begins with [part] at the next bar line, or when the loops start.
  void start(int part, {required int now}) {
    _isOn = true;
    _isStaying = false;
    _jump = null;
    _part = part;
    if (isCounting) _began = (_barsAt(now) - _tapLate).ceil();
  }

  /// Goes to [part] at the next bar line, or at once when nothing moves.
  void goTo(int part, {required int now}) {
    _advance(now);
    _isStaying = false;
    if (_isOn && isCounting) {
      _jump = (to: part, at: (_barsAt(now) + _jumpEarly).ceil());
    } else {
      _part = part;
    }
  }

  /// Repeats the part that is sung, or goes on after it.
  void stay({required bool on, required int now}) {
    _advance(now);
    _isStaying = on;
  }

  /// The words do not go with the loops any more. They stay where they are.
  void letGo() {
    _isOn = false;
    _isStaying = false;
    _jump = null;
  }

  /// Ends the words, and goes back to the beginning.
  void stop() {
    letGo();
    _part = 0;
  }

  /// Where the words are at [now].
  WordsPlace placeAt(int now) {
    _advance(now);
    final part = _parts[_part];
    final count = _count;
    if (!_isOn || count == null) {
      return WordsPlace(
        part: _part,
        isOn: _isOn,
        isStaying: _isStaying,
        barsLeft: part.bars,
      );
    }
    // Before its first bar line the part waits at its start.
    final at = math.max(_barsAt(now), _began);
    final lines = part.lines.length;
    final line = ((at - _began) / part.bars * lines).floor();
    final end = _jump?.at ?? _began + part.bars;
    return WordsPlace(
      part: _part,
      line: line.clamp(0, math.max(0, lines - 1)),
      isOn: true,
      isStaying: _isStaying,
      goingTo: _jump?.to,
      barsLeft: math.max(1, (end - at - .001).ceil()),
      span: (from: _timeOf(_began), to: _timeOf(_began + part.bars)),
    );
  }

  /// When [placeAt] says something else next, if nobody does anything. Null
  /// when it does not.
  int? changesAfter(int now) {
    if (!_isOn || !isCounting) return null;
    final at = _barsAt(now);
    final part = _parts[_part];
    final lines = part.lines.length;
    final next = [
      at.floor() + 1,
      for (var line = 1; line < lines; line++)
        _began + part.bars * line / lines,
    ].where((bar) => bar > at).reduce(math.min);
    return _timeOf(next) + 1;
  }

  double _barsAt(int time) {
    final count = _count!;
    return count.bars + (time - count.at) / count.barMicros;
  }

  int _timeOf(num bar) {
    final count = _count!;
    return count.at + ((bar - count.bars) * count.barMicros).ceil();
  }

  /// Goes over all the bar lines until [now].
  void _advance(int now) {
    if (_count == null) return;
    final at = _barsAt(now);
    while (_isOn) {
      if (_jump case final jump?) {
        if (at < jump.at) return;
        _part = jump.to;
        _began = jump.at;
        _jump = null;
        continue;
      }
      final end = _began + _parts[_part].bars;
      if (at < end) return;
      if (!_isStaying) {
        if (_part == _parts.length - 1) return stop();
        _part++;
      }
      _began = end;
    }
  }

  /// The loops stand still. The part waits, and starts over with them.
  void _hold() {
    _count = null;
    _doubtSince = null;
    if (_jump case (:final to, at: _)) _part = to;
    _jump = null;
  }
}
