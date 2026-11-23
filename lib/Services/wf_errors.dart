// ═════════════════════════════════════════════════════════════════════════════
// WfErrors — the ONE place that turns any failure into words for the screen (owner, 19 Oct, errors)
//
//   • users never see source code, stack traces, SQL, server paths, internal API details or raw
//     exception text: every error becomes a plain sentence the app owns;
//   • the server's `message` is shown only for business refusals meant for people (allow-list
//     below) and only after [safeText] — anything else gets the app's text for that code;
//   • an unknown / 5xx error shows exactly
//       "Something went wrong. Please try again or contact support. Reference ID: ERR-XXXXXX"
//     (the server's referenceId when it sent one, else a local ERR- id that the report carries).
//
// Client codes (app-owned): NET-, SYNC-, AUTH-, GPS-, APP-. Server codes are the server's.
// Pure (no Flutter, no I/O) apart from the [onUnknown] hook the reporter sets.
// ═════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import 'wf_api.dart' show WfApiError;
import 'wf_device_logs.dart';

class WfErrors {
  WfErrors._();

  // ── texts ─────────────────────────────────────────────────────────────────
  static const String generic = 'Something went wrong. Please try again or contact support.';
  static String genericWithRef(String ref) => '$generic Reference ID: $ref';

  static const String offline = 'Can\'t reach the server. Check your internet and try again.';
  static const String secure = 'Can\'t make a secure connection to the server. Check the phone\'s date and time, then try again.';
  static const String gpsOff = 'Location not available — turn on GPS and try again.';
  static const String gpsPermission = 'Location permission is off — allow location and try again.';
  static const String notYet = 'Not available yet — try again later.';
  static const String sessionEnded = 'Your session has ended. Please sign in again.';
  static const String checkDetails = 'This could not be saved. Please check the details and try again.';
  static const String changed = 'This could not be done — it may have changed. Pull to refresh and try again.';

  /// App-owned client codes → their text (shown + sent in reports as `code`).
  static const Map<String, String> clientTexts = {
    'NET-001': offline,                    // no internet / server not reachable
    'NET-002': offline,                    // timeout
    'NET-003': secure,                     // TLS / certificate pin
    'GPS-001': gpsOff,
    'GPS-002': gpsPermission,
    'AUTH-001': sessionEnded,
    'APP-000': generic,                    // unknown — always with a Reference ID
    'APP-001': 'Something went wrong on this screen. Please go back and try again.',
    'SYNC-001': 'It could not be sent last time. It will be tried again.',
  };

  /// Server codes whose text the app owns (the server's message is never shown for these).
  static const Map<String, String> serverTexts = {
    'CONSENT_REQUIRED': 'Please accept the location and selfie notice to continue.',
    'TOKEN_INVALID': sessionEnded,
    'TOKEN_REVOKED': sessionEnded,
    'HTTP_401': sessionEnded,
    'SIGNED_IN_ELSEWHERE': 'You signed in on another phone, so this phone was signed out.',
    'DEVICE_REVOKED': 'This phone was removed from your account. Please contact your HR.',
    'APP_UPDATE_REQUIRED': 'Please update the app to continue.',
    'UPDATE_APP': 'Please update the app to continue.',
    'HTTP_426': 'Please update the app to continue.',
    'MODULE_DISABLED': 'This feature is turned off for your company.',
    'APP_ACCESS_OFF': 'App access is turned off for your account. Please contact your HR.',
    'APP_DISABLED': 'App access is turned off for your account. Please contact your HR.',
    'ACCOUNT_FROZEN': 'Your company account is on hold. Please contact your HR.',
    'TENANT_DEACTIVATED': 'Your company account is on hold. Please contact your HR.',
    'HTTP_423': 'Your company account is on hold. Please contact your HR.',
    'EMPLOYEE_INACTIVE': 'Your employee record is not active. Please contact your HR.',
    // 28 Oct (contract): PERSON_INACTIVE (409) is about ANOTHER person (Timekeeper routes), never the user
    'PERSON_INACTIVE': 'This person is not active any more. Please check with your HR.',
    'MOCK_LOCATION': 'A fake-location app is on. Turn it off to continue.',
    'STORAGE_FULL': 'Your company’s storage is full. Please tell your HR.',
    'HTTP_403': 'This is not part of your company’s plan.',
    'HTTP_404': 'This could not be found. Pull to refresh and try again.',
    'NOT_FOUND': 'This could not be found. Pull to refresh and try again.',
    'HTTP_408': offline,
    'HTTP_429': 'Too many tries. Please wait a moment and try again.',
    'LOG_REQUEST_EXPIRED': 'This request has expired.',
    // D-147: email sign-in and the old-ID window
    'EMAIL_INCORRECT': 'No account uses this email. Check the email or ask your admin which email to use.',
    'PASSWORD_INCORRECT': 'Wrong password.',
    'LEGACY_ID_USED': 'This old ID is no longer used. Please sign in with your email.',
    'LEGACY_ID_EXPIRED': 'Old employee IDs can no longer be used. Please sign in with your email.',
    'EMAIL_MISSING': 'Your company has not added your email yet. Please contact your admin.',
  };

