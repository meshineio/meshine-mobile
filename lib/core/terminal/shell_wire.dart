import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:deskconn_mobile_app/core/wamp/core_client.dart';
import 'package:deskconn_mobile_app/core/wamp/session_encryption.dart';

import 'terminal_encryption.dart';

/// Envelope kinds of the shell and persistent terminal protocols.
const int shellKindControl = 0;
const int shellKindData = 1;

const Duration _requestTimeout = Duration(seconds: 15);
const int _maxFrameSize = 16 * 1024 * 1024;

class ShellStreamException implements Exception {
  ShellStreamException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One encrypted stream to the desktop, as the shell and persistent terminal protocols use it:
/// length-prefixed frames, a key exchange, then envelopes of a kind byte and encrypted bytes.
class ShellWire {
  ShellWire._(this._stream, this._enc);

  final RPCByteStream _stream;
  final Encryption _enc;
  bool _closed = false;
  Future<void> _pendingWrite = Future.value();

  bool get isClosed => _closed;

  Future<void> get written => _pendingWrite;

  /// Whether a session's desktop has read a request sent with the call.
  static final Expando<bool> _readsRequests = Expando();

  /// Opens [procedure]'s stream and exchanges keys on it.
  static Future<ShellWire> open(Session session, String procedure) async =>
      _exchangeKeys(await session.openRPCStream(procedure));

  /// Opens the persistent terminals' stream, makes [request] and returns the desktop's answer.
  ///
  /// The request goes with the call, encrypted with the session's keys, which takes one round
  /// trip. A desktop that doesn't read it there, such as an older one, returns no salt: it is then
  /// made on the stream, after exchanging keys.
  static Future<(ShellWire, Map<String, dynamic>)> request(
    Session session,
    String procedure,
    Map<String, dynamic> request,
  ) async {
    final plaintext = utf8.encode(jsonEncode(request));
    final encryption = SessionEncryption.deskconnd(session);
    final keys = await encryption.keysForPath();
    final encrypted = keys.encrypt(plaintext);
    final (salt, stream) = await session.callForStream(procedure, encrypted);
    final ShellWire wire;
    if (salt == null) {
      // It read them before, so it has lost the keys, as when it restarts: the next request gets new ones.
      if (_readsRequests[session] ?? false) encryption.invalidate(keys);
      wire = await _exchangeKeys(stream);
    } else {
      _readsRequests[session] = true;
      wire = ShellWire._(stream, await keys.forTerminalStream(coerceBytes(salt), encrypted));
    }
    try {
      if (salt == null) await wire.write(shellKindControl, plaintext);
      return (wire, await wire.readControl());
    } catch (_) {
      await wire.close();
      rethrow;
    }
  }

  static Future<ShellWire> _exchangeKeys(RPCByteStream stream) async {
    final wire = ShellWire._(stream, await Encryption.create());
    try {
      await stream.writeAll(_frame(utf8.encode(jsonEncode({'public_key': base64Encode(wire._enc.clientPublicKey)}))));
      final reply = jsonDecode(utf8.decode(await wire._readFrame().timeout(_requestTimeout))) as Map<String, dynamic>;
      final relayError = reply['error'] as String?;
      if (relayError != null && relayError.isNotEmpty) throw ShellStreamException(relayError);
      await wire._enc.acceptServerKey([...utf8.encode('KEY:'), ...base64Decode(reply['public_key'] as String)]);
    } catch (_) {
      await wire.close();
      rethrow;
    }
    return wire;
  }

  static Uint8List _frame(List<int> payload) {
    final framed = Uint8List(4 + payload.length);
    ByteData.sublistView(framed).setUint32(0, payload.length);
    framed.setRange(4, framed.length, payload);
    return framed;
  }

  Future<Uint8List> _readFrame() async {
    final header = await _stream.readExact(4);
    if (header.length != 4) throw ShellStreamException('shell stream closed');
    final length = ByteData.sublistView(header).getUint32(0);
    if (length > _maxFrameSize) throw ShellStreamException('shell frame too large: $length bytes');
    if (length == 0) return Uint8List(0);
    return _stream.readExact(length);
  }

  /// Writes one envelope now, for the requests that wait for their answer.
  Future<void> write(int kind, List<int> plaintext) => _stream.writeAll(_frame([kind, ..._enc.encrypt(plaintext)]));

  /// Queues one envelope: typing, resizes and pings all write to the one stream, and chaining
  /// keeps their frames from interleaving.
  void send(int kind, List<int> plaintext) {
    if (_closed) return;
    final framed = _frame([kind, ..._enc.encrypt(plaintext)]);
    _pendingWrite = _pendingWrite.then((_) => _stream.writeAll(framed)).catchError((Object _) {});
  }

  void sendControl(Map<String, dynamic> msg) => send(shellKindControl, utf8.encode(jsonEncode(msg)));

  /// The next envelope's kind and plaintext. Envelopes that don't decrypt are skipped. Throws once
  /// the stream ends.
  Future<(int, Uint8List)> read({Duration? timeout}) async {
    while (true) {
      final pending = _readFrame();
      final message = await (timeout == null ? pending : pending.timeout(timeout));
      if (message.isEmpty) continue;
      try {
        return (message[0], _enc.decrypt(message.sublist(1)));
      } catch (_) {
        continue;
      }
    }
  }

  /// The next control message, which a request waits for.
  Future<Map<String, dynamic>> readControl() async {
    final (kind, plaintext) = await read(timeout: _requestTimeout);
    if (kind != shellKindControl) throw ShellStreamException('unexpected shell response');
    return jsonDecode(utf8.decode(plaintext)) as Map<String, dynamic>;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    // What was queued last, such as a detach, goes out before the stream closes.
    try {
      await _pendingWrite.timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await _stream.close();
    } catch (_) {}
  }
}
