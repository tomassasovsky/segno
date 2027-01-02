import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_address.dart';
import 'package:console_link_client/src/console_link_client.dart';

/// Sends each call to the pretend console or to a real one, by its address, so
/// that nobody else has to choose.
class RoutingConsoleLinkClient implements ConsoleLinkClient {
  /// Creates a [RoutingConsoleLinkClient].
  const new({required this._socket, required this._pretend});

  final ConsoleLinkClient _socket;
  final ConsoleLinkClient _pretend;

  ConsoleLinkClient _at(ConsoleAddress address) =>
      address == ConsoleAddress.pretend ? _pretend : _socket;

  @override
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address) =>
      _at(address).hello(address);

  @override
  Future<FromConsole<PairAccepted>> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) => _at(address)
      .pair(address, code: code, deviceName: deviceName, installId: installId);

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) => _at(access.address).open(access, hello: hello);

  @override
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId) =>
      _at(access.address).takeFiles(access, takeId);

  @override
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId) =>
      _at(access.address).takePeaks(access, takeId);

  @override
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  }) =>
      _at(access.address).download(access, takeId: takeId, file: file, to: to);

  @override
  Future<TakePedalsReply> takePedals(
    ConsoleAccess access,
    String takeId, {
    required String language,
  }) => _at(access.address).takePedals(access, takeId, language: language);

  @override
  Future<TakeBoard> setTakePedals(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required PedalsAsk ask,
    required String language,
  }) => _at(
    access.address,
  ).setTakePedals(access, takeId, track: track, ask: ask, language: language);

  @override
  Future<RemadeReply> remade(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
  }) => _at(access.address).remade(access, takeId, track: track, name: name);

  @override
  Stream<List<int>> remadePiece(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
    required int piece,
  }) =>
      _at(access.address)
          .remadePiece(access, takeId, track: track, name: name, piece: piece);
}
