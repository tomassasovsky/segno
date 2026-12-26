// cspell:words ISIZE Timeable

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/src/ableton_preset.dart';
import 'package:ableton_preset/src/ableton_rack.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// Why a preset file could not be read.
enum PresetFailure {
  /// The file could not be opened or read.
  file,

  /// Not gzip, or the gzip stream is cut short or damaged.
  compression,

  /// Not well-formed XML (or not UTF-8).
  xml,

  /// Not an `<Ableton>` document of the schema this reader knows
  /// (`MajorVersion="5"`, Live 11 and 12).
  schema,

  /// The document holds no device.
  device,

  /// The file, or the document inflated from it, is larger than any preset
  /// ([maxPresetFileBytes], [maxPresetDocumentBytes]).
  size,
}

/// A preset file that could not be read, and why.
final class AbletonPresetException implements Exception {
  /// A failure to read a preset.
  const new(this.failure, this.message);

  /// Which stage of reading failed.
  final PresetFailure failure;

  /// What went wrong, for logs.
  final String message;

  @override
  String toString() => 'AbletonPresetException(${failure.name}): $message';
}

/// The schema version this reader understands.
const presetMajorVersion = '5';

/// The largest preset file read, compressed. Live's own library tops out
/// near 20 KB (a drum kit rack); 4 MiB leaves room for far larger user
/// racks, and a file above it is refused before it is read.
const int maxPresetFileBytes = 4 * 1024 * 1024;

/// The largest document inflated from a preset file. Live's own library
/// tops out near 400 KB of XML; 32 MiB leaves room for far larger user
/// racks while a small file that inflates without end (a decompression
/// bomb) is stopped there, not held in memory whole.
const int maxPresetDocumentBytes = 32 * 1024 * 1024;

/// How many racks may sit inside each other. Live's own library nests two
/// deep at most; a file nested without end stops here.
const int maxRackDepth = 16;

/// Children of a device element that are Live's own bookkeeping (browser,
/// view and automation state, the preset's own metadata), not parameters.
const _ignored = {
  'Annotation',
  'BreakoutIsExpanded',
  'IsExpanded',
  'IsFolded',
  'LastPresetRef',
  'LastSelectedClipEnvelopeIndex',
  'LastSelectedTimeableIndex',
  'LockedScripts',
  'LomId',
  'LomIdView',
  'ModulationSourceCount',
  'MpePitchBendUsesTuning',
  'OverwriteProtectionNumber',
  'ParametersListWrapper',
  'Pointee',
  'ShouldShowPresetName',
  'SourceContext',
  'UserName',
};

/// Reads Live device presets: `.adv` (one device) and `.adg` (a rack).
abstract final class AbletonPresetReader {
  /// Reads the preset file at [file]. [folderPath] is where the file sits
  /// in its library (see [AbletonPreset.folderPath]).
  ///
  /// Throws an [AbletonPresetException] when the file cannot be read.
  static Future<AbletonPreset> read(
    File file, {
    List<String> folderPath = const [],
  }) async => decode(
    await load(file),
    name: p.basenameWithoutExtension(file.path),
    folderPath: folderPath,
  );

  /// The bytes of the preset file at [file], for [decode]: the file is open
  /// only while they are read.
  ///
  /// Throws an [AbletonPresetException] when the file cannot be read or is
  /// more than [maxPresetFileBytes].
  static Future<Uint8List> load(File file) async {
    try {
      final length = await file.length();
      if (length > maxPresetFileBytes) throw _fileTooLarge(length);
      return await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw AbletonPresetException(PresetFailure.file, error.toString());
    }
  }

