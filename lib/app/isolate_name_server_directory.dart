import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:readout_repository/system.dart' show PortDirectory;

/// [PortDirectory] over `dart:ui`'s [IsolateNameServer], which is one registry
/// per Dart VM and therefore shared by every engine in the process.
class IsolateNameServerDirectory implements PortDirectory {
  /// Creates an [IsolateNameServerDirectory].
  const new();

  @override
  SendPort? lookup(String name) => IsolateNameServer.lookupPortByName(name);

  @override
  void publish(String name, SendPort port) {
    // Registering refuses a taken name, and a name outlives the isolate that
    // took it, so a stale mapping has to be removed first.
    IsolateNameServer.removePortNameMapping(name);
    IsolateNameServer.registerPortWithName(port, name);
  }
}
