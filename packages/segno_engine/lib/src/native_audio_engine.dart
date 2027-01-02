import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/src/audio_device.dart';
import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/audition.dart';
import 'package:segno_engine/src/backing.dart';
import 'package:segno_engine/src/bounce.dart';
import 'package:segno_engine/src/clock_sync.dart';
import 'package:segno_engine/src/engine_config.dart';
import 'package:segno_engine/src/engine_snapshot.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/fx_recipe.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';
import 'package:segno_engine/src/held_image.dart';
import 'package:segno_engine/src/history_entry.dart';
import 'package:segno_engine/src/instruments.dart';
import 'package:segno_engine/src/interface_inputs.dart';
import 'package:segno_engine/src/lane_cache.dart';
import 'package:segno_engine/src/loopback_info.dart';
import 'package:segno_engine/src/mix_settings.dart';
import 'package:segno_engine/src/native_audio_decoder.dart';
import 'package:segno_engine/src/output_fx_snapshot.dart';
import 'package:segno_engine/src/perf_target.dart';
import 'package:segno_engine/src/performance_render_progress.dart';
import 'package:segno_engine/src/plugin_descriptor.dart';
import 'package:segno_engine/src/recorded_rate.dart';
import 'package:segno_engine/src/selected_render.dart';
import 'package:segno_engine/src/synth_catalogue.dart';
import 'package:segno_engine/src/track_effect.dart';
import 'package:segno_engine/src/volume_space.dart';

/// Production [AudioEngine] that drives the native miniaudio engine over FFI.
///
/// Owns a single native engine handle. Exactly one instance should own the
/// audio device at a time (the main isolate); the visualizer window consumes
/// pushed frames rather than sharing this handle.
class NativeAudioEngine implements AudioEngine {
  /// Creates a [NativeAudioEngine], allocating the underlying engine. The
  /// library is the package's code asset (hook/build.dart).
  new() {
    _engine = le_engine_create();
    if (_engine == nullptr) {
      throw const EngineException(
        EngineResult.invalid,
        'failed to allocate native engine',
      );
    }
    _snapshotPtr = calloc<le_snapshot>();
    _telemetryPtr = calloc<le_callback_telemetry>();
    _fxWorkersPtr = calloc<le_fx_workers_telemetry>();
    _trackPtr = calloc<le_track_snapshot>();
    _lanePtr = calloc<le_lane_snapshot>();
    _cachesPtr = calloc<le_lane_cache_info>(LE_MAX_TRACKS * LE_MAX_LANES);
    _vizPtr = calloc<Float>(LE_VIZ_POINTS);
  }

  /// Capacity of the device-enumeration buffer; devices beyond this are not
  /// reported (far more than any realistic host exposes).
  static const int _maxDevices = 64;

  late final Pointer<le_engine> _engine;
  late final Pointer<le_snapshot> _snapshotPtr;
  late final Pointer<le_callback_telemetry> _telemetryPtr;
  late final Pointer<le_fx_workers_telemetry> _fxWorkersPtr;
  late final Pointer<le_track_snapshot> _trackPtr;
  late final Pointer<le_lane_snapshot> _lanePtr;
  late final Pointer<le_lane_cache_info> _cachesPtr;
  late final Pointer<Float> _vizPtr;
  bool _disposed = false;

  void _checkAlive() {
    if (_disposed) {
      throw const EngineException(
        EngineResult.invalid,
        'engine has been disposed',
      );
    }
  }

  @override
  String get version => le_version().cast<Utf8>().toDartString();

  @override
  String get deviceName {
    _checkAlive();
    return readNativeText(le_engine_device_name(_engine));
  }

  @override
  EngineResult start(EngineConfig config) {
    _checkAlive();
    final cfgPtr = calloc<le_config>();
    try {
      config.writeTo(cfgPtr);
      return EngineResult.fromCode(le_engine_start(_engine, cfgPtr));
    } finally {
      calloc.free(cfgPtr);
    }
  }

