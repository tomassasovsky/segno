import 'package:daw_export/src/manifest_json.dart';

/// The console's name for each effect type code (`le_fx_type`), as
/// `TrackEffectType` labels them. Reproduced here because this package does
/// not depend on `segno_engine`; the app's tests check the two agree.
const Map<int, String> effectTypeNames = {
  1: 'Drive',
  2: 'Filter',
  3: 'Delay',
  4: 'Tremolo',
  5: 'Octaver',
  6: 'Echo',
  7: 'Reverb',
  9: 'EQ',
  10: 'Compressor',
  11: 'Transient',
  12: 'HP / Gate',
  13: 'Doubler',
  14: 'Chorus',
  15: 'Wah',
  16: 'Overdrive',
  17: 'Distortion',
  18: 'Vinyl',
  19: 'Degrade',
  20: 'LPF',
  21: 'Spring reverb',
  22: 'Dub reverb',
  23: 'Ambience',
  24: 'Whammy',
  25: 'Pumper',
  26: 'Slicer',
  27: 'Mode delay',
  28: 'Dual octaver',
  29: 'Amp',
  30: 'Modulation',
  31: 'Room reverb',
  32: 'Smart Tune',
  33: 'Studio pitch shift',
  34: 'Vocal pitch shift',
  35: 'Harmonizer',
  36: 'Volume',
};

const int _kNone = 0;
const int _kPlugin = 8;
const Map<int, String> _kPluginFormats = {0: 'VST3', 1: 'CLAP'};

/// The effect chains a capture's arm snapshot recorded, as text: what each
/// track, input and the captured output played through when the take
/// started. Changes made during the take are in `events.log`, not here.
///
/// Every function reads the decoded `performance.json` and returns one line
/// per chain that has entries, or `null` when there are none. With
/// `details`, each built-in effect carries its stored parameters (each
/// `0..1` of its control's range) and each plugin its version and the note
/// that the offline render passes it through dry, as `fx-chains.txt` lists
/// them.
abstract final class EffectText {
  /// Looper track [channel]'s chains: its Track stage, then each lane's.
  static String? track(
    Map<String, dynamic> manifest,
    int channel, {
    bool details = false,
  }) {
    final arm = manifest['armSnapshot'];
    final lines = <String>[];
    for (final chain in _list(arm, 'trackChains')) {
      if (_int(chain['channel']) != channel) continue;
      final line = _chain(chain['effects'], chain['chainEnabled'], details);
      if (line != null) lines.add('Track: $line');
    }
    for (final t in tracksOf(arm)) {
      if (_int(t['channel']) != channel) continue;
      for (final lane in (t['lanes'] as List<dynamic>? ?? const [])) {
        final json = lane as Map<String, dynamic>;
        final line = _chain(json['effects'], json['chainEnabled'], details);
        if (line == null) continue;
        lines.add('Lane ${(_int(json['lane']) ?? 0) + 1}: $line');
      }
    }
    return lines.isEmpty ? null : lines.join('\n');
  }

  /// Looper track [channel]'s Track stage chain: the one its lanes sum
  /// into, which its Group track stands for (#1824).
  static String? trackStage(Map<String, dynamic> manifest, int channel) {
    for (final chain in _list(manifest['armSnapshot'], 'trackChains')) {
      if (_int(chain['channel']) != channel) continue;
      return _chain(chain['effects'], chain['chainEnabled'], false);
    }
    return null;
  }

  /// Lane [lane] of looper track [channel]'s chain (#1824).
  static String? lane(Map<String, dynamic> manifest, int channel, int lane) {
    for (final t in tracksOf(manifest['armSnapshot'])) {
      if (_int(t['channel']) != channel) continue;
      for (final entry in _list(t, 'lanes')) {
        if (_int(entry['lane']) != lane) continue;
        return _chain(entry['effects'], entry['chainEnabled'], false);
      }
    }
    return null;
  }

  /// Hardware input [input]'s monitor chain.
  static String? input(
    Map<String, dynamic> manifest,
    int input, {
    bool details = false,
  }) {
    for (final monitor in _list(manifest['armSnapshot'], 'monitors')) {
      if (_int(monitor['input']) != input) continue;
      return _chain(monitor['effects'], monitor['chainEnabled'], details);
    }
    return null;
  }

  /// The captured output's chain.
  static String? output(Map<String, dynamic> manifest, {bool details = false}) {
    final arm = manifest['armSnapshot'];
    if (arm is! Map<String, dynamic>) return null;
    return _chain(arm['outputEffects'], arm['outputChainEnabled'], details);
  }

  /// [effects] in order, consecutive entries of one rack grouped under its
  /// name, each switched-off entry or rack marked `off`; `null` when there
  /// are none.
  static String? _chain(Object? effects, Object? chainEnabled, bool details) {
    if (effects is! List) return null;
    final parts = <String>[];
    String? rackId;
    var rackLabel = '';
    final inRack = <String>[];
    void closeRack() {
      if (rackId != null) parts.add('$rackLabel (${inRack.join(', ')})');
      rackId = null;
      inRack.clear();
    }

    for (final effect in effects.whereType<Map<String, dynamic>>()) {
      final type = _int(effect['type']) ?? _kNone;
      if (type == _kNone) continue;
      final (id, label) = switch (effect['rack']) {
        {'id': final String id, 'name': final String name} && final rack => (
          id,
          rack['bypassed'] == true ? '$name off' : name,
        ),
        _ => (null, ''),
      };
      if (id != rackId) closeRack();
      if (id == null) {
        parts.add(_entry(effect, type, details));
        continue;
      }
      if (rackId == null) {
        rackId = id;
        rackLabel = label;
      }
      inRack.add(_entry(effect, type, details));
    }
    closeRack();
    if (parts.isEmpty) return null;
    final text = parts.join(', ');
    return chainEnabled == false ? '$text (chain off)' : text;
  }

  static String _entry(Map<String, dynamic> effect, int type, bool details) {
    final String name;
    if (type == _kPlugin) {
      final plugin = effect['plugin'] as Map<String, dynamic>?;
      final format = _kPluginFormats[_int(plugin?['format']) ?? 0] ?? 'plugin';
      final id = '$format ${plugin?['id'] ?? 'plugin'}';
      name = details
          ? '$id ${_version(_int(plugin?['version']) ?? 0)} '
                '[rendered as dry passthrough]'
          : id;
    } else {
      final label = effectTypeNames[type] ?? 'Effect $type';
      final params = effect['params'];
      name = details && params is List && params.isNotEmpty
          ? '$label (${params.map(_param).join(', ')})'
          : label;
    }
    return effect['enabled'] == false ? '$name off' : name;
  }

  static String _param(Object? p) => p is num ? p.toStringAsFixed(2) : '?';

  /// A plugin's packed `major << 16 | minor << 8 | patch` version.
  static String _version(int packed) => packed == 0
      ? 'vunknown'
      : 'v${(packed >> 16) & 0xFF}.${(packed >> 8) & 0xFF}.${packed & 0xFF}';

  static List<Map<String, dynamic>> _list(Object? json, String key) {
    if (json is! Map<String, dynamic>) return const [];
    final list = json[key];
    if (list is! List) return const [];
    return [for (final e in list) ?(e is Map<String, dynamic> ? e : null)];
  }

  static int? _int(Object? value) => value is num ? value.toInt() : null;
}
