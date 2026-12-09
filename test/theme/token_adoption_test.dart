import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Files under `lib/` that may still name a colour directly, and why.
///
/// This is the record of every surface the design-system reconciliation
/// (#499) deliberately did **not** take over. Adding an entry is a design
/// decision, not a way to silence the test — each one needs a reason that
/// survives being read out loud in review.
const _allowed = <String, String>{
  // Accepted Layout A reproduces the Fusion pedal's metal body, rubber pad
  // and nameplate. These are artwork materials; surrounding controls, text,
  // LEDs and encoder focus continue to use the app's theme tokens.
  'lib/control/view/pedal_setup/pedal_hardware_face.dart':
      'Fusion pedal artwork — hardware replica',

  'lib/app/view/offscreen_pass_warmup.dart':
      'an invisible warm-up pass at startup: its colour is never seen (#1914)',

  'lib/instruments/view/instrument_keyboard.dart':
      'touch keyboard artwork — the ivory and ebony key gradients of the pen, '
      'white and black in every palette (SEG-57)',

  'lib/looper/view/fx/stomp/fx_stomp_pedal.dart':
      'stomp pedal artwork — the approved pedal design, drawn in code (#1501)',

  'lib/looper/view/fx/stomp/fx_stomp_spec.dart':
      'stomp pedal looks — the approved pedal design table (#1501)',

  'lib/looper/view/fx/stomp/fx_stomp_graphics.dart':
      'stomp pedal face pictures — the approved pedal design (#1501)',

  // Runs in the second window, a separate engine that may have no theme
  // registered, so its theme lookups are null-guarded with literal fallbacks.
  // The playhead is deliberately white and carries its own gutter (3b).
  'lib/visualizer/widgets/waveform_view.dart':
      'themeless-context fallbacks + the white playhead',

  // Must match the Plymouth splash field (#08080A), not a theme token —
  // the goodbye mark is the same pixel the unit booted with.
  'lib/appliance/power_off/power_goodbye.dart':
      'Plymouth goodbye field — must match the boot splash hex',
};

/// Colour literals that carry no palette meaning.
final _harmless = RegExp(r'Colors\.transparent');

/// An inline alpha wash of a **state** colour — `accent`, `rec`, `success`,
/// `fx` or `warning`.
///
/// Those are the tokens that own a matching fill (`accentSurface`,
/// `recSurface`, `successSurface`, `fxSurface`, `warningTint`), so washing
/// them by hand is the same defect a hex is: the high-contrast flavor overrides
/// the surface tokens and cannot reach an inline alpha, which pins the washed
/// surface at the dark flavor's fill while every sibling brightens around it
/// (#737). The literal sweep below could not see this class — the alpha is
/// spelled as arithmetic on a token, not as a colour — which is how three
/// more of them survived that fix and had to be caught by eye (#768).
///
/// Deliberately narrow: an alpha on a NEUTRAL (`textPrimary` dimmed to an
/// unlit dot, `scrim` deepened for a barrier, `line` softened) is a dim, not
/// a fill, and has no token to reach for.
final _stateWash = RegExp(
  r'\.(accent|rec|success|fx|warning)\.withValues\(\s*alpha:',
);

/// Files that may still wash a state colour inline, and why.
const _allowedWash = <String, String>{};

void main() {
  test('the view layer resolves colour from the theme, not from literals', () {
    // #499 stage 3c. The reskin's whole premise is that colour lives in
    // SurfaceTheme/LooperTheme and nowhere else — a hex in a widget is
    // invisible to a palette migration and to the high-contrast variant, so
    // it silently rots. This walks `lib/` and fails on any new one.
    final offenders = <String>[];
    final literal = RegExp(r'Color\(0x|Colors\.[a-zA-Z]');

    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      // The theme package is where colour is *supposed* to be spelled out.
      if (entity.path.startsWith('lib/theme/')) continue;
      if (_allowed.containsKey(entity.path)) continue;

      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!literal.hasMatch(line)) continue;
        if (_harmless.hasMatch(line) && !RegExp(r'Color\(0x').hasMatch(line)) {
          continue;
        }
        offenders.add('${entity.path}:${i + 1}  ${line.trim()}');
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'Hardcoded colour in the view layer. Resolve it from '
          'context.surface / LooperTheme, or add the file to _allowed in this '
          'test with the design reason it is exempt.\n${offenders.join('\n')}',
    );
  });

  test('state colours are washed by token, not by an inline alpha', () {
    // The sibling rule to the sweep above, and the one #737 needed: a
    // selected/active surface takes `accentSurface` / `recSurface` /
    // `successSurface`, never `accent.withValues(alpha: …)`. See [_stateWash].
    final offenders = <String>[];

    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.startsWith('lib/theme/')) continue;
      if (_allowedWash.containsKey(entity.path)) continue;

      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!_stateWash.hasMatch(lines[i])) continue;
        offenders.add('${entity.path}:${i + 1}  ${lines[i].trim()}');
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'Inline alpha on a state colour. Use the matching surface token '
          '(accentSurface / recSurface / successSurface / fxSurface / '
          'warningTint), or add the file '
          'to _allowedWash with the reason no token fits.\n'
          '${offenders.join('\n')}',
    );
  });

  test('the wash allowlist does not outlive its files', () {
    final missing = _allowedWash.keys
        .where((p) => !File(p).existsSync())
        .toList();
    expect(missing, isEmpty, reason: 'no longer exist: $missing');

    final clean = _allowedWash.keys
        .where((p) => !_stateWash.hasMatch(File(p).readAsStringSync()))
        .toList();
    expect(
      clean,
      isEmpty,
      reason: 'these no longer wash a state colour — drop them: $clean',
    );
  });

  test('the allowlist does not outlive the files it exempts', () {
    // An exemption for a file that no longer exists is a stale claim about the
    // codebase, and it would silently cover a *new* file at the same path.
    final missing = _allowed.keys.where((p) => !File(p).existsSync()).toList();
    expect(
      missing,
      isEmpty,
      reason: 'allowlisted files no longer exist: $missing',
    );
  });

  test('every allowlisted file actually still names a colour', () {
    // The inverse: once a file is cleaned up, its exemption should go with it,
    // or the allowlist slowly becomes a list of places nobody checks.
    final literal = RegExp(r'Color\(0x|Colors\.[a-zA-Z]');
    final clean = <String>[];
    for (final path in _allowed.keys) {
      final body = File(path).readAsStringSync();
      final hasReal = body
          .split('\n')
          .any((l) => literal.hasMatch(l) && !_harmless.hasMatch(l));
      if (!hasReal) clean.add(path);
    }
    expect(
      clean,
      isEmpty,
      reason:
          'these files no longer need their exemption — drop them from '
          '_allowed: $clean',
    );
  });
}
