import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/backing.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';

/// Runs [work] off the calling isolate; the default is [Isolate.run].
typedef DecodeRunner = Future<R> Function<R>(R Function() work);

/// The [AudioDecoder] backed by the native engine library
/// (`le_backing_decode_watched`, `le_backing_probe_file`,
/// `le_backing_measure_file`, `le_backing_buffer_adapt`).
///
/// Each call works in a background isolate, so the calling isolate never
/// decodes. The decoded samples are a
/// native heap buffer; its address crosses back to the caller, who owns it
/// (see [DecodedAudio]).
class NativeAudioDecoder implements AudioDecoder {
  /// Creates a [NativeAudioDecoder]. [runner] is where the work runs (a test
  /// seam: it defaults to [Isolate.run]).
  new({DecodeRunner? runner, this._poll = const Duration(milliseconds: 50)})
    : _runner = runner ?? _isolateRun;

  final DecodeRunner _runner;

  /// How often a load that is watched says how far it is.
  final Duration _poll;

  static Future<R> _isolateRun<R>(R Function() work) => Isolate.run(work);

  @override
  Future<DecodedAudio> decode(
    String path, {
    required int sampleRate,
    int startFrame = 0,
    int maxFrames = 0,
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) async {
    final r = await _watched(
      (job) => _decodeHere(path, sampleRate, startFrame, maxFrames, job),
      cancelled: cancelled,
      onProgress: onProgress,
    );
    final result = EngineResult.fromCode(r.code);
    if (result == EngineResult.notReady) throw const AudioLoadCancelled();
    if (!result.isOk) throw EngineException(result, 'decode $path');
    return DecodedAudio(
      frames: r.frames,
      sampleRate: sampleRate,
      info: AudioFileInfo(
        sourceRate: r.sourceRate,
        sourceChannels: r.sourceChannels,
        sourceFrames: r.sourceFrames,
        truncated: r.truncated,
      ),
      payload: NativeDecodedAudioPayload(
        Pointer<le_backing_buffer>.fromAddress(r.address),
      ),
    );
  }

  @override
  Future<DecodedAudio> adapt(
    DecodedAudio audio, {
    required int frames,
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) async {
    final source = audio.payload;
    if (!audio.isOwned || source is! NativeDecodedAudioPayload) {
      throw const EngineException(EngineResult.invalid, 'adapt');
    }
    final address = source.buffer.address;
    final r = await _watched(
      (job) => _adaptHere(address, frames, job),
      cancelled: cancelled,
      onProgress: onProgress,
    );
    final result = EngineResult.fromCode(r.code);
    if (result == EngineResult.notReady) throw const AudioLoadCancelled();
    if (!result.isOk) throw EngineException(result, 'adapt');
    return DecodedAudio(
      frames: frames,
      sampleRate: audio.sampleRate,
      info: audio.info,
      payload: NativeDecodedAudioPayload(
        Pointer<le_backing_buffer>.fromAddress(r.address),
      ),
    );
  }

  /// Runs [work] with the address of a native job (0 when nothing watches it)
  /// and looks at that job until the work ends.
  Future<R> _watched<R>(
    R Function(int job) work, {
    required bool Function()? cancelled,
    required void Function(double fraction)? onProgress,
  }) async {
    if (cancelled == null && onProgress == null) {
      return await _runner(_bound(work, 0));
    }
    final job = le_load_job_create();
    if (cancelled?.call() ?? false) le_load_job_cancel(job);
    final timer = Timer.periodic(_poll, (_) {
      if (cancelled?.call() ?? false) le_load_job_cancel(job);
      onProgress?.call(le_load_job_fraction(job));
    });
    try {
      return await _runner(_bound(work, job.address));
    } finally {
      timer.cancel();
      le_load_job_free(job);
    }
  }

  /// [work] on [job] alone, so that the isolate is sent nothing else.
  static R Function() _bound<R>(R Function(int job) work, int job) =>
      () => work(job);

  @override
  Future<AudioProbe> probe(
    String path, {
    int buckets = 512,
    bool Function()? cancelled,
  }) async {
    final r = await _watched(
      (job) => _probeHere(path, buckets, job),
      cancelled: cancelled,
      onProgress: null,
    );
    final result = EngineResult.fromCode(r.code);
    if (result == EngineResult.notReady) throw const AudioLoadCancelled();
    if (!result.isOk) throw EngineException(result, 'probe $path');
    return AudioProbe(
      info: AudioFileInfo(
        sourceRate: r.sourceRate,
        sourceChannels: r.sourceChannels,
        sourceFrames: r.sourceFrames,
      ),
      peaks: r.peaks,
    );
  }

  @override
  Future<AudioFileInfo> measure(
    String path, {
    bool Function()? cancelled,
  }) async {
    final r = await _watched(
      (job) => _measureHere(path, job),
      cancelled: cancelled,
      onProgress: null,
    );
    final result = EngineResult.fromCode(r.code);
    if (result == EngineResult.notReady) throw const AudioLoadCancelled();
    if (!result.isOk) throw EngineException(result, 'measure $path');
    return AudioFileInfo(
      sourceRate: r.sourceRate,
      sourceChannels: r.sourceChannels,
      sourceFrames: r.sourceFrames,
    );
  }
}

typedef _Decoded = ({
  int code,
  int address,
  int frames,
  int sourceRate,
  int sourceChannels,
  int sourceFrames,
  bool truncated,
});

typedef _Probed = ({
  int code,
  int sourceRate,
  int sourceChannels,
  int sourceFrames,
  Float32List peaks,
});

/// The decode, in whatever isolate calls it (a background one).
_Decoded _decodeHere(String path, int rate, int start, int max, int job) {
  final pathPtr = path.toNativeUtf8();
  final out = calloc<Pointer<le_backing_buffer>>();
  final info = calloc<le_backing_decode_info>();
  try {
    final code = le_backing_decode_watched(
      pathPtr.cast(),
      rate,
      start,
      max,
      Pointer<le_load_job>.fromAddress(job),
      out,
      info,
    );
    return (
      code: code,
      address: out.value.address,
      frames: out.value == nullptr ? 0 : le_backing_buffer_frames(out.value),
      sourceRate: info.ref.source_rate,
      sourceChannels: info.ref.source_channels,
      sourceFrames: info.ref.source_frames,
      truncated: info.ref.truncated != 0,
    );
  } finally {
    calloc
      ..free(info)
      ..free(out);
    malloc.free(pathPtr);
  }
}

/// The stretch of the buffer at [source], in whatever isolate calls it.
({int code, int address}) _adaptHere(int source, int frames, int job) {
  final out = calloc<Pointer<le_backing_buffer>>();
  try {
    final code = le_backing_buffer_adapt(
      Pointer<le_backing_buffer>.fromAddress(source),
      frames,
      Pointer<le_load_job>.fromAddress(job),
      out,
    );
    return (code: code, address: out.value.address);
  } finally {
    calloc.free(out);
  }
}

/// The probe, in whatever isolate calls it.
_Probed _probeHere(String path, int buckets, int job) {
  final pathPtr = path.toNativeUtf8();
  final info = calloc<le_backing_decode_info>();
  final n = buckets < 0 ? 0 : buckets;
  final peaks = calloc<Float>(n == 0 ? 1 : n);
  try {
    final code = le_backing_probe_file(
      pathPtr.cast(),
      info,
      peaks,
      n,
      Pointer<le_load_job>.fromAddress(job),
    );
    return (
      code: code,
      sourceRate: info.ref.source_rate,
      sourceChannels: info.ref.source_channels,
      sourceFrames: info.ref.source_frames,
      peaks: Float32List.fromList(peaks.asTypedList(n)),
    );
  } finally {
    calloc
      ..free(peaks)
      ..free(info);
    malloc.free(pathPtr);
  }
}

/// The measure, in whatever isolate calls it.
({int code, int sourceRate, int sourceChannels, int sourceFrames}) _measureHere(
  String path,
  int job,
) {
  final pathPtr = path.toNativeUtf8();
  final info = calloc<le_backing_decode_info>();
  try {
    final code = le_backing_measure_file(
      pathPtr.cast(),
      info,
      Pointer<le_load_job>.fromAddress(job),
    );
    return (
      code: code,
      sourceRate: info.ref.source_rate,
      sourceChannels: info.ref.source_channels,
      sourceFrames: info.ref.source_frames,
    );
  } finally {
    calloc.free(info);
    malloc.free(pathPtr);
  }
}

/// A native decode's buffer. `NativeAudioEngine` hands [buffer] to the
/// engine; everything else goes through [DecodedAudio].
///
/// A native finalizer frees the buffer if the payload is dropped while still
/// owned (an exception between a decode and its hand-over, an engine already
/// disposed): the explicit protocol stays primary, the finalizer only bounds
/// the damage of a missed path (review of P3, L2). It is detached when the
/// engine takes the buffer and when [free] runs.
@internal
class NativeDecodedAudioPayload implements DecodedAudioPayload, Finalizable {
  /// Wraps [buffer].
  new(this.buffer) {
    if (buffer != nullptr) {
      _finalizer.attach(this, buffer.cast(), detach: this);
      _attached = true;
    }
  }

  /// One finalizer for the process: `le_backing_buffer_free` from the
  /// engine library.
  static final NativeFinalizer _finalizer = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<le_backing_buffer>)>>(
      le_backing_buffer_free,
    ).cast(),
  );

  bool _attached = false;

  /// Whether the finalizer still guards the buffer.
  @visibleForTesting
  bool get finalizerAttached => _attached;

  /// The engine-ready buffer.
  final Pointer<le_backing_buffer> buffer;

  @override
  Float32List copySamples(int frames) => Float32List.fromList(
    le_backing_buffer_pcm(buffer).asTypedList(frames * 2),
  );

  @override
  Float32List peaks(int buckets) {
    if (buckets <= 0) return Float32List(0);
    final out = calloc<Float>(buckets);
    try {
      le_backing_buffer_peaks(buffer, out, buckets);
      return Float32List.fromList(out.asTypedList(buckets));
    } finally {
      calloc.free(out);
    }
  }

  @override
  void free() {
    detach();
    le_backing_buffer_free(buffer);
  }

  @override
  void detach() {
    if (!_attached) return;
    _attached = false;
    _finalizer.detach(this);
  }
}
