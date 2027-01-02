import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/src/companion_requests.dart';
import 'package:companion_server_client/src/companion_server_client.dart';
import 'package:companion_server_client/src/guarded_server_socket.dart';
import 'package:companion_server_client/src/metered_socket.dart';
import 'package:companion_server_client/src/served_take.dart';
import 'package:companion_server_client/src/socket_companion_connection.dart';
import 'package:companion_server_client/src/stranger_rate.dart';
import 'package:companion_server_client/src/take_downloads.dart';
import 'package:crypto/crypto.dart';

/// How long a request may take to arrive, and its answer to leave.
const Duration _requestLimit = Duration(seconds: 5);

/// The longest body a request may have, but for a [PedalsAsk].
const int _maxBodyBytes = 4 * 1024;

/// How often the console's addresses are read again.
const Duration _addressesEvery = Duration(seconds: 5);

const Duration _retryAfter = Duration(seconds: 5);

/// What the name of a remade sound and the number of a piece can be.
final RegExp _remadeName = RegExp(r'^[\w-]+$');
final RegExp _pieceNumber = RegExp(r'^\d{1,6}$');

final RegExp _bearer = RegExp(r'^Bearer (\S+)$', caseSensitive: false);

/// What a route answers.
typedef _Reply = ({int status, Uint8List body, ContentType type});

/// The [CompanionServer] over `dart:io`. It speaks TLS only.
class HttpCompanionServer implements CompanionServer {
  new _(
    this._socket,
    this._requests,
    this._log, {
    required Duration Function() elapsed,
  }) : _http = HttpServer.listenOn(_socket),
       port = _socket.port,
       _strangers = StrangerRate(
         elapsed,
         perAddress: kMaxStrangerRequestsPerAddress,
         inAll: kMaxStrangerRequests,
       ) {
    // Now, so that it knows before the first request whether to wait.
    _downloads = TakeDownloads(
      paused: _requests.downloadsPaused,
      onError: _report,
    );
    // It closes a connection between one and two of these after its last
    // request, and one that has sent no whole head just the same.
    _http
      ..idleTimeout = _requestLimit ~/ 2
      ..listen(_answer, onError: _report);
    _addressTimer = Timer.periodic(_addressesEvery, (_) => _readAddresses());
  }

