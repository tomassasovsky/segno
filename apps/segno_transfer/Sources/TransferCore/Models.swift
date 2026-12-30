import Foundation

public struct Connection: Codable, Equatable {
  public var host: String
  public var user: String
  public var root: String
  public var identityFile: String

  public init(
    host: String = "", user: String = "root", root: String = "/data/Documents/exports",
    identityFile: String = ""
  ) {
    self.host = host
    self.user = user
    self.root = root
    self.identityFile = identityFile
  }

  public func validate() throws {
    let allowed = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:[]")
    guard !host.isEmpty, !host.hasPrefix("-"), host.unicodeScalars.allSatisfy(allowed.contains),
      !user.isEmpty,
      user.unicodeScalars.allSatisfy(
        CharacterSet(
          charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        ).contains),
      !user.hasPrefix("-"), root.hasPrefix("/"), !root.contains("\0")
    else {
      throw TransferError.message("Enter a valid appliance address and connection details.")
    }
  }
}

public struct RecordingCatalog: Decodable {
  public let recordings: [Recording]
  public let unavailable: Int
}

public struct Recording: Decodable, Identifiable {
  public let id: String
  public let name: String
  public let timestamp: String
  public let modified: Double
  public let duration: Double
  public let files: [RecordingFile]
  /// The take's Ableton Live set (`project.als`), when the console wrote one.
  public let liveSet: RecordingFile?

  /// The files a person chooses from: the main recording is its listening
  /// copy, at the loudness of released music, once every part has one. The
  /// original it was made from stays in `files`, which the Live set uses.
  public var choices: [RecordingFile] {
    let copied = Set(files.filter(\.isListeningCopy).map(\.name))
    let hasCopy =
      !copied.isEmpty
      && files.allSatisfy { !$0.isMain || $0.isListeningCopy || copied.contains($0.name) }
    return files.filter { !$0.isMain || $0.isListeningCopy == hasCopy }
  }

  public var date: Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    return formatter.date(from: timestamp) ?? Date(timeIntervalSince1970: modified)
  }

  public var durationLabel: String {
    guard duration.isFinite, duration >= 0, duration < 1_000_000_000 else { return "Unknown" }
    let seconds = Int(duration)
    return seconds >= 3600
      ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
      : String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
}

public struct RecordingFile: Decodable, Identifiable, Hashable {
  public var id: String { path }
  public let path: String
  public let bytes: Int64
  public let version: String

  /// Whether the file is a listening copy: the console keeps one of each part
  /// of the main recording, with the part's name (SEG-350).
  public var isListeningCopy: Bool { path.hasPrefix(Self.listening) }
  private static let listening = "listening/"

  /// The path, for a listening copy that of the part it was made from.
  public var name: String { isListeningCopy ? String(path.dropFirst(Self.listening.count)) : path }

  /// The part number of a main-recording part (`master-001.wav` is 1), the
  /// layout appliances write since #1198; nil for any other file.
  public var mainPart: Int? {
    guard name.count == 14, name.hasPrefix("master-"), name.hasSuffix(".wav") else { return nil }
    return Self.partNumber(name.dropFirst(7).prefix(3))
  }

  /// The input and part number of a live-input part as heard
  /// (`input-0-001.wav` is input 0, part 1); nil for any other file.
  public var inputPart: (input: Int, part: Int)? { Self.inputPart(path, prefix: "input-") }

  /// The input and part number of an input's raw recording (#1805,
  /// `input-raw-0-001.wav` is input 0, part 1); nil for any other file.
  public var rawInputPart: (input: Int, part: Int)? {
    Self.inputPart(path, prefix: "input-raw-")
  }

  private static func inputPart(_ path: String, prefix: String) -> (input: Int, part: Int)? {
    guard path.hasPrefix(prefix), path.hasSuffix(".wav"), !path.contains("/") else { return nil }
    let fields = path.dropFirst(prefix.count).dropLast(4).split(
      separator: "-", omittingEmptySubsequences: false)
    guard fields.count == 2, !fields[0].isEmpty,
      fields[0].allSatisfy({ $0.isASCII && $0.isNumber }), let input = Int(fields[0]),
      let part = partNumber(fields[1])
    else { return nil }
    return (input, part)
  }

  /// Whether the file is (part of) the main recording.
  public var isMain: Bool { name == "master.wav" || mainPart != nil }

  private static func partNumber(_ digits: Substring) -> Int? {
    guard digits.count == 3, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
      let value = Int(digits), value > 0
    else { return nil }
    return value
  }

  public var role: String {
    if name == "master.wav" { return "Main recording" }
    if let part = mainPart { return "Main recording · Part \(part)" }
    if let input = inputPart { return "Live input \(input.input) · Part \(input.part)" }
    if let input = rawInputPart { return "Raw input \(input.input) · Part \(input.part)" }
    if path.hasPrefix("live-input-") { return "Live input · " + baseName }
    if path.hasPrefix("stems/dry/") { return "Dry track · " + baseName }
    if path == "stems/wet/master.wav" { return "Rendered track mix" }
    if path.hasPrefix("stems/wet/") { return "Track with effects · " + baseName }
    if path.hasPrefix("loops/") { return "Loop · " + baseName }
    return path
  }

  public var baseName: String {
    URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
  }
  public var sizeLabel: String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  public func suggestedName(recording: Recording) -> String {
    if name == "master.wav" { return recording.name + ".wav" }
    if let part = mainPart {
      return recording.name + " · Part " + String(format: "%03d", part) + ".wav"
    }
    return recording.name + " — " + path.replacingOccurrences(of: "/", with: "-")
  }
}

public enum TransferError: LocalizedError {
  case message(String)
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .message(let message): return message
    case .cancelled: return "Download cancelled."
    }
  }
}

public final class CancellationToken: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false
  public init() {}
  public func cancel() {
    lock.lock()
    stopped = true
    lock.unlock()
  }
  public var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }
  public func check() throws { if isCancelled { throw TransferError.cancelled } }
}

public enum DownloadName {
  public static func validated(_ input: String) throws -> String {
    var value = try folder(input)
    if !value.lowercased().hasSuffix(".wav") { value += ".wav" }
    guard value.utf8.count <= 240 else {
      throw TransferError.message("This filename is too long. Use a shorter name.")
    }
    return value
  }

  /// `input` as the name of one file or folder in the download folder.
  public static func folder(_ input: String) throws -> String {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, value != ".", value != "..", !value.hasPrefix("."),
      !value.contains("/"), !value.contains(":"), !value.contains("\\"),
      !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    else {
      throw TransferError.message("Use a filename without slashes, colons or control characters.")
    }
    guard value.utf8.count <= 240 else {
      throw TransferError.message("This filename is too long. Use a shorter name.")
    }
    return value
  }
}