  @override
  EngineResult stop() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_stop(_engine));
  }

  @override
  EngineResult setFxWorkers({required int count, List<int>? cores}) {
    _checkAlive();
    if (cores == null) {
      return EngineResult.fromCode(
        le_engine_set_fx_workers(_engine, count, nullptr),
      );
    }
    if (cores.length != count + 1) return EngineResult.invalid;
    final ptr = calloc<Int32>(cores.length);
    try {
      for (var i = 0; i < cores.length; i++) {
        ptr[i] = cores[i];
      }
      return EngineResult.fromCode(
        le_engine_set_fx_workers(_engine, count, ptr),
      );
    } finally {
      calloc.free(ptr);
    }
  }

  @override
  ReopenResult reopen(EngineConfig config) {
    _checkAlive();
    final cfgPtr = calloc<le_config>();
    final outcomePtr = calloc<Int32>();
    final droppedPtr = calloc<Int32>();
    final ratePtr = calloc<Int32>();
    try {
      config.writeTo(cfgPtr);
      // RETAINED (0), nothing dropped, until the native side writes a
      // decision: a failed open never reaches the settle step and leaves the
      // material in place.
      outcomePtr.value = 0;
      droppedPtr.value = 0;
      ratePtr.value = 0;
      final result = EngineResult.fromCode(
        le_engine_reopen(_engine, cfgPtr, outcomePtr, droppedPtr, ratePtr),
      );
      return (
        result: result,
        outcome: ReopenOutcome.fromCode(outcomePtr.value),
        droppedTracks: droppedPtr.value,
        openedRate: ratePtr.value,
      );
    } finally {
      calloc
        ..free(cfgPtr)
        ..free(outcomePtr)
        ..free(droppedPtr)
        ..free(ratePtr);
    }
  }

  @override
  bool get commandsSettled {
    _checkAlive();
    return le_engine_commands_settled(_engine) != 0;
  }

  /// Runs between the snapshot's header read and its first track read.
  /// [PumpedNativeEngine] overrides it, so a test can publish in between.
  @protected
  void didReadSnapshotHeader() {}

  @override
  EngineSnapshot snapshot() {
    _checkAlive();
    le_engine_get_snapshot(_engine, _snapshotPtr);
    didReadSnapshotHeader();
    final count = _snapshotPtr.ref.track_count;
    final tracks = <TrackSnapshot>[];
    for (var i = 0; i < count; i++) {
      le_engine_get_track(_engine, i, _trackPtr);
      // The native track snapshot can't expose its lane array directly over
      // this ffi version, so read each active lane individually.
      final laneCount = _trackPtr.ref.lane_count;
      final lanes = <LaneSnapshot>[];
      for (var l = 0; l < laneCount; l++) {
        le_engine_get_lane(_engine, i, l, _lanePtr);
        lanes.add(LaneSnapshot.fromNative(_lanePtr.ref));
      }
      // The full snapshot owns this read's timing tuple. A callback between
      // the full and standalone track reads must not mix two timing vectors.
      final timing = _snapshotPtr.ref.record_timing_overrides[i];
      _trackPtr.ref
        ..quantize_override = timing < 0 ? -1 : (timing == 0 ? 0 : 1)
        ..quantize_div_override = timing < 0
            ? -1
            : (timing == 0 ? 0 : timing - 1);
      tracks.add(TrackSnapshot.fromNative(_trackPtr.ref, lanes));
    }
    return EngineSnapshot.fromNative(_snapshotPtr.ref, tracks);
  }

  @override
  CallbackTelemetry callbackTelemetry() {
    _checkAlive();
    // Its own native entry point, not a block on `le_snapshot`. Two reasons,
    // both deliberate: keeping the telemetry off the snapshot is what stops a
    // per-callback counter from ever reaching the render-rate projection (see
    // [CallbackTelemetry]); and `le_engine_get_snapshot` has a SIDE EFFECT —
    // it drains the engine's event ring, collecting retired undo layers —
    // which a diagnostic read has no business triggering. This call is pure
    // relaxed atomic loads, with no track or lane walk.
    le_engine_get_callback_telemetry(_engine, _telemetryPtr);
    return CallbackTelemetry.fromNative(_telemetryPtr.ref);
  }

  @override
  FxWorkersTelemetry fxWorkersTelemetry() {
    _checkAlive();
    le_engine_get_fx_workers_telemetry(_engine, _fxWorkersPtr);
    return FxWorkersTelemetry.fromNative(_fxWorkersPtr.ref);
  }

  @override
  LoopbackInfo detectLoopback() {
    final ptr = calloc<le_loopback_info>();
    try {
      // Returns LE_OK on success; on failure it still zero-fills the struct
      // (available == 0), so mapping the result is safe either way.
      le_detect_loopback(ptr);
      return LoopbackInfo.fromNative(ptr);
    } finally {
      calloc.free(ptr);
    }
  }

  @override
  Future<InterfaceInputsInfo> readInterfaceInputs(String captureDeviceId) =>
      _readInterfaceInputsOffIsolate(offIsolate, captureDeviceId);

  @override
  Future<EngineResult> setInterfaceInput(
    String captureDeviceId, {
    required InterfaceControl control,
    required int index,
    required int value,
  }) async => EngineResult.fromCode(
    await _setInterfaceInputOffIsolate(
      offIsolate,
      captureDeviceId,
      control.code,
      index,
      value,
    ),
  );

  @override
  List<AudioDevice> enumerateDevices() {
    _checkAlive();
    return [..._enumerate(isInput: false), ..._enumerate(isInput: true)];
  }

  /// Reads one direction's devices via the matching native enumeration call.
  /// Capacity is fixed; any devices beyond [_maxDevices] are not reported.
  List<AudioDevice> _enumerate({required bool isInput}) {
    final outPtr = calloc<le_device_info>(_maxDevices);
    final countPtr = calloc<Int32>();
    try {
      final code = isInput
          ? le_enumerate_capture_devices(outPtr, _maxDevices, countPtr)
          : le_enumerate_playback_devices(outPtr, _maxDevices, countPtr);
      if (code != 0) return const [];
      final count = countPtr.value;
      return [
        for (var i = 0; i < count; i++)
          AudioDevice(
            id: readNativeString((outPtr + i).ref.id),
            name: readNativeString((outPtr + i).ref.name),
            isDefault: (outPtr + i).ref.is_default != 0,
            isInput: isInput,
            inputChannels: (outPtr + i).ref.input_channels,
            outputChannels: (outPtr + i).ref.output_channels,
          ),
      ];
    } finally {
      calloc
        ..free(outPtr)
        ..free(countPtr);
    }
  }

  @override
  EngineResult scanBegin({bool rescan = false}) {
    _checkAlive();
    return EngineResult.fromCode(le_plugin_scan_begin(_engine, rescan ? 1 : 0));
  }

  @override
  PluginScanProgress scanPoll() {
    _checkAlive();
    final donePtr = calloc<Int32>();
    final foundPtr = calloc<Int32>();
    final scannedPtr = calloc<Int32>();
    final totalPtr = calloc<Int32>();
    try {
      le_plugin_scan_poll(_engine, donePtr, foundPtr, scannedPtr, totalPtr);
      return PluginScanProgress(
        done: donePtr.value != 0,
        found: foundPtr.value,
        scanned: scannedPtr.value,
        total: totalPtr.value,
      );
    } finally {
      calloc
        ..free(donePtr)
        ..free(foundPtr)
        ..free(scannedPtr)
        ..free(totalPtr);
    }
  }

  @override
  List<PluginDescriptor> scanResults() {
    _checkAlive();
    // The native `found` count is monotonic, so polling it here bounds the read
    // to the entries published so far — a mid-scan call returns a valid prefix,
    // a post-`done` call returns the full set.
    final found = scanPoll().found;
    if (found <= 0) return const [];
    final descPtr = calloc<le_plugin_desc>();
    try {
      final result = <PluginDescriptor>[];
      for (var i = 0; i < found; i++) {
        if (le_plugin_scan_get(_engine, i, descPtr) != 0) continue;
        result.add(
          PluginDescriptor(
            id: readNativeString(descPtr.ref.id),
            name: readNativeString(descPtr.ref.name, capacity: 128),
            vendor: readNativeString(descPtr.ref.vendor, capacity: 128),
            path: readNativeString(descPtr.ref.path, capacity: 1024),
            format: PluginFormat.fromCode(descPtr.ref.format),
            version: descPtr.ref.version,
          ),
        );
      }
      return result;
    } finally {
      calloc.free(descPtr);
    }
  }

  @override
  EngineResult scanCancel() {
    _checkAlive();
    return EngineResult.fromCode(le_plugin_scan_cancel(_engine));
  }

  @override
  PluginSlotHandle? preparePlugin({required String pluginId}) => _loadPlugin(
    pluginId,
    (id, out) => le_engine_prepare_plugin(_engine, id, out),
  );

  @override
  EngineResult discardPreparedPlugin(PluginSlotHandle slot) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return EngineResult.invalid;
    return EngineResult.fromCode(
      le_engine_discard_prepared_plugin(_engine, slot.pointer),
    );
  }

  @override
  EngineResult preparePluginParam(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return EngineResult.invalid;
    return EngineResult.fromCode(
      le_engine_prepare_plugin_param(_engine, slot.pointer, paramId, value),
    );
  }

  bool _writeFxRecipe(le_fx_recipe target, FxRecipe recipe) {
    if (!recipe.isValid) return false;
    target
      ..count = recipe.slots.length
      ..pre_count = recipe.preCount
      ..enabled = recipe.enabled ? 1 : 0;
    for (var i = 0; i < recipe.slots.length; i++) {
      final slot = recipe.slots[i];
      final plugin = slot.plugin;
      if (plugin != null && plugin is! _NativePluginSlotHandle) return false;
      target.type[i] = plugin == null ? slot.type.code : kPluginFxCode;
      target.plugin[i] = plugin == null
          ? nullptr
          : (plugin as _NativePluginSlotHandle).pointer;
      target.slot_enabled[i] = slot.enabled ? 1 : 0;
      // The cells the type reads; the calloc'd rest stay 0.
      final width = plugin == null ? slot.type.params.length : 0;
      for (var p = 0; p < width && p < slot.params.length; p++) {
        target.params[i][p] = slot.params[p];
      }
      target.input_mode[i] = slot.channels.input.index;
      target.output_mode[i] = slot.channels.output.index;
      target.placement[i] = slot.channels.placement;
      target.level[i] = slot.channels.level;
      target.rack[i] = slot.rack.bits | slot.path.bits;
      target.instance[i] = slot.instance;
    }
    return true;
  }

  @override
  EngineResult setFxRecipe({
    required FxOwner owner,
    required FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) {
    _checkAlive();
    if (revision <= 0 || revision > 0xffffffff) return EngineResult.invalid;
    final ptr = calloc<le_fx_recipe>();
    try {
      if (!_writeFxRecipe(ptr.ref, recipe)) return EngineResult.invalid;
      return EngineResult.fromCode(
        le_engine_set_fx_recipe(
          _engine,
          owner.index,
          channel,
          lane,
          revision,
          ptr,
        ),
      );
    } finally {
      calloc.free(ptr);
    }
  }

  @override
  int fxRecipeRevision({
    required FxOwner owner,
    int channel = 0,
    int lane = 0,
  }) {
    _checkAlive();
    return le_engine_fx_recipe_revision(_engine, owner.index, channel, lane);
  }

  @override
  PluginSlotHandle? setLanePlugin({
    required int channel,
    required int lane,
    required int index,
    required String pluginId,
  }) => _loadPlugin(
    pluginId,
    (idPtr, outSlot) => le_engine_set_lane_plugin(
      _engine,
      channel,
      lane,
      index,
      idPtr,
      outSlot,
    ),
  );

  @override
  PluginSlotHandle? setMonitorPlugin({
    required int input,
    required int index,
    required String pluginId,
  }) => _loadPlugin(
    pluginId,
    (idPtr, outSlot) =>
        le_engine_set_monitor_plugin(_engine, input, index, idPtr, outSlot),
  );

  /// Shared marshalling for the two plugin-load calls: passes [pluginId] as a C
  /// string + an out-slot pointer to [call], and wraps the published handle.
  PluginSlotHandle? _loadPlugin(
    String pluginId,
    int Function(Pointer<Char> idPtr, Pointer<Pointer<le_plugin_slot>> outSlot)
    call,
  ) {
    _checkAlive();
    final idPtr = pluginId.toNativeUtf8();
    final outSlot = calloc<Pointer<le_plugin_slot>>();
    try {
      final code = call(idPtr.cast(), outSlot);
      if (code != 0) return null;
      return _NativePluginSlotHandle(outSlot.value);
    } finally {
      malloc.free(idPtr);
      calloc.free(outSlot);
    }
  }

  @override
  EngineResult clearLanePlugin({
    required int channel,
    required int lane,
    required int index,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_clear_lane_plugin(_engine, channel, lane, index),
    );
  }

  @override
  EngineResult clearMonitorPlugin({required int input, required int index}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_clear_monitor_plugin(_engine, input, index),
    );
  }

  @override
  List<PluginParamInfo> pluginParamInfos(PluginSlotHandle slot) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return const [];
    final countPtr = calloc<Int32>();
    final infoPtr = calloc<le_plugin_param_info>();
    try {
      if (le_plugin_param_count(slot.pointer, countPtr) != 0) {
        return const [];
      }
      final count = countPtr.value;
      final result = <PluginParamInfo>[];
      for (var i = 0; i < count; i++) {
        if (le_plugin_param_info_at(slot.pointer, i, infoPtr) != 0) {
          continue;
        }
        result.add(
          PluginParamInfo(
            id: infoPtr.ref.id,
            name: readNativeString(infoPtr.ref.name, capacity: 128),
            unit: readNativeString(infoPtr.ref.unit, capacity: 32),
            min: infoPtr.ref.min,
            max: infoPtr.ref.max,
            def: infoPtr.ref.def,
            stepCount: infoPtr.ref.step_count,
            flags: infoPtr.ref.flags,
          ),
        );
      }
      return result;
    } finally {
      calloc
        ..free(countPtr)
        ..free(infoPtr);
    }
  }

  @override
  double pluginParamGet(PluginSlotHandle slot, int paramId) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return 0;
    final out = calloc<Double>();
    try {
      if (le_plugin_param_get(slot.pointer, paramId, out) != 0) {
        return 0;
      }
      return out.value;
    } finally {
      calloc.free(out);
    }
  }

  @override
  String? pluginParamValueText(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return null;
    const capacity = 128;
    final out = calloc<Char>(capacity);
    try {
      final code = le_plugin_param_value_text(
        slot.pointer,
        paramId,
        value,
        out,
        capacity,
      );
      if (code != 0) return null; // unsupported / invalid -> no text
      return out.cast<Utf8>().toDartString();
    } finally {
      calloc.free(out);
    }
  }

  @override
  EngineResult pluginParamSet(
    PluginSlotHandle slot,
    int paramId,
    double value,
  ) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return EngineResult.invalid;
    return EngineResult.fromCode(
      le_plugin_param_set(slot.pointer, paramId, value),
    );
  }

  @override
  EngineResult pluginEditorOpen(PluginSlotHandle slot) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return EngineResult.invalid;
    return EngineResult.fromCode(le_plugin_editor_open(slot.pointer));
  }

  @override
  EngineResult pluginEditorClose(PluginSlotHandle slot) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return EngineResult.invalid;
    return EngineResult.fromCode(le_plugin_editor_close(slot.pointer));
  }

  @override
  bool pluginEditorIsOpen(PluginSlotHandle slot) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return false;
    final out = calloc<Int32>();
    try {
      if (le_plugin_editor_is_open(slot.pointer, out) != 0) {
        return false;
      }
      return out.value != 0;
    } finally {
      calloc.free(out);
    }
  }

  @override
  Uint8List pluginStateGet(PluginSlotHandle slot) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return Uint8List(0);
    final sizePtr = calloc<Int32>();
    try {
      if (le_plugin_state_size(slot.pointer, sizePtr) != 0) {
        return Uint8List(0);
      }
      final size = sizePtr.value;
      if (size <= 0) return Uint8List(0);
      final buf = calloc<Uint8>(size);
      final written = calloc<Int32>();
      try {
        if (le_plugin_state_get(slot.pointer, buf, size, written) != 0) {
          return Uint8List(0);
        }
        // Copy out of native memory before it's freed. Clamp to the allocated
        // size: `buf` was sized from le_plugin_state_size, but `written` comes
        // from le_plugin_state_get's own (later) size query — if the plugin's
        // state grew between the two calls, an unclamped length would read past
        // the buffer.
        final n = written.value < size ? written.value : size;
        return Uint8List.fromList(buf.asTypedList(n));
      } finally {
        calloc
          ..free(buf)
          ..free(written);
      }
    } finally {
      calloc.free(sizePtr);
    }
  }

  @override
  EngineResult pluginStateSet(PluginSlotHandle slot, Uint8List state) {
    _checkAlive();
    if (slot is! _NativePluginSlotHandle) return EngineResult.invalid;
    if (state.isEmpty) {
      return EngineResult.fromCode(
        le_plugin_state_set(slot.pointer, nullptr, 0),
      );
    }
    final buf = calloc<Uint8>(state.length);
    try {
      buf.asTypedList(state.length).setAll(0, state);
      return EngineResult.fromCode(
        le_plugin_state_set(slot.pointer, buf, state.length),
      );
    } finally {
      calloc.free(buf);
    }
  }

  @override
  EngineResult measureLatencyPath({
    required int output,
    required int input,
    required double amplitude,
    required int request,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_measure_latency_path(
        _engine,
        output,
        input,
        amplitude,
        request,
      ),
    );
  }

  @override
  EngineResult cancelLatency({required int request}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_cancel_latency(_engine, request));
  }

  @override
  RequestAdmission toggleFade({required int channel, required double seconds}) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(
        le_engine_toggle_fade(_engine, channel, seconds, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  @override
  RequestAdmission fadeTo({
    required int channel,
    required bool fadeIn,
    required double seconds,
  }) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(
        le_engine_fade_to(_engine, channel, fadeIn ? 1 : 0, seconds, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  @override
  RequestAdmission installFade({
    required int channel,
    required FadeImage image,
  }) {
    _checkAlive();
    final request = calloc<Uint64>();
    final value = calloc<le_fade_image>();
    try {
      value.ref
        ..amount = image.amount
        ..target = image.target
        ..full_travel_seconds = image.fullTravelSeconds
        ..lifetime = image.lifetime
        ..generation = image.generation;
      final result = EngineResult.fromCode(
        le_engine_install_fade(_engine, channel, value, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc
        ..free(value)
        ..free(request);
    }
  }

  @override
  RequestAdmission toggleReverse({required int channel}) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(
        le_engine_toggle_reverse(_engine, channel, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  @override
  RequestAdmission editLength({
    required int channel,
    required LengthEdit edit,
  }) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(
        le_engine_edit_length(_engine, channel, edit.index, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  @override
  RequestAdmission installReverse({
    required int channel,
    required bool reversed,
  }) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(
        le_engine_install_reverse(_engine, channel, reversed ? 1 : 0, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  @override
  RequestAdmission setSpeed(SpeedFactor factor) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(
        le_engine_set_speed(_engine, factor.numer, factor.denom, request),
      );
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  /// Posts one checked request through [post], which fills the request id.
  RequestAdmission _admit(int Function(Pointer<Uint64> request) post) {
    _checkAlive();
    final request = calloc<Uint64>();
    try {
      final result = EngineResult.fromCode(post(request));
      return (result: result, request: request.value);
    } finally {
      calloc.free(request);
    }
  }

  @override
  RequestAdmission transposeStep({required int channel, required int delta}) =>
      _admit(
        (request) => le_engine_transpose_step(_engine, channel, delta, request),
      );

  @override
  RequestAdmission installTranspose({
    required int channel,
    required int semitones,
  }) => _admit(
    (request) =>
        le_engine_install_transpose(_engine, channel, semitones, request),
  );

  @override
  RequestAdmission setFollowTempo({int? channel, bool? follow}) {
    if (channel == null && follow == null) {
      return (result: EngineResult.invalid, request: 0);
    }
    return _admit(
      (request) => le_engine_set_follow_tempo(
        _engine,
        channel ?? -1,
        follow == null ? -1 : (follow ? 1 : 0),
        request,
      ),
    );
  }

  @override
  RequestAdmission setPitchMode({int? channel, PitchMode? mode}) {
    if (channel == null && mode == null) {
      return (result: EngineResult.invalid, request: 0);
    }
    return _admit(
      (request) => le_engine_set_pitch_mode(
        _engine,
        channel ?? -1,
        mode?.code ?? -1,
        request,
      ),
    );
  }

  @override
  RequestAdmission setLoopQuantize({int? channel, LoopQuantize? value}) {
    if (channel == null && value == null) {
      return (result: EngineResult.invalid, request: 0);
    }
    return _admit(
      (request) => le_engine_set_loop_quantize(
        _engine,
        channel ?? -1,
        value?.note.code ?? -1,
        value?.amount ?? 0,
        request,
      ),
    );
  }

  @override
  RequestAdmission setLoopQuantizeBypass({required bool bypassed}) => _admit(
    (request) =>
        le_engine_set_loop_quantize_bypass(_engine, bypassed ? 1 : 0, request),
  );

  @override
  RequestAdmission setTransposeBypass({required bool bypassed}) => _admit(
    (request) =>
        le_engine_set_transpose_bypass(_engine, bypassed ? 1 : 0, request),
  );

  @override
  EngineResult? readRequestResult(int request) {
    _checkAlive();
    final result = calloc<Int32>();
    try {
      final status = EngineResult.fromCode(
        le_engine_read_request_result(_engine, request, result),
      );
      if (status == EngineResult.notReady) return null;
      return status.isOk ? EngineResult.fromCode(result.value) : status;
    } finally {
      calloc.free(result);
    }
  }

  @override
  EngineResult setMix(EngineMixSettings settings) {
    _checkAlive();
    if (!settings.isValid) return EngineResult.invalid;
    final ptr = calloc<le_mix_settings>();
    try {
      _writeMix(ptr.ref, settings);
      return EngineResult.fromCode(le_engine_set_mix(_engine, ptr));
    } finally {
      calloc.free(ptr);
    }
  }

  void _writeMix(le_mix_settings target, EngineMixSettings settings) {
    final native = target..revision = settings.revision;
    for (final entry in settings.trackLevels.entries) {
      native.track_gain_mask |= 1 << entry.key;
      native.track_gain[entry.key] = entry.value;
    }
    for (final entry in settings.lanes.entries) {
      final i = entry.key.$1 * kMaxLanes + entry.key.$2;
      native.lane_mask |= 1 << i;
      native.lane_gain[i] = entry.value.gain;
      native.lane_pan[i] = entry.value.pan;
    }
    for (final entry in settings.images.entries) {
      final i = entry.key.$1 * kMaxLanes + entry.key.$2;
      native.image_mask |= 1 << i;
      native.image_gain[i] = entry.value.gain;
      native.image_pan[i] = entry.value.pan;
    }
    for (final entry in settings.monitors.entries) {
      native.monitor_mask |= 1 << entry.key;
      native.monitor_gain[entry.key] = entry.value.gain;
      native.monitor_pan[entry.key] = entry.value.pan;
    }
    for (final entry in settings.trims.entries) {
      native.trim_mask |= 1 << entry.key;
      native.input_trim[entry.key] = entry.value;
    }
    for (final entry in settings.solos.entries) {
      native.solo_mask |= 1 << entry.key;
      if (entry.value) native.solo_values |= 1 << entry.key;
    }
    for (final entry in settings.outputs.entries) {
      native.output_mask |= 1 << entry.key;
      native.output_level[entry.key] = entry.value.level;
      native.output_balance[entry.key] = entry.value.balance;
      if (entry.value.muted) native.output_muted |= 1 << entry.key;
      if (entry.value.mono) native.output_mono |= 1 << entry.key;
    }
    for (final entry in settings.laneInputs.entries) {
      final i = entry.key.$1 * kMaxLanes + entry.key.$2;
      native.routing_input_mask |= 1 << i;
      native.lane_input[i] = entry.value;
    }
    for (final entry in settings.laneOutputs.entries) {
      final i = entry.key.$1 * kMaxLanes + entry.key.$2;
      native.routing_output_mask |= 1 << i;
      native.lane_output[i] = entry.value;
    }
    for (final entry in settings.laneCounts.entries) {
      native.lane_count_mask |= 1 << entry.key;
      native.lane_count[entry.key] = entry.value;
    }
    for (final channel in settings.sourceTracks) {
      native.source_track_mask |= 1 << channel;
    }
  }

  @override
  EngineResult recordWithImage(RecordImage image, {int channel = 0}) {
    _checkAlive();
    if (!image.isValid) return EngineResult.invalid;
    final ptr = calloc<le_record_image>();
    final recipes = image.laneFx.isEmpty
        ? nullptr.cast<le_fx_recipe>()
        : calloc<le_fx_recipe>(LE_MAX_LANES);
    try {
      final native = ptr.ref
        ..revision = image.revision
        ..lane_fx = recipes;
      for (final entry in image.laneFx.entries) {
        if (!_writeFxRecipe(recipes[entry.key], entry.value)) {
          return EngineResult.invalid;
        }
        native.fx_lane_mask |= 1 << entry.key;
      }
      for (final lane in image.heardLanes) {
        native.heard_mask |= 1 << lane;
      }
      for (final entry in image.lanes.entries) {
        native.lane_mask |= 1 << entry.key;
        native.gain[entry.key] = entry.value.gain;
        native.pan[entry.key] = entry.value.pan;
      }
      return EngineResult.fromCode(
        le_engine_record_with_image(_engine, channel, ptr),
      );
    } finally {
      calloc.free(ptr);
      if (recipes != nullptr) calloc.free(recipes);
    }
  }

  @override
  EngineResult record({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_record(_engine, channel));
  }

  @override
  EngineResult stopTrack({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_stop_track(_engine, channel));
  }

  @override
  EngineResult stopTrackWhen(
    TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_stop_track_when(
        _engine,
        channel,
        when.code,
        fadeSeconds,
        last ? 1 : 0,
      ),
    );
  }

  @override
  EngineResult spareTail({int channel = 0, int following = 0}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_spare_tail(_engine, channel, following),
    );
  }

  @override
  EngineResult play({int channel = 0, bool aligned = false}) {
    _checkAlive();
    return EngineResult.fromCode(
      aligned
          ? le_engine_play_aligned(_engine, channel)
          : le_engine_play(_engine, channel),
    );
  }

  @override
  EngineResult clear({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_clear(_engine, channel));
  }

  @override
  EngineResult clearUndoable({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_clear_undoable(_engine, channel));
  }

  @override
  bool clearRestorePending({int channel = 0}) {
    _checkAlive();
    return le_engine_clear_restore_pending(_engine, channel) != 0;
  }

  @override
  EngineResult historyModeGate({required int channels, required bool redo}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_history_mode_gate(_engine, channels, redo ? 1 : 0),
    );
  }

  @override
  bool redoReclears({int channel = 0}) {
    _checkAlive();
    return le_engine_redo_reclears(_engine, channel) != 0;
  }

  @override
  bool undoRestoresClear({int channel = 0}) {
    _checkAlive();
    return le_engine_undo_restores_clear(_engine, channel) != 0;
  }

  @override
  bool emptyPending({int channel = 0}) {
    _checkAlive();
    return le_engine_empty_pending(_engine, channel) != 0;
  }

  @override
  EngineResult undo({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_undo(_engine, channel));
  }

  @override
  EngineResult redo({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_redo(_engine, channel));
  }

  @override
  EngineResult peel({int channel = 0}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_peel(_engine, channel));
  }

  @override
  EngineResult setLaneCount({required int channel, required int count}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_count(_engine, channel, count),
    );
  }

  @override
  EngineResult setLaneVolume(double volume, {int channel = 0, int lane = 0}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_volume(_engine, channel, lane, volume),
    );
  }

  @override
  EngineResult setLaneMute({
    required bool muted,
    int channel = 0,
    int lane = 0,
    bool byStop = false,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_mute(
        _engine,
        channel,
        lane,
        !muted
            ? 0
            : byStop
            ? LE_LANE_MUTE_STOP
            : 1,
      ),
    );
  }

  @override
  EngineResult setLanePan({
    required double pan,
    int channel = 0,
    int lane = 0,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_pan(_engine, channel, lane, pan),
    );
  }

  @override
  EngineResult setTrackSolo({required int channel, required bool solo}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_solo(_engine, channel, solo ? 1 : 0),
    );
  }

  // A direct store, not a ring command: works while stopped, like the enable
  // setters.
  @override
  EngineResult setInputTrim({required int input, required double gain}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_input_trim(_engine, input, gain),
    );
  }

  @override
  EngineResult setLaneInput({
    required int channel,
    required int lane,
    required int inputChannel,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_input(_engine, channel, lane, inputChannel),
    );
  }

  @override
  EngineResult setLaneOutput({
    required int channel,
    required int lane,
    required int mask,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_output(_engine, channel, lane, mask),
    );
  }

  @override
  EngineResult setRecordOffset(int frames) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_record_offset(_engine, frames));
  }

  @override
  Float32List exportTrack(int channel) {
    _checkAlive();
    le_engine_get_track(_engine, channel, _trackPtr);
    final frames = _trackPtr.ref.length_frames;
    // Per-track buffers are mono: one sample per frame.
    if (frames <= 0) return Float32List(0);
    final buf = calloc<Float>(frames);
    try {
      final n = le_engine_export_track(_engine, channel, buf, frames);
      if (n <= 0) return Float32List(0);
      return Float32List.fromList(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  @override
  Float32List exportTrackLane(int channel, int lane) {
    _checkAlive();
    le_engine_get_lane(_engine, channel, lane, _lanePtr);
    final frames = _lanePtr.ref.length_frames;
    // Per-lane buffers are mono: one sample per frame.
    if (frames <= 0) return Float32List(0);
    final buf = calloc<Float>(frames);
    try {
      final n = le_engine_export_track_lane(
        _engine,
        channel,
        lane,
        buf,
        frames,
      );
      if (n <= 0) return Float32List(0);
      return Float32List.fromList(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  @override
  EngineResult importTrack(int channel, Float32List pcm) =>
      importTrackLane(channel, 0, pcm);

  @override
  EngineResult importTrackLane(int channel, int lane, Float32List pcm) {
    _checkAlive();
    // Per-lane buffers are mono: one sample per frame.
    final frames = pcm.length;
    if (frames <= 0) return EngineResult.invalid;
    final buf = calloc<Float>(pcm.length);
    try {
      buf.asTypedList(pcm.length).setAll(0, pcm);
      return EngineResult.fromCode(
        le_engine_import_track_lane(_engine, channel, lane, buf, frames),
      );
    } finally {
      calloc.free(buf);
    }
  }

  @override
  int trackAudioRev(int channel) {
    _checkAlive();
    return le_engine_track_audio_rev(_engine, channel);
  }

  @override
  Float32List exportLayer(int channel, int lane, int ordinal) {
    _checkAlive();
    // Each image has its own length (#1168): a zero-capacity call asks it.
    final frames = le_engine_export_layer(
      _engine,
      channel,
      lane,
      ordinal,
      nullptr,
      0,
    );
    // A slot shorter than its image is torn: fail the save at capture rather
    // than write an empty layer the next read would refuse (#1168).
    if (frames < 0) {
      throw StateError(
        'layer $ordinal of track $channel lane $lane is torn: '
        '${EngineResult.fromCode(frames).name}',
      );
    }
    if (frames == 0) return Float32List(0);
    final buf = calloc<Float>(frames);
    try {
      final n = le_engine_export_layer(
        _engine,
        channel,
        lane,
        ordinal,
        buf,
        frames,
      );
      if (n <= 0) return Float32List(0);
      return Float32List.fromList(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  @override
  Float32List exportLayerHeard(int channel, int lane, int ordinal) {
    _checkAlive();
    final frames = le_engine_export_layer_heard(
      _engine,
      channel,
      lane,
      ordinal,
      nullptr,
      0,
    );
    // Torn as exportLayer reads it: fail the save rather than drop the image.
    if (frames < 0) {
      throw StateError(
        'heard layer $ordinal of track $channel lane $lane is torn: '
        '${EngineResult.fromCode(frames).name}',
      );
    }
    if (frames == 0) return Float32List(0);
    final heard = _copyStereo(
      frames,
      (buf) => le_engine_export_layer_heard(
        _engine,
        channel,
        lane,
        ordinal,
        buf,
        frames,
      ),
    );
    if (heard.length != 2 * frames) {
      throw StateError(
        'heard layer $ordinal of track $channel lane $lane changed while '
        'it was read',
      );
    }
    return heard;
  }

  @override
  Float32List exportTrackLaneHeard(int channel, int lane) {
    _checkAlive();
    le_engine_get_lane(_engine, channel, lane, _lanePtr);
    if (_lanePtr.ref.heard == 0) return Float32List(0);
    final frames = _lanePtr.ref.length_frames;
    if (frames <= 0) return Float32List(0);
    return _copyStereo(
      frames,
      (buf) => le_engine_export_track_lane_heard(
        _engine,
        channel,
        lane,
        buf,
        frames,
      ),
    );
  }

  /// Copies up to [frames] interleaved stereo frames that [read] writes into
  /// a native buffer, as many as it reports written.
  Float32List _copyStereo(int frames, int Function(Pointer<Float> buf) read) {
    final buf = calloc<Float>(2 * frames);
    try {
      final n = read(buf);
      if (n <= 0) return Float32List(0);
      return Float32List.fromList(buf.asTypedList(2 * n));
    } finally {
      calloc.free(buf);
    }
  }

  @override
  EngineResult beginLayer(
    int channel,
    int lane,
    int ordinal, {
    required int frames,
    RecordedRate? recordedAt,
    bool heard = false,
  }) {
    _checkAlive();
    return EngineResult.fromCode(switch (recordedAt) {
      null => le_engine_import_begin(
        _engine,
        channel,
        lane,
        ordinal,
        heard ? 1 : 0,
        frames,
      ),
      RecordedRate(:final hz, :final length) => le_engine_import_begin_own(
        _engine,
        channel,
        lane,
        ordinal,
        heard ? 1 : 0,
        frames,
        hz,
        length,
      ),
    });
  }

  @override
  EngineResult writeLayer(
    int channel,
    int lane,
    int ordinal,
    Float32List pcm, {
    bool heard = false,
  }) {
    _checkAlive();
    if (pcm.isEmpty || heard && pcm.length.isOdd) return EngineResult.invalid;
    final buf = malloc<Float>(pcm.length);
    try {
      buf.asTypedList(pcm.length).setAll(0, pcm);
      return EngineResult.fromCode(
        le_engine_import_write(
          _engine,
          channel,
          lane,
          ordinal,
          heard ? 1 : 0,
          buf,
          heard ? pcm.length ~/ 2 : pcm.length,
        ),
      );
    } finally {
      malloc.free(buf);
    }
  }

  @override
  EngineResult releaseLoops() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_release_loops(_engine));
  }

  @override
  int? sessionRoom({bool loops = false}) {
    _checkAlive();
    final room = le_engine_session_room(_engine, loops ? 1 : 0);
    return room == _unknownRoom ? null : room;
  }

  /// `INT64_MAX`: the free memory is not known.
  static const _unknownRoom = 0x7fffffffffffffff;

  @override
  int importBytes(int frames, {RecordedRate? recordedAt, bool heard = false}) {
    _checkAlive();
    return le_engine_import_bytes(
      _engine,
      frames,
      recordedAt?.hz ?? 0,
      recordedAt?.length ?? frames,
      heard ? 1 : 0,
    );
  }

  @override
  List<int> exportImageKeys(int channel) {
    _checkAlive();
    final keys = calloc<Uint32>(TrackHistory.maxImages);
    try {
      final count = le_engine_export_image_keys(
        _engine,
        channel,
        keys,
        TrackHistory.maxImages,
      );
      return [
        for (var i = 0; i < count && i < TrackHistory.maxImages; i++) keys[i],
      ];
    } finally {
      calloc.free(keys);
    }
  }

  @override
  int holdImage(int channel, int ordinal) {
    _checkAlive();
    final hold = le_engine_hold_image(_engine, channel, ordinal);
    if (hold > 0) return hold;
    if (hold == le_result.LE_ERR_NOT_READY.value) throw const HeldImageGone();
    throw StateError(
      'layer $ordinal of track $channel cannot be held: '
      '${EngineResult.fromCode(hold).name}',
    );
  }

  @override
  HeldRead readHeldImage(
    int hold,
    int lane, {
    bool heard = false,
    bool recorded = false,
    int offset = 0,
    Float32List? into,
  }) {
    _checkAlive();
    final samples = into?.length ?? 0;
    final buf = samples == 0 ? nullptr : malloc<Float>(samples);
    final stamp = calloc<Uint32>();
    try {
      final read = recorded
          ? le_engine_hold_read_recorded
          : le_engine_hold_read;
      final n = read(
        _engine,
        hold,
        lane,
        heard ? 1 : 0,
        offset,
        heard ? samples ~/ 2 : samples,
        buf,
        stamp,
      );
      if (n < 0) {
        if (n == le_result.LE_ERR_NOT_READY.value) return const HeldBusy();
        if (n == le_result.LE_ERR_NOT_FOUND.value) return const HeldGone();
        throw StateError(
          'lane $lane of hold $hold cannot be read: '
          '${EngineResult.fromCode(n).name}',
        );
      }
      if (into != null && n > 0) {
        final count = heard ? 2 * n : n;
        into.setRange(0, count, buf.asTypedList(count));
      }
      return HeldFrames(n, stamp: stamp.value);
    } finally {
      calloc.free(stamp);
      if (buf != nullptr) malloc.free(buf);
    }
  }

  @override
  ({int frames, int hz})? heldRecording(int hold) {
    _checkAlive();
    final rate = calloc<Int32>();
    try {
      final frames = le_engine_hold_recorded(_engine, hold, rate);
      if (frames > 0) return (frames: frames, hz: rate.value);
      if (frames == 0) return null;
      if (frames == le_result.LE_ERR_NOT_READY.value ||
          frames == le_result.LE_ERR_NOT_FOUND.value) {
        throw const HeldImageGone();
      }
      throw StateError(
        'hold $hold cannot be read: ${EngineResult.fromCode(frames).name}',
      );
    } finally {
      calloc.free(rate);
    }
  }

  @override
  void releaseHold(int hold) {
    _checkAlive();
    le_engine_hold_release(_engine, hold);
  }

  @override
  TrackHistory exportHistory(int channel) {
    _checkAlive();
    final undoCount = calloc<Int32>();
    final empty = calloc<Int32>();
    try {
      // A zero-capacity call returns the entry count (or a negative error).
      final count = le_engine_export_history(
        _engine,
        channel,
        empty,
        empty,
        empty,
        0,
        undoCount,
      );
      if (count < 0) return TrackHistory.none;
      if (count == 0) return TrackHistory(const [], undoCount: undoCount.value);
      final kinds = calloc<Int32>(count);
      final skipped = calloc<Int32>(count);
      final starts = calloc<Int32>(count);
      try {
        final n = le_engine_export_history(
          _engine,
          channel,
          kinds,
          skipped,
          starts,
          count,
          undoCount,
        );
        if (n != count) {
          throw StateError('history of track $channel changed while read');
        }
        return TrackHistory([
          for (var i = 0; i < count; i++)
            HistoryEntry(
              HistoryKind.fromCode(kinds[i]) ?? HistoryKind.bounce,
              skipped: skipped[i],
              start: starts[i],
            ),
        ], undoCount: undoCount.value);
      } finally {
        calloc
          ..free(kinds)
          ..free(skipped)
          ..free(starts);
      }
    } finally {
      calloc
        ..free(undoCount)
        ..free(empty);
    }
  }

  @override
  EngineResult finalizeHistory(
    int channel,
    TrackHistory history, {
    required List<int> imageLengths,
  }) {
    _checkAlive();
    final entries = history.entries;
    final count = entries.length;
    final images = imageLengths.length;
    // One element at least: the allocator refuses a zero-byte request.
    final kinds = calloc<Int32>(count == 0 ? 1 : count);
    final skipped = calloc<Int32>(count == 0 ? 1 : count);
    final starts = calloc<Int32>(count == 0 ? 1 : count);
    final lens = calloc<Int32>(images == 0 ? 1 : images);
    try {
      for (var i = 0; i < count; i++) {
        kinds[i] = entries[i].kind.code;
        skipped[i] = entries[i].skipped;
        starts[i] = entries[i].start;
      }
      for (var o = 0; o < images; o++) {
        lens[o] = imageLengths[o];
      }
      return EngineResult.fromCode(
        le_engine_finalize_history(
          _engine,
          channel,
          kinds,
          skipped,
          starts,
          count,
          history.undoCount,
          lens,
          images,
        ),
      );
    } finally {
      calloc
        ..free(kinds)
        ..free(skipped)
        ..free(starts)
        ..free(lens);
    }
  }

  @override
  EngineResult importSpan(int channel, int spanFrames) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_import_span(_engine, channel, spanFrames),
    );
  }

  @override
  EngineResult importAnchor(int channel, int anchorLap) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_import_anchor(_engine, channel, anchorLap),
    );
  }

  @override
  EngineResult commitSession(int baseFrames, {required int loopBeats}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_commit_session(_engine, baseFrames, loopBeats),
    );
  }

  @override
  EngineResult setRecordTimingSettings({
    required RecordTiming defaultTiming,
    required GridDivision rememberedDivision,
    required Map<int, RecordTiming> trackOverrides,
    required int editMask,
  }) {
    _checkAlive();
    if (trackOverrides.keys.any((channel) => channel < 0 || channel >= 8)) {
      return EngineResult.invalid;
    }
    final ptr = calloc<le_record_timing_settings>();
    try {
      ptr.ref
        ..default_timing = defaultTiming.code
        ..remembered_division = rememberedDivision.code
        ..edit_mask = editMask;
      for (var channel = 0; channel < 8; channel++) {
        ptr.ref.track_timing[channel] = trackOverrides[channel]?.code ?? -1;
      }
      return EngineResult.fromCode(
        le_engine_set_record_timing_settings(_engine, ptr),
      );
    } finally {
      calloc.free(ptr);
    }
  }

  @override
  EngineResult cancelArm({required int channel}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_cancel_arm(_engine, channel));
  }

  @override
  EngineResult stopRecordControl({required int channel}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_stop_record_control(_engine, channel),
    );
  }

  @override
  EngineResult stopRecordPark({required int channel, int following = 0}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_stop_record_park(_engine, channel, following),
    );
  }

  @override
  EngineResult cancelCountIn() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_cancel_count_in(_engine));
  }

  @override
  EngineResult finalizeTake({required int channel}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_finalize_take(_engine, channel));
  }

  @override
  EngineResult setRecDub({required bool enabled}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_rec_dub(_engine, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setTakeSnap({required bool enabled}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_take_snap(_engine, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setMasterGain(double gain) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_master_gain(_engine, gain));
  }

  @override
  EngineResult setLimiter({required bool enabled, double ceiling = 0.99}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_limiter(_engine, enabled ? 1 : 0, ceiling),
    );
  }

  @override
  EngineResult setOutputEnabled({required int output, required bool enabled}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_enabled(_engine, output, enabled ? 1 : 0),
    );
  }

  // ---- Output bus chains (slice 3b) ----

  @override
  OutputFxSnapshot outputFxSnapshot({required int bus}) {
    _checkAlive();
    final ptr = calloc<le_output_fx_snapshot>();
    try {
      final result = le_engine_get_output_fx_snapshot(_engine, bus, ptr);
      if (result != 0) throw StateError('Output chain unavailable: $result');
      final value = ptr.ref;
      return OutputFxSnapshot(
        chainEnabled: value.chain_enabled != 0,
        effects: [
          for (var i = 0; i < value.count; i++)
            OutputEffectSnapshot(
              type: value.type[i],
              enabled: value.enabled[i] != 0,
              params: [
                for (var p = 0; p < LE_FX_PARAMS; p++) value.params[i][p],
              ],
            ),
        ],
      );
    } finally {
      calloc.free(ptr);
    }
  }

  @override
  EngineResult setOutputFx({
    required int bus,
    required int index,
    required TrackEffectType type,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_fx(_engine, bus, index, type.code),
    );
  }

  @override
  EngineResult setOutputFxCount({required int bus, required int count}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_fx_count(_engine, bus, count),
    );
  }

  @override
  EngineResult setOutputFxParam({
    required int bus,
    required int index,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_fx_param(_engine, bus, index, param, value),
    );
  }

  @override
  EngineResult setOutputFxEnabled({
    required int bus,
    required int index,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_fx_enabled(_engine, bus, index, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setOutputFxChainEnabled({
    required int bus,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_fx_chain_enabled(_engine, bus, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setAllTracksFx({
    required int index,
    required TrackEffectType type,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_all_tracks_fx(_engine, index, type.code),
    );
  }

  @override
  EngineResult setAllTracksFxCount({required int count}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_all_tracks_fx_count(_engine, count),
    );
  }

  @override
  EngineResult setAllTracksFxParam({
    required int index,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_all_tracks_fx_param(_engine, index, param, value),
    );
  }

  @override
  EngineResult setAllTracksFxEnabled({
    required int index,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_all_tracks_fx_enabled(_engine, index, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setAllTracksFxChainEnabled({required bool enabled}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_all_tracks_fx_chain_enabled(_engine, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setLaneFxChannels({
    required int channel,
    required int lane,
    required int index,
    required FxChannels channels,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_fx_channels(
        _engine,
        channel,
        lane,
        index,
        channels.input.index,
        channels.output.index,
        channels.placement,
        channels.level,
      ),
    );
  }

  @override
  EngineResult setMonitorInputFxChannels({
    required int input,
    required int index,
    required FxChannels channels,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_fx_channels(
        _engine,
        input,
        index,
        channels.input.index,
        channels.output.index,
        channels.placement,
        channels.level,
      ),
    );
  }

  @override
  EngineResult setTrackFxChannels({
    required int channel,
    required int index,
    required FxChannels channels,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_fx_channels(
        _engine,
        channel,
        index,
        channels.input.index,
        channels.output.index,
        channels.placement,
        channels.level,
      ),
    );
  }

  @override
  EngineResult setOutputFxChannels({
    required int bus,
    required int index,
    required FxChannels channels,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_fx_channels(
        _engine,
        bus,
        index,
        channels.input.index,
        channels.output.index,
        channels.placement,
        channels.level,
      ),
    );
  }

  @override
  EngineResult setAllTracksFxChannels({
    required int index,
    required FxChannels channels,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_all_tracks_fx_channels(
        _engine,
        index,
        channels.input.index,
        channels.output.index,
        channels.placement,
        channels.level,
      ),
    );
  }

  // ---- Output buses (slice 3b) ----

  @override
  EngineResult setOutputLevel({required int bus, required double level}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_level(_engine, bus, level),
    );
  }

  @override
  EngineResult setOutputMute({required int bus, required bool muted}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_mute(_engine, bus, muted ? 1 : 0),
    );
  }

  @override
  EngineResult setOutputMono({required int bus, required bool mono}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_mono(_engine, bus, mono ? 1 : 0),
    );
  }

  @override
  EngineResult setOutputBalance({required int bus, required double balance}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_output_balance(_engine, bus, balance),
    );
  }

  @override
  EngineResult cutSound() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_cut_sound(_engine));
  }

  @override
  EngineResult setOverdubFeedback(double feedback) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_overdub_feedback(_engine, feedback),
    );
  }

  @override
  EngineResult setTrackOverdubFeedback({
    required int channel,
    required double? feedback,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_overdub_feedback(_engine, channel, feedback ?? -1.0),
    );
  }

  // ---- tempo grid + click/count-in (TempoControl, A4a) ----

  @override
  EngineResult setTempo(double bpm) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_tempo(_engine, bpm));
  }

  @override
  EngineResult restoreTempo({
    required double bpm,
    required TempoSource source,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_restore_tempo(_engine, bpm, source.index),
    );
  }

  @override
  EngineResult clearTempo() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_clear_tempo(_engine));
  }

  @override
  EngineResult scaleLoopBars({required bool double}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_scale_loop_bars(_engine, double ? 1 : -1),
    );
  }

  @override
  EngineResult setTimeSignature(int num, int den) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_time_signature(_engine, num, den),
    );
  }

  @override
  EngineResult tapTempo() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_tap_tempo(_engine));
  }

  @override
  EngineResult setSyncTempo({required bool on}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_sync_tempo(_engine, on ? 1 : 0));
  }

  @override
  EngineResult setClickMode(ClickMode mode) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_click_mode(_engine, mode.code));
  }

  @override
  EngineResult setClickOutput(int mask) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_click_output(_engine, mask));
  }

  @override
  EngineResult setClickVolume(double volume) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_click_volume(_engine, volume));
  }

  // ---- backing player (#1200) ----

  /// The native buffer behind [audio], or null when it is not a native
  /// decode the caller still owns.
  static Pointer<le_backing_buffer>? _ownedBuffer(DecodedAudio audio) {
    final payload = audio.payload;
    if (!audio.isOwned || payload is! NativeDecodedAudioPayload) return null;
    return payload.buffer;
  }

  @override
  EngineResult backingLoad(
    DecodedAudio audio, {
    required int item,
    required bool play,
  }) {
    _checkAlive();
    final buffer = _ownedBuffer(audio);
    if (buffer == null) return EngineResult.invalid;
    final result = EngineResult.fromCode(
      le_engine_backing_load(_engine, buffer, item, play ? 1 : 0),
    );
    if (result.isOk) audio.markTransferred();
    return result;
  }

  @override
  EngineResult backingStageNext(DecodedAudio? audio, {required int item}) {
    _checkAlive();
    if (audio == null) {
      return EngineResult.fromCode(
        le_engine_backing_stage_next(_engine, nullptr, item),
      );
    }
    final buffer = _ownedBuffer(audio);
    if (buffer == null) return EngineResult.invalid;
    final result = EngineResult.fromCode(
      le_engine_backing_stage_next(_engine, buffer, item),
    );
    if (result.isOk) audio.markTransferred();
    return result;
  }

  @override
  EngineResult backingClear() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_backing_clear(_engine));
  }

  @override
  EngineResult backingTransport(BackingTransportOp op) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_backing_transport(_engine, op.index),
    );
  }

  @override
  EngineResult backingSeek(int frame) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_backing_seek(_engine, frame));
  }

  @override
  EngineResult setBackingEnd(BackingEnd mode) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_backing_set_end(_engine, mode.index),
    );
  }

  @override
  EngineResult setBackingOutput(int mask) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_backing_set_output(_engine, mask));
  }

  @override
  EngineResult setBackingLevel(double gain) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_backing_set_level(_engine, gain));
  }

  @override
  EngineResult setBackingPan(double pan) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_backing_set_pan(_engine, pan));
  }

  @override
  EngineResult setClickPan(double pan) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_click_pan(_engine, pan));
  }

  @override
  BackingState backingState() {
    _checkAlive();
    final out = calloc<le_backing_state>();
    try {
      if (!EngineResult.fromCode(le_engine_backing_state(_engine, out)).isOk) {
        return const BackingState();
      }
      final s = out.ref;
      return BackingState(
        epoch: s.epoch,
        item: s.item,
        nextItem: s.next_item,
        transport: BackingTransport.fromCode(s.transport),
        position: s.position,
        frames: s.frames,
        endCount: s.end_count,
        lastEnd: BackingEndEvent.fromCode(s.last_end),
        endMode: BackingEnd.fromCode(s.end_mode),
        outputMask: s.mask,
        level: s.level,
        pan: s.pan,
        clickPan: s.click_pan,
        owned: s.owned,
        ownedBytes: s.owned_bytes,
      );
    } finally {
      calloc.free(out);
    }
  }

  @override
  EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required RecordStartEditKind editKind,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_record_start(
        _engine,
        countInBars,
        soundStart ? 1 : 0,
        editKind.index,
      ),
    );
  }

  @override
  EngineResult setTrackLengthPreset({required int channel, required int bars}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_length_preset(_engine, channel, bars),
    );
  }

  @override
  EngineResult setTrackLengthPresets(List<int> bars) {
    _checkAlive();
    if (bars.isEmpty ||
        bars.length > LE_MAX_TRACKS ||
        bars.any((value) => value < 0 || value > LE_LENGTH_PRESET_MAX_BARS)) {
      return EngineResult.invalid;
    }
    final values = calloc<Int32>(bars.length);
    try {
      values.asTypedList(bars.length).setAll(0, bars);
      return EngineResult.fromCode(
        le_engine_set_track_length_presets(_engine, values, bars.length),
      );
    } finally {
      calloc.free(values);
    }
  }

  // ---- looper mode (LooperModeControl, B2a) ----

  @override
  LooperModeGate looperModeGate(LooperMode mode) {
    _checkAlive();
    final code = le_engine_looper_mode_gate(_engine, mode.code);
    // A stopped engine has nothing to refuse: the switch is remembered and
    // re-applied on start, like every other mode-adjacent setting.
    return code < 0 ? LooperModeGate.open : LooperModeGate.fromCode(code);
  }

  @override
  List<int> looperModeUnfit(LooperMode mode) {
    _checkAlive();
    // A stopped engine reports an error code: it holds no takes to clear.
    final mask = le_engine_looper_mode_unfit(_engine, mode.code);
    return [
      for (var channel = 0; channel < LE_MAX_TRACKS; channel++)
        if (mask > 0 && mask & (1 << channel) != 0) channel,
    ];
  }

  @override
  EngineResult setLooperMode(LooperMode mode) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_looper_mode(_engine, mode.code));
  }

  @override
  EngineResult setLooperModeWithPresets(LooperMode mode, List<int> bars) {
    _checkAlive();
    if (bars.isEmpty ||
        bars.length > LE_MAX_TRACKS ||
        bars.any((value) => value < 0 || value > LE_LENGTH_PRESET_MAX_BARS)) {
      return EngineResult.invalid;
    }
    final values = calloc<Int32>(bars.length);
    try {
      values.asTypedList(bars.length).setAll(0, bars);
      return EngineResult.fromCode(
        le_engine_set_looper_mode_with_presets(
          _engine,
          mode.code,
          values,
          bars.length,
        ),
      );
    } finally {
      calloc.free(values);
    }
  }

  @override
  LooperModeGate timingTrackGate({required int channel}) {
    _checkAlive();
    final code = le_engine_timing_track_gate(_engine, channel);
    return code < 0 ? LooperModeGate.open : LooperModeGate.fromCode(code);
  }

  @override
  EngineResult crownPrimary({required int channel}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_crown_primary(_engine, channel));
  }

  @override
  EngineResult setRhythmTracks({required int mask}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_rhythm_tracks(_engine, mask));
  }

  @override
  EngineResult setOneShot({required int channel, required bool oneShot}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_one_shot(_engine, channel, oneShot ? 1 : 0),
    );
  }

  @override
  EngineResult setOneShotMask({required int channels, required bool oneShot}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_one_shot_mask(_engine, channels, oneShot ? 1 : 0),
    );
  }

  @override
  EngineResult setLaneFx({
    required int channel,
    required int lane,
    required int index,
    required TrackEffectType type,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_fx(_engine, channel, lane, index, type.code),
    );
  }

  @override
  EngineResult setLaneFxCount({
    required int channel,
    required int lane,
    required int count,
    int preCount = 0,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_fx_count(_engine, channel, lane, count, preCount),
    );
  }

  @override
  EngineResult setLaneFxParam({
    required int channel,
    required int lane,
    required int index,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_fx_param(_engine, channel, lane, index, param, value),
    );
  }

  @override
  EngineResult setLaneFxEnabled({
    required int channel,
    required int lane,
    required int index,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_fx_enabled(
        _engine,
        channel,
        lane,
        index,
        enabled ? 1 : 0,
      ),
    );
  }

  @override
  EngineResult setLaneFxChainEnabled({
    required int channel,
    required int lane,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_fx_chain_enabled(
        _engine,
        channel,
        lane,
        enabled ? 1 : 0,
      ),
    );
  }

  @override
  EngineResult setLaneSource({
    required int channel,
    required int lane,
    required LaneSource source,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_lane_source(_engine, channel, lane, source.code),
    );
  }

  @override
  EngineResult heardAttach({required int channel, required int lane}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_heard_attach(_engine, channel, lane),
    );
  }

  @override
  int laneFxFingerprint({required int channel, required int lane}) =>
      le_engine_lane_fx_fingerprint(_engine, channel, lane);

  @override
  Map<(int, int), LaneCacheState> laneCacheStates() {
    _checkAlive();
    // One native call, one drain + scheduler tick for the whole sweep — never
    // le_engine_get_lane_cache in a loop, which drains per lane (#418).
    final filled = le_engine_get_all_lane_caches(
      _engine,
      _cachesPtr,
      LE_MAX_TRACKS * LE_MAX_LANES,
    );
    // A rejected call (e.g. unconfigured engine) fills nothing; report
    // "nothing observed" rather than reading whatever the buffer holds.
    if (filled <= 0) return const {};
    final states = <(int, int), LaneCacheState>{};
    for (var i = 0; i < filled; i++) {
      states[(i ~/ LE_MAX_LANES, i % LE_MAX_LANES)] = LaneCacheState.fromNative(
        _cachesPtr[i].state,
      );
    }
    return states;
  }

  @override
  LaneCacheState transposeCacheState({required int channel}) {
    _checkAlive();
    final result = le_engine_get_transpose_cache(_engine, channel, _cachesPtr);
    if (!EngineResult.fromCode(result).isOk) return LaneCacheState.live;
    return LaneCacheState.fromNative(_cachesPtr.ref.state);
  }

  // ---- Track-stage (per-track stereo bus) chain (FX v3 part 1b) ----

  @override
  EngineResult setTrackFx({
    required int channel,
    required int index,
    required TrackEffectType type,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_fx(_engine, channel, index, type.code),
    );
  }

  @override
  EngineResult setTrackFxCount({
    required int channel,
    required int count,
    int preCount = 0,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_fx_count(_engine, channel, count, preCount),
    );
  }

  @override
  EngineResult setTrackFxParam({
    required int channel,
    required int index,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_fx_param(_engine, channel, index, param, value),
    );
  }

  @override
  EngineResult setTrackFxEnabled({
    required int channel,
    required int index,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_fx_enabled(_engine, channel, index, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setTrackFxChainEnabled({
    required int channel,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_fx_chain_enabled(_engine, channel, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setTrackMonitorThrough({
    required int channel,
    required MonitorThrough mode,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_track_monitor_through(_engine, channel, mode.code),
    );
  }

  @override
  EngineResult setArmedTrack(int? channel) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_armed_track(_engine, channel ?? -1),
    );
  }

  @override
  EngineResult setTunerInput({required int input}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_tuner_input(_engine, input));
  }

  @override
  EngineResult setTunerMute({required int inputMask}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_tuner_mute(_engine, inputMask));
  }

  @override
  EngineResult setMonitorInputEnabled({
    required int input,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input(_engine, input, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setMonitorWhileRecording({
    required int input,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_while_recording(_engine, input, enabled ? 1 : 0),
    );
  }

  @override
  EngineResult setMonitorInputOutput({required int input, required int mask}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_output(_engine, input, mask),
    );
  }

  @override
  EngineResult setMonitorInputVolume({
    required int input,
    required double volume,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_volume(_engine, input, volume),
    );
  }

  @override
  EngineResult setMonitorInputMute({required int input, required bool muted}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_mute(_engine, input, muted ? 1 : 0),
    );
  }

  @override
  EngineResult setMonitorInputPan({required int input, required double pan}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_pan(_engine, input, pan),
    );
  }

  @override
  EngineResult setMonitorInputFx({
    required int input,
    required int index,
    required TrackEffectType type,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_fx(_engine, input, index, type.code),
    );
  }

  @override
  EngineResult setMonitorInputFxCount({
    required int input,
    required int count,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_fx_count(_engine, input, count),
    );
  }

  @override
  EngineResult setMonitorInputFxParam({
    required int input,
    required int index,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_fx_param(_engine, input, index, param, value),
    );
  }

  @override
  EngineResult setMonitorInputFxEnabled({
    required int input,
    required int index,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_fx_enabled(
        _engine,
        input,
        index,
        enabled ? 1 : 0,
      ),
    );
  }

  @override
  EngineResult setMonitorInputFxChainEnabled({
    required int input,
    required bool enabled,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_monitor_input_fx_chain_enabled(
        _engine,
        input,
        enabled ? 1 : 0,
      ),
    );
  }

  @override
  int monitorFxFingerprint({required int input}) =>
      le_engine_monitor_fx_fingerprint(_engine, input);

  @override
  Float32List readVisual() {
    _checkAlive();
    final n = le_engine_read_visual(_engine, _vizPtr, LE_VIZ_POINTS);
    if (n <= 0) return Float32List(0);
    return Float32List.fromList(_vizPtr.asTypedList(n));
  }

  @override
  Float32List readTrackVisual(int channel) {
    _checkAlive();
    final n = le_engine_read_track_visual(
      _engine,
      channel,
      _vizPtr,
      LE_VIZ_POINTS,
    );
    if (n <= 0) return Float32List(0);
    return Float32List.fromList(_vizPtr.asTypedList(n));
  }

  @override
  Float32List? readLoopNotes(int channel) {
    _checkAlive();
    final count = le_engine_read_loop_notes(_engine, channel, nullptr, 0);
    if (count == le_result.LE_ERR_NOT_READY.value) return null;
    if (count <= 0) return Float32List(0);
    final out = calloc<Float>(count * 2);
    try {
      // Read again with room for them all: only this thread changes the count.
      final n = le_engine_read_loop_notes(_engine, channel, out, count);
      return n < 0 ? null : Float32List.fromList(out.asTypedList(count * 2));
    } finally {
      calloc.free(out);
    }
  }

  @override
  void perfNoteLoop(int channel, int rev) {
    _checkAlive();
    le_perf_note_loop(_engine, channel, rev);
  }

  @override
  EngineResult perfArm(PerfTarget target) {
    _checkAlive();
    final dirPtr = target.captureDir.toNativeUtf8();
    final sidecar = target.liveSidecarDir;
    final sidecarPtr = sidecar == null ? nullptr : sidecar.toNativeUtf8();
    final mirror = target.mirrorDir;
    final mirrorPtr = mirror == null ? nullptr : mirror.toNativeUtf8();
    final native = calloc<le_perf_target>();
    try {
      native.ref
        ..capture_dir = dirPtr.cast()
        ..live_sidecar_dir = sidecarPtr.cast()
        ..volume_generation = target.volumeGeneration
        ..part_bytes = target.partBytes
        ..ring_seconds = target.ringSeconds
        // UINT64_MAX (all ones) is the native "no budget".
        ..reserve_bytes = target.reserveBytes ?? -1
        ..mirror_dir = mirrorPtr.cast()
        ..checkpoint_ms = target.checkpointMs
        ..idle_stop_seconds = target.idleStopSeconds
        ..max_seconds = target.maxSeconds;
      for (var i = 0; i < PerfTarget.takeIdBytes; i++) {
        native.ref.take_id[i] = target.takeId[i];
      }
      return EngineResult.fromCode(le_perf_arm(_engine, native));
    } finally {
      calloc.free(native);
      if (sidecarPtr != nullptr) malloc.free(sidecarPtr);
      if (mirrorPtr != nullptr) malloc.free(mirrorPtr);
      malloc.free(dirPtr);
    }
  }

  @override
  EngineResult setPerfFollowOutput({required bool follow}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_perf_set_follow_output(_engine, follow ? 1 : 0),
    );
  }

  @override
  EngineResult perfDisarm() {
    _checkAlive();
    return EngineResult.fromCode(le_perf_disarm(_engine));
  }

  /// No `_checkAlive()`, deliberately: this is the one call on this class that
  /// never touches the engine handle — it is a question about a directory — so
  /// it stays valid after [dispose].
  ///
  /// It is also SYNCHRONOUS, unlike the `df` subprocess it replaced. On a local
  /// volume `statvfs` is microseconds and this is strictly less blocking than
  /// the fork it replaced (which stalled this same isolate for 1.8-3.1 ms); on
  /// a network mount whose server has gone away it can block for that mount's
  /// timeout. The appliance's capture volume is local NVMe.
  @override
  VolumeSpace? volumeSpace(String path) {
    if (path.isEmpty) return null;
    final pathPtr = path.toNativeUtf8();
    final totalPtr = calloc<Uint64>();
    final freePtr = calloc<Uint64>();
    try {
      final code = le_volume_space(pathPtr.cast(), totalPtr, freePtr);
      if (!EngineResult.fromCode(code).isOk) return null;
      return VolumeSpace(totalBytes: totalPtr.value, freeBytes: freePtr.value);
    } finally {
      calloc
        ..free(freePtr)
        ..free(totalPtr);
      malloc.free(pathPtr);
    }
  }

  @override
  EngineResult renderBegin(String captureDir) {
    _checkAlive();
    final dirPtr = captureDir.toNativeUtf8();
    try {
      return EngineResult.fromCode(
        le_perf_render_begin(_engine, dirPtr.cast()),
      );
    } finally {
      malloc.free(dirPtr);
    }
  }

  @override
  PerformanceRenderProgress renderPoll() {
    _checkAlive();
    final donePtr = calloc<Int32>();
    final progressPtr = calloc<Int32>();
    try {
      final result = le_perf_render_poll(
        _engine,
        donePtr,
        progressPtr,
        nullptr,
      );
      return PerformanceRenderProgress(
        done: donePtr.value != 0,
        progressPercent: progressPtr.value,
        failed: !EngineResult.fromCode(result).isOk,
      );
    } finally {
      calloc
        ..free(donePtr)
        ..free(progressPtr);
    }
  }

  @override
  List<PerformanceRenderTrackStatus> renderTrackStatuses() {
    _checkAlive();
    final countPtr = calloc<Int32>();
    final channelPtr = calloc<Int32>();
    final succeededPtr = calloc<Int32>();
    try {
      le_perf_render_poll(_engine, nullptr, nullptr, countPtr);
      final count = countPtr.value;
      if (count <= 0) return const [];
      final result = <PerformanceRenderTrackStatus>[];
      for (var i = 0; i < count; i++) {
        if (le_perf_render_track_status(_engine, i, channelPtr, succeededPtr) !=
            0) {
          continue;
        }
        result.add(
          PerformanceRenderTrackStatus(
            channel: channelPtr.value,
            succeeded: succeededPtr.value != 0,
          ),
        );
      }
      return result;
    } finally {
      calloc
        ..free(countPtr)
        ..free(channelPtr)
        ..free(succeededPtr);
    }
  }

  @override
  EngineResult renderCancel() {
    _checkAlive();
    return EngineResult.fromCode(le_perf_render_cancel(_engine));
  }

  @override
  EngineResult listeningCopyBegin(String captureDir, List<String> files) {
    _checkAlive();
    return using((arena) {
      final names = arena<Pointer<Char>>(files.length);
      for (final (i, file) in files.indexed) {
        names[i] = file.toNativeUtf8(allocator: arena).cast();
      }
      return EngineResult.fromCode(
        le_perf_loudness_begin(
          _engine,
          captureDir.toNativeUtf8(allocator: arena).cast(),
          names,
          files.length,
        ),
      );
    });
  }

  @override
  EngineResult? listeningCopyResult() {
    _checkAlive();
    return using((arena) {
      final done = arena<Int32>();
      final result = le_perf_loudness_poll(_engine, done);
      return done.value == 0 ? null : EngineResult.fromCode(result);
    });
  }

  @override
  void listeningCopyCancel() {
    _checkAlive();
    le_perf_loudness_cancel(_engine);
  }

  @override
  EngineResult remakeBegin(
    String captureDir, {
    required String spec,
    required String out,
  }) {
    _checkAlive();
    return using(
      (arena) => EngineResult.fromCode(
        le_perf_remake_begin(
          _engine,
          captureDir.toNativeUtf8(allocator: arena).cast(),
          spec.toNativeUtf8(allocator: arena).cast(),
          out.toNativeUtf8(allocator: arena).cast(),
        ),
      ),
    );
  }

  @override
  int remakeFrames() {
    _checkAlive();
    return using((arena) {
      final frames = arena<Uint64>();
      le_perf_remake_poll(_engine, nullptr, frames);
      return frames.value;
    });
  }

  @override
  EngineResult? remakeResult() {
    _checkAlive();
    return using((arena) {
      final done = arena<Int32>();
      final result = le_perf_remake_poll(_engine, done, nullptr);
      return done.value == 0 ? null : EngineResult.fromCode(result);
    });
  }

  @override
  void remakeCancel() {
    _checkAlive();
    le_perf_remake_cancel(_engine);
  }

  /// What [auditionStartFile] waits for before its one retry: longer than
  /// one audio block, so the voice has handed back the preview before last.
  /// A test that pumps the engine itself replaces it.
  @visibleForTesting
  Future<void> Function() auditionRetryWait = () =>
      Future<void>.delayed(const Duration(milliseconds: 30));

  /// Runs the audition's decode off the calling isolate ([Isolate.run]). A
  /// test replaces it to see that every decode goes through it.
  @visibleForTesting
  OffIsolateRunner offIsolate = Isolate.run;

  @override
  Future<AuditionStart> auditionStartFile(
    String path, {
    bool Function()? stillWanted,
  }) async {
    _checkAlive();
    final now = snapshot();
    final rate = now.sampleRate;
    if (rate <= 0) return const AuditionStart(result: EngineResult.notRunning);
    // It plays on every enabled output (#1305): with none, nothing would
    // sound, so it is refused before the decode.
    final device = (1 << now.outputChannels) - 1;
    if (now.outputEnabledMask & device == 0) {
      return const AuditionStart(result: EngineResult.invalid);
    }
    // The decode reads and converts up to two minutes of audio: never on the
    // calling (UI) isolate. The buffer crosses back as an address.
    final decoded = await _decodeAuditionOffIsolate(
      offIsolate,
      path,
      rate,
      kAuditionMaxSeconds * rate,
    );
    if (decoded.code != 0) {
      return AuditionStart(
        result: EngineResult.fromCode(decoded.code),
        sourceRate: decoded.sourceRate,
      );
    }
    final buffer = Pointer<le_backing_buffer>.fromAddress(decoded.address);
    if (_disposed) {
      le_backing_buffer_free(buffer);
      return const AuditionStart(result: EngineResult.invalid);
    }
    bool withdrawn() => stillWanted != null && !stillWanted();
    if (withdrawn()) {
      le_backing_buffer_free(buffer);
      return const AuditionStart(result: EngineResult.invalid, cancelled: true);
    }
    var result = EngineResult.fromCode(
      le_engine_audition_start(_engine, buffer),
    );
    if (result == EngineResult.notReady) {
      await auditionRetryWait();
      if (!_disposed && withdrawn()) {
        le_backing_buffer_free(buffer);
        return const AuditionStart(
          result: EngineResult.invalid,
          cancelled: true,
        );
      }
      result = _disposed
          ? EngineResult.invalid
          : EngineResult.fromCode(le_engine_audition_start(_engine, buffer));
    }
    if (result != EngineResult.ok) {
      // Refused: the buffer is still ours.
      le_backing_buffer_free(buffer);
      return AuditionStart(result: result, sourceRate: decoded.sourceRate);
    }
    return AuditionStart(
      result: result,
      frames: decoded.frames,
      rate: rate,
      sourceRate: decoded.sourceRate,
      truncated: decoded.truncated,
    );
  }

  @override
  Future<Float32List?> filePeaks(String path, {required int buckets}) async {
    if (buckets <= 0) return null;
    return await Isolate.run(() => _filePeaks(path, buckets));
  }

  @override
  EngineResult auditionStop() {
    _checkAlive();
    return EngineResult.fromCode(le_engine_audition_stop(_engine));
  }

  @override
  AuditionState auditionState() {
    _checkAlive();
    final out = calloc<le_audition_state>();
    try {
      if (le_engine_audition_state(_engine, out) != 0) {
        return const AuditionState();
      }
      final s = out.ref;
      return AuditionState(
        epoch: s.epoch,
        frames: s.frames,
        position: s.position,
        outputs: s.outputs,
      );
    } finally {
      calloc.free(out);
    }
  }

  /// Fills a native request from [request]; the caller frees `path`.
  void _fillRenderRequest(
    Pointer<le_render_request> native,
    RenderRequest request,
    Pointer<Utf8> path,
  ) {
    native.ref
      ..source_mask = request.sourceMask
      ..length_bars = request.lengthBars ?? 0
      ..tails = request.tails.index
      ..mix_fx = request.mixFx ? 1 : 0
      ..target = request.target.index
      ..path = path.cast()
      ..max_frames = request.maxFrames ?? 0;
  }

  @override
  RenderMeasurement measureRender(RenderRequest request) {
    _checkAlive();
    final native = calloc<le_render_request>();
    final plan = calloc<le_render_plan>();
    final path = request.path == null ? nullptr : request.path!.toNativeUtf8();
    try {
      _fillRenderRequest(native, request, path);
      final result = EngineResult.fromCode(
        le_engine_render_measure(_engine, native, plan),
      );
      if (!result.isOk) return (result: result, plan: null);
      final p = plan.ref;
      return (
        result: result,
        plan: RenderPlan(
          frames: p.frames,
          method: RenderMethod.fromCode(p.method),
          beatsMilli: p.beats_milli,
          tempoSet: p.tempo_set != 0,
          pluginTracks: renderTracksOfMask(p.plugin_mask),
          fadedTracks: renderTracksOfMask(p.faded_mask),
          pendingTracks: renderTracksOfMask(p.pending_mask),
          onceCutTracks: renderTracksOfMask(p.once_cut_mask),
        ),
      );
    } finally {
      if (path != nullptr) malloc.free(path);
      calloc
        ..free(native)
        ..free(plan);
    }
  }

  @override
  RenderAdmission beginRender(RenderRequest request) {
    _checkAlive();
    final native = calloc<le_render_request>();
    final job = calloc<Uint32>();
    final path = request.path == null ? nullptr : request.path!.toNativeUtf8();
    try {
      _fillRenderRequest(native, request, path);
      final result = EngineResult.fromCode(
        le_engine_render_begin(_engine, native, job),
      );
      return (result: result, job: result.isOk ? job.value : 0);
    } finally {
      if (path != nullptr) malloc.free(path);
      calloc
        ..free(native)
        ..free(job);
    }
  }

  @override
  RenderJobStatus? pollRender(int job) {
    _checkAlive();
    final state = calloc<Int32>();
    final permille = calloc<Int32>();
    final result = calloc<Int32>();
    try {
      final rc = le_engine_render_poll(_engine, job, state, permille, result);
      if (rc != 0) return null;
      return RenderJobStatus(
        state: RenderJobState.fromCode(state.value),
        permille: permille.value,
        failure: EngineResult.fromCode(result.value),
      );
    } finally {
      calloc
        ..free(state)
        ..free(permille)
        ..free(result);
    }
  }

  @override
  Float32List? copyRender(int job, {required int maxFrames}) {
    _checkAlive();
    if (maxFrames <= 0) return null;
    final out = calloc<Float>(maxFrames * 2);
    try {
      final frames = le_engine_render_copy(_engine, job, out, maxFrames);
      if (frames < 0) return null;
      return Float32List.fromList(out.asTypedList(frames * 2));
    } finally {
      calloc.free(out);
    }
  }

  @override
  EngineResult cancelRender(int job) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_render_cancel(_engine, job));
  }

  @override
  RequestAdmission bounce(BounceRequest request) {
    _checkAlive();
    final native = calloc<le_bounce_request>();
    try {
      return _admitBounce(
        topology: request.topology,
        laneFx: request.laneFx,
        trackFx: request.trackFx,
        send: (topology, laneFx, trackFx, receipt) {
          native.ref
            ..job = request.job
            ..destination = request.destination
            ..keep_sources = request.keepSources ? 1 : 0
            ..topology = topology
            ..lane_fx = laneFx
            ..lane_fx_count = request.laneFx.length
            ..track_fx = trackFx;
          return le_engine_bounce(_engine, native, receipt);
        },
      );
    } finally {
      calloc.free(native);
    }
  }

  @override
  RequestAdmission importAudio(ImportRequest request) {
    _checkAlive();
    final buffer = _ownedBuffer(request.audio);
    if (buffer == null) return (result: EngineResult.invalid, request: 0);
    final native = calloc<le_bounce_request>();
    try {
      return _admitBounce(
        topology: request.topology,
        laneFx: request.laneFx,
        trackFx: request.trackFx,
        send: (topology, laneFx, trackFx, receipt) {
          native.ref
            ..destination = request.destination
            ..topology = topology
            ..lane_fx = laneFx
            ..lane_fx_count = request.laneFx.length
            ..track_fx = trackFx
            ..buffer = buffer
            ..length_frames = request.lengthFrames
            ..bars = request.bars;
          return le_engine_bounce(_engine, native, receipt);
        },
      );
    } finally {
      calloc.free(native);
    }
  }

  @override
  RequestAdmission recoverBounce(BounceRecovery request) {
    _checkAlive();
    final native = calloc<le_bounce_recover_request>();
    try {
      return _admitBounce(
        topology: request.topology,
        laneFx: request.laneFx,
        trackFx: request.trackFx,
        send: (topology, laneFx, trackFx, receipt) {
          native.ref
            ..destination = request.destination
            ..redo = request.redo ? 1 : 0
            ..topology = topology
            ..lane_fx = laneFx
            ..lane_fx_count = request.laneFx.length
            ..track_fx = trackFx;
          return le_engine_bounce_recover(_engine, native, receipt);
        },
      );
    } finally {
      calloc.free(native);
    }
  }

  /// Marshals what a Bounce and its recovery share, then sends it.
  RequestAdmission _admitBounce({
    required EngineMixSettings? topology,
    required List<FxRecipe> laneFx,
    required FxRecipe? trackFx,
    required int Function(
      Pointer<le_mix_settings> topology,
      Pointer<le_fx_recipe> laneFx,
      Pointer<le_fx_recipe> trackFx,
      Pointer<Uint64> receipt,
    )
    send,
  }) {
    const refused = (result: EngineResult.invalid, request: 0);
    if (!(topology?.isValid ?? true) || laneFx.length > LE_MAX_LANES) {
      return refused;
    }
    final mix = topology == null
        ? nullptr.cast<le_mix_settings>()
        : calloc<le_mix_settings>();
    final lanes = laneFx.isEmpty
        ? nullptr.cast<le_fx_recipe>()
        : calloc<le_fx_recipe>(laneFx.length);
    final track = trackFx == null
        ? nullptr.cast<le_fx_recipe>()
        : calloc<le_fx_recipe>();
    final receipt = calloc<Uint64>();
    try {
      if (topology != null) _writeMix(mix.ref, topology);
      for (final (lane, recipe) in laneFx.indexed) {
        if (!_writeFxRecipe(lanes[lane], recipe)) return refused;
      }
      if (trackFx != null && !_writeFxRecipe(track.ref, trackFx)) {
        return refused;
      }
      final result = EngineResult.fromCode(send(mix, lanes, track, receipt));
      return (result: result, request: result.isOk ? receipt.value : 0);
    } finally {
      if (mix != nullptr) calloc.free(mix);
      if (lanes != nullptr) calloc.free(lanes);
      if (track != nullptr) calloc.free(track);
      calloc.free(receipt);
    }
  }

  @override
  BounceGroup? bounceGroup({required int channel, required bool redo}) {
    _checkAlive();
    final out = calloc<le_bounce_group>();
    try {
      final rc = le_engine_bounce_group(_engine, channel, redo ? 1 : 0, out);
      if (rc != 0) return null;
      return BounceGroup(
        destination: out.ref.destination,
        sources: renderTracksOfMask(out.ref.source_mask),
        whole: out.ref.whole != 0,
      );
    } finally {
      calloc.free(out);
    }
  }

  @override
  EngineResult withdrawBounce({required int channel}) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_bounce_withdraw(_engine, channel));
  }

  // ---- InstrumentHost (#1197) ----

  /// The catalogue never changes for a build, so it is read once.
  SynthCatalogue? _catalogue;

  @override
  SynthCatalogue synthCatalogue() => _catalogue ??= readSynthCatalogue();

  @override
  EngineResult setInstrument({
    required int slot,
    required int? patch,
    List<double>? params,
  }) {
    _checkAlive();
    if (params != null && params.length != kSynthFamilyParams) {
      return EngineResult.invalid;
    }
    final paramsPtr = params == null
        ? nullptr
        : calloc<Float>(kSynthFamilyParams);
    try {
      if (params != null) {
        for (var p = 0; p < kSynthFamilyParams; p++) {
          paramsPtr[p] = params[p];
        }
      }
      return EngineResult.fromCode(
        le_engine_set_instrument(_engine, slot, patch ?? -1, paramsPtr),
      );
    } finally {
      if (paramsPtr != nullptr) calloc.free(paramsPtr);
    }
  }

  @override
  EngineResult setInstrumentParam({
    required int slot,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_instrument_param(_engine, slot, param, value),
    );
  }

  @override
  List<double> instrumentDeviceDefaults(InstrumentDevice device) {
    final count = device.params;
    final out = calloc<Float>(count);
    try {
      final rc = le_inst_device_defaults(device.id, out, count);
      if (rc != 0) throw StateError('no defaults for ${device.name}: $rc');
      return List.unmodifiable(out.asTypedList(count));
    } finally {
      calloc.free(out);
    }
  }

  @override
  EngineResult setInstrumentDevice({
    required int slot,
    required InstrumentDevice device,
    required List<double> values,
  }) {
    _checkAlive();
    if (values.length != device.params) return EngineResult.invalid;
    final valuesPtr = calloc<Float>(values.length);
    try {
      for (var p = 0; p < values.length; p++) {
        valuesPtr[p] = values[p];
      }
      return EngineResult.fromCode(
        le_engine_set_instrument_device(_engine, slot, device.id, valuesPtr),
      );
    } finally {
      calloc.free(valuesPtr);
    }
  }

  @override
  EngineResult setInstrumentDeviceParam({
    required int slot,
    required int param,
    required double value,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_set_instrument_device_param(_engine, slot, param, value),
    );
  }

  @override
  EngineResult setInstrumentDeviceParams({
    required int slot,
    required InstrumentDevice device,
    required List<double> values,
  }) {
    _checkAlive();
    if (values.length != device.params) return EngineResult.invalid;
    final valuesPtr = calloc<Float>(values.length);
    try {
      for (var p = 0; p < values.length; p++) {
        valuesPtr[p] = values[p];
      }
      return EngineResult.fromCode(
        le_engine_set_instrument_device_params(_engine, slot, valuesPtr),
      );
    } finally {
      calloc.free(valuesPtr);
    }
  }

  @override
  List<double> instrumentEffectDefaults(InstrumentEffect effect) {
    final count = effect.params;
    final out = calloc<Float>(count);
    try {
      final rc = le_inst_fx_defaults(effect.id, out, count);
      if (rc != 0) throw StateError('no defaults for ${effect.name}: $rc');
      return List.unmodifiable(out.asTypedList(count));
    } finally {
      calloc.free(out);
    }
  }

  @override
  EngineResult setInstrumentEffects({
    required int slot,
    required List<InstrumentEffectValues> effects,
  }) {
    _checkAlive();
    if (effects.any((e) => !e.isComplete)) return EngineResult.invalid;
    return _setEffects(slot, null, effects);
  }

  @override
  bool instrumentSoundFits(int bytes) {
    _checkAlive();
    return le_engine_instrument_sound_fits(_engine, bytes) != 0;
  }

  @override
  int instrumentEffectsBytes(List<InstrumentEffectValues> effects) {
    _checkAlive();
    if (effects.any((e) => !e.isComplete)) return 0;
    return _withEffects(
      effects,
      (ids, values, sounds) => le_engine_instrument_effects_bytes(
        _engine,
        ids,
        effects.length,
        values,
        sounds,
      ),
    );
  }

  @override
  int instrumentRackBytes(List<InstrumentRackChain> chains) {
    _checkAlive();
    return chains.fold(
      0,
      (sum, chain) =>
          sum +
          le_engine_instrument_device_bytes(
            chain.device?.id ?? LE_INST_DEVICE_NONE,
          ) +
          instrumentEffectsBytes(chain.effects) +
          chain.sampleBytes,
    );
  }

  /// Hands [effects] to [slot], or to chain [chain] of the rack begun on it.
  EngineResult _setEffects(
    int slot,
    int? chain,
    List<InstrumentEffectValues> effects,
  ) => EngineResult.fromCode(
    _withEffects(
      effects,
      (ids, values, sounds) => chain == null
          ? le_engine_set_instrument_effects(
              _engine,
              slot,
              ids,
              effects.length,
              values,
              sounds,
            )
          : le_engine_set_rack_chain_effects(
              _engine,
              slot,
              chain,
              ids,
              effects.length,
              values,
              sounds,
            ),
    ),
  );

  /// What [call] returns for [effects], in native memory until it does.
  static int _withEffects(
    List<InstrumentEffectValues> effects,
    int Function(Pointer<Int32>, Pointer<Float>, Pointer<le_inst_fx_sound>)
    call,
  ) => using((arena) {
    final values = [for (final e in effects) ...e.values];
    final idsPtr = arena<Int32>(effects.length + 1);
    final valuesPtr = arena<Float>(values.length + 1);
    final soundsPtr = arena<le_inst_fx_sound>(effects.length + 1);
    for (final (i, e) in effects.indexed) {
      idsPtr[i] = e.effect.id;
      if (e.sound case final sound?) {
        final samples = arena<Float>(sound.samples.length + 1);
        samples.asTypedList(sound.samples.length).setAll(0, sound.samples);
        soundsPtr[i]
          ..samples = samples
          ..frames = sound.frames
          ..channels = sound.channels
          ..sample_rate = sound.sampleRate;
      }
    }
    valuesPtr.asTypedList(values.length).setAll(0, values);
    return call(idsPtr, valuesPtr, soundsPtr);
  });

  @override
  EngineResult setInstrumentEffectParams({
    required int slot,
    required int index,
    required InstrumentEffectValues values,
  }) {
    _checkAlive();
    if (!values.isComplete) return EngineResult.invalid;
    final valuesPtr = calloc<Float>(values.values.length);
    try {
      valuesPtr.asTypedList(values.values.length).setAll(0, values.values);
      return EngineResult.fromCode(
        le_engine_set_instrument_effect_params(
          _engine,
          slot,
          index,
          values.effect.id,
          valuesPtr,
        ),
      );
    } finally {
      calloc.free(valuesPtr);
    }
  }

  @override
  EngineResult setInstrumentWavetable({
    required int slot,
    required int oscillator,
    required Float32List samples,
  }) {
    _checkAlive();
    if (samples.length % kWavetableFrame != 0 ||
        samples.length > kWavetableFrame * kWavetableFramesMax) {
      return EngineResult.invalid;
    }
    return _setWavetable(slot, _ownInstrument, oscillator, samples);
  }

  /// The chain that stands for a slot's own instrument.
  static const int _ownInstrument = -1;

  EngineResult _setWavetable(
    int slot,
    int chain,
    int oscillator,
    Float32List samples,
  ) {
    final frames = samples.length ~/ kWavetableFrame;
    final samplesPtr = calloc<Float>(samples.isEmpty ? 1 : samples.length);
    try {
      samplesPtr.asTypedList(samples.length).setAll(0, samples);
      return EngineResult.fromCode(
        le_engine_set_instrument_wavetable(
          _engine,
          slot,
          chain,
          oscillator,
          samplesPtr,
          frames,
        ),
      );
    } finally {
      calloc.free(samplesPtr);
    }
  }

  @override
  EngineResult setInstrumentSamples({
    required int slot,
    required List<InstrumentSampleZone> zones,
  }) {
    _checkAlive();
    if (zones.length > kSamplerZonesMax || zones.any((z) => !z.isValid)) {
      return EngineResult.invalid;
    }
    return _setSamples(slot, _ownInstrument, zones);
  }

  EngineResult _setSamples(
    int slot,
    int chain,
    List<InstrumentSampleZone> zones,
  ) {
    final begun = EngineResult.fromCode(
      le_engine_begin_instrument_samples(_engine, slot, chain),
    );
    if (begun != EngineResult.ok) return begun;
    final settings = calloc<Float>(kSamplerZoneSettings);
    // The zone each sample was copied for: the others that play it share it.
    final copied = <_SampleKey, int>{};
    try {
      for (final (at, zone) in zones.indexed) {
        settings.asTypedList(kSamplerZoneSettings).setAll(0, zone.settings);
        final of = copied.putIfAbsent(
          _keyOf(zone.int16, zone.float32, zone.channels, zone.sampleRate),
          () => at,
        );
        final added = of == at
            ? _addSampleZone(slot, chain, zone, settings)
            : _shareSampleZone(slot, chain, zone, settings, of);
        if (added != EngineResult.ok) return added;
      }
    } finally {
      calloc.free(settings);
    }
    return EngineResult.fromCode(
      le_engine_commit_instrument_samples(_engine, slot, chain),
    );
  }

  EngineResult _addSampleZone(
    int slot,
    int chain,
    InstrumentSampleZone zone,
    Pointer<Float> settings,
  ) {
    final int16 = zone.int16;
    final float32 = zone.float32;
    final markerCount = zone.markers.length;
    final markers = markerCount == 0 ? nullptr : calloc<Int32>(markerCount);
    Pointer<Int16> intData = nullptr;
    Pointer<Float> floatData = nullptr;
    final arena = Arena();
    try {
      if (markerCount > 0) {
        markers.asTypedList(markerCount).setAll(0, zone.markers);
      }
      if (int16 != null) {
        intData = calloc<Int16>(int16.length);
        intData.asTypedList(int16.length).setAll(0, int16);
      } else {
        floatData = calloc<Float>(float32!.length);
        floatData.asTypedList(float32.length).setAll(0, float32);
      }
      return EngineResult.fromCode(
        le_engine_add_instrument_sample(
          _engine,
          slot,
          chain,
          settings,
          intData,
          floatData,
          zone.frames,
          zone.channels,
          zone.sampleRate,
          markers,
          markerCount,
          zone.warp == null ? nullptr : _warpOf(zone.warp!, arena),
        ),
      );
    } finally {
      arena.releaseAll();
      if (markers != nullptr) calloc.free(markers);
      if (intData != nullptr) calloc.free(intData);
      if (floatData != nullptr) calloc.free(floatData);
    }
  }

  /// Adds [zone], which plays the sample of the zone added as number [of].
  EngineResult _shareSampleZone(
    int slot,
    int chain,
    InstrumentSampleZone zone,
    Pointer<Float> settings,
    int of,
  ) => using(
    (arena) => EngineResult.fromCode(
      le_engine_share_instrument_sample(
        _engine,
        slot,
        chain,
        settings,
        of,
        _markersOf(zone.markers, arena),
        zone.markers.length,
        zone.warp == null ? nullptr : _warpOf(zone.warp!, arena),
      ),
    ),
  );

  static _SampleKey _keyOf(
    Int16List? int16,
    Float32List? float32,
    int channels,
    double rate,
  ) => (sample: int16 ?? float32! as List<num>, channels: channels, rate: rate);

  static Pointer<Int32> _markersOf(List<int> markers, Arena arena) {
    if (markers.isEmpty) return nullptr;
    final native = arena<Int32>(markers.length);
    native.asTypedList(markers.length).setAll(0, markers);
    return native;
  }

  /// [warp] for the engine, which copies it, in [arena]'s memory.
  static Pointer<le_sampler_warp> _warpOf(
    InstrumentSampleWarp warp,
    Arena arena,
  ) {
    final points = warp.frames.length;
    final onsets = warp.onsets.length;
    final native = arena<le_sampler_warp>();
    native.ref
      ..mode = warp.mode.index
      ..repeat = warp.repeat.index
      ..grid = warp.grid
      ..envelope = warp.envelope
      ..point_count = points
      ..frames = arena<Double>(points)
      ..beats = arena<Double>(points)
      ..onsets = onsets == 0 ? nullptr : arena<Int32>(onsets)
      ..onset_count = onsets;
    native.ref.frames.asTypedList(points).setAll(0, warp.frames);
    native.ref.beats.asTypedList(points).setAll(0, warp.beats);
    if (onsets > 0) {
      native.ref.onsets.asTypedList(onsets).setAll(0, warp.onsets);
    }
    return native;
  }

  @override
  EngineResult setPadSamples({
    required int slot,
    required InstrumentDevice device,
    required List<PadSample> samples,
  }) {
    _checkAlive();
    if (samples.length > kPadsMax || samples.any((s) => !s.isValid)) {
      return EngineResult.invalid;
    }
    return _setPads(device, slot, _ownInstrument, samples);
  }

  EngineResult _setPads(
    InstrumentDevice device,
    int slot,
    int chain,
    List<PadSample> samples,
  ) {
    final begun = EngineResult.fromCode(
      le_engine_begin_pad_samples(_engine, device.id, slot, chain),
    );
    if (begun != EngineResult.ok) return begun;
    // The pad each sample was copied for: the others that play it share it.
    final copied = <_SampleKey, int>{};
    for (final sample in samples) {
      final key = _keyOf(
        sample.int16,
        sample.float32,
        sample.channels,
        sample.sampleRate.toDouble(),
      );
      final of = copied[key];
      // A pad given two samples plays the last, so it lends the first no more.
      copied
        ..removeWhere((_, pad) => pad == sample.pad)
        ..putIfAbsent(key, () => sample.pad);
      final added = of == null
          ? _addPadSample(device, slot, chain, sample)
          : _sharePadSample(device, slot, chain, sample, of);
      if (added != EngineResult.ok) return added;
    }
    return EngineResult.fromCode(
      le_engine_commit_pad_samples(_engine, device.id, slot, chain),
    );
  }

  /// Gives [sample]'s pad the sample pad [of] was given.
  EngineResult _sharePadSample(
    InstrumentDevice device,
    int slot,
    int chain,
    PadSample sample,
    int of,
  ) => using((arena) {
    final settings = le_pad_sample_setting.LE_PAD_SAMPLE_SETTINGS.value;
    final zone = arena<Double>(settings);
    zone.asTypedList(settings).setAll(0, _padSettings(sample));
    return EngineResult.fromCode(
      le_engine_share_pad_sample(
        _engine,
        device.id,
        slot,
        chain,
        zone,
        of,
        _markersOf(sample.markers, arena),
        sample.markers.length,
      ),
    );
  });

  /// [sample]'s settings, in the native `le_pad_sample_setting` order.
  static List<double> _padSettings(PadSample sample) => [
    sample.pad.toDouble(),
    sample.start,
    sample.end,
  ];

  EngineResult _addPadSample(
    InstrumentDevice device,
    int slot,
    int chain,
    PadSample sample,
  ) {
    final int16 = sample.int16;
    final float32 = sample.float32;
    final markerCount = sample.markers.length;
    final settings = le_pad_sample_setting.LE_PAD_SAMPLE_SETTINGS.value;
    final zone = calloc<Double>(settings);
    final markers = markerCount == 0 ? nullptr : calloc<Int32>(markerCount);
    Pointer<Int16> intData = nullptr;
    Pointer<Float> floatData = nullptr;
    try {
      zone.asTypedList(settings).setAll(0, _padSettings(sample));
      if (markerCount > 0) {
        markers.asTypedList(markerCount).setAll(0, sample.markers);
      }
      if (int16 != null) {
        intData = calloc<Int16>(int16.length);
        intData.asTypedList(int16.length).setAll(0, int16);
      } else {
        floatData = calloc<Float>(float32!.length);
        floatData.asTypedList(float32.length).setAll(0, float32);
      }
      return EngineResult.fromCode(
        le_engine_add_pad_sample(
          _engine,
          device.id,
          slot,
          chain,
          zone,
          intData,
          floatData,
          sample.frames,
          sample.channels,
          sample.sampleRate,
          markers,
          markerCount,
        ),
      );
    } finally {
      calloc.free(zone);
      if (markers != nullptr) calloc.free(markers);
      if (intData != nullptr) calloc.free(intData);
      if (floatData != nullptr) calloc.free(floatData);
    }
  }

  @override
  EngineResult setInstrumentRack({
    required int slot,
    required List<InstrumentRackChain> chains,
  }) {
    _checkAlive();
    if (chains.any((chain) => !chain.isValid)) return EngineResult.invalid;
    var result = EngineResult.fromCode(
      le_engine_begin_instrument_rack(_engine, slot),
    );
    for (final chain in chains) {
      if (!result.isOk) return result;
      result = _addRackChain(slot, chain);
    }
    if (!result.isOk) return result;
    return EngineResult.fromCode(
      le_engine_commit_instrument_rack(_engine, slot),
    );
  }

  /// Adds [chain] to the rack begun on [slot], with all it plays.
  EngineResult _addRackChain(int slot, InstrumentRackChain chain) {
    final native = calloc<le_inst_chain>();
    final values = calloc<Float>(chain.values.length + 1);
    final int at;
    try {
      values.asTypedList(chain.values.length).setAll(0, chain.values);
      native.ref
        ..rack = chain.rack ?? -1
        ..device = chain.device?.id ?? LE_INST_DEVICE_NONE
        ..is_return = chain.device == null ? 1 : 0
        ..pad_note = chain.pad?.note ?? -1
        ..play_note = chain.pad?.plays ?? 0
        ..choke = chain.pad?.choke ?? 0
        ..out = chain.out ?? -1
        ..modulation = chain.modulation ?? -1
        ..pressure = chain.pressure ?? -1
        ..slide = chain.slide ?? -1;
      for (final (range, to) in [
        (chain.keys, native.ref.key),
        (chain.velocities, native.ref.velocity),
      ]) {
        to
          ..lo = range.low
          ..hi = range.high
          ..fade_lo = range.fadeLow
          ..fade_hi = range.fadeHigh;
      }
      for (final (i, gain) in chain.sends.indexed) {
        native.ref.send[i] = gain;
      }
      at = le_engine_add_rack_chain(_engine, slot, native, values);
    } finally {
      calloc
        ..free(native)
        ..free(values);
    }
    if (at < 0) return EngineResult.fromCode(at);
    var result = _setEffects(slot, at, chain.effects);
    if (chain.noteEffects.isNotEmpty && result.isOk) {
      result = _setNoteEffects(slot, at, chain.noteEffects);
    }
    if (chain.zones.isNotEmpty && result.isOk) {
      result = _setSamples(slot, at, chain.zones);
    }
    if (chain.samples.isNotEmpty && result.isOk) {
      result = _setPads(chain.device!, slot, at, chain.samples);
    }
    for (final (osc, table) in chain.wavetables.indexed) {
      if (table.isEmpty || !result.isOk) continue;
      result = _setWavetable(slot, at, osc, table);
    }
    return result;
  }

  EngineResult _setNoteEffects(
    int slot,
    int chain,
    List<InstrumentNoteEffectValues> effects,
  ) {
    final values = [for (final effect in effects) ...effect.values];
    final ids = calloc<Int32>(effects.length);
    final native = calloc<Float>(values.length);
    try {
      ids
          .asTypedList(effects.length)
          .setAll(0, effects.map((each) => each.effect.id));
      native.asTypedList(values.length).setAll(0, values);
      return EngineResult.fromCode(
        le_engine_set_rack_chain_note_effects(
          _engine,
          slot,
          chain,
          ids,
          effects.length,
          native,
        ),
      );
    } finally {
      calloc
        ..free(ids)
        ..free(native);
    }
  }

  @override
  EngineResult setNotesRoom(int nsPerFrame) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_set_notes_room(_engine, nsPerFrame));
  }

  @override
  EngineResult resetInstrument(int slot) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_reset_instrument(_engine, slot));
  }

  @override
  EngineResult instrumentNoteOn({
    required int slot,
    required int origin,
    required int note,
    required int velocity,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_instrument_note_on(_engine, slot, origin, note, velocity),
    );
  }

  @override
  EngineResult instrumentChordOn({
    required int slot,
    required int origin,
    required List<int> notes,
    required int velocity,
  }) {
    _checkAlive();
    if (notes.isEmpty || notes.length > kMaxChordNotes) {
      return EngineResult.invalid;
    }
    final notesPtr = calloc<Int32>(notes.length);
    try {
      for (var n = 0; n < notes.length; n++) {
        notesPtr[n] = notes[n];
      }
      return EngineResult.fromCode(
        le_engine_instrument_chord_on(
          _engine,
          slot,
          origin,
          notesPtr,
          notes.length,
          velocity,
        ),
      );
    } finally {
      calloc.free(notesPtr);
    }
  }

  @override
  EngineResult instrumentRelease(int origin) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_instrument_note_off(_engine, origin),
    );
  }

  @override
  EngineResult instrumentSustain({
    required int slot,
    required int origin,
    required bool on,
  }) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_instrument_sustain(_engine, slot, origin, on ? 1 : 0),
    );
  }

  @override
  EngineResult setInstrumentRoutes(List<InstrumentRoute> routes) {
    _checkAlive();
    if (routes.length > kMaxInstruments) return EngineResult.invalid;
    final table = calloc<le_inst_routes>();
    try {
      writeInstrumentRoutes(table.ref, routes);
      return EngineResult.fromCode(
        le_engine_set_instrument_routes(_engine, table),
      );
    } finally {
      calloc.free(table);
    }
  }

  // ---- MidiInputSink ----

  @override
  EngineResult attachMidiInput(MidiCaptureHandle capture, {required int port}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_attach_midi_input(_engine, capture.pointer, port),
    );
  }

  @override
  EngineResult detachMidiInput(int port) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_detach_midi_input(_engine, port));
  }

  // ---- ClockSync ----

  /// The requests the engine accepted: it numbers them from 1.
  int _clockRequests = 0;

  @override
  RequestAdmission setClockSync(ClockSyncVector settings) {
    _checkAlive();
    final result = EngineResult.fromCode(
      le_engine_set_clock_sync(
        _engine,
        settings.sourcePort ?? -1,
        settings.followTransport ? 1 : 0,
        settings.lossPolicy.index,
      ),
    );
    if (!result.isOk) return (result: result, request: 0);
    return (result: result, request: ++_clockRequests);
  }

  @override
  EngineResult attachMidiOutput(MidiOutputHandle output, {required int slot}) {
    _checkAlive();
    return EngineResult.fromCode(
      le_engine_attach_midi_out(_engine, slot, output.pointer),
    );
  }

  @override
  EngineResult detachMidiOutput(int slot) {
    _checkAlive();
    return EngineResult.fromCode(le_engine_detach_midi_out(_engine, slot));
  }

  @override
  EngineResult setClockOutput(int slot, ClockOutputConfig config) {
    _checkAlive();
    final sent = EngineResult.fromCode(
      le_engine_set_clock_output(
        _engine,
        slot,
        config.clock ? 1 : 0,
        config.playStop ? 1 : 0,
        config.offsetMs,
      ),
    );
    if (!sent.isOk) return sent;
    return EngineResult.fromCode(
      le_engine_set_midi_thru(_engine, slot, config.thru ? 1 : 0),
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    le_engine_destroy(_engine);
    calloc
      ..free(_telemetryPtr)
      ..free(_fxWorkersPtr)
      ..free(_snapshotPtr)
      ..free(_trackPtr)
      ..free(_lanePtr)
      ..free(_cachesPtr)
      ..free(_vizPtr);
  }
}

