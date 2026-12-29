import 'dart:io';

import 'package:companion_server_client/src/metered_socket.dart';
import 'package:test/test.dart';

void main() {
  group(MeteredSocket, () {
    test(
      'fails aloud when more of a socket is used than it passes on',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final socket = await Socket.connect(server.address, server.port);
        addTearDown(socket.destroy);

        expect(() => MeteredSocket(socket).write('x'), throwsNoSuchMethodError);
      },
    );
  });
}
