import 'package:companion/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// What the console calls this device in its list. The system does not give an
/// app the name its owner gave it.
String deviceNameOf(BuildContext context) {
  // Where a tablet begins for Android too.
  final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
  return defaultTargetPlatform == TargetPlatform.iOS
      ? (isTablet ? 'iPad' : 'iPhone')
      : (isTablet
            ? context.l10n.connectTabletName
            : context.l10n.connectPhoneName);
}