/// A device-free [NativeAudioEngine] for deterministic tests.
///
/// [start] only CONFIGURES the native engine — no audio device is opened —
/// and [pump] drives the same block processor the real device callback runs
/// (`le_engine_process`), exactly like the native test suite pumps it. Every
/// other call (record/undo/effects/snapshot/…) is the production FFI path on
/// the same handle, so a test harness exercises the real engine end to end
/// with fully controlled time. Lives here (not a test helper file) because it
/// needs the engine handle the production class keeps private —
/// exported from the package barrel like the mock engine.
class PumpedNativeEngine extends NativeAudioEngine {
  /// Creates a [PumpedNativeEngine]. The library is the package's code
  /// asset, which every `flutter test` run builds (hook/build.dart).
  new();

  /// Runs once, during the next [snapshot], between its header read and its
  /// first track read, then clears itself: how a test interleaves a native
  /// publication with one snapshot.
  void Function()? betweenSnapshotReads;

  @override
  void didReadSnapshotHeader() {
    final callback = betweenSnapshotReads;
    betweenSnapshotReads = null;
    callback?.call();
  }

  int _sampleRate = 48000;
  int _inputChannels = 1;
  int _outputChannels = 1;

  /// Configures the engine (tracks/buffers/sample rate) WITHOUT opening a
  /// device. The engine is then fully drivable via [pump].
  @override
  EngineResult start(EngineConfig config) {
    _checkAlive();
    _sampleRate =
        simulatedSampleRate ??
        (config.sampleRate > 0 ? config.sampleRate : 48000);
    _inputChannels = config.inputChannels > 0 ? config.inputChannels : 1;
    _outputChannels = config.outputChannels > 0 ? config.outputChannels : 1;
    return EngineResult.fromCode(
      le_engine_configure(
        _engine,
        _sampleRate,
        _inputChannels,
        _outputChannels,
        config.maxLoopFrames,
      ),
    );
  }