  /// Business refusals whose server `message` is written for the employee (validation, balances,
  /// shift / place / vehicle rules) — shown when [safeText] passes, else the fallback below.
  static const Map<String, String> userMessageCodes = {
    'VALIDATION_FAILED': checkDetails,
    'VALIDATION': checkDetails,
    'LEAVE_BALANCE': 'Not enough leave balance for these dates.',
    'OVER_BALANCE': 'Not enough leave balance for these dates.',
    'FEATURE_NOT_ENTITLED': 'This is not in your company’s plan.',
    'POSSIBLE_DUPLICATE': 'This looks like a record that already exists.',
    'DOCUMENT_REQUIRED': 'This needs a supporting document. Attach it first.',
    'ALREADY_CLOCKED_IN': 'You are already clocked in.',
    'ALREADY_CLOCKED_OUT': 'You are already clocked out.',
    'ALREADY_OUT': 'You are already clocked out.',
    'NOT_CLOCKED_IN': 'You are not clocked in.',
    'NOT_OUT': 'Clock out first.',
    'CLOCK_IN_BLOCKED': 'Clock-in is not allowed right now.',
    'NO_SHIFT': 'You have no shift right now.',
    'NOT_EMPLOYED': 'Before your joining date.',   // prod 31 Oct
    'OVERTIME_NOT_ALLOWED': 'Overtime is not allowed.',
    // D-182 (§38): fallbacks only — the server's message is shown when it sends one
    'AFTER_SHIFT_NOT_ALLOWED': 'Clock-in after shift end is not allowed for you. Please contact your admin.',
    'OVERTIME_NOT_STARTED': 'Your overtime has not started yet. Please try again later.',
    'OVERTIME_LIMIT_USED': 'You have used your overtime limit for this shift. Please contact your admin.',
    'GEOFENCE_REFUSED': 'You are outside your work area.',
    'OUTSIDE': 'You are outside your work area.',
    'TIMEZONE_NOT_ALLOWED': 'Set the phone to the company’s time zone and try again.',
    'SELFIE_REQUIRED': 'A selfie is needed for this.',
    'PLACE_REQUIRED': 'Choose the place first.',
    'WEAK_GPS': 'The GPS signal is weak. Move to the open and try again.',
    'EVENT_NOT_ALLOWED': 'This is not allowed right now.',
    'VEHICLE_ASSIGNED': 'This vehicle is already assigned.',
    'VEHICLE_DISPOSED': 'This vehicle is no longer in use.',
    'VEHICLE_NOT_AVAILABLE': 'This vehicle is not available.',
    'VEHICLE_OUT': 'This vehicle is already out.',
    'DRIVER_BUSY': 'The driver is busy with another trip.',
    'NO_ALLOCATION': 'Nothing is allocated to you here.',
    'NOT_ALLOCATED_HERE': 'You are not allocated to this place.',
    'CARD_NOT_ACTIVE': 'This card is not active.',
    'PENDING_WAGER': 'There is a pending payment for this person.',
    'NO_LICENCE': 'A valid licence is needed for this.',
    'LICENCE_EXPIRED': 'The licence has expired.',
    'POOL_OFF': 'This is turned off for your company.',
    'LOCATION_REQUEST_OPEN': 'A location correction is already waiting for approval.',
    'NOT_OPEN': 'This can no longer be changed.',
    // server 1.15.1 (§20.2 shop visibility)
    'SHOP_NOT_IN_YOUR_LIST': 'This shop is not in your shop list any more. Your shops are being refreshed — pick the shop again.',
    // Work-Force (28 Oct): clock-in buffer policy
    'CLOCKIN_NOT_OPEN': 'Too early to clock in — your shift has not opened for clock-in yet.',
    'CLOCKIN_CLOSED': 'Clock-in for this shift has closed. Please contact your supervisor.',
  };

