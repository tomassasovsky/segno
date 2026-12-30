import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  test('every look prints a name of its own', () {
    final names = [for (final spec in kFxStompSpecs.values) spec.name];
    expect(names.toSet(), hasLength(names.length));
  });

  test('names and labels print dark on a light body, light on a dark one, '
      'unless the design sets the ink', () {
    expect(kFxStompSpecs['High-pass gate']!.bodyInk, kFxStompDarkInk);
    expect(kFxStompSpecs['Delay']!.bodyInk, kFxStompLightInk);
    expect(kFxStompSpecs['Amp']!.bodyInk, const Color(0xFF2A1A08));
    expect(kFxStompSpecs['Spring reverb']!.bodyInk, const Color(0xFFF1D39A));
    // A window face's labels print on its panel.
    expect(kFxStompSpecs['Pitch shift']!.panelInk, kFxStompDarkInk);
  });
}
