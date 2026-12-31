// Measures what plain and encrypted traffic cost the console, next to its
// playing app (SEG-324). It is a program of its own and shares only how
// it sends with the app. docs/COMPANION.md says how to run it.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:companion_server_client/src/guarded_server_socket.dart';

/// As in `take_downloads.dart`.
const int _chunkBytes = 64 * 1024;
const int _megabyte = 1024 * 1024;

const String _usage = '''
link_load serve <port> <certificate> <key> <file>
    Plain HTTP at <port>, TLS at the next one. Sends <file> over and over.
link_load get <host> <port> <plain|tls> <MB/s> <seconds> [<MB/s>]
    Downloads at that rate. With the last number, reads no faster than that,
    as a busy tablet does.
link_load connect <host> <port> <plain|tls> <per second> <seconds>
    Opens new connections at that rate, one small request on each.''';

Future<void> main(List<String> arguments) async {
  switch (arguments) {
    case ['serve', final port, final certificate, final key, final file]:
      await _serve(int.parse(port), certificate, key, File(file));
    case [
          'get',
          final host,
          final port,
          final kind,
          final rate,
          final time,
          ...final reads,
        ]
        when reads.length < 2:
      await _Client(host, int.parse(port), kind).get(
        rate,
        int.parse(time),
        readRate: reads.isEmpty ? double.infinity : double.parse(reads.single),
      );
    case [
      'connect',
      final host,
      final port,
      final kind,
      final rate,
      final time,
    ]:
      await _Client(
        host,
        int.parse(port),
        kind,
      ).connect(int.parse(rate), int.parse(time));
    case _:
      print(_usage);
      exitCode = 64;
  }
}

Future<void> _serve(int port, String certificate, String key, File file) async {
  final context = SecurityContext()
    ..useCertificateChain(certificate)
    ..usePrivateKey(key)
    ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;
  final any = InternetAddress.anyIPv4;
  final plain = await ServerSocket.bind(any, port);
  final tls = await SecureServerSocket.bind(any, port + 1, context);
  print('plain at $port, TLS at ${port + 1}');
  for (final socket in [
    _EvenServerSocket(plain, plain.address, plain.port),
    _EvenServerSocket(tls, tls.address, tls.port),
  ]) {
    HttpServer.listenOn(socket)
        .listen((request) => unawaited(_answer(request, file)));
  }
}

Future<void> _answer(HttpRequest request, File file) async {
  final response = request.response;
  try {
    if (request.uri.path == '/load') {
      final asked = request.uri.queryParameters;
      final rate = (double.parse(asked['rate']!) * _megabyte).round();
      final bytes = rate * int.parse(asked['seconds']!);
      // As for a take: without it each chunk would need small writes more.
      response.contentLength = bytes;
      await response.addStream(_paced(file, bytes, bytesPerSecond: rate));
    } else {
      response.write(jsonEncode({'ticks': _processorTicks()}));
    }
    await response.close();
  } on Exception catch (error) {
    print('ended: $error');
  }
}

/// [bytes] of [file], over and over, in the steps in which the console sends a
/// take.
Stream<List<int>> _paced(
  File file,
  int bytes, {
  required int bytesPerSecond,
}) async* {
  final clock = Stopwatch()..start();
  final source = await file.open();
  final step = _chunkBytes * Duration.microsecondsPerSecond ~/ bytesPerSecond;
  var next = 0;
  try {
    for (var left = bytes; left > 0;) {
      final now = clock.elapsedMicroseconds;
      final at = max(now, next);
      next = at + step;
      await Future<void>.delayed(Duration(microseconds: at - now));
      var chunk = await source.read(min(left, _chunkBytes));
      if (chunk.isEmpty) {
        await source.setPosition(0);
        chunk = await source.read(min(left, _chunkBytes));
      }
      if (chunk.isEmpty) throw const FileSystemException('The file is empty');
      left -= chunk.length;
      yield chunk;
    }
  } finally {
    await source.close();
  }
}

