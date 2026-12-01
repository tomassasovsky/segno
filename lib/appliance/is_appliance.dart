import 'dart:io';

import 'package:update_repository/system.dart' show kApplianceHelperPath;

/// Whether this process runs on the console: Linux, with the appliance
/// image's update helper installed. The one predicate every appliance-only
/// source (the pedal link, the power key) is gated on.
bool isAppliance() =>
    Platform.isLinux && File(kApplianceHelperPath).existsSync();
