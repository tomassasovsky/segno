import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/l10n/l10n.dart';

/// What Bank's press brings on the faces that page Tracks or Inputs (Mixer
/// and FX): the page after [page] of [domain]'s [channelCount] sources, the
/// first [jackCount] of them jacks. Inputs pages name what they hold: the
/// jacks by number, the instruments that follow them by kind (#1197).
String footMixerNextPageWords(
  AppLocalizations l10n, {
  required FootMixerDomain domain,
  required int page,
  required int channelCount,
  required int jackCount,
}) {
  final next = (page + 1) % footMixerPages(channelCount);
  final first = next * 4 + 1;
  final last = (first + 3).clamp(0, channelCount);
  final lastJack = last.clamp(0, jackCount);
  if (domain == FootMixerDomain.tracks) {
    return l10n.footMixerTracksPage(first, last);
  }
  if (channelCount == 0) return l10n.footMixerEmptyInputs;
  if (first > jackCount) return l10n.footMixerInstrumentsPage;
  if (last > jackCount) {
    return first == lastJack
        ? l10n.footMixerInputInstrumentsPage(first)
        : l10n.footMixerInputsInstrumentsPage(first, lastJack);
  }
  return first == last
      ? l10n.footMixerInputPage(first)
      : l10n.footMixerInputsPage(first, last);
}

/// What Bank's hold brings on the same faces: the other [domain].
String footMixerOtherDomainWords(
  AppLocalizations l10n,
  FootMixerDomain domain,
) => switch (domain) {
  FootMixerDomain.tracks => l10n.signalSectionInputs,
  FootMixerDomain.inputs => l10n.signalSectionTracks,
};
