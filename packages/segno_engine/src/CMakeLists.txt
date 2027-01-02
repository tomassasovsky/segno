# Builds the segno_engine_core native audio engine as a shared library: the
# package's code asset. hook/build.dart configures and builds this project
# for every Flutter build and test run, on Linux and macOS.
#
# Sources are grouped into subdirectories by concern: core/ (the portable engine
# + primitives + the public ABI header), platform/ (the per-OS device seams),
# midi/ (the MIDI input/output seam), and
# miniaudio/ (the vendored backend). Every subdirectory with headers is on the
# include path below, so sources keep using flat `#include "x.h"`.
# 3.16: enable_language(OBJCXX) for the macOS plugin editor window.
cmake_minimum_required(VERSION 3.16)
# C for the engine; C++ for the one Signalsmith Stretch shim TU (stretch/
# le_stretch.cpp, #1179) and, when SEGNO_ENABLE_PLUGINS is on, the plugin host.
project(segno_engine_core VERSION 0.1.0 LANGUAGES C CXX)

# The kinds that match the Looper X's (SEG-120..124): one TU per kind
# beside engine_fx.c, which calls them. A glob, so each kind's PR adds
# its files without touching the others' lines; ENGINE_SRC's engine*.c in
# src/test/engine_build.sh matches them too.
file(GLOB LE_FX_LX_SRC CONFIGURE_DEPENDS
  "${CMAKE_CURRENT_SOURCE_DIR}/core/engine_fx_lx_*.c")

