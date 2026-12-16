import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/drift_editor_layout.dart';
import 'package:segno/instruments/view/electric_editor_layout.dart';

/// The editor of [device], by its preset element name; null for a device
/// with no editor.
DeviceEditorLayout? deviceEditorLayoutOf(String device) => switch (device) {
  'Drift' => driftEditorLayout,
  'LoungeLizard' => electricEditorLayout,
  _ => null,
};
