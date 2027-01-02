import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/l10n/l10n.dart';

/// What a list row calls [button] in [bank] — `REC / PLAY`, or `Track 5`.
///
/// Sentence case for the track switches: a column of list items shouting in
/// upper case reads as four headings rather than four rows.
String pedalSwitchLabel(AppLocalizations l10n, PedalButton button, int bank) {
  final channel = pedalTrackChannel(button, bank);
  if (channel == null) return pedalButtonLegend(button);
  return l10n.controlTrackSwitchName(channel + 1);
}

/// What a caption calls [button] in [bank] — the upper-case form of
/// [pedalSwitchLabel], since it sits among other upper-case captions.
///
/// A second string rather than `toUpperCase()` on the first: a locale where a
/// caption is not upper-cased has to be able to say so, and casing a
/// translated string in code takes that away.
String pedalSwitchLegend(AppLocalizations l10n, PedalButton button, int bank) {
  final channel = pedalTrackChannel(button, bank);
  if (channel == null) return pedalButtonLegend(button);
  return l10n.controlTrackSwitchLegend(channel + 1);
}

/// What the console calls the CTRL [jack]: `CTRL 1`, on the Pedals page and
/// wherever an assignment names it.
String externalJackName(AppLocalizations l10n, PedalCtrlJack jack) =>
    switch (jack) {
      PedalCtrlJack.ctrl1 => l10n.externalJackCtrl1,
      PedalCtrlJack.ctrl2 => l10n.externalJackCtrl2,
    };

/// What a jack's [type] of pedal is called.
String externalTypeLabel(AppLocalizations l10n, ExternalJackType type) =>
    switch (type) {
      ExternalJackType.expression => l10n.externalTypeExpression,
      ExternalJackType.singleSwitch => l10n.externalTypeSingle,
      ExternalJackType.dualSwitch => l10n.externalTypeDual,
    };

/// What the switch at [index] on [jack] is called: `CTRL 1 · Button 2` on a
/// dual switch, and the jack's own name on a single one.
String externalSwitchName(
  AppLocalizations l10n,
  PedalCtrlJack jack,
  ExternalJackType type,
  int index,
) {
  final name = externalJackName(l10n, jack);
  return type.switchCount > 1
      ? l10n.actionScoped(name, l10n.externalButton(index + 1))
      : name;
}

/// What [on] is called: Track 1, Clear, CTRL 1 or, [short]ly, 1.
String footswitchName(
  AppLocalizations l10n,
  FxFootswitch on, {
  required FxFootswitches among,
  bool short = false,
}) => switch (on) {
  ConsoleFootswitch(:final key) => switch (pedalTrackChannel(
    key.button,
    key.bank ?? 0,
  )) {
    final channel? when short => '${channel + 1}',
    final channel? => l10n.controlTrackSwitchName(channel + 1),
    null => l10n.footPedalClear,
  },
  JackFootswitch(:final jack, :final index) => externalSwitchName(
    l10n,
    jack,
    among.external.forJack(jack).type,
    index,
  ),
};