  /// No device to stop; the configuration (and all content) stays live.
  @override
  EngineResult stop() => EngineResult.ok;

  bool _deviceLost = false;

  /// When set, what [enumerateDevices] reports instead of the host's devices:
  /// a device-free harness drives a pinned-device reconnect by unplugging and
  /// re-plugging this list.
  List<AudioDevice>? simulatedDevices;

  @override
  List<AudioDevice> enumerateDevices() {
    final simulated = simulatedDevices;
    if (simulated != null) {
      _checkAlive();
      return List.unmodifiable(simulated);
    }
    return super.enumerateDevices();
  }

  /// When set, the sample rate the simulated device negotiates on [start]
  /// and [reopen] regardless of the requested one — the way a real interface
  /// that switched its clock while unplugged comes back at another rate.
  int? simulatedSampleRate;

  /// Rehearses a device loss: the next [snapshot] reports the device absent
  /// (as the backend's device-lost notification would) until [reopen]
  /// succeeds. The engine itself keeps running the pump — there is no device
  /// to lose — so a caller's reconnect path (stop, then reopen) can be driven
  /// end to end without hardware.
  void simulateDeviceLoss() {
    _checkAlive();
    _deviceLost = true;
    le_engine_mark_device_lost(_engine);
  }

  /// The device-free twin of [NativeAudioEngine.reopen]: the same retention
  /// decision, material settle and runtime reset through
  /// `le_engine_reopen_configured`, with [config]'s shape standing in for the
  /// negotiated device parameters. Clears a pending [simulateDeviceLoss].
  @override
  ReopenResult reopen(EngineConfig config) {
    _checkAlive();
    final sampleRate =
        simulatedSampleRate ??
        (config.sampleRate > 0 ? config.sampleRate : 48000);
    final inputs = config.inputChannels > 0 ? config.inputChannels : 1;
    final outputs = config.outputChannels > 0 ? config.outputChannels : 1;
    final outcomePtr = calloc<Int32>();
    final droppedPtr = calloc<Int32>();
    try {
      outcomePtr.value = 0;
      droppedPtr.value = 0;
      final result = EngineResult.fromCode(
        le_engine_reopen_configured(
          _engine,
          sampleRate,
          inputs,
          outputs,
          config.maxLoopFrames,
          outcomePtr,
          droppedPtr,
        ),
      );
      if (result.isOk) {
        _sampleRate = sampleRate;
        _inputChannels = inputs;
        _outputChannels = outputs;
        _deviceLost = false;
      }
      return (
        result: result,
        outcome: ReopenOutcome.fromCode(outcomePtr.value),
        droppedTracks: droppedPtr.value,
        openedRate: result.isOk ? sampleRate : 0,
      );
    } finally {
      calloc
        ..free(outcomePtr)
        ..free(droppedPtr);
    }
  }