  /// Opens the server. Throws what `dart:io` throws when the port cannot be
  /// opened, or when it cannot use the certificate.
  static Future<HttpCompanionServer> open({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
    required void Function(String message)? log,
  }) async {
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(certificate))
      ..usePrivateKeyBytes(utf8.encode(privateKey))
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;
    // A console without IPv6 cannot open `anyIPv6`.
    final socket = await RawServerSocket.bind(InternetAddress.anyIPv4, port);
    final clock = Stopwatch()..start();
    Duration elapsed() => clock.elapsed;
    final server = HttpCompanionServer._(
      GuardedServerSocket(
        socket,
        handshake: (socket) => RawSecureSocket.secureServer(socket, context),
        elapsed: elapsed,
      ),
      requests,
      log,
      elapsed: elapsed,
    );
    await server._readAddresses();
    return server;
  }

  final GuardedServerSocket _socket;
  final HttpServer _http;
  final CompanionRequests _requests;
  final void Function(String message)? _log;
  late final TakeDownloads _downloads;
  final Set<SocketCompanionConnection> _links = {};
  late final Timer _addressTimer;
  final StrangerRate _strangers;
  bool _isClosed = false;

  @override
  final int port;

  @override
  List<String> addresses = const [];

  @override
  void endDownload(String deviceId) => _downloads.end(deviceId);

  @override
  Future<void> close() async {
    _isClosed = true;
    _addressTimer.cancel();
    for (final link in [..._links]) {
      link.cut();
    }
    await _downloads.close();
    // The HTTP server does not close a socket that it was given.
    await _socket.close();
    await _http.close(force: true);
  }

  Future<void> _readAddresses() =>
      NetworkInterface.list(type: InternetAddressType.IPv4).then<void>(
        (interfaces) => addresses = [
          for (final NetworkInterface(:addresses) in interfaces)
            for (final address in addresses) address.address,
        ],
        // The next time may do.
        onError: _report,
      );

  // Only its type: the text of an error can quote a proof or a token.
  void _report(Object error, StackTrace stackTrace) =>
      _log?.call('companion server: ${error.runtimeType}\n$stackTrace');

  /// Answers one request, and never throws.
  Future<void> _answer(HttpRequest request) async {
    final response = request.response..deadline = _requestLimit;
    response.done.ignore();
    try {
      final reply = await _route(request);
      if (reply == null) return;
      response.deadline = _requestLimit;
      final (:status, :body, :type) = reply;
      response
        ..statusCode = status
        ..headers.contentType = type
        ..contentLength = body.length;
      if (status == HttpStatus.serviceUnavailable) {
        response.headers.set(
          HttpHeaders.retryAfterHeader,
          _retryAfter.inSeconds,
        );
      }
      response.add(body);
      await response.close();
    } on Object catch (error, stackTrace) {
      _report(error, stackTrace);
      response.deadline = Duration.zero;
    }
  }

  /// What to say to [request], or null when that has been said.
  Future<_Reply?> _route(HttpRequest request) async {
    // Null when the device is gone already.
    final address = request.connectionInfo?.remoteAddress.address ?? '';
    final token = _tokenOf(request);
    final deviceId = token == null ? null : await _requests.deviceOf(token);
    if (deviceId != null) {
      _socket.trust(address);
    } else if (!_strangers.allows(address)) {
      // To say why would be as much work as to answer.
      request.response.deadline = Duration.zero;
      return null;
    }
    // A browser says which page asks. No page has any business here.
    if (request.headers['origin'] != null) {
      return _refuse(.badMessage, status: HttpStatus.forbidden);
    }
    final path = _pathOf(request);
    final method = switch (path) {
      ['pair', 'start'] ||
      ['pair', 'finish'] ||
      ['takes', _, 'pedals', _] => 'POST',
      ['hello'] ||
      ['ws'] ||
      ['takes', _, 'peaks'] ||
      ['takes', _, 'files', ...] ||
      ['takes', _, 'pedals'] ||
      ['takes', _, 'remade', _, _] ||
      ['takes', _, 'remade', _, _, _] => 'GET',
      _ => null,
    };
    if (method == null) return _refuse(.notFound);
    if (request.method != method) {
      return _refuse(.badMessage, status: HttpStatus.methodNotAllowed);
    }
    switch (path) {
      case ['hello']:
        return _say(_requests.hello());
      case ['pair', 'start']:
        return await _startPairing(request, address);
      case ['pair', 'finish']:
        return await _finishPairing(request);
    }
    if (deviceId == null) return _refuse(.unknownDevice);
    switch (path) {
      case ['takes', final takeId, 'peaks']:
        // The console may have to read the whole take first.
        request.response.deadline = null;
        return switch (await _requests.peaks(takeId)) {
          PeaksReady(:final bytes) => (
            status: HttpStatus.ok,
            body: bytes,
            type: ContentType.binary,
          ),
          PeaksRefused(:final reason) => _refuse(reason),
        };
      case ['takes', final takeId, 'files']:
        final take = await _requests.files(takeId);
        return take == null ? _refuse(.notFound) : _say(take.toReply());
      case ['takes', final takeId, 'files', ...final name]:
        final file = await _fileOf(takeId, name.join('/'));
        if (file == null) return _refuse(.notFound);
        // The player may have forgotten the device since.
        if (await _requests.deviceOf(token!) == null) {
          return _refuse(.unknownDevice);
        }
        if (_downloads.isPaused) return _refuse(.takeRunning);
        await _downloads.send(request, file, deviceId: deviceId);
        return null;
      case ['takes', final takeId, 'pedals']:
        // The console may have to read the whole log of the take first.
        request.response.deadline = null;
        final pedals = await _requests.takePedals(
          takeId,
          language: _languageOf(request),
        );
        return pedals == null ? _refuse(.notFound) : _say(pedals);
      case ['takes', final takeId, 'pedals', final track]:
        return await _setPedals(request, takeId, track);
      case ['takes', final takeId, 'remade', final track, final name]:
        if (!_isRemade(track, name)) return _refuse(.notFound);
        if (_downloads.isPaused) return _refuse(.takeRunning);
        final reply = await _requests.remade(
          takeId,
          track,
          name,
          deviceId: deviceId,
        );
        return reply == null ? _refuse(.notFound) : _say(reply);
      case [
        'takes',
        final takeId,
        'remade',
        final track,
        final name,
        final number,
      ]:
        if (!_isRemade(track, name) || !_pieceNumber.hasMatch(number)) {
          return _refuse(.notFound);
        }
        if (_downloads.isPaused) return _refuse(.takeRunning);
        final piece = await _requests.remadePiece(
          takeId,
          track,
          name,
          int.parse(number),
          deviceId: deviceId,
        );
        if (piece == null) return _refuse(.notFound);
        // The player may have forgotten the device since.
        if (await _requests.deviceOf(token!) == null) {
          return _refuse(.unknownDevice);
        }
        if (_downloads.isPaused) return _refuse(.takeRunning);
        await _downloads.sendPiece(request, piece, deviceId: deviceId);
        return null;
      default:
        return await _connect(request, deviceId);
    }
  }

  static List<String> _pathOf(HttpRequest request) {
    try {
      return request.uri.pathSegments;
    } on FormatException {
      return const [];
    }
  }

  /// Whether there can be a remade sound [name] of [track]. The console looks
  /// it up among those it knows; this turns away what cannot be one before the
  /// console is asked.
  static bool _isRemade(String track, String name) =>
      BoardPlace.tryParse(track) != null && _remadeName.hasMatch(name);

  /// The language to answer in, as the WebSocket chooses it.
  static String _languageOf(HttpRequest request) {
    try {
      final language = request.uri.queryParameters['language'];
      if (kCompanionLanguages.contains(language)) return language!;
    } on FormatException {
      // It is none.
    }
    return 'en';
  }

  static String? _tokenOf(HttpRequest request) =>
      switch (request.headers[HttpHeaders.authorizationHeader]) {
        [final value] => _bearer.firstMatch(value)?[1],
        _ => null,
      };

  Future<_Reply> _startPairing(HttpRequest request, String address) async {
    final body = await _bodyOf(request, limit: _maxBodyBytes);
    if (body == null) return _refuseLength();
    final PairStartAsk ask;
    try {
      ask = PairStartAsk.fromJson(_decode(body));
    } on CompanionFormatException {
      return _refuse(.badMessage);
    }
    return switch (_requests.startPairing(ask, address: address)) {
      final PairStarted started => _say(started),
      PairRefused(:final reason) => _refuse(reason),
    };
  }

  Future<_Reply> _finishPairing(HttpRequest request) async {
    final body = await _bodyOf(request, limit: _maxBodyBytes);
    if (body == null) return _refuseLength();
    final PairFinishAsk ask;
    try {
      ask = PairFinishAsk.fromJson(_decode(body));
    } on CompanionFormatException {
      return _refuse(.badMessage);
    }
    return switch (await _requests.finishPairing(ask)) {
      final PairFinished finished => _say(finished),
      PairRefused(:final reason) => _refuse(reason),
    };
  }

  Future<_Reply> _setPedals(
    HttpRequest request,
    String takeId,
    String track,
  ) async {
    if (BoardPlace.tryParse(track) == null) return _refuse(.notFound);
    final body = await _bodyOf(request, limit: kMaxPedalsAskBytes);
    if (body == null) return _refuseLength();
    // The console may have to read the whole log of the take first.
    request.response.deadline = null;
    try {
      final board = await _requests.setTakePedals(
        takeId,
        track,
        PedalsAsk.fromJson(_decode(body)),
        language: _languageOf(request),
      );
      return board == null ? _refuse(.notFound) : _say(board);
    } on CompanionFormatException {
      return _refuse(.badMessage);
    }
  }

  /// The body, or null for one longer than [limit]. Such a one is read to its
  /// end all the same, or its sender would not hear why; the limit on the
  /// request ends that.
  static Future<Uint8List?> _bodyOf(
    HttpRequest request, {
    required int limit,
  }) async {
    final body = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in request) {
      length += chunk.length;
      if (length <= limit) body.add(chunk);
    }
    return length > limit ? null : body.takeBytes();
  }

  static Map<String, Object?> _decode(Uint8List body) =>
      CompanionCodec.decodeBody(utf8.decode(body, allowMalformed: true));

  /// The file [name] of a take, or null when there is none to send.
  Future<ServedFile?> _fileOf(String takeId, String name) async {
    final take = await _requests.files(takeId);
    // Only what the console listed. The name never becomes a path: this runs
    // as root, and would read whatever that leads to.
    final file = take?.files.where((file) => file.name == name).firstOrNull;
    return file != null && await _isPlainFile(file) ? file : null;
  }

  /// Whether [file] is itself in the take, and no link leads elsewhere.
  static Future<bool> _isPlainFile(ServedFile file) async {
    if (await _typeOf(file.path) != FileSystemEntityType.file) return false;
    var folder = File(file.path).parent;
    for (final _ in file.name.split('/').skip(1)) {
      if (await _typeOf(folder.path) != FileSystemEntityType.directory) {
        return false;
      }
      folder = folder.parent;
    }
    return true;
  }

  // The take can be on a slow disk, and this isolate also draws the screen.
  static Future<FileSystemEntityType> _typeOf(String path) =>
      // It is slower than the blocking call, but it does not block.
      // ignore: avoid_slow_async_io
      FileSystemEntity.type(path, followLinks: false);

  Future<_Reply?> _connect(HttpRequest request, String deviceId) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      return _refuse(.badMessage);
    }
    if (!_requests.mayConnect(deviceId)) return _refuse(.tooManyDevices);
    // By hand, because the SDK's own upgrade keeps the socket to itself, and
    // only the socket can be cut.
    final key = request.headers['sec-websocket-key']!.first;
    final response = request.response
      ..statusCode = HttpStatus.switchingProtocols
      ..contentLength = 0;
    response.headers
      ..set(HttpHeaders.connectionHeader, 'Upgrade')
      ..set(HttpHeaders.upgradeHeader, 'websocket')
      ..set('Sec-WebSocket-Accept', _acceptOf(key));
    final socket = MeteredSocket(await response.detachSocket());
    final link = SocketCompanionConnection(
      WebSocket.fromUpgradedSocket(
        socket,
        serverSide: true,
        // The messages are small, and packing them takes time and memory.
        compression: CompressionOptions.compressionOff,
        // One that is a little too long still gets a `bye`. This is for one
        // that would fill the memory, as the meter is for one in many frames.
        maxPayloadLength: kMaxServerFrameBytes,
      ),
      socket,
      deviceId: deviceId,
      onError: _report,
    );
    if (_isClosed) {
      link.cut();
      return null;
    }
    _links.add(link);
    unawaited(link.done.whenComplete(() => _links.remove(link)));
    try {
      _requests.connected(link);
    } on Object catch (error, stackTrace) {
      _report(error, stackTrace);
      link.cut();
    }
    return null;
  }

  /// RFC 6455, 4.2.2.
  static String _acceptOf(String key) => base64Encode(
    sha1
        .convert(ascii.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
        .bytes,
  );

  static _Reply _say(WireValue value, {int status = HttpStatus.ok}) => (
    status: status,
    body: utf8.encode(CompanionCodec.encode(value)),
    type: ContentType.json,
  );

  static _Reply _refuseLength() =>
      _refuse(.badMessage, status: HttpStatus.requestEntityTooLarge);

  static _Reply _refuse(RouteReason reason, {int? status}) =>
      _say(RouteRefusal(reason), status: status ?? reason.status);
}
