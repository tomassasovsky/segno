import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// A catalogue that never loads, counting how often it was asked.
class _Unloadable extends TestFxCatalogue {
  new() : super(failure: StateError('no assets'));

  int asked = 0;

  @override
  Future<FxCatalogue> catalogue() {
    asked++;
    return super.catalogue();
  }
}

void main() {
  tearDown(resetSegnoNavigatorForTest);

  group('openSound', () {
    testWidgets('a catalogue that fails to load opens nothing and frees the '
        'route for the next open', (tester) async {
      final repository = _Unloadable();
      final cubit = FxCatalogueCubit(repository: repository, log: silentLog);
      addTearDown(cubit.close);
      await tester.pumpWidget(
        BlocProvider.value(
          value: cubit,
          child: MaterialApp(
            navigatorKey: segnoNavigatorKey,
            home: const SizedBox(),
          ),
        ),
      );

      var opens = 0;
      for (var i = 0; i < 2; i++) {
        unawaited(openSound().then((_) => opens++));
        await tester.pumpAndSettle();
      }

      expect(opens, 2);
      expect(repository.asked, 2);
      expect(find.byType(SoundPage), findsNothing);
    });
  });
}