  /// Processes [frames] frames of constant [input] through the engine's block
  /// processor — the audio callback, minus the device. `frames == 0` still
  /// drains the command/event rings and advances per-block maintenance (the
  /// native suites' `drain` idiom). Buffers are sized `frames * channels`
  /// because the native side treats input/output as interleaved across the
  /// engine's configured channel counts (set in [start]); `input` is
  /// broadcast as a constant across every input channel.
  void pump({int frames = 512, double input = 0, Float32List? output}) {
    _checkAlive();
    if (frames < 0) return;
    final inPtr = calloc<Float>(frames == 0 ? 1 : frames * _inputChannels);
    final outPtr = calloc<Float>(frames == 0 ? 1 : frames * _outputChannels);
    try {
      for (var i = 0; i < frames * _inputChannels; i++) {
        inPtr[i] = input;
      }
      le_engine_process(_engine, outPtr, inPtr, frames);
      // A test that reads what the engine played passes [output]: the block's
      // interleaved frames, as many as fit.
      if (output != null) {
        final n = frames * _outputChannels;
        output.setRange(
          0,
          n < output.length ? n : output.length,
          outPtr.asTypedList(n == 0 ? 1 : n),
        );
      }
    } finally {
      calloc
        ..free(inPtr)
        ..free(outPtr);
    }
  }

