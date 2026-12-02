/// Which of the console's two screens this Flutter engine renders.
///
/// ivi-homescreen on the appliance starts one engine per screen from the same
/// bundle and the same `main`, and names each one's role in its Dart arguments
/// (homescreen.toml): `--segno-screen=main` or `--segno-screen=readout`. The
/// macOS dev host names none and runs the main screen alone.
enum SegnoScreen {
  /// The main console UI. Owns the audio engine and every repository.
  main,

  /// The 7" readout. Owns nothing: it draws what the main screen sends it and
  /// reports a touch on it back to the main screen as activity.
  readout,
}

/// The argument prefix an embedder uses to name the screen.
const segnoScreenArgPrefix = '--segno-screen=';

/// The screen named in [args], or `null` when none is named (the macOS dev
/// host).
///
/// Throws [ArgumentError] for a value that names no screen: a typo in the
/// embedder config must not start a second main screen, with a second audio
/// engine, in the same process.
SegnoScreen? segnoScreenFrom(List<String> args) {
  for (final arg in args) {
    if (!arg.startsWith(segnoScreenArgPrefix)) continue;
    final name = arg.substring(segnoScreenArgPrefix.length);
    for (final screen in SegnoScreen.values) {
      if (screen.name == name) return screen;
    }
    throw ArgumentError.value(arg, 'args', 'names no Segno screen');
  }
  return null;
}
