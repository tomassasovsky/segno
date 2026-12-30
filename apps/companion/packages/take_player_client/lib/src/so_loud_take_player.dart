import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:take_player_client/src/heard_clock.dart';
import 'package:take_player_client/src/scheduled_voice.dart';
import 'package:take_player_client/src/take_player.dart';
import 'package:take_player_client/src/voice_plan.dart';
import 'package:take_player_client/src/wav_header.dart';

/// The [TakePlayer] of Android and iOS, over flutter_soloud.
class SoLoudTakePlayer implements TakePlayer {
  /// Creates a [SoLoudTakePlayer]. A test gives its own [engine] and [watch].
  new({SoLoud? engine, Stopwatch? watch})
    : _given = engine,
      _watch = watch ?? Stopwatch();

  /// How many voices the engine plays at once, of 16 on its own. It drops the
  /// quietest above that.
  static const _voiceCount = 64;

  /// The frames the engine mixes at a time. It moves its clock once for each
  /// block, and draws a line of a level from the end of one to the next.
  static const _blockFrames = 512;

  /// What a file needs to be read ahead before its voice is heard.
  static const _lead = Duration(milliseconds: 150);

  /// The least of it for a voice that was planned too late, such as one that
  /// was planned from what is heard on a slow Bluetooth speaker.
  static const _shortLead = Duration(milliseconds: 50);

  /// How long a sound takes to end that is cut anywhere, so that it does not
  /// click.
  static const _fade = Duration(milliseconds: 20);

  /// The longest last line to silence that the engine ends a voice with.
  static const _shortEnd = Duration(milliseconds: 50);

  /// How much earlier a voice that comes from silence starts, unheard: its
  /// level is then on its way at its first sample, wherever that is in a block.
  static const _silentStart = Duration(milliseconds: 20);

  /// How often it looks what is heard, about once a frame of the screen.
  static const _every = Duration(milliseconds: 16);

  /// What the engine does by itself: its device stops this long after the last
  /// voice.
  static const _idle = Duration(milliseconds: 500);

  final SoLoud? _given;

  /// Runs while this player's clock does.
  final Stopwatch _watch;
  Timer? _ticks;
  late final SoLoud _engine = _given ?? SoLoud.instance;

  final StreamController<Duration> _position = StreamController.broadcast();
  final Map<String, ({PlayerSource source, AudioSource sound, FileStat stat})>
  _open = {};
  final List<ScheduledVoice> _voices = [];

  Future<void> _loads = Future.value();
  int? _sampleRate;
  void Function()? _onLost;

  // Where this player's clock is zero on the engine's, or null while it stands.
  Duration? _zero;
  late HeardClock _clock;
  Duration _heard = Duration.zero;
  Duration _latency = Duration.zero;

  @override
  Stream<Duration> get position => _position.stream;

  // One at a time: a file of another rate starts the engine again.
  @override
  Future<PlayerSource> load(String path) {
    final loaded = _loads.then((_) => _load(path));
    _loads = loaded.then((_) {}, onError: (_) {});
    return loaded;
  }

  Future<PlayerSource> _load(String path) async {
    final open = _open[path];
    try {
      final stat = File(path).statSync();
      if (open != null &&
          open.stat.size == stat.size &&
          open.stat.modified == stat.modified) {
        return open.source;
      }
      final header = await readWavHeader(path);
      if (header == null) throw TakePlayerException(path);
      // Another file is there now. The engine opens a path only once.
      if (open != null) await close(open.source);
      if (header.sampleRate != _sampleRate) await _start(header.sampleRate);
      final sound = await _engine.loadFile(path, mode: LoadMode.disk);
      final source = PlayerSource(
        path: path,
        length: Duration(
          microseconds:
              (header.frames * Duration.microsecondsPerSecond / _sampleRate!)
                  .round(),
        ),
      );
      _open[path] = (source: source, sound: sound, stat: stat);
      return source;
    } on Exception {
      throw TakePlayerException(path);
    }
  }

  Future<void> _start(int sampleRate) async {
    await stopAll();
    _open.clear();
    _sampleRate = null;
    // It closes what the engine had before.
    await _engine.init(sampleRate: sampleRate, bufferSize: _blockFrames);
    _engine.setMaxActiveVoiceCount(_voiceCount);
    _sampleRate = sampleRate;
  }