  /// The pump reports a live, present "device": without this the repository's
  /// reconnect supervisor would read the never-started engine as a lost
  /// device and stop/start it mid-test, resetting every track. Only
  /// [simulateDeviceLoss] makes it read absent, until the next [reopen].
  @override
  EngineSnapshot snapshot() {
    final s = super.snapshot();
    return s.copyWith(
      isRunning: true,
      devicePresent: !_deviceLost,
      sampleRate: s.sampleRate > 0 ? s.sampleRate : _sampleRate,
    );
  }
}

/// A [PluginSlotHandle] wrapping the native `le_plugin_slot*`. The pointer is
/// owned by the engine (freed when the slot is cleared / the engine is
/// disposed); this is only a token, never freed here.
@immutable
class _NativePluginSlotHandle implements PluginSlotHandle {
  const new(this.pointer);

  /// The opaque native slot pointer.
  final Pointer<le_plugin_slot> pointer;

  @override
  bool operator ==(Object other) =>
      other is _NativePluginSlotHandle && other.pointer == pointer;

  @override
  int get hashCode => pointer.hashCode;
}

/// How [NativeAudioEngine.offIsolate] runs a computation: [Isolate.run]'s
/// shape.
typedef OffIsolateRunner = Future<R> Function<R>(
  FutureOr<R> Function() computation,
);