add_library(segno_engine SHARED
  # ---- core/: the portable engine (S1 split into per-concern TUs) ----
  core/engine.c              # residual control-thread core + shared helpers
  core/engine_digest.c       # SHA-256, file digests, directory fsync (engine-free)
  core/engine_fx.c           # the effects DSP (the FX chain kernels)
  ${LE_FX_LX_SRC}            # the Looper X kinds engine_fx.c runs
  core/rt_alloc.c            # the audio-thread allocator (rt_alloc.h)
  core/engine_session.c      # session export / import / commit
  core/engine_devices.c      # device discovery, loopback, id resolution, backend
  core/engine_interface.c    # the interface adapters: input switches, routing
  core/engine_snapshot.c     # published-state snapshots + visualization reads
  core/engine_process.c      # THE audio-thread TU (le_engine_process + transport)
  core/engine_commands.c     # control-thread command producers
  core/engine_fx_recipe.c    # prepared FX publication and resource retirement
  core/engine_cache.c        # Loop-stage wet cache (scheduler + render worker)
  core/engine_heard.c        # the heard image: what a take was heard as (#1713)
  core/engine_heard_tail.c   # the heard image's rendered tails (#1713)
  core/engine_live.c         # the live input through a track's chain (SEG-125)
  core/engine_own_rate.c     # images kept at the rate they were recorded at (SEG-288)
  core/engine_own_ahead.c    # the next moment of each, converted ahead (SEG-288)
  core/engine_own_copy.c     # the converted copies those play from (SEG-288)
  core/engine_mix_heard.c    # the mixer with the heard image compiled in (#1713)
  core/engine_mix_jobs.c     # the mixer whose track chains run as jobs (#1729)
  core/engine_mix_own.c      # the heard one, reading images at a rate of their own (SEG-288)
  core/engine_mix_own_jobs.c # the jobs one, reading them too (SEG-288)
  core/engine_render.c       # shared render recipe: Bounce + Save selected audio
  core/engine_quantize.c     # Quantize: hits, moves and their render (SEG-306)
  core/engine_wav.c          # the one native streaming WAV writer
  core/engine_backing.c      # backing player buffers + control API (#1200)
  core/engine_workers.c      # effects on more than one core (#1515)
  core/engine_decode.c       # the audio-file decoder + offline resampler (#1200)
  core/engine_audition.c     # Library audition voice control API (#1178)
  core/engine_instruments.c  # instrument slots, note rings, synth in the callback (#1197)
  core/engine_prefault.c    # background prefaulter ahead of the write head (#900)
  core/engine_hold.c         # images a save reads while the player plays on (SEG-300)
  core/engine_image.c        # loop images a performance writes from the engine's memory (SEG-327)
  core/engine_memory.c       # what may be taken, and what goes for it (SEG-300)
  core/engine_take.c         # how long a take can get (SEG-300)
  core/engine_analysis.c     # beat analysis of a free first take (#1936)
  core/engine_clock_send.c   # MIDI clock out and its scheduler thread (#1228)
  core/engine_chords.c       # the chords the Harmonizer sings on (SEG-85)
  # The vendored aubio subset (third_party/aubio, GPL-3.0-or-later) as one
  # TU behind le_aubio.h (#1936). Listed explicitly in ENGINE_SRC
  # (src/test/engine_build.sh) too.
  core/le_aubio.c
  # The decoder's 2:1 half-band resampler (#697 S8) — a pure TU, no engine
  # state. NOT matched by ENGINE_SRC's engine*.c glob (src/test/
  # engine_build.sh) — it is listed explicitly there; keep the two in sync.
  core/halfband.c            # 2:1 half-band decimator (engine_decode.c)
  # Instrument synthesis (#1197) — pure TUs like the resampler: the voice
  # pool and the patch table (whose catalogue reads are exported). Listed
  # explicitly in ENGINE_SRC (src/test/engine_build.sh) too.
  core/synth_voice.c         # instrument voice pool (synth_voice.h)
  core/synth_patch.c         # the 19 patches + le_synth_patch_info & co.
  core/drift_voice.c         # the Drift device (drift_voice.h, SEG-109)
  core/operator_voice.c      # the Operator device (operator_voice.h, SEG-109)
  core/ableton_filters.c     # the filter circuits Operator and Wavetable share
  core/ableton_env.c         # the envelope and Clean filter Operator and the sampler share
  core/meld_voice.c          # the Meld device (meld_voice.h, SEG-109)
  core/meld_osc.c            # Meld's oscillators
  core/meld_filter.c         # Meld's filters
  core/analog_voice.c        # the Analog device (analog_voice.h, SEG-109)
  core/electric_voice.c      # the Electric device (electric_voice.h, SEG-109)
  core/tension_voice.c       # the Tension device (tension_voice.h, SEG-109)
  core/collision_voice.c     # the Collision device (collision_voice.h, SEG-109)
  core/wavetable_voice.c     # the Wavetable device (wavetable_voice.h, SEG-109)
  core/sampler_voice.c       # the sample player (sampler_voice.h, SEG-109)
  core/sampler_warp.c        # its samples stretched to the tempo (sampler_warp.h, SEG-109)
  core/impulse_voice.c       # the drum pads (impulse_voice.h, SEG-109)
  core/drum_sampler_voice.c  # Live's Drum Sampler (drum_sampler_voice.h, SEG-109)
  core/pad_samples.c         # the samples both play (pad_samples.h, SEG-109)
  core/instrument_fx.c       # the effects after an instrument (SEG-109)
  core/instrument_rack.c     # several instruments side by side (SEG-109)
  core/instrument_note_fx.c  # the note effects of a rack's chain (SEG-109)
  core/instrument_note_timed.c  # those that keep time (SEG-109)
  core/instrument_fx_auto_filter.c
  core/instrument_fx_auto_pan.c
  core/instrument_fx_beat_repeat.c
  core/instrument_fx_channel_eq.c
  core/instrument_fx_chorus.c
  core/instrument_fx_circuits.c
  core/instrument_fx_compressor.c
  core/instrument_fx_convolver.c
  core/instrument_fx_corpus.c
  core/instrument_fx_delay.c
  core/instrument_fx_drum_buss.c
  core/instrument_fx_echo.c
  core/instrument_fx_eq_eight.c
  core/instrument_fx_eq_three.c
  core/instrument_fx_erosion.c
  core/instrument_fx_filter_delay.c
  core/instrument_fx_gate.c
  core/instrument_fx_glue.c
  core/instrument_fx_grain_delay.c
  core/instrument_fx_hybrid.c
  core/instrument_fx_hybrid_reverbs.c
  core/instrument_fx_limiter.c
  core/instrument_fx_multiband.c
  core/instrument_fx_old_auto_filter.c
  core/instrument_fx_old_chorus.c
  core/instrument_fx_old_flanger.c
  core/instrument_fx_old_phaser.c
  core/instrument_fx_old_redux.c
  core/instrument_fx_overdrive.c
  core/instrument_fx_pedal.c
  core/instrument_fx_phaser.c
  core/instrument_fx_redux.c
  core/instrument_fx_resonators.c
  core/instrument_fx_reverb.c
  core/instrument_fx_roar.c
  core/instrument_fx_roar_shapers.c
  core/instrument_fx_saturator.c
  core/instrument_fx_shifter.c
  core/instrument_fx_spectral_resonator.c
  core/instrument_fx_spectral_time.c
  core/instrument_fx_tube.c
  core/instrument_fx_utility.c
  core/instrument_fx_vinyl.c
  core/instrument_fx_vocoder.c
  core/instrument_budget.c   # the notes fit the time they have (SEG-341)
  core/instrument_devices.c  # the device table (instrument_devices.h)
  core/meld_mix.c            # Meld's output stage (tone, gains)
  core/le_math.c             # the devices' math functions (le_math.h, SEG-109)
  # The miniaudio device backend (le_device_backend.h), compiled unconditionally
  # — the only device backend this build ships; another backend slots in behind
  # le_select_backend.
  core/engine_miniaudio.c
  core/lockfree_ring.c
  core/loop_clock.c
  core/tempo_grid.c          # pure-value tempo/bar/subdivision math
  core/audio_ring.c          # float SPSC ring (performance-recording capture)
  core/perf_log_ring.c       # perf event log: SPSC ring of frame-tagged le_command entries
  core/layer_staging_ring.c  # the loop images a performance still has to write
  core/perf_drain.c          # perf-capture drain thread: rings -> raw PCM + sidecar
  core/perf_checkpoint.c     # durable two-slot take checkpoints (#1198 D4)
  core/json_read.c           # minimal read-only JSON parser (performance.json)
  core/loudness.c            # one loudness for every recording: meter + limiter (SEG-350)
  core/perf_loudness.c       # writes a recording's listening copy (SEG-350)
  core/perf_render.c         # offline renderer: replay capture dir -> dry stems
  # Control-thread plugin-slot lifecycle (load/clear + quiescent handshake).
  # Always compiled; calls le_plugin_slot_create which is the real host on a
  # plugin build and a NULL-returning stub otherwise.
  core/engine_plugin.c
  # le_plugin_* stubs for non-SEGNO_ENABLE_PLUGINS builds (Linux today; macOS
  # compiles the real host). Internally #ifndef-guarded, so it
  # compiles to an empty object when plugins are enabled and
  # host/plugin_scan.cpp + host/slot.cpp provide the real symbols.
  core/plugin_disabled.c
  # ---- platform/: per-OS device seams (engine_platform.h) ----
  # Each is wrapped whole in its OS guard, so the one that doesn't match the
  # build target compiles to a near-empty object — every build lists both.
  # Linux is the appliance; macOS remains only as a development host.
  platform/engine_linux.c
  platform/engine_apple.c
  # ---- midi/: native USB MIDI seam (le_midi_backend.h) ----
  # midi.c is the portable core (ring + parser + FFI surface, no OS MIDI
  # headers); both backend TUs are OS-guarded like the platform seam.
  midi/midi.c
  midi/midi_backend_linux.c
  midi/midi_backend_apple.c
  # The console's DIN sockets, a serial port (#1228 Part 7).
  midi/midi_backend_serial.c
  # le_clock_send.c (#1228) says when each MIDI output is due its clock: pure
  # values, and an engine dependency (core/engine_clock_send.c), not an OS
  # MIDI backend.
  midi/le_clock_send.c
  # le_clock_follow.c (#1228) is the pure-value MIDI clock follower the
  # audio thread drives from the source port's pulses; an engine dependency
  # like le_clock_send.c.
  midi/le_clock_follow.c
  # ---- miniaudio/: the vendored backend ----
  miniaudio/miniaudio_impl.c
  # ---- stretch/: the C ABI over the vendored Signalsmith Stretch (#1179) ----
  # The only C++ TU of the portable engine; it includes the header-only
  # library relatively from ../third_party/signalsmith-stretch, so no include
  # path is added. Mirrored by run_native_tests.sh and the benches (compiled
  # with $CXX) — keep them in sync.
  stretch/le_stretch.cpp
)

