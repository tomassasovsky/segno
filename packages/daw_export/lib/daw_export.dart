/// Generates an Ableton Live 12 `.als` set from a finalized
/// performance-recording capture, and reads the capture as loops and tracks
/// over time.
library;

export 'src/als_builder.dart';
export 'src/automation_thinning.dart';
export 'src/chain_state.dart' show EffectChannels, kChainSlots;
export 'src/chain_timeline.dart';
export 'src/daw_project.dart';
export 'src/device_chain.dart';
export 'src/effect_text.dart';
export 'src/event_log_reader.dart';
export 'src/fx_chains.dart';
export 'src/manifest_reader.dart';
export 'src/segno_vst3_plugins.dart';
export 'src/take_pedals.dart';
export 'src/take_stems.dart';
export 'src/take_timeline.dart';
export 'src/take_timeline_reader.dart';