  // ── safety check ──────────────────────────────────────────────────────────
  static final RegExp _unsafe = RegExp(
      r'(exception|error:|stack|trace|\bat\s+\S+\s*\(|\.(js|ts|dart|java|kt|py|sql)\b|:\d+:\d+|'
      r'\b(select|insert|update|delete)\b.+\b(from|into|set|where)\b|\bora-\d|sqlstate|sqlite|postgres|prisma|'
      r'constraint|duplicate key|relation "|syntax error|null pointer|undefined|'
      r'node_modules|/api/|/var/|/home/|/usr/|/data/|/srv/|/opt/|[a-z]:\\|cannot (get|post|put|patch|delete) |'
      r'<html|<\w+>|[{}\[\]]|https?://|\bbearer\b|eyj[a-z0-9_\-]{8,})',
      caseSensitive: false);

  /// Pure: [s] is fit for the screen (plain words, ≤ 200 chars, nothing technical).
  static bool safeText(String? s) {
    final t = (s ?? '').trim();
    if (t.isEmpty || t.length > 200) return false;
    return !_unsafe.hasMatch(t);
  }

  // ── reference ids ─────────────────────────────────────────────────────────
  static const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ23456789';
  static final Random _rnd = Random.secure();
  static final RegExp refPattern = RegExp(r'^ERR-[A-Z2-9]{6}$');

  /// A local reference in the server's shape (ERR- + 6 of A-Z / 2-9).
  static String newRef() => 'ERR-${List.generate(6, (_) => _alphabet[_rnd.nextInt(_alphabet.length)]).join()}';

  static final Expando<String> _refs = Expando<String>('wf_err_ref');

  /// One reference per error object (a rebuilt screen shows the same id; reported once).
  static String refFor(Object e) {
    if (e is WfApiError && e.referenceId != null) return e.referenceId!;
    if (e is String || e is num || e is bool) return newRef();
    return _refs[e] ??= newRef();
  }

  /// Set by WfErrorReporter: an error the app could not name (shown with [ref]) is reported.
  static void Function(Object error, String ref)? onUnknown;
  static final Expando<bool> _told = Expando<bool>('wf_err_told');

  static String _unknown(Object e) {
    final ref = refFor(e);
    final hook = onUnknown;
    if (hook != null) {
      final first = e is String || e is num || e is bool || _told[e] != true;
      if (first) {
        if (!(e is String || e is num || e is bool)) _told[e] = true;
        try {
          hook(e, ref);
        } catch (_) {}
      }
    }
    return genericWithRef(ref);
  }

  // ── classification ────────────────────────────────────────────────────────
  /// No internet, timeout, server down / busy — expected; never reported, never an error screen.
  static bool isPassing(Object e) {
    if (e is WfApiError) return e.status >= 500 || e.status == 408 || e.status == 429;
    return e is SocketException || e is TimeoutException || e is http.ClientException || e is HandshakeException;
  }

  /// A server answer (not a refusal the app made itself with its own words).
  static bool fromServer(WfApiError e) =>
      e.fromServer || e.referenceId != null || e.status >= 500 || e.code.startsWith('HTTP_');

  /// App-owned code of [e] (client code or the server's code) for reports.
  static String codeOf(Object e) {
    if (e is WfApiError) return e.code.isEmpty ? 'HTTP_${e.status}' : e.code;
    if (e is SocketException && e.message.startsWith('ssl')) return 'NET-003';
    if (e is HandshakeException) return 'NET-003';
    if (e is TimeoutException) return 'NET-002';
    if (e is SocketException || e is http.ClientException) return 'NET-001';
    if (e is LocationServiceDisabledException) return 'GPS-001';
    if (e is PermissionDeniedException) return 'GPS-002';
    return 'APP-000';
  }

  // ── the mapper ────────────────────────────────────────────────────────────
  /// Words for the screen. [balanceNote] adds the leave balance (self-service), [tooLarge] the
  /// file-size text; both are passed in so this file stays free of screen code.
  static String text(Object? e, {String? Function(Map<String, dynamic>? data, String message)? balanceNote,
      String Function(String message)? tooLarge}) {
    if (e == null) return _unknown(Object());
    if (e is WfApiError) return _api(e, balanceNote: balanceNote, tooLarge: tooLarge);
    final code = codeOf(e);
    if (code != 'APP-000') return clientTexts[code]!;
    return _unknown(e);
  }

  /// owner (19 Oct, errors): text under a form field / in a form banner — the server's own words
  /// for a 400 / 422 when they are plain, else [text].
  static String fieldText(Object e) {
    if (e is WfApiError && (e.status == 400 || e.status == 422) && safeText(e.message)) return e.message.trim();
    return text(e);
  }

