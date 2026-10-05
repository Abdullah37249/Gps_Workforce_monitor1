// ═════════════════════════════════════════════════════════════════════════════
// WfVault — selfies and photos are encrypted while they wait to upload (v10.6, audit 3, Part G)
//
// AES-256-GCM (package:cryptography, pure Dart). One random 32-byte key per install, kept only in
// flutter_secure_storage (`wf_vault_key`); the sign-out wipe deletes it (WfAuth.clearAll) together
// with the files, so nothing left on the phone can be read afterwards.
//   bytes  → seal()       = "WFV1" | nonce(12) | ciphertext | tag(16)
//   base64 → sealText()   = "wfv1:" + base64(seal(bytes))   (for base64 kept in SQLite / prefs)
// open() / openText() decrypt ONLY to upload; data without the marker (saved before 10.6) is
// returned unchanged, so nothing queued before the update is lost.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'wf_auth.dart';

class WfVault {
  WfVault._();

  static const String keyName = 'wf_vault_key';
  static final List<int> _magic = utf8.encode('WFV1');
  static const String textPrefix = 'wfv1:';
  static final AesGcm _aes = AesGcm.with256bits();

  static SecretKey? _key;

  /// Tests set a key directly (no secure storage there).
  @visibleForTesting
  static set debugKey(List<int> k) => _key = SecretKey(k);

  static Future<SecretKey> _secret() async {
    if (_key != null) return _key!;
    var b64 = await WfAuth.secureRead(keyName);
    if (b64 == null || b64.isEmpty) {
      final r = Random.secure();
      b64 = base64Encode(List<int>.generate(32, (_) => r.nextInt(256)));
      await WfAuth.secureWrite(keyName, b64);
    }
    return _key = SecretKey(base64Decode(b64));
  }

  /// Sign-out wipe: the key is gone (WfAuth.clearAll deletes it); the cached copy too.
  static void forget() => _key = null;

  static bool isSealed(List<int> data) =>
      data.length >= 4 && data[0] == _magic[0] && data[1] == _magic[1] && data[2] == _magic[2] && data[3] == _magic[3];

  static Future<Uint8List> seal(List<int> plain) async {
    if (isSealed(plain)) return Uint8List.fromList(plain);
    final box = await _aes.encrypt(plain, secretKey: await _secret(), nonce: _aes.newNonce());
    return Uint8List.fromList([..._magic, ...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  /// Plain bytes; data without the marker (older than 10.6) is returned as it is.
  static Future<Uint8List> open(List<int> data) async {
    if (!isSealed(data)) return Uint8List.fromList(data);
    final nonce = data.sublist(4, 16);
    final mac = Mac(data.sublist(data.length - 16));
    final ct = data.sublist(16, data.length - 16);
    final plain = await _aes.decrypt(SecretBox(ct, nonce: nonce, mac: mac), secretKey: await _secret());
    return Uint8List.fromList(plain);
  }

  // ── base64 kept in SQLite / preferences ─────────────────────────────────────
  static bool isSealedText(String? s) => s != null && s.startsWith(textPrefix);

  /// base64 of an image → "wfv1:" + base64(sealed bytes). Empty / already sealed: unchanged.
  static Future<String?> sealText(String? base64Image) async {
    if (base64Image == null || base64Image.isEmpty || isSealedText(base64Image)) return base64Image;
    try {
      return textPrefix + base64Encode(await seal(base64Decode(base64Image)));
    } catch (_) {
      return base64Image;   // not base64 (should not happen): left as it was
    }
  }

  /// The plain base64 again (only to upload). Text without the prefix is returned unchanged.
  static Future<String?> openText(String? s) async {
    if (!isSealedText(s)) return s;
    return base64Encode(await open(base64Decode(s!.substring(textPrefix.length))));
  }

  // ── files ─────────────────────────────────────────────────────────────────
  static Future<void> writeFile(File f, List<int> plain) async {
    await f.writeAsBytes(await seal(plain), flush: true);
  }

  static Future<Uint8List> readFile(File f) async => open(await f.readAsBytes());
}