  @override
  void schedule(PlayerSource source, VoicePlan plan) {
    final sound = _open[source.path]?.sound;
    if (sound == null) return;
    final now = _engine.getEngineTime();
    final at = (_zero ?? _run(now)) + plan.at;

    // Late, it starts further in: it stays with the voices that are not.
    final soonest = now + _shortLead;
    final skipped = at < soonest ? soonest - at : Duration.zero;
    if (skipped >= plan.length) return;
    final gain = gainAt(plan, skipped);
    final early = gain == 0
        ? _least(_silentStart, _least(plan.from, at + skipped - soonest))
        : Duration.zero;

    final end = at + plan.length;
    final lines = linesOf(plan, at: at);
    final fadeOut = _fadeOutOf(lines, end: end);
    // Each frame of a file comes out one later than it was planned, so without
    // this the last would be missing where the next voice goes on.
    final frame = Duration(
      microseconds: (Duration.microsecondsPerSecond / _sampleRate!).ceil(),
    );
    final SoundHandle handle;
    try {
      handle = _engine.playScheduled(sound, at + skipped - early, volume: gain);
      // It moves at once, because it has not started.
      unawaited(_engine.seek(handle, plan.from + skipped - early));
    } on SoLoudException {
      // The file is gone, or there is no room for one more voice.
      return;
    }
    final far = math.cos(plan.pan.abs() * math.pi / 2);
    _engine
      // The engine's own pan is quieter in the middle than the console's.
      ..setPanAbsolute(handle, plan.pan > 0 ? far : 1, plan.pan < 0 ? far : 1)
      // At level 0 it would stand still.
      ..setInaudibleBehavior(handle, true, false)
      ..stopScheduled(handle, end + frame, fadeOut: fadeOut);
    _voices.add(
      ScheduledVoice(
        source: source,
        handle: handle,
        at: at,
        end: end,
        lines: fadeOut > Duration.zero ? lines.take(lines.length - 1) : lines,
      )..follow(_engine, now),
    );
  }

  /// The length of a short last line to silence. The engine does it with the
  /// stop, exactly and without being told again.
  Duration _fadeOutOf(List<LevelLine> lines, {required Duration end}) {
    if (lines.isEmpty) return Duration.zero;
    final last = lines.last;
    final length = last.to - last.from;
    return last.gain == 0 && last.to == end && length <= _shortEnd
        ? length
        : Duration.zero;
  }

  Duration _run(Duration now) {
    // Without a voice its device would stop, and its clock with it.
    _engine.setAudioDeviceIdleTimeout(null);
    _clock = HeardClock(now);
    _heard = Duration.zero;
    _watch
      ..reset()
      ..start();
    _ticks = Timer.periodic(_every, (_) => _tick());
    return _zero = now + _lead;
  }

  void _tick() {
    final now = _engine.getEngineTime();
    _voices.removeWhere((voice) => voice.end <= now);
    for (final voice in _voices) {
      voice.follow(_engine, now);
    }
    // Before the device has played for a moment, it does not know.
    final latency =
        _engine.getOutputLatency() + _engine.getHardwareOutputLatency();
    if (latency > _latency) _latency = latency;
    final heard =
        _clock.read(engine: now, watch: _watch.elapsed) - _zero! - _latency;
    if (heard > _heard) _heard = heard;
    _position.add(_heard);
  }

  @override
  void endAt(Duration at) {
    final zero = _zero;
    if (zero == null) return;
    final moment = zero + at;
    final now = _engine.getEngineTime();
    // The fade begins at the moment, so that voices that rise from it on fill
    // it.
    final end = (moment > now ? moment : now) + _fade;
    _voices.removeWhere((voice) {
      if (voice.at < moment) return false;
      _engine.stop(voice.handle).ignore();
      return true;
    });
    for (final voice in _voices) {
      if (voice.end <= end) continue;
      voice.end = end;
      _engine.stopScheduled(voice.handle, end, fadeOut: _fade);
    }
  }

  @override
  Future<void> claim(void Function() onLost) {
    final before = _onLost;
    _onLost = onLost;
    if (before != onLost) before?.call();
    return stopAll();
  }

  @override
  Future<void> stopAll() async {
    if (_zero == null) return;
    _zero = null;
    _ticks?.cancel();
    _watch.stop();
    _latency = Duration.zero;
    _engine.setAudioDeviceIdleTimeout(_idle);
    await _stop((_) => true);
  }

  @override
  Future<void> close(PlayerSource source) async {
    final open = _open.remove(source.path);
    if (open == null) return;
    await _stop((voice) => voice.source == source);
    // Another rate can have closed it since.
    if (_engine.isValidAudioSource(open.sound)) {
      await _engine.disposeSource(open.sound);
    }
  }

  Future<void> _stop(bool Function(ScheduledVoice voice) which) async {
    final ending = _voices.where(which).toList();
    _voices.removeWhere(which);
    await Future.wait([
      for (final voice in ending)
        // One that cannot be stopped has ended.
        _engine
            .stop(voice.handle, fadeOut: _fade)
            .onError<SoLoudException>((_, _) {}),
    ]);
  }
}

Duration _least(Duration one, Duration other) => one < other ? one : other;