# C11 gives us <stdatomic.h> for the lock-free ring and snapshot publication;
# C++17 is what the stretch shim (and the vendored VST3 SDK, when enabled) need.
set_target_properties(segno_engine PROPERTIES
  C_STANDARD 11
  C_STANDARD_REQUIRED ON
  CXX_STANDARD 17
  CXX_STANDARD_REQUIRED ON
  OUTPUT_NAME "segno_engine"
)

# Every subdirectory holding headers is on the include path, so sources keep
# their flat `#include "engine_private.h"` / "miniaudio.h" / "le_midi_backend.h"
# form regardless of which folder they (or the includer) live in.
target_include_directories(segno_engine PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/core"
  "${CMAKE_CURRENT_SOURCE_DIR}/midi"
  "${CMAKE_CURRENT_SOURCE_DIR}/miniaudio"
)

# DART_SHARED_LIB keeps the FFI-exported symbols visible in the stripped release
# library (mirrors the flutter plugin_ffi template contract).
target_compile_definitions(segno_engine PUBLIC DART_SHARED_LIB)

if(UNIX AND NOT APPLE)
  # miniaudio dlopen()s ALSA/PulseAudio/JACK at runtime; we only need libc bits.
  find_package(Threads REQUIRED)
  target_link_libraries(segno_engine PRIVATE Threads::Threads ${CMAKE_DL_LIBS} m)
  # The ALSA-sequencer MIDI backend (midi_backend_linux.c) links libasound
  # directly (unlike miniaudio, which dlopen()s it). Needs libasound2-dev.
  find_package(ALSA REQUIRED)
  target_link_libraries(segno_engine PRIVATE ALSA::ALSA)
  # Resolve every external symbol at load (BIND_NOW), so the first call the
  # audio thread makes to a libc or libm function never runs the lazy-binding
  # resolver on the callback, which writes the GOT and runs code in ld.so that
  # nothing has prefaulted (rt_alloc.h, engine_platform.h).
  target_link_options(segno_engine PRIVATE "LINKER:-z,now")
  # The audio callback's hot section (#1718, core/engine_hot.h): GNU ld keeps
  # .text.hot.* together by default; lld and mold do so only when asked.
  if(CMAKE_C_COMPILER_LINKER_ID MATCHES "^(LLD|MOLD)$")
    target_link_options(segno_engine PRIVATE "LINKER:-z,keep-text-section-prefix")
  endif()
