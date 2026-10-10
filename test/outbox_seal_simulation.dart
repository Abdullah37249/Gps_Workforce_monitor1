// ignore_for_file: avoid_print — a dev script run with `dart run`, its output is the point
// v9.4: the store encryption (copied from lib/Services/wf_outbox.dart) — dart run test/outbox_seal_simulation.dart
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
/// Encrypt-then-MAC with HMAC-SHA256: keystream block i = HMAC(k, "enc"|nonce|i), tag = HMAC(k, "mac"|nonce|ct).
class Seal {
  static Uint8List seal(Uint8List key, List<int> plain) {
    final rnd = Random.secure();
    final nonce = Uint8List.fromList(List.generate(16, (_) => rnd.nextInt(256)));
    final ct = _xor(key, nonce, plain);
    final tag = Hmac(sha256, key).convert([...utf8.encode('mac'), ...nonce, ...ct]).bytes;
    return Uint8List.fromList([...nonce, ...tag, ...ct]);
  }

  static Uint8List open(Uint8List key, List<int> data) {
    final nonce = data.sublist(0, 16), tag = data.sublist(16, 48), ct = data.sublist(48);
    final want = Hmac(sha256, key).convert([...utf8.encode('mac'), ...nonce, ...ct]).bytes;
    var diff = 0;
    for (var i = 0; i < 32; i++) {
      diff |= want[i] ^ tag[i];
    }
    if (diff != 0) throw const FormatException('outbox: damaged');
    return _xor(key, nonce, ct);
  }

  static Uint8List _xor(Uint8List key, List<int> nonce, List<int> data) {
    final out = Uint8List(data.length);
    final h = Hmac(sha256, key);
    final prefix = [...utf8.encode('enc'), ...nonce];
    for (var block = 0; block * 32 < data.length; block++) {
      final ks = h.convert([...prefix, (block >> 24) & 255, (block >> 16) & 255, (block >> 8) & 255, block & 255]).bytes;
      for (var i = 0; i < 32 && block * 32 + i < data.length; i++) {
        out[block * 32 + i] = data[block * 32 + i] ^ ks[i];
      }
    }
    return out;
  }
}

void main() {
  final rnd = Random.secure();
  final key = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
  final msg = utf8.encode(jsonEncode({'path': '/attendance/clock-in', 'body': {'clientRef': 'x' * 3000, 'lat': 31.5}}));
  final sealed = Seal.seal(key, msg);
  final back = Seal.open(key, sealed);
  print('round trip ok: ${utf8.decode(back) == utf8.decode(msg)} (${msg.length} bytes)');
  print('ciphertext differs from plain text: ${!utf8.decode(sealed.sublist(48), allowMalformed: true).contains('clock-in')}');
  final bad = Uint8List.fromList(sealed)..[60] ^= 1;
  try { Seal.open(key, bad); print('tamper NOT detected'); } catch (e) { print('tamper detected: $e'); }
  final other = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
  try { Seal.open(other, sealed); print('wrong key NOT detected'); } catch (e) { print('wrong key detected: $e'); }
}
