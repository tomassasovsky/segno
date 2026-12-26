import 'package:segno/instruments/view/analog_editor_layout.dart';
import 'package:segno/instruments/view/collision_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/drift_editor_layout.dart';
import 'package:segno/instruments/view/drum_sampler_editor_layout.dart';
import 'package:segno/instruments/view/electric_editor_layout.dart';
import 'package:segno/instruments/view/impulse_editor_layout.dart';
import 'package:segno/instruments/view/meld_editor_layout.dart';
import 'package:segno/instruments/view/operator_editor_layout.dart';
import 'package:segno/instruments/view/simpler_editor_layout.dart';
import 'package:segno/instruments/view/tension_editor_layout.dart';
import 'package:segno/instruments/view/wavetable_editor_layout.dart';

/// The editor of [device], by its preset element name; null for a device
/// with no editor.
DeviceEditorLayout? deviceEditorLayoutOf(String device) => switch (device) {
  'Drift' => driftEditorLayout,
  'Operator' => operatorEditorLayout,
  'InstrumentMeld' => meldEditorLayout,
  'UltraAnalog' => analogEditorLayout,
  'LoungeLizard' => electricEditorLayout,
  'StringStudio' => tensionEditorLayout,
  'Collision' => collisionEditorLayout,
  'InstrumentVector' => wavetableEditorLayout,
  'OriginalSimpler' => simplerEditorLayout,
  'MultiSampler' => samplerEditorLayout,
  'InstrumentImpulse' => impulseEditorLayout,
  'DrumCell' => drumSamplerEditorLayout,
  _ => null,
};
