import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/src/console_state.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:token_store_client/token_store_client.dart';

/// The consoles this device is paired with, on the device.
///
/// What cannot be kept there still holds until the app ends: a full disk must
/// not end a set.
class KnownConsoles {
  /// Creates [KnownConsoles].
  new({required this._documents, required this._tokens});

  static const String _document = 'consoles';

  final DocumentStore _documents;
  final TokenStore _tokens;

  /// The tokens that the system did not take.
  final Map<String, String> _unkept = {};

  late final Future<void> _loaded = _load();
  Future<void> _written = Future.value();

  /// The consoles, the last one used first. Empty before [load].
  List<KnownConsole> list = const [];

  /// Reads the [list], once.
  Future<void> load() => _loaded;

  Future<void> _load() async {
    try {
      final json = await _documents.read(_document);
      list = [
        if (json case {'consoles': final List<Object?> consoles})
          for (final console in consoles)
            if (console case {
              'id': final String id,
              'name': final String name,
              'host': final String host,
              'port': final int port,
            })
              KnownConsole(
                id: id,
                name: name,
                address: ConsoleAddress(host, port),
              ),
      ];
    } on DocumentStoreException {
      // The player pairs again, which writes a new one.
      await _keep(() => _documents.setAside(_document));
    }
  }

  /// The one with [id], or null.
  KnownConsole? withId(String id) =>
      list.where((console) => console.id == id).firstOrNull;

  /// Puts [console] first.
  void use(KnownConsole console) {
    if (list.firstOrNull == console) return;
    list = [
      console,
      for (final other in list)
        if (other.id != console.id) other,
    ];
    _write();
  }

  /// Puts [console] last.
  void add(KnownConsole console) {
    list = [
      for (final other in list)
        if (other.id != console.id) other,
      console,
    ];
    _write();
  }

  /// Forgets the console with [id], and its token.
  Future<void> remove(String id) async {
    list = [
      for (final console in list)
        if (console.id != id) console,
    ];
    _unkept.remove(id);
    _write();
    try {
      await _tokens.delete(id);
    } on TokenStoreException {
      // Without the console in the list, the next pairing replaces it.
    }
  }

  /// The token of the console with [id], or null when this device is not
  /// paired with it.
  ///
  /// Throws: a [TokenStoreException] when it cannot be read now.
  Future<String?> token(String id) async =>
      _unkept[id] ?? await _tokens.read(id);

  /// Keeps the [token] of the console with [id].
  Future<void> keepToken(String id, String token) async {
    try {
      await _tokens.write(id, token);
      // A broken store can take what it does not give back.
      if (await _tokens.read(id) != token) {
        _unkept[id] = token;
        return;
      }
      _unkept.remove(id);
    } on TokenStoreException {
      _unkept[id] = token;
    }
  }

  void _write() {
    final json = {
      'consoles': [
        for (final KnownConsole(:id, :name, :address) in list)
          {'id': id, 'name': name, 'host': address.host, 'port': address.port},
      ],
    };
    // One after the other, or an older list could be the last one written.
    _written = _written.then(
      (_) => _keep(() => _documents.write(_document, json)),
    );
  }

  Future<void> _keep(Future<void> Function() write) async {
    try {
      await write();
    } on DocumentStoreException {
      // It holds until the app ends.
    }
  }
}
