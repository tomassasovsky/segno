/// The version both sides must share to talk.
const int kCompanionProtocolVersion = 1;

/// The console's port.
const int kCompanionPort = 7346;

/// The service type the console announces.
const String kCompanionServiceType = '_segno._tcp';

/// The longest frame the app may send, in bytes.
const int kMaxClientFrameBytes = 64 * 1024;

/// The longest frame the console may send, in bytes.
const int kMaxServerFrameBytes = 1024 * 1024;

/// The most characters in a device's name.
const int kMaxDeviceNameLength = 40;

/// How many points a track's or a take's picture has at most.
const int kPeakCount = 512;

/// The languages the console can write its texts in.
const Set<String> kCompanionLanguages = {'en', 'es'};
