/// What a console-facts source reports about the disk, before the repository
/// turns it into a domain reading.
typedef StorageReading = ({
  bool known,
  int sessionBytes,
  int captureBytes,
  int pluginBytes,
  int systemBytes,
  int freeBytes,
  int pluginCount,
});

/// What a source reports when it cannot read the disk.
const StorageReading unknownStorage = (
  known: false,
  sessionBytes: 0,
  captureBytes: 0,
  pluginBytes: 0,
  systemBytes: 0,
  freeBytes: 0,
  pluginCount: 0,
);

/// The firmware record a source read from the flasher's file.
typedef BoardFlashReading = ({String firmware, int protocol});

/// What a source reports about the box, before the repository names it.
typedef ConsoleFactsReading = ({
  String name,
  String serial,
  String systemImage,
  List<String> panels,
  BoardFlashReading? lastFlashed,
});

/// What a source reports when none of the identity files can be read.
const ConsoleFactsReading unknownFacts = (
  name: '',
  serial: '',
  systemImage: '',
  panels: <String>[],
  lastFlashed: null,
);
