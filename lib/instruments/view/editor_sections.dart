import 'package:segno/instruments/view/device_editor_layout.dart';

/// A run of a tab's rows under one name (the first row's label; a row with
/// no label goes on from the one above): drawn under a caption.
class EditorSection {
  /// Creates an [EditorSection].
  const new(this.label, this.controls);

  /// The row label key (`AppLocalizations.deviceEditorRow`), or empty.
  final String label;

  /// Its controls, in order.
  final List<EditorControl> controls;
}

/// [rows] as sections, with the controls [values] shows (and what More
/// settings adds when [more]).
List<EditorSection> editorSections(
  List<EditorRow> rows, {
  required bool more,
  required Map<String, double> values,
}) {
  final sections = <EditorSection>[];
  for (final row in rows) {
    final controls = [
      for (final control in row.shown(all: more))
        if (editorShows(control, values)) control,
    ];
    if (row.label.isEmpty && sections.isNotEmpty) {
      final last = sections.removeLast();
      sections.add(EditorSection(last.label, [...last.controls, ...controls]));
    } else {
      sections.add(EditorSection(row.label, controls));
    }
  }
  return [
    for (final section in sections)
      if (section.controls.isNotEmpty) section,
  ];
}

/// What a control does in a drawing.
enum EditorRole {
  /// A filter's cutoff.
  cutoff,

  /// A filter's resonance.
  resonance,

  /// An envelope's attack time.
  attack,

  /// An envelope's decay time.
  decay,

  /// An envelope's sustain level.
  sustain,

  /// An envelope's release time.
  release,
}

/// [control]'s role in a drawing, or null.
EditorRole? editorRoleOf(EditorControl control) {
  if (control.kind != EditorControlKind.slider) return null;
  final label = control.label;
  bool ends(String word) =>
      label == word ||
      label.endsWith(word[0].toUpperCase() + word.substring(1));
  if (label.startsWith('lfo') || label.startsWith('env')) {
    // An LFO's or an envelope's amount on the filter, not the filter.
    if (ends('frequency') || ends('resonance')) return null;
  }
  if (ends('frequency') && label != 'fixedFrequency') return EditorRole.cutoff;
  if (ends('resonance')) return EditorRole.resonance;
  if (ends('attack')) return EditorRole.attack;
  if (ends('decay')) return EditorRole.decay;
  if (ends('sustain')) return EditorRole.sustain;
  if (ends('release')) return EditorRole.release;
  return null;
}

/// The first control of each role in [controls].
Map<EditorRole, EditorControl> editorRoles(Iterable<EditorControl> controls) {
  final roles = <EditorRole, EditorControl>{};
  for (final control in controls) {
    if (editorRoleOf(control) case final role?) {
      roles.putIfAbsent(role, () => control);
    }
  }
  return roles;
}

/// What a drawing shows.
enum EditorPicture {
  /// An envelope's shape, its points dragged.
  envelope,

  /// A filter's response, its point dragged.
  filter,
}

/// The drawing [roles] make: an envelope (attack and release), else a filter
/// (cutoff), else none.
EditorPicture? editorPictureOf(Map<EditorRole, EditorControl> roles) =>
    roles.containsKey(EditorRole.attack) &&
        roles.containsKey(EditorRole.release)
    ? EditorPicture.envelope
    : roles.containsKey(EditorRole.cutoff)
    ? EditorPicture.filter
    : null;

/// A control on the Main tab, with the section it comes from.
typedef EditorMainControl = ({EditorControl control, String section});

/// The eight controls of the Main tab (InstrMain): the filter's cutoff and
/// resonance, the first envelope's attack and release, a detune, a tone
/// control, the LFO's amount and the volume, as far as the device has
/// them; then the first tab's sliders until there are eight.
List<EditorMainControl> editorMainControls(DeviceEditorLayout layout) {
  final places = <EditorMainControl>[];
  final tabOf = <String, String>{};
  for (final tab in layout.tabs) {
    if (tab.panel != EditorTabPanel.rows) continue;
    var section = '';
    for (final row in tab.rows) {
      if (row.label.isNotEmpty) section = row.label;
      for (final control in row.controls) {
        if (control.kind != EditorControlKind.slider) continue;
        // A control a mode hides is not always there to show.
        if (control.shownWhen != null) continue;
        places.add((control: control, section: section));
        tabOf[control.parameter] = tab.name;
      }
    }
  }
  final chosen = <EditorMainControl>[];
  bool taken(EditorMainControl p) =>
      chosen.any((c) => c.control.parameter == p.control.parameter);
  EditorMainControl? pick(bool Function(EditorMainControl p) test) {
    for (final place in places) {
      if (!taken(place) && test(place)) {
        chosen.add(place);
        return place;
      }
    }
    return null;
  }

  bool inFilter(EditorMainControl p) =>
      tabOf[p.control.parameter]!.toLowerCase().contains('filter') ||
      p.section.toLowerCase().contains('filter');
  final cutoff = pick(
    (p) => editorRoleOf(p.control) == EditorRole.cutoff && inFilter(p),
  );
  pick(
    (p) =>
        editorRoleOf(p.control) == EditorRole.resonance &&
        (cutoff == null || p.section == cutoff.section),
  );
  final attack = pick((p) => editorRoleOf(p.control) == EditorRole.attack);
  pick(
    (p) =>
        editorRoleOf(p.control) == EditorRole.release &&
        (attack == null || p.section == attack.section),
  );
  pick((p) => p.control.label == 'detune');
  pick(
    (p) => const {
      'shape',
      'tone',
      'color',
      'brightness',
      'morph',
      'position',
    }.contains(p.control.label),
  );
  pick(
    (p) =>
        p.control.label == 'amount' &&
        tabOf[p.control.parameter]!.toLowerCase().contains('lfo'),
  );
  pick((p) => p.control.label == 'volume');
  for (final place in places) {
    if (chosen.length >= 8) break;
    if (!taken(place)) chosen.add(place);
  }
  return chosen.take(8).toList();
}