/// The processor time of this process in ticks, 100 of which are a second.
int _processorTicks() {
  if (!Platform.isLinux) return 0;
  final stat = File('/proc/self/stat').readAsStringSync();
  // After the name, which may have spaces: the state, and ten fields more.
  final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
  return int.parse(fields[11]) + int.parse(fields[12]);
}

/// Sends evenly on each connection, as the console's server does.
class _EvenServerSocket extends StreamView<Socket> implements ServerSocket {
  new(Stream<Socket> socket, this.address, this.port)
    : super(
        socket.map((connection) {
          if (Platform.isLinux) connection.setRawOption(evenSending);
          return connection;
        }),
      );

  @override
  final InternetAddress address;

  @override
  final int port;

  // The program serves until it is ended.
  @override
  Future<ServerSocket> close() async => this;
}

class _Client {
  new(this._host, int port, this._kind)
    : _port = _kind == 'tls' ? port + 1 : port;

  final String _host;
  final int _port;
  final String _kind;

  Future<HttpClientResponse> _ask(HttpClient client, String path) async {
    final scheme = _kind == 'tls' ? 'https' : 'http';
    final request = await client.getUrl(
      Uri.parse('$scheme://$_host:$_port$path'),
    );
    request.persistentConnection = false;
    return await request.close();
  }

  // The certificate is the tool's own, and it carries nothing worth reading.
  HttpClient _open() =>
      HttpClient(context: SecurityContext())
        ..badCertificateCallback = (_, _, _) => true;

  Future<int> _ticks() async {
    final client = _open();
    final response = await _ask(client, '/ticks');
    final body = await utf8.decodeStream(response);
    client.close();
    return (jsonDecode(body) as Map<String, dynamic>)['ticks'] as int;
  }

  Future<void> get(String rate, int seconds, {required double readRate}) async {
    final client = _open();
    final before = await _ticks();
    final clock = Stopwatch()..start();
    final response = await _ask(client, '/load?rate=$rate&seconds=$seconds');
    var bytes = 0;
    await for (final chunk in response) {
      bytes += chunk.length;
      final due = bytes / _megabyte / readRate * Duration.microsecondsPerSecond;
      final wait = due.round() - clock.elapsedMicroseconds;
      if (wait > 0) await Future<void>.delayed(Duration(microseconds: wait));
    }
    final took = clock.elapsedMicroseconds / Duration.microsecondsPerSecond;
    final used = await _ticks() - before;
    client.close();
    print(
      'get $_kind asked $rate MB/s '
      'got ${(bytes / _megabyte / took).toStringAsFixed(1)} MB/s '
      'processor ${(used / took).toStringAsFixed(1)} % of a core',
    );
  }

  Future<void> connect(int perSecond, int seconds) async {
    final before = await _ticks();
    final clock = Stopwatch()..start();
    final times = <int>[];
    var failed = 0;
    final open = <Future<void>>[];
    for (var i = 0; i < perSecond * seconds; i++) {
      final due = i * Duration.microsecondsPerSecond ~/ perSecond;
      final wait = due - clock.elapsedMicroseconds;
      await Future<void>.delayed(Duration(microseconds: max(0, wait)));
      open.add(() async {
        final began = clock.elapsedMicroseconds;
        final client = _open();
        try {
          await (await _ask(client, '/ticks')).drain<void>();
          times.add(clock.elapsedMicroseconds - began);
        } on IOException {
          failed++;
        } finally {
          client.close();
        }
      }());
    }
    await open.wait;
    final took = clock.elapsedMicroseconds / Duration.microsecondsPerSecond;
    final used = await _ticks() - before;
    times.sort();
    final median = times.isEmpty ? 0 : times[times.length ~/ 2] / 1000;
    print(
      'connect $_kind $perSecond a second, median $median ms, '
      '$failed failed, processor ${(used / took).toStringAsFixed(1)} '
      '% of a core',
    );
  }
}
