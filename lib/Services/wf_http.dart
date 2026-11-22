// ═════════════════════════════════════════════════════════════════════════════
// WfHttp — the one keep-alive connection to Work-Force (build 96, LABLI1, owner 22 Nov)
//
// Prod 20 Nov: on weak 4.5G every call paid a fresh DNS + TCP + TLS (top-level http.get makes a
// new client per call), waited one 30 s timeout and was never retried after a timeout. Now:
//   • one shared client per isolate (HttpClient, so WfTls's pinned roots apply as before),
//     idle connections closed after 15 s; dropped on a network change (WfNetMonitor)
//   • connect at most 10 s, the whole reply at most 25 s
//   • one immediate retry on a NEW connection for GETs and for POSTs that carry a clientRef
//     (the server answers a repeat with the same record), after a timeout or a broken connection
//   • every failure is classified by stage (dns / connect / tls / response) and address family
//     (v4 / v6), so the IPv6 question can be settled from the field (WfNetDiag)
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

class WfHttp {
  WfHttp._();

  static const connectTimeout = Duration(seconds: 10);
  static const replyTimeout = Duration(seconds: 25);
  static const idleTimeout = Duration(seconds: 15);

  static HttpClient? _io;
  static http.Client? _client;

  /// The shared client (made on first use, after WfTls.install() put the pin in place).
  static http.Client get client {
    final c = _client;
    if (c != null) return c;
    final io = HttpClient()
      ..connectionTimeout = connectTimeout
      ..idleTimeout = idleTimeout;
    _io = io;
    return _client = IOClient(io);
  }

  /// Network changed / a connection broke: the next call opens a new connection. Calls still
  /// running on the old one finish (close without force).
  static void reset() {
    final io = _io;
    _io = null;
    _client = null;
    try { io?.close(); } catch (_) {}
  }

  /// Pure: may a call that failed on the network be sent again at once? GETs always; POST / PUT
  /// only with a clientRef in the body (a repeat makes no second record).
  static bool repeatable(String method, Object? body) {
    if (method == 'GET') return true;
    return body is Map && body['clientRef'] is String && (body['clientRef'] as String).isNotEmpty;
  }

  /// Pure: the stage a network failure happened at.
  ///   dns      — the name could not be looked up
  ///   connect  — no TCP connection within [connectTimeout] (or refused / unreachable)
  ///   tls      — the secure handshake failed
  ///   response — connected, but no (complete) answer within [replyTimeout], or the line dropped
  static String stageOf(Object e) {
    final t = '${e.runtimeType} $e'.toLowerCase();
    if (e is HandshakeException || e is TlsException || t.contains('handshake') || t.contains('certificate')) return 'tls';
    if (t.contains('failed host lookup') || t.contains('no address associated') || t.contains('nodename')) return 'dns';
    if (e is TimeoutException) return 'response';
    if (e is SocketException) {
      if (t.contains('connection timed out') || t.contains('timed out') || t.contains('refused') ||
          t.contains('network is unreachable') || t.contains('no route')) {
        return 'connect';
      }
      return e.address != null ? 'connect' : 'response';
    }
    return 'response';   // http.ClientException: the connection closed while waiting
  }

  /// Pure: v4 / v6 of the address a connect failure names (null when the error has none).
  static String? familyOf(Object e) {
    if (e is SocketException && e.address != null) {
      return e.address!.type == InternetAddressType.IPv6 ? 'v6' : e.address!.type == InternetAddressType.IPv4 ? 'v4' : null;
    }
    return null;
  }
}
