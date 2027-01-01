import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_address.dart';
import 'package:console_link_client/src/console_link_client.dart';
import 'package:console_link_client/src/link_exception.dart';
import 'package:console_link_client/src/part_file.dart';
import 'package:console_link_client/src/socket_console_link.dart';
import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:raw_socket_adapter/raw_socket_adapter.dart';

/// How long a console may take to be reached, to answer, and to send the next
/// bytes of a file.
const Duration _connectLimit = Duration(seconds: 3);
const Duration _answerLimit = Duration(seconds: 5);
const Duration _bytesLimit = Duration(seconds: 10);

/// How often the end of a pairing is sent when no answer comes, and how long
/// after each other. The console waits 30 seconds for it.
const int _finishTries = 3;
const Duration _betweenFinishes = Duration(seconds: 1);

/// How long a console may take for the picture and the pedals of a take: it
/// reads the whole recording or its log for them, which can be more than a
/// gigabyte.
const Duration _takeLimit = Duration(seconds: 30);

/// The [ConsoleLinkClient] of a real console, over `dart:io`. Every connection
/// is encrypted, and its certificate says which console it is.
class SocketConsoleLinkClient implements ConsoleLinkClient {
  /// A console signs its certificate itself, so no authority is asked.
  static final SecurityContext _noAuthorities = SecurityContext();

  /// Opens the connections of one call. Each one tells [onConnected] the
  /// certificate of the console it reached, and is ended when that is not the
  /// one of [consoleId], before anything is sent on it.
  static HttpClient _httpFor({
    String? consoleId,
    void Function(Uint8List certificate)? onConnected,
  }) => HttpClient()
    ..connectionTimeout = _connectLimit
    // A file comes as it is, so that its parts fit together.
    ..autoUncompress = false
    // The console is on this network, whatever proxy the device uses.
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (uri, _, _) =>
        _connect(uri, consoleId: consoleId, onConnected: onConnected);

  /// Begins a connection. It keeps the one under the encryption, because
  /// closing that is the only way to give up on a console that goes silent in
  /// the handshake.
  static Future<ConnectionTask<Socket>> _connect(
    Uri uri, {
    required String? consoleId,
    required void Function(Uint8List certificate)? onConnected,
  }) async {
    final connecting = await RawSocket.startConnect(uri.host, uri.port);
    RawSocket? under;

    Future<Socket> encrypted() async {
      final socket = under = await connecting.socket;
      final over = await RawSecureSocket.secure(
        socket,
        context: _noAuthorities,
        // Not here: a console can send more certificates than its own, and this
        // hears of one that is not trusted, whichever that is. The one whose
        // key the console has is looked at below.
        onBadCertificate: (_) => true,
      );
      final certificate = _certificateOf(over);
      if (certificate == null ||
          consoleId != null && consoleIdOf(certificate) != consoleId) {
        unawaited(socket.close());
        throw const HandshakeException('Another console');
      }
      onConnected?.call(certificate);
      return RawSocketAdapter(over, under: socket);
    }

    return ConnectionTask.fromSocket(encrypted(), () {
      connecting.cancel();
      unawaited(under?.close());
    });
  }

  /// The certificate of the console at the other end, or null when it is gone
  /// already.
  static Uint8List? _certificateOf(RawSecureSocket socket) {
    try {
      return socket.peerCertificate?.der;
      // `dart:io` throws an error for a connection that was just reset.
    } on Object {
      return null;
    }
  }

