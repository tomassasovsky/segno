# pairing_crypto

What the console and the companion app need to trust each other over a network
that they do not trust (SEG-324): the console's self-signed certificate, and
the exchange in which both show that they know the same six digits without
sending them. BoringSSL does the cryptography, through `package:boring`; none
of it is written here.

It is a support package. It does no I/O and keeps no codes, timers or ids:
those belong to `companion_repository`, which makes the console's certificate
with it, and to `console_link_client`. The exchange is not used yet.

## Usage

```dart
import 'package:pairing_crypto/pairing_crypto.dart';

// The console, once. It saves both texts.
final certificate = ConsoleCertificate.generate();

// The app, with the certificate that the connection shows.
final app = PairingExchange(.app, code: typed, certificateDer: shown.der);
send(app.message);

// The console, with its own certificate.
final console = PairingExchange(
  .console,
  code: code,
  certificateDer: certificate.der,
);
send(console.message);

// The app proves first. The console answers only when that proof is right.
final appProofs = app.finish(fromConsole);
send(appProofs.mine);
final consoleProofs = console.finish(fromApp);
if (consoleProofs.isTheirs(proof)) send(consoleProofs.mine);
```

## Notes

- The exchange is SPAKE2 as in Android's wireless debugging. The certificate is
  part of it, so somebody in between who shows their own gets no proof that is
  accepted.
- It allows one try of a code for each exchange. Whoever uses it has to limit
  how many exchanges may begin.
- A certificate's name and dates mean nothing. A device compares the whole
  certificate.
- `boring` is experimental, so its version is exact. Read its changelog before
  changing it.
- Building downloads BoringSSL as a library that the package names by its
  SHA-256.
- `third_party/boringssl/LICENSE` is the licence that `boring` ships for it,
  under a first line that names it. Flutter adds it to an app's open source
  notices.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