  static String _api(WfApiError e, {String? Function(Map<String, dynamic>?, String)? balanceNote,
      String Function(String)? tooLarge}) {
    final msg = e.message.trim();
    // 16 Oct: a route the server does not have yet answers "Cannot GET /api/…"
    if (e.status == 404 && RegExp(r'^Cannot (GET|POST|PUT|PATCH|DELETE) ').hasMatch(msg)) return notYet;
    if (e.status == 413 || e.code == 'FILE_TOO_LARGE') {
      final t = safeText(msg) ? msg : '';
      return tooLarge != null ? tooLarge(t) : 'The file is too large';
    }
    // 5xx: always the generic text + the server's (or a local) reference
    if (e.status >= 500 && e.status < 600) return e.referenceId != null ? genericWithRef(e.referenceId!) : _unknown(e);
    final user = userMessageCodes[e.code];
    if (user != null) {
      if (e.code == 'FEATURE_NOT_ENTITLED') return safeText(msg) ? '$msg (not in your plan)' : user;
      final shown = safeText(msg) ? msg : user;
      if ((e.code == 'LEAVE_BALANCE' || e.code == 'OVER_BALANCE') && balanceNote != null) {
        final note = balanceNote(e.data, shown);
        if (note != null) return '$shown ($note)';
      }
      return shown;
    }
    if (!fromServer(e)) return safeText(msg) ? msg : _unknown(e);   // the app's own words
    if (e.status == 408) return offline;
    final own = serverTexts[e.code];
    if (own != null) return own;
    // a refusal the app does not know: plain words by status (reported so it can be added above)
    final byStatus = serverTexts['HTTP_${e.status}'];
    if (byStatus != null) return byStatus;
    if (e.status == 400 || e.status == 422) return checkDetails;
    if (e.status == 409 || e.status == 410) return changed;
    return _unknown(e);
  }

  // ── sanitizer ─────────────────────────────────────────────────────────────
  static final List<MapEntry<RegExp, String Function(Match)>> _extra = [
    MapEntry(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/=]+', caseSensitive: false), (_) => 'Bearer ***'),
    MapEntry(RegExp(r'eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*'), (_) => '***jwt***'),
    MapEntry(RegExp(r'''((?:password|passwd|pwd|pin|token|secret|otp|refreshToken|accessToken|authorization|cnic|phone|email)["']?\s*[:=]\s*["']?)[^\s"',}&]+''', caseSensitive: false),
        (m) => '${m[1]}***'),
    // a URL's query string (ids, tokens, positions) is never kept
    MapEntry(RegExp(r'(https?://[^\s?#"]+)\?[^\s"]*'), (m) => '${m[1]}?…'),
    MapEntry(RegExp(r'([?&](?:lat|lng|lon|latitude|longitude|token|key)=)[^&\s"]+', caseSensitive: false), (m) => '${m[1]}***'),
    // phone files: /data/user/0/<pkg>/…, /storage/emulated/0/…, /data/data/…
    MapEntry(RegExp(r'/(?:data/user/\d+|data/data|storage/emulated/\d+|sdcard)/[^\s:)"]*'), (_) => '<app>'),
    // coordinates: any decimal with 4+ places (positions are masked whole, not shortened)
    MapEntry(RegExp(r'-?\b\d{1,3}\.\d{4,}\b'), (_) => '<coord>'),
    // long hex / base64 runs (keys, hashes, images)
    MapEntry(RegExp(r'\b[0-9a-fA-F]{32,}\b'), (_) => '<hex>'),
    MapEntry(RegExp(r'[A-Za-z0-9+/=_\-]{40,}'), (_) => '<data>'),
  ];

  /// Pure: [s] with secrets and personal data masked (tokens, passwords, CNIC, phones, e-mails,
  /// positions, phone file paths, query strings, long keys) and the employee's [name] replaced.
  static String sanitize(String s, {String? name}) {
    var out = s;
    for (final m in _extra) {
      out = out.replaceAllMapped(m.key, m.value);
    }
    out = WfDeviceLogs.mask(out);   // e-mails, CNIC, phones (+ anything the log masker knows)
    final n = (name ?? '').trim();
    if (n.isNotEmpty) {
      final parts = {n, ...n.split(RegExp(r'\s+')).where((p) => p.length >= 3)}.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      for (final p in parts) {
        out = out.replaceAll(RegExp(RegExp.escape(p), caseSensitive: false), '<name>');
      }
    }
    return out;
  }

  static const String appPackage = 'package:GPS_Workforce_Monitor/';
  static const int maxFrames = 60;