  @override
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address) async {
    late String consoleId;
    final reply = await _askJson(
      address,
      const ['hello'],
      HelloReply.fromJson,
      onConnected: (certificate) => consoleId = consoleIdOf(certificate),
    );
    return (consoleId: consoleId, reply: reply);
  }

  @override
  Future<FromConsole<PairAccepted>> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) async {
    late Uint8List certificate;
    late PairingExchange exchange;
    final PairStarted(:exchangeId, :message) = await _askJson(
      address,
      const ['pair', 'start'],
      PairStarted.fromJson,
      onConnected: (shown) {
        certificate = shown;
        exchange = PairingExchange(.app, code: code, certificateDer: shown);
      },
      body: () => PairStartAsk(exchange.message),
    );
    final PairingProofs proofs;
    try {
      proofs = exchange.finish(message);
    } on FormatException {
      throw const BadReply();
    }
    final consoleId = consoleIdOf(certificate);
    final PairFinished(:proof, :accepted) = await _finishPairing(
      address,
      // Somebody in between could have passed the start on as it was, and take
      // the token now.
      consoleId: consoleId,
      ask: PairFinishAsk(
        exchangeId: exchangeId,
        proof: proofs.mine,
        deviceName: deviceName,
        installId: installId,
      ),
    );
    if (!proofs.isTheirs(proof)) throw const WrongCode();
    return (consoleId: consoleId, reply: accepted);
  }

  /// Sends [ask], and again when no answer comes: the console may have paired
  /// this device already, and its code is used up then.
  Future<PairFinished> _finishPairing(
    ConsoleAddress address, {
    required String consoleId,
    required PairFinishAsk ask,
  }) async {
    for (var tries = 1; ; tries++) {
      try {
        return await _askJson(
          address,
          const ['pair', 'finish'],
          PairFinished.fromJson,
          consoleId: consoleId,
          body: () => ask,
        );
      } on NoConsole {
        if (tries == _finishTries) rethrow;
        await Future<void>.delayed(_betweenFinishes);
      }
    }
  }

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) async {
    final address = access.address;
    final connecting = WebSocket.connect(
      '${_uri(address, const ['ws'], scheme: 'wss')}',
      headers: _headersOf(access),
      // The messages are small, and packing them costs the console time.
      compression: CompressionOptions.compressionOff,
      customClient: _httpFor(consoleId: access.consoleId),
    );
    try {
      final socket = await connecting.timeout(_answerLimit);
      return SocketConsoleLink(socket)..send(hello);
    } on TimeoutException {
      // It may still open, and then nobody would close it.
      connecting.then((socket) => socket.close()).ignore();
      throw const NoConsole();
    } on WebSocketException catch (error) {
      throw switch (error.httpStatusCode) {
        HttpStatus.unauthorized => const UnknownDevice(),
        HttpStatus.tooManyRequests => const TooManyDevices(),
        _ => const BadReply(),
      };
    } on IOException {
      throw const NoConsole();
    }
  }

  @override
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId) =>
      _askJson(
        access.address,
        ['takes', takeId, 'files'],
        TakeFilesReply.fromJson,
        access: access,
      );

  @override
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId) async {
    final peaks = await _ask(
      access.address,
      ['takes', takeId, 'peaks'],
      access: access,
      limit: _takeLimit,
    );
    return peaks.length == kPeakCount ? peaks : throw const BadReply();
  }

  @override
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  }) {
    HttpClientRequest? asking;
    var stopped = false;

    Future<PartBody> ask(PartFound? part) async {
      // The rest of another version is of no use.
      final found = part?.etag == file.etag ? part : null;
      final request = asking = await _request(access.address, [
        'takes',
        takeId,
        'files',
        ...file.name.split('/'),
      ], access: access);
      if (stopped) request.abort();
      if (found != null) {
        request.headers
          ..set(HttpHeaders.rangeHeader, 'bytes=${found.bytes}-')
          ..set(HttpHeaders.ifRangeHeader, found.etag);
      }
      final response = await request.close().timeout(_answerLimit);
      final bytes = response.timeout(_bytesLimit);
      final etag = response.headers.value(HttpHeaders.etagHeader) ?? file.etag;
      switch (response.statusCode) {
        case HttpStatus.ok when etag != file.etag:
          throw const FileChanged();
        case HttpStatus.ok when response.contentLength >= 0:
          return (
            etag: etag,
            from: 0,
            total: response.contentLength,
            bytes: bytes,
          );
        case HttpStatus.partialContent when found != null:
          final (:from, :total) = _rangeOf(response);
          return (etag: found.etag, from: from, total: total, bytes: bytes);
        // More is here than the file has, or just all of it.
        case HttpStatus.requestedRangeNotSatisfiable when found != null:
          request.abort();
          return await ask(null);
        case _:
          throw _refusalOf(response, await _bodyOf(response));
      }
    }

    return downloadPart(
      to: to,
      ask: (found) => _orNoConsole(() => ask(found)),
      stop: () {
        stopped = true;
        asking?.abort();
      },
    );
  }

  @override
  Future<TakePedalsReply> takePedals(
    ConsoleAccess access,
    String takeId, {
    required String language,
  }) => _askJson(
    access.address,
    ['takes', takeId, 'pedals'],
    TakePedalsReply.fromJson,
    access: access,
    language: language,
    limit: _takeLimit,
  );

  @override
  Future<TakeBoard> setTakePedals(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required PedalsAsk ask,
    required String language,
  }) => _askJson(
    access.address,
    ['takes', takeId, 'pedals', track],
    TakeBoard.fromJson,
    access: access,
    body: () => ask,
    language: language,
    limit: _takeLimit,
  );

  @override
  Future<RemadeReply> remade(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
  }) => _askJson(
    access.address,
    ['takes', takeId, 'remade', track, name],
    RemadeReply.fromJson,
    access: access,
  );

  @override
  Stream<List<int>> remadePiece(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
    required int piece,
  }) {
    final bytes = StreamController<List<int>>();
    HttpClientRequest? asking;
    StreamSubscription<List<int>>? receiving;
    var stopped = false;

    void fail(LinkException error) {
      bytes.addError(error);
      unawaited(bytes.close());
    }

    Future<void> run() async {
      try {
        final response = await _orNoConsole(() async {
          final request = asking = await _request(access.address, [
            'takes',
            takeId,
            'remade',
            track,
            name,
            '$piece',
          ], access: access);
          if (stopped) request.abort();
          final response = await request.close().timeout(_answerLimit);
          return response.statusCode == HttpStatus.ok
              ? response
              : throw _refusalOf(response, await _bodyOf(response));
        });
        receiving = response
            .timeout(_bytesLimit)
            .listen(
              bytes.add,
              onError: (Object _) => fail(const NoConsole()),
              onDone: bytes.close,
              cancelOnError: true,
            );
      } on LinkException catch (error) {
        fail(error);
      }
    }

    bytes
      ..onListen = run
      ..onPause = (() => receiving?.pause())
      ..onResume = (() => receiving?.resume())
      ..onCancel = () {
        stopped = true;
        asking?.abort();
        return receiving?.cancel();
      };
    return bytes.stream;
  }

  static final RegExp _contentRange = RegExp(r'^bytes (\d+)-\d+/(\d+)$');

  static ({int from, int total}) _rangeOf(HttpClientResponse response) {
    final range = _contentRange.firstMatch(
      response.headers.value(HttpHeaders.contentRangeHeader) ?? '',
    );
    return range == null
        ? throw const BadReply()
        : (from: int.parse(range[1]!), total: int.parse(range[2]!));
  }

  Future<T> _askJson<T>(
    ConsoleAddress address,
    List<String> path,
    T Function(Map<String, Object?> json) read, {
    ConsoleAccess? access,
    String? consoleId,
    WireValue Function()? body,
    String? language,
    void Function(Uint8List certificate)? onConnected,
    Duration limit = _answerLimit,
  }) async {
    final reply = await _ask(
      address,
      path,
      access: access,
      consoleId: consoleId,
      body: body,
      language: language,
      onConnected: onConnected,
      limit: limit,
    );
    try {
      return read(_decode(reply));
    } on CompanionFormatException {
      throw const BadReply();
    }
  }

  /// Asks for [path], or posts [body] to it, and gives the bytes of the answer,
  /// which has to begin within [limit]. The body is made when the connection is
  /// there.
  Future<Uint8List> _ask(
    ConsoleAddress address,
    List<String> path, {
    ConsoleAccess? access,
    String? consoleId,
    WireValue Function()? body,
    String? language,
    void Function(Uint8List certificate)? onConnected,
    Duration limit = _answerLimit,
  }) => _orNoConsole(() async {
    final request = await _request(
      address,
      path,
      access: access,
      consoleId: consoleId,
      body: body,
      language: language,
      onConnected: onConnected,
    );
    try {
      final response = await request.close().timeout(limit);
      final reply = await _bodyOf(response);
      return response.statusCode == HttpStatus.ok
          ? reply
          : throw _refusalOf(response, reply);
    } on TimeoutException {
      request.abort();
      rethrow;
    }
  });

  static Future<T> _orNoConsole<T>(Future<T> Function() ask) async {
    try {
      return await ask();
    } on IOException {
      throw const NoConsole();
    } on TimeoutException {
      throw const NoConsole();
    }
  }

  Future<HttpClientRequest> _request(
    ConsoleAddress address,
    List<String> path, {
    ConsoleAccess? access,
    String? consoleId,
    WireValue Function()? body,
    String? language,
    void Function(Uint8List certificate)? onConnected,
  }) async {
    final http = _httpFor(
      consoleId: access?.consoleId ?? consoleId,
      onConnected: onConnected,
    );
    final request = await http.openUrl(
      body == null ? 'GET' : 'POST',
      _uri(address, path, language: language),
    );
    request
      // The token goes nowhere but to this console.
      ..followRedirects = false
      // A connection kept from before the device slept is dead, and nothing
      // says so before a request is lost on it.
      ..persistentConnection = false;
    _headersOf(access).forEach(request.headers.set);
    if (body != null) {
      final bytes = utf8.encode(CompanionCodec.encode(body()));
      request
        ..headers.contentType = ContentType.json
        ..contentLength = bytes.length
        ..add(bytes);
    }
    return request;
  }

  static Map<String, String> _headersOf(ConsoleAccess? access) => {
    if (access != null)
      HttpHeaders.authorizationHeader: 'Bearer ${access.token}',
  };

  /// Throws a [NoConsole] for an address that cannot be one: the player can
  /// type it.
  static Uri _uri(
    ConsoleAddress address,
    List<String> path, {
    String scheme = 'https',
    String? language,
  }) {
    final ConsoleAddress(:host, :port) = address;
    if (host.isEmpty || port < 1 || port > 0xFFFF) throw const NoConsole();
    try {
      return Uri(
        scheme: scheme,
        host: host,
        port: port,
        pathSegments: path,
        queryParameters: language == null ? null : {'language': language},
      );
    } on FormatException {
      throw const NoConsole();
    }
  }

  static Future<Uint8List> _bodyOf(HttpClientResponse response) async {
    final body = BytesBuilder();
    await for (final chunk in response.timeout(_answerLimit)) {
      body.add(chunk);
      if (body.length > kMaxServerFrameBytes) throw const BadReply();
    }
    return body.takeBytes();
  }

  static Map<String, Object?> _decode(List<int> body) =>
      CompanionCodec.decodeBody(utf8.decode(body, allowMalformed: true));

  static LinkException _refusalOf(HttpClientResponse response, List<int> body) {
    // A console that forgot this device says no more than that.
    if (response.statusCode == HttpStatus.unauthorized) {
      return const UnknownDevice();
    }
    try {
      return switch (RouteRefusal.fromJson(_decode(body)).reason) {
        .pairingClosed => const PairingClosed(),
        .wrongCode => const WrongCode(),
        .slowDown => const SlowDown(),
        .badMessage => const BadReply(),
        .unknownDevice => const UnknownDevice(),
        .tooManyDevices => const TooManyDevices(),
        .notFound => const NotFound(),
        .takeRunning => const TakeRunning(),
        .playing => const StillPlaying(),
      };
    } on CompanionFormatException {
      return const BadReply();
    }
  }
}