/// Runs [_decodeAudition] through [run]. A top-level function, so the
/// closure sent to the isolate captures only these values and never the
/// caller's scope (which may hold objects that cannot cross isolates).
Future<({int code, int address, int frames, int sourceRate, bool truncated})>
_decodeAuditionOffIsolate(
  OffIsolateRunner run,
  String path,
  int rate,
  int maxFrames,
) => run(() => _decodeAudition(path, rate, maxFrames));

/// Decodes at most [maxFrames] frames of the preview at [path] at [rate],
/// a bounded read of the app's one decoder (`le_backing_decode_file`). Runs
/// inside `Isolate.run` and hands the buffer back as an address the caller
/// owns.
({int code, int address, int frames, int sourceRate, bool truncated})
_decodeAudition(String path, int rate, int maxFrames) {
  final out = calloc<Pointer<le_backing_buffer>>();
  final info = calloc<le_backing_decode_info>();
  final cPath = path.toNativeUtf8();
  try {
    final code = le_backing_decode_file(
      cPath.cast(),
      rate,
      0,
      maxFrames,
      out,
      info,
    );
    return (
      code: code,
      address: code == 0 ? out.value.address : 0,
      frames: code == 0 ? le_backing_buffer_frames(out.value) : 0,
      sourceRate: info.ref.source_rate,
      truncated: info.ref.truncated != 0,
    );
  } finally {
    calloc
      ..free(out)
      ..free(info);
    malloc.free(cPath);
  }
}

