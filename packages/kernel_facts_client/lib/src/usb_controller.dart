import 'dart:io';

/// Whether sound card [card] is a USB interface on the same USB controller
/// as a touch screen (SEG-302).
///
/// On the console the two rear USB ports lead to different controllers. One
/// is the audio interface's alone; the other also carries the touch screens,
/// whose traffic made the sound drop out (#1914). So sharing a controller
/// with a touch screen is what makes a port the wrong one, wherever the
/// controllers are numbered this boot. A hub in between says nothing either
/// way: some interfaces have one inside.
///
/// False for a card that is not on USB, with no touch screen on USB, and
/// when the card or the list of inputs cannot be read under [sysfs]. An input
/// that cannot be read is passed over: it may have gone since it was listed.
bool soundCardSharesTouchController(int card, {String sysfs = '/sys'}) {
  try {
    final controller = _usbController(
      Directory('$sysfs/class/sound/card$card/device'),
    );
    if (controller == null) return false;
    return Directory('$sysfs/class/input')
        .listSync()
        .where((entry) => _inputName.hasMatch(entry.path))
        .any((entry) => _isTouchScreenOn(controller, Directory(entry.path)));
  } on FileSystemException {
    return false;
  }
}

/// `input12`, not the `event12` and `mouse0` listed beside it.
final _inputName = RegExp(r'/input\d+$');

/// A root hub in a device's path. A USB 3 controller has two, one for each
/// speed, so the controller is what comes before them.
final _rootHub = RegExp(r'/usb\d+/');

/// The path of the USB controller [device] is on, or null when it is on none.
String? _usbController(Directory device) {
  final path = device.resolveSymbolicLinksSync();
  final hub = _rootHub.firstMatch(path);
  return hub == null ? null : path.substring(0, hub.start);
}

/// Whether [input] is a touch screen on [controller]. False when it cannot be
/// read.
bool _isTouchScreenOn(String controller, Directory input) {
  try {
    return _isTouchScreen(input) && _usbController(input) == controller;
  } on FileSystemException {
    return false;
  }
}

/// Whether [input] is touched where it shows: the kernel's
/// `INPUT_PROP_DIRECT`, bit 1 of `properties`, whose lowest word comes last.
bool _isTouchScreen(Directory input) {
  final words = File('${input.path}/properties').readAsStringSync().trim();
  final lowest = int.tryParse(words.split(' ').last, radix: 16) ?? 0;
  return lowest & 0x2 != 0;
}