  /// Reads a preset from the gzip-compressed bytes of its file.
  ///
  /// Without [rackContents] a rack is only named: its [AbletonPreset.rack]
  /// is null. A library's racks hold over a million values.
  ///
  /// Throws an [AbletonPresetException] when the bytes are not a preset,
  /// or are more than [maxPresetFileBytes].
  static AbletonPreset decode(
    List<int> bytes, {
    required String name,
    List<String> folderPath = const [],
    bool rackContents = true,
  }) {
    final root = _root(_gunzip(bytes));
    if (root.name.local != 'Ableton' ||
        root.getAttribute('MajorVersion') != presetMajorVersion) {
      throw AbletonPresetException(
        PresetFailure.schema,
        'expected <Ableton MajorVersion="$presetMajorVersion">, found '
        '<${root.name.local} '
        'MajorVersion="${root.getAttribute('MajorVersion')}">',
      );
    }
    final element = root.childElements.firstOrNull;
    if (element == null) {
      throw const AbletonPresetException(
        PresetFailure.device,
        'the document holds no device',
      );
    }
    return element.name.local == 'GroupDevicePreset'
        ? _rack(element, name, folderPath, 0, contents: rackContents)
        : _device(element, name, folderPath);
  }

  /// The device preset [element] holds.
  static AbletonPreset _device(
    XmlElement element,
    String name,
    List<String> folderPath,
  ) {
    if (element.name.local.startsWith('MxDevice')) {
      return _maxDevice(element, name, folderPath);
    }
    final values = <String, StoredValue>{};
    final unread = <String>[];
    final parts = <Map<String, StoredValue>>[];
    for (final child in element.childElements) {
      if (_ignored.contains(child.name.local)) continue;
      _collect(child, '', 1, values, unread, parts);
    }
    return AbletonPreset(
      device: element.name.local,
      kind: PresetKind.device,
      name: name,
      folderPath: folderPath,
      values: values,
      unread: unread,
      sampleParts: List.unmodifiable(parts),
    );
  }

  /// The Max for Live device [element] holds: its On, the name of its patch
  /// as `Patch`, its parameters by their names, and what else it keeps, each
  /// number by its name in a `Settings/`.
  static AbletonPreset _maxDevice(
    XmlElement element,
    String name,
    List<String> folderPath,
  ) {
    String? stored(XmlElement? parameter) =>
        parameter?.getElement('Manual')?.getAttribute('Value');
    final patch = element
        .getElement('PatchSlot')
        ?.descendantElements
        .where((e) => e.name.local == 'RelativePath')
        .firstOrNull
        ?.getAttribute('Value');
    final parameters = element
        .getElement('ParameterList')
        ?.getElement('ParameterList')
        ?.childElements;
    return AbletonPreset(
      device: element.name.local,
      kind: PresetKind.device,
      name: name,
      folderPath: folderPath,
      values: {
        if (stored(element.getElement('On')) case final on?)
          'On': StoredValue(on),
        if (patch != null) 'Patch': StoredValue(p.url.basename(patch)),
        for (final parameter in parameters ?? const <XmlElement>[])
          if (parameter.getElement('Name')?.getAttribute('Value')
              case final name?)
            if (stored(parameter.getElement('Timeable')) case final value?)
              name: StoredValue(value),
        ..._maxSettings(element),
      },
      unread: const [],
    );
  }

