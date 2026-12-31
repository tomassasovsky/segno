import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:boring/boring.dart';
import 'package:equatable/equatable.dart';
import 'package:ffi/ffi.dart';
import 'package:pairing_crypto/src/boring_checks.dart';

/// The certificate that a console shows, and its private key.
///
/// The console signs it itself, so its name and dates prove nothing. A device
/// knows the console by the [der] it saw when it was paired.
class ConsoleCertificate extends Equatable {
  /// Creates the [ConsoleCertificate] that was saved as [pem] and
  /// [privateKeyPem].
  const new({required this.pem, required this.privateKeyPem});

  /// Makes a new one, with a new P-256 key. No two are the same.
  factory generate() => BoringArena.using((arena) {
    final key = arena.register(
      checked(EVP_PKEY_generate_from_alg(EVP_pkey_ec_p256())),
      EVP_PKEY_free,
    );
    final certificate = arena.register(checked(X509_new()), X509_free);
    final name = X509_get_subject_name(certificate);
    final text = utf8.encode('Segno');
    check(X509_set_version(certificate, X509_VERSION_3));
    check(ASN1_INTEGER_set(X509_get_serialNumber(certificate), 1));
    checked(ASN1_TIME_set_posix(X509_getm_notBefore(certificate), _notBefore));
    checked(ASN1_TIME_set_posix(X509_getm_notAfter(certificate), _notAfter));
    check(
      X509_NAME_add_entry_by_txt(
        name,
        'CN'.toNativeUtf8(allocator: arena).cast(),
        MBSTRING_UTF8,
        arena.copyBytes(text),
        text.length,
        -1,
        0,
      ),
    );
    check(X509_set_issuer_name(certificate, name));
    check(X509_set_pubkey(certificate, key));
    // It gives the length of the signature, and 0 when it fails.
    check(X509_sign(certificate, key, EVP_sha256()).clamp(0, 1));
    return ConsoleCertificate(
      pem: _written(arena, (out) => PEM_write_bio_X509(out, certificate)),
      privateKeyPem: _written(
        arena,
        (out) => PEM_write_bio_PrivateKey(
          out,
          key,
          nullptr,
          nullptr,
          0,
          nullptr,
          nullptr,
        ),
      ),
    );
  });

  /// 1 January 2020 and 31 December 9999. A console without a network has a
  /// wrong clock, so the certificate is valid at any time it may show.
  static const int _notBefore = 1577836800;
  static const int _notAfter = 253402300799;

  /// The certificate, as `SecurityContext.useCertificateChainBytes` takes it.
  final String pem;

  /// The private key, as `SecurityContext.usePrivateKeyBytes` takes it.
  final String privateKeyPem;

  /// The certificate as a device receives it: `X509Certificate.der`.
  Uint8List get der => base64.decode(
    pem.split('\n').where((line) => !line.startsWith('-----')).join(),
  );

  @override
  List<Object?> get props => [pem, privateKeyPem];

  @override
  String toString() => 'ConsoleCertificate(with a private key)';

  static String _written(
    BoringArena arena,
    int Function(Pointer<BIO> out) write,
  ) {
    final out = arena.register(checked(BIO_new(BIO_s_mem())), BIO_free);
    final text = arena<Pointer<Uint8>>();
    final length = arena<Size>();
    check(write(out));
    check(BIO_mem_contents(out, text, length));
    return ascii.decode(text.value.asTypedList(length.value));
  }
}