  /// Pure: the stack's frame lines (ours, Flutter's, packages', dart:), at most [maxFrames], sanitized.
  /// 27 Oct (prod 0c53a18f): only our and dart: frames were kept, so a null check inside Flutter's
  /// gesture code arrived as "#14 … #24" with no location at all.
  static String sanitizeStack(String stack, {String? name}) {
    final keep = stack
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.startsWith('#'))
        .take(maxFrames)
        .map((l) => sanitize(l, name: name));
    return keep.join('\n');
  }

  /// Pure: the same problem → the same fingerprint (numbers and ids ignored; app frames only).
  static String fingerprint({required String category, required String type, String? code, String? message,
      String? stack, String? apiPath}) {
    final frames = (stack ?? '')
        .split('\n')
        .where((l) => l.contains(appPackage))
        .take(3)
        .map((l) => l.replaceFirst(RegExp(r'^#\d+\s+'), '').replaceAll(RegExp(r':\d+(:\d+)?(?=\)|$)'), ''))
        .join('|');
    final msg = (message ?? '').replaceAll(RegExp(r'\d+'), '#');
    final key = '$category|$type|${code ?? ''}|${apiPath ?? ''}|${frames.isNotEmpty ? frames : msg.substring(0, min(msg.length, 120))}';
    // FNV-1a 64-bit
    var h = BigInt.parse('cbf29ce484222325', radix: 16);
    final prime = BigInt.parse('100000001b3', radix: 16);
    final mask64 = (BigInt.one << 64) - BigInt.one;
    for (final b in utf8.encode(key)) {
      h = ((h ^ BigInt.from(b)) * prime) & mask64;
    }
    return h.toRadixString(16).padLeft(16, '0');
  }

  /// Pure: the network code of a connection failure (monitoring rebuild APP-1, 29 Oct: category
  /// "network", not crash / api / ui), or null when it is not one. A proxy / tunnel answer
  /// (502–504, 520–530) is NET_GATEWAY_<status>; a failed secure connection NET_HANDSHAKE; no
  /// answer in time NET_TIMEOUT; an unknown host NET_DNS; a refused / dropped connection NET_RESET.
  /// [fromApi]: it happened on a server call (a bare timeout elsewhere — the database, a start-up
  /// step — is not a network failure).
  static String? networkCode({Object? error, int? status, bool fromApi = false}) {
    if (status != null && (status == 502 || status == 503 || status == 504 || (status >= 520 && status <= 530))) {
      return 'NET_GATEWAY_$status';
    }
    if (error == null) return null;
    if (error is WfApiError) return null;   // the server answered
    final t = '${error.runtimeType} $error'.toLowerCase();
    final gw = RegExp(r'\bhttp[ _](50[234]|52\d|530)\b').firstMatch(t);
    if (gw != null) return 'NET_GATEWAY_${gw.group(1)}';
    if (t.contains('handshake') || t.contains('certificate') || t.contains('ssl') || t.contains('net-003')) return 'NET_HANDSHAKE';
    final timeout = error is TimeoutException || t.contains('timed out') || t.contains('timeout');
    if (t.contains('net-002') || timeout && (fromApi || t.contains('socket') || t.contains('connection') || t.contains('http'))) return 'NET_TIMEOUT';
    if (t.contains('host lookup') || t.contains('no address associated') || t.contains('nodename nor servname')) return 'NET_DNS';
    if (error is SocketException || error is http.ClientException || error is HttpException ||
        t.contains('socketexception') || t.contains('clientexception') || t.contains('connection refused') ||
        t.contains('connection reset') || t.contains('connection closed') || t.contains('broken pipe') ||
        t.contains('network is unreachable') || t.contains('net-001')) {
      return 'NET_RESET';
    }
    return null;
  }

  /// Pure: an API path for a report — no query, ids (numbers, uuids, codes with digits) → :id.
  static String apiPath(String path) {
    final p = path.split('?').first.split('#').first;
    return p
        .split('/')
        .map((s) => s.isEmpty
            ? s
            : RegExp(r'^\d+$').hasMatch(s) ||
                    RegExp(r'^[0-9a-fA-F\-]{16,}$').hasMatch(s) ||
                    (RegExp(r'\d').hasMatch(s) && RegExp(r'^[A-Za-z0-9_\-%.]+$').hasMatch(s) && s.length > 3 && !RegExp(r'^v\d+$').hasMatch(s))
                ? ':id'
                : s)
        .join('/');
  }

  /// Pure: the referenceId in an error body ({code, message, referenceId}).
  static String? referenceIn(Object? body) {
    if (body is! Map) return null;
    final r = body['referenceId'];
    return r is String && r.trim().isNotEmpty ? r.trim() : null;
  }
}