  /// The numbers of the settings a Max for Live device keeps: a hexadecimal
  /// JSON object of short lists.
  static Map<String, StoredValue> _maxSettings(XmlElement element) {
    final hex = element
        .getElement('BlobSlot')
        ?.descendantElements
        .where((e) => e.name.local == 'Blob')
        .firstOrNull
        ?.innerText
        .replaceAll(RegExp(r'\s'), '');
    if (hex == null || hex.length.isOdd) return const {};
    try {
      final text = utf8.decode([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
      final settings = jsonDecode(text.replaceAll('\x00', ''));
      if (settings is! Map<String, dynamic>) return const {};
      return {
        for (final MapEntry(:key, :value) in settings.entries)
          if (value case [final num number, ...])
            'Settings/$key': StoredValue('$number'),
      };
    } on FormatException {
      return const {};
    }
  }

  /// The rack preset [element] holds, inside [depth] other racks.
  static AbletonPreset _rack(
    XmlElement element,
    String name,
    List<String> folderPath,
    int depth, {
    bool contents = true,
  }) {
    final rack = element.getElement('Device')?.childElements.firstOrNull;
    if (rack == null) {
      throw const AbletonPresetException(
        PresetFailure.device,
        'the rack preset holds no device',
      );
    }
    if (depth > maxRackDepth) {
      throw const AbletonPresetException(
        PresetFailure.device,
        'racks sit more than $maxRackDepth deep in each other',
      );
    }
    List<RackChain> chains(String list) => List.unmodifiable([
      for (final chain
          in element.getElement(list)?.childElements ?? <XmlElement>[])
        _chain(chain, depth),
    ]);
    return AbletonPreset(
      device: rack.name.local,
      kind: PresetKind.rack,
      name: name,
      folderPath: folderPath,
      values: const {},
      unread: const [],
      rack: contents
          ? RackContents(
              values: _valuesOf(rack),
              chains: chains('BranchPresets'),
              returns: chains('ReturnBranchPresets'),
            )
          : null,
    );
  }

  /// The chain [element] holds, in a rack inside [depth] others. A nested
  /// preset that holds no device is read as an unknown one, so a rack is
  /// never taken to play what it leaves out.
  static RackChain _chain(XmlElement element, int depth) {
    final selector = element.getElement('BranchSelectorRange');
    final mixer = element
        .getElement('MixerPreset')
        ?.descendantElements
        .where((e) => e.name.local.endsWith('BranchMixerDevice'))
        .firstOrNull;
    final presets = element.getElement('DevicePresets')?.childElements;
    return RackChain(
      name: element.getElement('Name')?.getAttribute('Value') ?? '',
      soloed: element.getElement('IsSoloed')?.getAttribute('Value') == 'true',
      zone: {
        if (element.getElement('ZoneSettings') case final zone?)
          ..._valuesOf(zone),
        if (selector != null)
          for (final entry in _valuesOf(selector).entries)
            'BranchSelectorRange/${entry.key}': entry.value,
      },
      mixer: mixer == null ? const {} : _valuesOf(mixer),
      output: mixer
          ?.getElement('RoutingHelper')
          ?.getElement('Routable')
          ?.getElement('Target')
          ?.getAttribute('Value'),
      sends: List.unmodifiable([
        for (final send
            in mixer?.getElement('SendInfos')?.childElements ??
                const <XmlElement>[])
          _sendOf(send),
      ]),
      devices: List.unmodifiable([
        for (final preset in presets ?? const <XmlElement>[])
          if (preset.name.local == 'GroupDevicePreset' &&
              preset.getElement('Device')?.childElements.firstOrNull != null)
            _rack(preset, '', const [], depth + 1)
          else
            _device(
              preset.getElement('Device')?.childElements.firstOrNull ?? preset,
              '',
              const [],
            ),
      ]),
    );
  }

  /// The gain [send] stores, or null when it is not connected.
  static double? _sendOf(XmlElement send) {
    if (send.getElement('EnabledByUser')?.getAttribute('Value') != 'true') {
      return null;
    }
    final gain = send.getElement('Send')?.getElement('Manual');
    return double.tryParse(gain?.getAttribute('Value') ?? '');
  }

  /// The parameters of [element], without Live's bookkeeping.
  static Map<String, StoredValue> _valuesOf(XmlElement element) {
    final values = <String, StoredValue>{};
    for (final child in element.childElements) {
      if (_ignored.contains(child.name.local)) continue;
      _collect(child, '', 1, values, []);
    }
    return values;
  }

  /// Reads [element], inside the elements [path] names, into [values]: a
  /// parameter, or a group whose elements are read in turn under its name.
  /// What is neither, repeats a name, or sits deeper than [_maxDepth] goes
  /// to [unread].
  static void _collect(
    XmlElement element,
    String path,
    int depth,
    Map<String, StoredValue> values,
    List<String> unread, [
    List<Map<String, StoredValue>>? parts,
  ]) {
    // Connections share one element name: each is told by its target.
    final key =
        '$path${element.getAttribute('TargetId') ?? element.name.local}';
    // A sample player's zones share their names: each is read on its own.
    if (parts != null && element.name.local == 'SampleParts') {
      for (final part in element.findElements('MultiSamplePart')) {
        final zone = <String, StoredValue>{};
        for (final child in part.childElements) {
          _collect(child, '', 1, zone, unread);
        }
        parts.add(Map.unmodifiable(zone));
      }
      return;
    }
    // A stretched sample's markers and onsets share their names too: each is
    // told by its place among them.
    if (_warpLists[element.name.local] case (final item, final settings)?) {
      for (final (i, event) in element.findElements(item).indexed) {
        for (final name in settings) {
          final raw = event.getAttribute(name);
          if (raw != null) values['$key/$item.$i/$name'] = StoredValue(raw);
        }
      }
      return;
    }
    final value = _parameter(element);
    if (value != null && !values.containsKey(key)) {
      values[key] = value;
      return;
    }
    final group =
        value == null &&
        depth < _maxDepth &&
        element.getElement('Manual') == null &&
        element.getAttribute('Value') == null &&
        element.childElements.isNotEmpty;
    if (!group) {
      unread.add(key);
      return;
    }
    for (final child in element.childElements) {
      _collect(child, '$key/', depth + 1, values, unread, parts);
    }
  }

  /// The lists of a zone's warping, each with its items' name and what they
  /// store.
  static const _warpLists = {
    'WarpMarkers': ('WarpMarker', ['SecTime', 'BeatTime']),
    'UserOnsets': ('OnsetEvent', ['Time']),
  };

  /// How deep a device's parameters, and those of one of its zones, are
  /// read; Live's own sit five deep at most. A document nested without end
  /// stops here.
  static const _maxDepth = 8;

  /// A parameter is an element holding `<Manual Value=...>`, or a
  /// childless element with a `Value` attribute (the enum selectors, such
  /// as `Filter_ModSource1`).
  static StoredValue? _parameter(XmlElement element) {
    final manual = element.getElement('Manual');
    if (manual != null) {
      final raw = manual.getAttribute('Value');
      return raw == null ? null : StoredValue(raw);
    }
    final raw = element.getAttribute('Value');
    if (raw == null || element.childElements.isNotEmpty) return null;
    return StoredValue(raw);
  }

  static AbletonPresetException _fileTooLarge(int length) =>
      AbletonPresetException(
        PresetFailure.size,
        'the file is $length bytes, more than $maxPresetFileBytes',
      );

  /// Inflates [bytes] a chunk at a time and stops once the output passes
  /// [maxPresetDocumentBytes]. `dart:io`'s decoder returns what it could
  /// decode from a cut-short stream without complaint, so the trailer's
  /// size (ISIZE, the last four bytes, little-endian, modulo 2^32) is
  /// checked against the output. Live writes one gzip member per file.
  static List<int> _gunzip(List<int> bytes) {
    if (bytes.length > maxPresetFileBytes) throw _fileTooLarge(bytes.length);
    if (bytes.length < 18 || bytes[0] != 0x1f || bytes[1] != 0x8b) {
      throw const AbletonPresetException(PresetFailure.compression, 'not gzip');
    }
    final out = _CappedSink();
    try {
      gzip.decoder.startChunkedConversion(out)
        ..add(bytes)
        ..close();
    } on FormatException catch (error) {
      throw AbletonPresetException(PresetFailure.compression, error.message);
    }
    final decoded = out.bytes.takeBytes();
    final n = bytes.length;
    final size =
        bytes[n - 4] |
        bytes[n - 3] << 8 |
        bytes[n - 2] << 16 |
        bytes[n - 1] << 24;
    if (size != decoded.length & 0xffffffff) {
      throw AbletonPresetException(
        PresetFailure.compression,
        'the gzip stream is cut short or damaged: the trailer says $size '
        'bytes, ${decoded.length} decoded',
      );
    }
    return decoded;
  }

  /// The document's root element. `package:xml` reports every parse
  /// error as a [FormatException].
  static XmlElement _root(List<int> bytes) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(utf8.decode(bytes));
    } on FormatException catch (error) {
      throw AbletonPresetException(PresetFailure.xml, error.message);
    }
    final root = document.childElements.firstOrNull;
    if (root == null) {
      throw const AbletonPresetException(
        PresetFailure.xml,
        'the document has no root element',
      );
    }
    return root;
  }
}

/// Collects the inflated document and throws once it would pass
/// [maxPresetDocumentBytes], which stops the decoder mid-stream.
final class _CappedSink implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > maxPresetDocumentBytes) {
      throw const AbletonPresetException(
        PresetFailure.size,
        'the document inflates to more than $maxPresetDocumentBytes bytes',
      );
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}