/// Runs [_readInterfaceInputs] through [run]: the read reaches the USB
/// device, so never on the calling (UI) isolate. Top-level, so the closure
/// captures only these values.
Future<InterfaceInputsInfo> _readInterfaceInputsOffIsolate(
  OffIsolateRunner run,
  String captureDeviceId,
) => run(() => _readInterfaceInputs(captureDeviceId));

/// Runs [_setInterfaceInput] through [run], as
/// [_readInterfaceInputsOffIsolate] does.
Future<int> _setInterfaceInputOffIsolate(
  OffIsolateRunner run,
  String captureDeviceId,
  int control,
  int index,
  int value,
) => run(() => _setInterfaceInput(captureDeviceId, control, index, value));

/// Reads the interface's input switches (`le_interface_inputs_read`). Runs
/// inside `Isolate.run`.
InterfaceInputsInfo _readInterfaceInputs(String captureDeviceId) {
  final out = calloc<le_interface_inputs>();
  final uid = captureDeviceId.isEmpty
      ? nullptr
      : captureDeviceId.toNativeUtf8().cast<Char>();
  try {
    le_interface_inputs_read(uid, out);
    return InterfaceInputsInfo.fromNative(out);
  } finally {
    calloc.free(out);
    if (uid != nullptr) malloc.free(uid);
  }
}

/// Sets one switch (`le_interface_input_set`); returns its le_result.
int _setInterfaceInput(
  String captureDeviceId,
  int control,
  int index,
  int value,
) {
  final uid = captureDeviceId.isEmpty
      ? nullptr
      : captureDeviceId.toNativeUtf8().cast<Char>();
  try {
    return le_interface_input_set(uid, control, index, value);
  } finally {
    if (uid != nullptr) malloc.free(uid);
  }
}

/// Streams the file at [path] through the decoder (`le_backing_probe_file`)
/// and reads [buckets] peaks, keeping no PCM. Runs inside `Isolate.run`;
/// null when the file does not decode.
Float32List? _filePeaks(String path, int buckets) {
  final info = calloc<le_backing_decode_info>();
  final peaks = calloc<Float>(buckets);
  final cPath = path.toNativeUtf8();
  try {
    if (le_backing_probe_file(cPath.cast(), info, peaks, buckets, nullptr) !=
        0) {
      return null;
    }
    return Float32List.fromList(peaks.asTypedList(buckets));
  } finally {
    calloc
      ..free(info)
      ..free(peaks);
    malloc.free(cPath);
  }
}

/// Reads the engine's synthesis catalogue: pure reads of
/// static tables, no engine handle.
@visibleForTesting
SynthCatalogue readSynthCatalogue() {
  final patch = calloc<le_synth_patch_desc>();
  final param = calloc<le_synth_param_desc>();
  try {
    final patches = <SynthPatch>[];
    final count = le_synth_patch_count();
    for (var i = 0; i < count; i++) {
      if (le_synth_patch_info(i, patch) != 0) continue;
      final family = SynthFamily.fromCode(patch.ref.family);
      if (family == null) continue;
      patches.add(
        SynthPatch(
          index: i,
          id: readNativeString(patch.ref.id, capacity: LE_SYNTH_ID_CHARS),
          family: family,
          defaults: List.unmodifiable([
            for (var p = 0; p < kSynthFamilyParams; p++) patch.ref.defaults[p],
          ]),
        ),
      );
    }
    final params = <SynthFamily, List<SynthParamInfo>>{};
    for (final family in SynthFamily.values) {
      final infos = <SynthParamInfo>[];
      for (var p = 0; p < kSynthFamilyParams; p++) {
        if (le_synth_param_info(family.index, p, param) != 0) break;
        final unit = SynthParamUnit.fromCode(param.ref.unit);
        if (unit == null) break;
        infos.add(
          SynthParamInfo(
            key: readNativeString(param.ref.key, capacity: LE_SYNTH_KEY_CHARS),
            unit: unit,
            atMin: param.ref.at_min,
            atMax: param.ref.at_max,
            exponential: param.ref.exponential != 0,
          ),
        );
      }
      if (infos.length == kSynthFamilyParams) {
        params[family] = List.unmodifiable(infos);
      }
    }
    return SynthCatalogue(
      patches: List.unmodifiable(patches),
      params: Map.unmodifiable(params),
    );
  } finally {
    calloc
      ..free(patch)
      ..free(param);
  }
}

/// Writes [routes] (one per slot; missing slots play no MIDI) into [table].
/// The engine validates every field; out-of-range values are written as given
/// so it refuses them rather than this silently clamping them.
@visibleForTesting
void writeInstrumentRoutes(le_inst_routes table, List<InstrumentRoute> routes) {
  for (var k = 0; k < kMaxInstruments; k++) {
    final route = k < routes.length ? routes[k] : InstrumentRoute.disabled;
    final out = table.inst[k]
      ..midi_enabled = route.midiEnabled ? 1 : 0
      ..resting = route.resting ? 1 : 0
      ..port = route.port
      ..channel = route.channel
      ..low = route.low
      ..high = route.high
      // More remaps than the table holds: an invalid count the engine refuses.
      ..remap_count = route.remaps.length;
    final remaps = route.remaps.length < kMaxInstrumentRemaps
        ? route.remaps.length
        : kMaxInstrumentRemaps;
    for (var m = 0; m < remaps; m++) {
      final remap = route.remaps[m];
      final x = out.remaps[m]
        ..port = remap.port
        ..channel = remap.channel
        ..kind = remap.kind == MidiRemapKind.note
            ? LE_INST_REMAP_NOTE
            : LE_INST_REMAP_CC
        ..number = remap.number
        ..count = remap.notes.length;
      final notes = remap.notes.length < kMaxRemapNotes
          ? remap.notes.length
          : kMaxRemapNotes;
      for (var n = 0; n < notes; n++) {
        x.notes[n] = remap.notes[n];
      }
    }
  }
}

/// What makes two zones play one sample: the same list of it (a list equals
/// itself alone), read the same way.
typedef _SampleKey = ({List<num> sample, int channels, double rate});
