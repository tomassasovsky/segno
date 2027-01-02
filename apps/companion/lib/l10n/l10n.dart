import 'package:companion/l10n/gen/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

export 'package:companion/l10n/gen/app_localizations.dart';

/// The app's strings, and the Material, Cupertino and widgets libraries'
/// own strings from material_ui.
///
/// Use this, not `AppLocalizations.localizationsDelegates`: gen-l10n lists
/// flutter_localizations' delegates there, which do not supply the
/// `MaterialLocalizations` that material_ui's widgets look up. Under any
/// locale but `en` they would find none.
const appLocalizationsDelegates = <LocalizationsDelegate<dynamic>>[
  AppLocalizations.delegate,
  ...GlobalMaterialLocalizations.delegates,
];

extension AppLocalizationsX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}
