import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/options_sheet.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Opens the open-source notices: a list of packages in a sheet that keeps
/// one size, whose rows open in place, one at a time.
///
/// Flutter's own `showLicensePage` is a Material master-detail route: an app
/// bar, a back chevron, list tiles, and a second page per package, none of
/// which this console has.
///
/// [packages] is handed in rather than read here, because the row that opens
/// this panel already prints how many there are: `LicenseRegistry.licenses`
/// re-runs every collector on each access, and Flutter's own re-decompresses
/// and re-parses the whole NOTICES asset — so a second walk would make the
/// appliance pay that twice per visit for a list it has already read.
Future<void> showConsoleLicences(
  BuildContext context, {
  required Future<List<ConsoleLicencePackage>> packages,
}) => showSystemSheet<void>(
  context,
  builder: (_) => _ConsoleLicencesSheet(packages: packages),
);

/// Walks the licence registry once, keyed by package.
///
/// Rebuilt into a package-keyed list rather than held as entries: one package
/// can register several licences, and the row is the package. The caller holds
/// the future and passes it to [showConsoleLicences], so one walk serves both
/// the count and the list.
Future<List<ConsoleLicencePackage>> readConsoleLicencePackages() async {
  final byPackage = <String, List<List<LicenseParagraph>>>{};
  await for (final entry in LicenseRegistry.licenses) {
    final paragraphs = entry.paragraphs.toList();
    for (final package in entry.packages) {
      byPackage.putIfAbsent(package, () => []).add(paragraphs);
    }
  }
  final names = byPackage.keys.toList()..sort();
  return [
    for (final name in names) ConsoleLicencePackage(name, byPackage[name]!),
  ];
}

/// One package and the licences it ships under.
@immutable
class ConsoleLicencePackage {
  /// Creates a [ConsoleLicencePackage].
  const new(this.name, this.paragraphs);

  /// The package's name, as the registry reports it.
  final String name;

  /// Every licence's paragraphs, in registry order, one list per licence.
  final List<List<LicenseParagraph>> paragraphs;
}

class _ConsoleLicencesSheet extends StatefulWidget {
  const new({required this.packages});

  /// The one walk of the registry, already in flight or already done.
  final Future<List<ConsoleLicencePackage>> packages;

  @override
  State<_ConsoleLicencesSheet> createState() => _ConsoleLicencesSheetState();
}

class _ConsoleLicencesSheetState extends State<_ConsoleLicencesSheet> {
  /// The list's height, whatever is in it.
  static const double _listHeight = 8 * SheetOptionRow.height;

  List<ConsoleLicencePackage>? _packages;

  /// Which package is showing its text, or null when none is.
  String? _open;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// Takes the walk the About face already started, rather than making its
  /// own.
  Future<void> _load() async {
    final packages = await widget.packages;
    if (!mounted) return;
    setState(() => _packages = packages);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final packages = _packages;
    return SystemSheet(
      key: const Key('console_licences_sheet'),
      title: l10n.aboutNoticesRow,
      actions: [
        SystemButton(
          key: const Key('console_licences_close'),
          label: l10n.close,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          AppText(
            // Silent until the walk finishes: a count of nothing is not a
            // count of zero.
            packages == null
                ? l10n.licencesReading
                : l10n.aboutNoticesCount(packages.length),
            style: _muted(context),
          ),
          SizedBox(
            height: _listHeight,
            child: packages == null
                ? null
                : SheetScrollFade(
                    child: ListView.builder(
                      key: const Key('console_licences_list'),
                      padding: EdgeInsets.zero,
                      itemCount: packages.length,
                      itemBuilder: (context, index) {
                        final package = packages[index];
                        final open = _open == package.name;
                        return _LicenceRow(
                          package: package,
                          last: index == packages.length - 1,
                          open: open,
                          onToggle: () => setState(
                            () => _open = open ? null : package.name,
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// The sheet's quiet text: the counts and the licences.
TextStyle _muted(BuildContext context) =>
    TextStyle(color: context.stagePalette.muted, fontSize: 22, height: 1.4);

/// One package of the licence list: its row, and the drawer of its licences
/// that opens under it.
class _LicenceRow extends StatelessWidget {
  const new({
    required this.package,
    required this.last,
    required this.open,
    required this.onToggle,
  });

  final ConsoleLicencePackage package;

  /// Whether it is the list's last row.
  final bool last;

  /// Whether its drawer is open.
  final bool open;

  /// Opens or closes its drawer.
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final count = context.l10n.licenceCount(package.paragraphs.length);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kSystemSheetOpen;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: open,
          child: BoardTappable(
            key: Key('console_licence_${package.name}'),
            semanticLabel: '${package.name}, $count',
            radius: 8,
            onTap: onToggle,
            builder: (context, pressed) => AnimatedContainer(
              duration: boardPressEase(pressed),
              curve: Curves.easeOut,
              height: SheetOptionRow.height,
              decoration: BoxDecoration(
                color: pressed
                    ? context.stagePalette.rowPressed
                    : context.stagePalette.clear,
                border: last && !open
                    ? null
                    : Border(
                        bottom: BorderSide(
                          color: context.stagePalette.divider,
                          width: 2,
                        ),
                      ),
              ),
              child: Row(
                spacing: 18,
                children: [
                  Expanded(
                    child: AppText(
                      package.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SheetOptionRow.labelStyle(context),
                    ),
                  ),
                  AppText(count, style: _muted(context)),
                  AnimatedRotation(
                    turns: open ? 0.25 : 0,
                    duration: duration,
                    curve: Curves.easeOut,
                    child: BoardGlyphView(
                      glyph: BoardGlyph.chevron,
                      color: context.stagePalette.faintText,
                      size: 26,
                      stroke: 2.6,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          key: Key('console_licence_drawer_${package.name}'),
          duration: duration,
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: open
              ? _LicenceText(licences: package.paragraphs)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// A package's licences, one after another with a rule between them.
class _LicenceText extends StatelessWidget {
  const new({required this.licences});

  final List<List<LicenseParagraph>> licences;

  /// A licence paragraph's own indent, in the units the registry reports it.
  static double _indent(LicenseParagraph paragraph) =>
      paragraph.indent == LicenseParagraph.centeredIndent
      ? 0
      // One step per indent level, the text's own size.
      : paragraph.indent * 22.0;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, licence) in licences.indexed) ...[
          if (index > 0)
            Divider(
              height: 40,
              thickness: 2,
              color: context.stagePalette.divider,
            ),
          for (final paragraph in licence)
            Padding(
              padding: EdgeInsets.only(left: _indent(paragraph), bottom: 12),
              child: AppText(
                paragraph.text,
                textAlign: paragraph.indent == LicenseParagraph.centeredIndent
                    ? TextAlign.center
                    : TextAlign.left,
                style: _muted(context),
              ),
            ),
        ],
      ],
    ),
  );
}
