import 'dart:ui' show Color;

/// The one bridge between the two colour worlds.
///
/// A pedal colour is three bytes bound for an LED and has no toolkit; [Color]
/// is what a swatch is painted with. Opaque always — an LED has no alpha, and
/// a translucent indicator would be a rendering the hardware could not match.
Color pedalColorDisplay(int r, int g, int b) => Color.fromARGB(0xFF, r, g, b);
