import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/output_fault_notice.dart';
import 'package:segno/l10n/l10n.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final es = lookupAppLocalizations(const Locale('es'));

  String said(
    AppLocalizations l10n,
    List<int> outputs, {
    Map<int, String> names = const {},
    int channels = 8,
  }) =>
      outputFaultNotice(outputs, names: names, channels: channels).title(l10n);

  test('one output is called by its name, or its jacks', () {
    expect(said(en, [0], names: const {0: 'Main'}), 'Damaged signal on Main');
    expect(said(es, [1]), 'Señal dañada en Salidas 3–4');
  });

  test('two unnamed pairs say "Outputs" once', () {
    expect(said(en, [0, 1]), 'Damaged signal on Outputs 1–2 and 3–4');
    expect(said(es, [0, 1]), 'Señal dañada en Salidas 1–2 y 3–4');
  });

  test('two with a name, or a single jack, are each called whole', () {
    expect(
      said(en, [0, 1], names: const {0: 'Main'}),
      'Damaged signal on Main and Outputs 3–4',
    );
    expect(
      said(en, [0, 1], channels: 3),
      'Damaged signal on Outputs 1–2 and Output 3',
    );
  });

  test('three or more are counted', () {
    expect(said(en, [0, 1, 2]), 'Damaged signal on 3 outputs');
    expect(said(es, [0, 1, 2]), 'Señal dañada en 3 salidas');
  });

  test('its one action opens Sound', () {
    final notice = outputFaultNotice([0], names: const {}, channels: 2);
    expect(notice.action?.label(en), 'Sound');
    expect(notice.body, isNull);
  });
}