endif()

# macOS, the development host. The build hook (hook/build.dart) builds this
# project there too, with plugin hosting on. miniaudio and the MIDI seam need
# the audio and MIDI frameworks; the plugin editor window needs AppKit.
if(APPLE)
  target_link_libraries(segno_engine PRIVATE
    "-framework CoreAudio" "-framework AudioToolbox" "-framework AudioUnit"
    "-framework CoreMIDI" "-framework CoreFoundation")
endif()

# Compile the stretch shim TU with hidden visibility (#1179): on Linux its
# out-of-line Signalsmith Stretch and std::vector instantiations would
# otherwise be default-visibility weak exports of libsegno_engine.so, and
# Signalsmith is a common plugin dependency, so a dlopen'd plugin could
# interpose them (or have its own copy interposed). Nothing outside the
# engine calls le_stretch_*; the FFI surface is untouched.
if(UNIX AND NOT APPLE)
  set_source_files_properties(stretch/le_stretch.cpp
    PROPERTIES COMPILE_OPTIONS "-fvisibility=hidden;-fvisibility-inlines-hidden")
endif()

# The device ports and the engine's own math functions (SEG-109): their fused
# multiply-adds are written out as fmaf, and every other product and sum
# rounds on its own, so the compiler must not fuse any other (GCC fuses by
# default). test/engine_build.sh passes the same flag to the scripts' builds.
if(NOT MSVC)
  set_source_files_properties(core/drift_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/operator_voice.c core/ableton_filters.c core/ableton_env.c
    PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/meld_voice.c core/meld_osc.c core/meld_filter.c core/meld_mix.c
    PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/analog_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/electric_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/tension_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/collision_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/wavetable_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/sampler_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/sampler_warp.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/impulse_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/drum_sampler_voice.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/instrument_fx.c core/instrument_fx_auto_filter.c
    core/instrument_fx_auto_pan.c core/instrument_fx_beat_repeat.c
    core/instrument_fx_channel_eq.c core/instrument_fx_chorus.c core/instrument_fx_circuits.c
    core/instrument_fx_compressor.c core/instrument_fx_corpus.c
    core/instrument_fx_delay.c core/instrument_fx_drum_buss.c core/instrument_fx_echo.c
    core/instrument_fx_eq_eight.c core/instrument_fx_eq_three.c core/instrument_fx_erosion.c
    core/instrument_fx_filter_delay.c core/instrument_fx_gate.c core/instrument_fx_glue.c
    core/instrument_fx_grain_delay.c core/instrument_fx_hybrid.c
    core/instrument_fx_hybrid_reverbs.c core/instrument_fx_limiter.c
    core/instrument_fx_multiband.c core/instrument_fx_old_auto_filter.c
    core/instrument_fx_old_chorus.c core/instrument_fx_old_flanger.c
    core/instrument_fx_old_phaser.c core/instrument_fx_old_redux.c
    core/instrument_fx_overdrive.c core/instrument_fx_pedal.c core/instrument_fx_phaser.c
    core/instrument_fx_redux.c core/instrument_fx_resonators.c core/instrument_fx_reverb.c
    core/instrument_fx_roar.c core/instrument_fx_roar_shapers.c core/instrument_fx_saturator.c
    core/instrument_fx_shifter.c core/instrument_fx_spectral_resonator.c
    core/instrument_fx_spectral_time.c core/instrument_fx_tube.c core/instrument_fx_utility.c
    core/instrument_fx_vinyl.c core/instrument_fx_vocoder.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/le_math.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
  set_source_files_properties(core/engine_fx_lx_chord.c PROPERTIES COMPILE_OPTIONS "-ffp-contract=off")
endif()

# --- VST3 + CLAP plugin hosting (vendored SDK include roots) ----------------
#
# Plugin hosting (third_party/vst3sdk + third_party/clap, both MIT — see
# third_party/README.md) is macOS-only today: hook/build.dart turns
# SEGNO_ENABLE_PLUGINS on for macOS. On Linux this is OFF; the engine then links only
# the le_plugin_scan_* stub (core/plugin_scan_disabled.c, above) so FFI
# resolves, and the build stays byte-identical apart from that stub.
#
# The appliance is aarch64 Linux, where third-party plugins are effectively
# unavailable (vendors do not ship arm64 Linux builds), so enabling this here
# would buy nothing today — see the product call on issue #920.
option(SEGNO_ENABLE_PLUGINS "Build VST3/CLAP plugin hosting" OFF)

# Vendored and used as-is — fixed (non-configurable) paths normalized to an
# absolute location every configure, so they can never go stale.
get_filename_component(SEGNO_VST3_SDK_DIR
  "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/vst3sdk" ABSOLUTE)
get_filename_component(SEGNO_CLAP_DIR
  "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/clap/include" ABSOLUTE)

if(SEGNO_ENABLE_PLUGINS)
  if(NOT EXISTS "${SEGNO_VST3_SDK_DIR}" OR NOT EXISTS "${SEGNO_CLAP_DIR}")
    message(FATAL_ERROR
      "SEGNO_ENABLE_PLUGINS=ON but the vendored VST3/CLAP SDKs are missing under "
      "${CMAKE_CURRENT_SOURCE_DIR}/../third_party (a broken or partial checkout?). "
      "Restore them. See third_party/README.md.")
  endif()
  # The VST3 SDK is C++ (the language is enabled at project() above); CLAP is
  # a C header API consumed from C++.
  target_include_directories(segno_engine PRIVATE
    "${SEGNO_VST3_SDK_DIR}"
    "${SEGNO_CLAP_DIR}"
  )
  target_compile_definitions(segno_engine PRIVATE SEGNO_ENABLE_PLUGINS)
  # The scan ABI + thread and the two format backends, plus the three vendored
  # IID translation units the host queryInterface()s against:
  #   - coreiids.cpp    : pluginterfaces base IIDs (IComponent / scanning).
  #   - commoniids.cpp  : the GUI IIDs (IPlugView / IPlugFrame) the editor needs.
  #   - vstinitiids.cpp : the VST-domain class IIDs (IAudioProcessor / …).
  # The backends' directory walkers + bundle loading are implemented for macOS
  # (part 8); Linux compiles to empty.
  target_sources(segno_engine PRIVATE
    host/plugin_scan.cpp
    host/scan_vst3.cpp
    host/scan_clap.cpp
    host/slot.cpp
    host/host_vst3.cpp
    host/host_clap.cpp
    "${SEGNO_VST3_SDK_DIR}/pluginterfaces/base/coreiids.cpp"
    "${SEGNO_VST3_SDK_DIR}/public.sdk/source/common/commoniids.cpp"
    "${SEGNO_VST3_SDK_DIR}/public.sdk/source/vst/vstinitiids.cpp"
  )
  # The editor window (the host's only Objective-C) and the SDK include probe.
  if(APPLE)
    enable_language(OBJCXX)
    target_sources(segno_engine PRIVATE
      host/plugin_probe.cpp
      host/native_window_controller.mm
    )
    set_source_files_properties(host/native_window_controller.mm
      PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
    target_link_libraries(segno_engine PRIVATE
      "-framework AppKit" "-framework Foundation")
  endif()
endif()
