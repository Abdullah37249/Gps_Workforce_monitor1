import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';

class PlayIntegrityService {
  static final PlayIntegrityService _instance =
  PlayIntegrityService._internal();

  PlayIntegrityService._internal();
  factory PlayIntegrityService() => _instance;

  static const MethodChannel _channel = MethodChannel('play_integrity');

  // v10.10 (audit L1): the 1-second token debug loop is removed (never called; a token request a second)

  Future<String?> requestIntegrityToken() async {
    try {
      final String? token = await _channel.invokeMethod('getIntegrityToken', {
        'cloudProjectNumber': '651989973255',
      });
      debugPrint('✅ Play Integrity token obtained (${token?.length ?? 0} chars)');   // v10.10 (L1): never the token itself
      return token;
    } catch (e) {
      debugPrint('❌ Play Integrity Error: $e');
      return null;
    }
  }
}