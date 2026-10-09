import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:image_picker/image_picker.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import '../../ui/app_ui.dart';
import '../../ViewModels/login_view_model.dart';

const String _kEmployeesUrl =
    'http://oracle.metaxperts.net/ords/gps_workforce/nophoneemployee/get';

const String _kClockInUrl =
    'http://oracle.metaxperts.net/ords/gps_workforce/attendanceinpost/post/';
const String _kClockOutUrl =
    'http://oracle.metaxperts.net/ords/gps_workforce/attendanceout/post/';

const String _kPendingQueueKey = 'emp_attendance_pending_queue';
const String _kEmployeesCacheKey = 'emp_attendance_employees_cache';

class EmployeeAttendanceScreen extends StatefulWidget {
  const EmployeeAttendanceScreen({super.key});

  @override
  State<EmployeeAttendanceScreen> createState() =>
      _EmployeeAttendanceScreenState();
}

class _EmployeeAttendanceScreenState extends State<EmployeeAttendanceScreen> {
  static const _bg   = Color(0xFFF4F6F5);
  static const _teal = Color(0xFF0B6B57);

  List<Map<String, dynamic>> _all      = [];
  List<Map<String, dynamic>> _filtered = [];
  bool   _loading = true;
  String _error   = '';
  final  _searchCtrl = TextEditingController();

  final Set<String> _clockInLoading  = {};
  final Set<String> _clockOutLoading = {};

  final Map<String, Timer?> _timers = {};
  final Map<String, int> _elapsedSeconds = {};
  final Map<String, bool> _isClockedIn = {};
  final Map<String, String> _attendanceIds = {};

  final Map<String, int> _serialCounter = {};

  StreamSubscription<List<ConnectivityResult>>? _connSub;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _loadPersistedState();
    _fetchEmployees();
    _searchCtrl.addListener(_applySearch);
    _syncPending();
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) {
        debugPrint('🌐 [EMP-SYNC] Connectivity restored — syncing queue');
        _syncPending();
      }
    });
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPersistedState() async {
    final prefs = await SharedPreferences.getInstance();

    final savedEmps = prefs.getStringList('emp_clocked_in_list') ?? [];

    for (String emp_id in savedEmps) {
      final savedSeconds      = prefs.getInt('emp_elapsed_seconds_$emp_id') ?? 0;
      final savedAttendanceId = prefs.getString('emp_attendance_id_$emp_id') ?? '';
      final savedStartTime    = prefs.getInt('emp_start_time_$emp_id') ?? 0;

      if (!mounted) return;
      setState(() {
        _isClockedIn[emp_id]    = true;
        _elapsedSeconds[emp_id] = savedSeconds;
        _attendanceIds[emp_id]  = savedAttendanceId;
      });

      if (savedStartTime > 0) {
        final currentTime = DateTime.now().millisecondsSinceEpoch;
        final elapsedSinceStart = (currentTime - savedStartTime) ~/ 1000;
        if (!mounted) return;
        setState(() {
          _elapsedSeconds[emp_id] = savedSeconds + elapsedSinceStart;
        });
      }

      _startTimer(emp_id);
    }
  }

  Future<void> _saveClockedInState(
      String emp_id, int elapsedSeconds, String attendanceId) async {
    final prefs = await SharedPreferences.getInstance();

    List<String> clockedIn = prefs.getStringList('emp_clocked_in_list') ?? [];
    if (!clockedIn.contains(emp_id)) {
      clockedIn.add(emp_id);
      await prefs.setStringList('emp_clocked_in_list', clockedIn);
    }

    await prefs.setInt('emp_elapsed_seconds_$emp_id', elapsedSeconds);
    await prefs.setInt('emp_start_time_$emp_id', DateTime.now().millisecondsSinceEpoch);
    await prefs.setString('emp_attendance_id_$emp_id', attendanceId);
  }

  Future<void> _removeClockedInState(String emp_id) async {
    final prefs = await SharedPreferences.getInstance();

    List<String> clockedIn = prefs.getStringList('emp_clocked_in_list') ?? [];
    clockedIn.remove(emp_id);
    await prefs.setStringList('emp_clocked_in_list', clockedIn);

    await prefs.remove('emp_elapsed_seconds_$emp_id');
    await prefs.remove('emp_start_time_$emp_id');
    await prefs.remove('emp_attendance_id_$emp_id');
  }

  Future<void> _saveSerialCounter(String emp_id, int serial, DateTime date) async {
    final prefs = await SharedPreferences.getInstance();
    final dateKey = DateFormat('yyyy-MM-dd').format(date);
    final key = 'emp_serial_counter_${emp_id}_$dateKey';
    await prefs.setInt(key, serial);
    debugPrint('💾 [SERIAL] Saved: $key = $serial');
  }

  Future<int> _loadSerialCounter(String emp_id, DateTime date) async {
    final prefs = await SharedPreferences.getInstance();
    final dateKey = DateFormat('yyyy-MM-dd').format(date);
    final key = 'emp_serial_counter_${emp_id}_$dateKey';
    final savedSerial = prefs.getInt(key);

    if (savedSerial != null) {
      debugPrint('📂 [SERIAL] Loaded: $key = $savedSerial');
      return savedSerial;
    }

    debugPrint('📂 [SERIAL] No saved serial for $key, starting from 1');
    return 1;
  }

  String _formatElapsedTime(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  void _startTimer(String emp_id) {
    _timers[emp_id]?.cancel();

    _timers[emp_id] = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted) {
        setState(() {
          _elapsedSeconds[emp_id] = (_elapsedSeconds[emp_id] ?? 0) + 1;
        });
        if ((_elapsedSeconds[emp_id] ?? 0) % 30 == 0) {
          _saveClockedInState(emp_id, _elapsedSeconds[emp_id] ?? 0, _attendanceIds[emp_id] ?? '');
        }
      }
    });
  }

  void _stopTimer(String emp_id) {
    _timers[emp_id]?.cancel();
    _timers[emp_id] = null;
  }

  void _resetTimer(String emp_id) async {
    _stopTimer(emp_id);
    await _removeClockedInState(emp_id);
    if (!mounted) return;
    setState(() {
      _elapsedSeconds[emp_id] = 0;
      _isClockedIn[emp_id] = false;
      _attendanceIds.remove(emp_id);
    });
  }

  Future<String?> _captureSelfie() async {
    debugPrint('📸 [SELFIE] Starting selfie capture...');
    try {
      final ImagePicker picker = ImagePicker();
      final XFile? photo = await picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        imageQuality: 50,
      );

      if (photo == null) {
        debugPrint('📸 [SELFIE] User cancelled — no photo taken');
        return null;
      }

      debugPrint('📸 [SELFIE] Photo path: ${photo.path}');

      Uint8List bytes = await photo.readAsBytes();
      debugPrint('📸 [SELFIE] Original size: ${bytes.length} bytes (${(bytes.length / 1024).toStringAsFixed(2)} KB)');

      bytes = await _compressImageIfNeeded(bytes);

      const int absoluteMaxBytes = 30 * 1024;
      if (bytes.length > absoluteMaxBytes) {
        debugPrint('📸 [SELFIE] Still too large (${(bytes.length / 1024).toStringAsFixed(1)} KB), applying emergency compression...');
        bytes = await _emergencyCompress(bytes);
      }

      if (bytes.isEmpty) {
        debugPrint('❌ [SELFIE] Bytes are 0');
        return null;
      }

      debugPrint('📸 [SELFIE] Final selfie size: ${(bytes.length / 1024).toStringAsFixed(2)} KB');

      final base64Image = base64Encode(bytes);
      debugPrint('📸 [SELFIE] Base64 length: ${base64Image.length} chars (${(base64Image.length / 1024).toStringAsFixed(1)} KB)');

      if (base64Image.length > 40000) {
        debugPrint('⚠️ [SELFIE] WARNING: Base64 is ${(base64Image.length / 1024).toStringAsFixed(1)} KB - may exceed database column limit');
      }

      return base64Image;
    } catch (e) {
      debugPrint('❌ [SELFIE] Error capturing / compressing photo: $e');
      return null;
    }
  }

  Future<Uint8List> _compressImageIfNeeded(Uint8List bytes) async {
    const int maxBytes = 25 * 1024;

    if (bytes.length <= maxBytes) {
      debugPrint('📸 [COMPRESS] Image within limit — no compression needed');
      return bytes;
    }

    debugPrint('📸 [COMPRESS] Image exceeds 25 KB (${(bytes.length / 1024).toStringAsFixed(1)} KB) — compressing...');

    try {
      Uint8List current = bytes;
      int attempt = 0;
      const int maxAttempts = 8;

      while (current.length > maxBytes && attempt < maxAttempts) {
        attempt++;

        final codec = await ui.instantiateImageCodec(current);
        final frame = await codec.getNextFrame();
        final image = frame.image;

        double scale = (maxBytes / current.length);
        if (attempt == 1) scale = scale * 0.9;
        else if (attempt == 2) scale = scale * 0.7;
        else if (attempt >= 3) scale = scale * 0.5;
        scale = scale.clamp(0.05, 0.9);

        final int newWidth = (image.width * scale).toInt().clamp(30, image.width);
        final int newHeight = (image.height * scale).toInt().clamp(30, image.height);

        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          Rect.fromLTWH(0, 0, newWidth.toDouble(), newHeight.toDouble()),
          Paint()..filterQuality = FilterQuality.high,
        );
        final picture = recorder.endRecording();
        final resized = await picture.toImage(newWidth, newHeight);
        final byteData = await resized.toByteData(format: ui.ImageByteFormat.png);

        if (byteData == null) break;

        current = byteData.buffer.asUint8List();
        debugPrint('📸 [COMPRESS] Attempt $attempt → ${(current.length / 1024).toStringAsFixed(1)} KB (${newWidth}x$newHeight)');

        if (newWidth <= 30 || newHeight <= 30) {
          debugPrint('⚠️ [COMPRESS] Image too small to reduce further — stopping');
          break;
        }
      }

      debugPrint('📸 [COMPRESS] Final size: ${(current.length / 1024).toStringAsFixed(1)} KB after $attempt attempt(s)');
      return current;
    } catch (e) {
      debugPrint('❌ [COMPRESS] Compression failed: $e — returning original bytes');
    }

    return bytes;
  }

  Future<Uint8List> _emergencyCompress(Uint8List bytes) async {
    try {
      debugPrint('🚨 [EMERGENCY] Applying emergency compression...');
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final int newWidth = (image.width * 0.2).toInt().clamp(40, image.width);
      final int newHeight = (image.height * 0.2).toInt().clamp(40, image.height);

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(0, 0, newWidth.toDouble(), newHeight.toDouble()),
        Paint()..filterQuality = FilterQuality.low,
      );
      final picture = recorder.endRecording();
      final resized = await picture.toImage(newWidth, newHeight);
      final byteData = await resized.toByteData(format: ui.ImageByteFormat.png);

      if (byteData != null) {
        final compressed = byteData.buffer.asUint8List();
        debugPrint('🚨 [EMERGENCY] Compressed to ${(compressed.length / 1024).toStringAsFixed(1)} KB');
        return compressed;
      }
    } catch (e) {
      debugPrint('❌ [EMERGENCY] Emergency compression failed: $e');
    }
    return bytes;
  }

  Future<String> _buildAttendanceId({required String emp_id}) async {
    final now = DateTime.now();
    final day = DateFormat('dd').format(now);
    final month = DateFormat('MMM').format(now).toUpperCase();
    final yy = DateFormat('yy').format(now);
    final ePart = emp_id.padLeft(4, '0');

    final dateKey = DateFormat('yyyy-MM-dd').format(now);
    final serialKey = '$emp_id-$dateKey';

    int serial = _serialCounter[serialKey] ?? 0;

    if (serial == 0) {
      serial = await _loadSerialCounter(emp_id, now);
      _serialCounter[serialKey] = serial;
    }

    final loginVM = Get.find<LoginViewModel>();
    final companyCode = loginVM.currentUser.value?.company_code?.toString() ?? '';

    final serialFormatted = serial.toString().padLeft(3, '0');
    final id = companyCode.isNotEmpty
        ? '$companyCode-ATD-EMP-$ePart-$day-$month-$yy-$serialFormatted'
        : 'ATD-EMP-$ePart-$day-$month-$yy-$serialFormatted';

    final nextSerial = serial + 1;
    _serialCounter[serialKey] = nextSerial;
    await _saveSerialCounter(emp_id, nextSerial, now);

    debugPrint('🆔 Generated ID: $id (Serial: $serial for date: $dateKey)');
    return id;
  }

  Future<Position?> _getLocation() async {
    debugPrint('📍 [LOCATION] Checking permission…');
    try {
      LocationPermission perm = await Geolocator.checkPermission();
      debugPrint('📍 [LOCATION] Permission status: $perm');

      if (perm == LocationPermission.denied) {
        debugPrint('📍 [LOCATION] Requesting permission…');
        perm = await Geolocator.requestPermission();
        debugPrint('📍 [LOCATION] After request: $perm');
      }

      if (perm == LocationPermission.deniedForever ||
          perm == LocationPermission.denied) {
        debugPrint('❌ [LOCATION] Permission denied — returning null');
        return null;
      }

      debugPrint('📍 [LOCATION] Getting current position (high accuracy, 10s timeout)…');
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      ).timeout(const Duration(seconds: 10));

      debugPrint('✅ [LOCATION] Got position: lat=${pos.latitude}, lng=${pos.longitude}, accuracy=${pos.accuracy}m');
      return pos;
    } catch (e, stack) {
      debugPrint('❌ [LOCATION] Exception: $e');
      debugPrint('❌ [LOCATION] Stack: $stack');
      return null;
    }
  }

  IOClient _buildClient() {
    final httpClient = HttpClient()
      ..badCertificateCallback = (cert, host, port) => true;
    return IOClient(httpClient);
  }

  Future<bool> _isOnline() async {
    try {
      final res = await Connectivity().checkConnectivity();
      return res.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  Future<void> _enqueue(String url, Map<String, dynamic> body) async {
    final prefs = await SharedPreferences.getInstance();
    final q = prefs.getStringList(_kPendingQueueKey) ?? [];
    final b = Map<String, dynamic>.from(body)..['attendance_mode'] = 'offline';
    q.add(jsonEncode({'url': url, 'body': b, 'tries': 0}));
    await prefs.setStringList(_kPendingQueueKey, q);
    debugPrint('📥 [EMP-SYNC] Queued offline record → $url (queue: ${q.length})');
  }

  Future<Map<String, dynamic>> _postOrQueue(
      String url, Map<String, dynamic> body) async {
    if (!await _isOnline()) {
      await _enqueue(url, body);
      return {'code': -1, 'body': ''};
    }
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getStringList(_kPendingQueueKey) ?? []).isNotEmpty) {
      await _enqueue(url, body);
      _syncPending();
      return {'code': -1, 'body': ''};
    }
    try {
      final response = await _buildClient()
          .post(Uri.parse(url),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body))
          .timeout(const Duration(seconds: 15));
      return {'code': response.statusCode, 'body': response.body};
    } on SocketException catch (e) {
      debugPrint('📴 [EMP-SYNC] SocketException → queue: $e');
    } on TimeoutException catch (e) {
      debugPrint('📴 [EMP-SYNC] Timeout → queue: $e');
    } on HttpException catch (e) {
      debugPrint('📴 [EMP-SYNC] HttpException → queue: $e');
    }
    await _enqueue(url, body);
    return {'code': -1, 'body': ''};
  }

  Future<void> _syncPending() async {
    if (_syncing) return;
    _syncing = true;
    int posted = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      List<String> q = prefs.getStringList(_kPendingQueueKey) ?? [];
      if (q.isEmpty) return;
      if (!await _isOnline()) return;
      debugPrint('🔄 [EMP-SYNC] Syncing ${q.length} pending record(s)…');

      while (q.isNotEmpty) {
        final item = jsonDecode(q.first) as Map<String, dynamic>;
        bool remove = false;
        try {
          final response = await _buildClient()
              .post(Uri.parse(item['url']),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(item['body']))
              .timeout(const Duration(seconds: 20));
          final code = response.statusCode;
          debugPrint('🔄 [EMP-SYNC] ${item['url']} → $code');
          if (code == 200 || code == 201) {
            remove = true;
            posted++;
          } else if (code == 409) {
            remove = true;
          } else {
            final tries = ((item['tries'] ?? 0) as int) + 1;
            if (tries >= 5) {
              debugPrint('⚠️ [EMP-SYNC] Dropping after $tries failed tries: ${response.body}');
              remove = true;
            } else {
              item['tries'] = tries;
              q[0] = jsonEncode(item);
              await prefs.setStringList(_kPendingQueueKey, q);
              break;
            }
          }
        } catch (e) {
          debugPrint('📴 [EMP-SYNC] Still offline / network error: $e');
          break;
        }
        if (remove) {
          q.removeAt(0);
          await prefs.setStringList(_kPendingQueueKey, q);
        }
      }
      if (posted > 0) {
        _showSnack('🔄 $posted offline attendance record(s) synced',
            const Color(0xFF1F9D78));
      }
    } catch (e) {
      debugPrint('❌ [EMP-SYNC] Error: $e');
    } finally {
      _syncing = false;
    }
  }

  Future<void> _clockIn(Map<String, dynamic> emp) async {
    final emp_id   = _val(emp, ['emp_id', 'EMP_ID', 'empid', 'EMPID']);
    final empName  = _val(emp, ['emp_name', 'EMP_NAME', 'empname', 'EMPNAME']);

    debugPrint('🟢 [CLOCK-IN] ===== START =====');
    debugPrint('🟢 [CLOCK-IN] Employee: $empName | ID: $emp_id');

    final String? selfieBase64 = await _captureSelfie();

    if (selfieBase64 == null || selfieBase64.isEmpty) {
      debugPrint('❌ [CLOCK-IN] Selfie capture failed or cancelled');
      _showSnack('📸 Selfie required to clock in', const Color(0xFFB42318));
      return;
    }

    final selfieSizeKB = selfieBase64.length / 1024;
    if (selfieSizeKB > 50) {
      debugPrint('⚠️ [CLOCK-IN] Selfie base64 is ${selfieSizeKB.toStringAsFixed(1)} KB - may be too large');
      _showSnack(
        '⚠️ Selfie too large (${selfieSizeKB.toStringAsFixed(0)} KB). Please try again.',
        const Color(0xFFB45309),
      );
      return;
    }

    debugPrint('✅ [CLOCK-IN] Selfie captured successfully (${selfieBase64.length} chars, ${selfieSizeKB.toStringAsFixed(1)} KB)');

    setState(() => _clockInLoading.add(emp_id));

    try {
      final loginVM = Get.find<LoginViewModel>();
      final user    = loginVM.currentUser.value;
      final prefs   = await SharedPreferences.getInstance();

      final companyCode = user?.company_code?.toString()
          ?? prefs.getString('company_code')
          ?? prefs.getString('companyCode')
          ?? '';

      debugPrint('🟢 [CLOCK-IN] company_code: "$companyCode"');

      debugPrint('🟢 [CLOCK-IN] Fetching location…');
      final pos = await _getLocation();
      final lat = pos?.latitude.toStringAsFixed(7)  ?? '';
      final lng = pos?.longitude.toStringAsFixed(7) ?? '';
      debugPrint('🟢 [CLOCK-IN] Location → lat="$lat" lng="$lng"');

      final now = DateTime.now();
      final attendanceId = await _buildAttendanceId(emp_id: emp_id);
      _attendanceIds[emp_id] = attendanceId;

      final attendanceInDate = DateFormat('MM/dd/yyyy').format(now);
      final attendanceInTime = DateFormat('HH:mm:ss').format(now);

      debugPrint('🟢 [CLOCK-IN] Generated ID: $attendanceId');
      debugPrint('🟢 [CLOCK-IN] Date: $attendanceInDate | Time: $attendanceInTime');

      final body = {
        'attendance_in_id':   attendanceId,
        'attendance_in_date': attendanceInDate,
        'attendance_in_time': attendanceInTime,
        'emp_id':             emp_id,
        'emp_name':           empName,
        'job':                '',
        'lat_in':             lat,
        'lng_in':             lng,
        'city':               '',
        'address':            '',
        'posted':             0,
        'profile':            selfieBase64,
        'company_code':       companyCode,
        'location_name':      '',
        'attendance_mode':    'online',
      };

      final bodyJson = jsonEncode(body);
      debugPrint('📦 [CLOCK-IN] Total request body size: ${(bodyJson.length / 1024).toStringAsFixed(1)} KB');

      debugPrint('╔══ CLOCK IN POST ═══════════════════════════════');
      debugPrint('║ URL: $_kClockInUrl');
      debugPrint('║ Employee: $empName ($emp_id)');
      debugPrint('║ ID: $attendanceId');
      debugPrint('║ Selfie Size: ${(selfieBase64.length / 1024).toStringAsFixed(1)} KB');
      debugPrint('║ LatLng: $lat, $lng');
      debugPrint('╚════════════════════════════════════════════════');

      final result = await _postOrQueue(_kClockInUrl, body);
      final int statusCode = result['code'];
      final String respBody = result['body'];

      debugPrint('🟢 [CLOCK-IN] Response Status: $statusCode');
      debugPrint('🟢 [CLOCK-IN] Response Body: $respBody');

      if (statusCode == -1) {
        setState(() {
          _isClockedIn[emp_id] = true;
          _elapsedSeconds[emp_id] = 0;
        });
        _startTimer(emp_id);
        await _saveClockedInState(emp_id, 0, attendanceId);
        _showSnack(
          '📴 Offline — $empName clock-in saved at $attendanceInTime, will sync automatically',
          const Color(0xFFB45309),
        );
      } else if (statusCode == 200 || statusCode == 201) {
        debugPrint('✅ [CLOCK-IN] SUCCESS for $empName at $attendanceInTime');

        setState(() {
          _isClockedIn[emp_id] = true;
          _elapsedSeconds[emp_id] = 0;
        });
        _startTimer(emp_id);
        await _saveClockedInState(emp_id, 0, attendanceId);

        _showSnack(
          '✅ $empName clocked in at $attendanceInTime with selfie',
          const Color(0xFF1F9D78),
        );
      } else {
        debugPrint('❌ [CLOCK-IN] FAILED — status $statusCode');
        _showSnack(
          statusCode == 409
              ? 'Clock-in ID already used. Please try again.'
              : 'Clock-in failed ($statusCode): ${_serverMsg(respBody)}',
          const Color(0xFFB42318),
        );
      }
    } catch (e, stack) {
      debugPrint('❌ [CLOCK-IN] EXCEPTION: $e');
      debugPrint('❌ [CLOCK-IN] Stack: $stack');
      _showSnack('Clock-in error: $e', const Color(0xFFB42318));
    } finally {
      if (mounted) setState(() => _clockInLoading.remove(emp_id));
      debugPrint('🟢 [CLOCK-IN] ===== END =====');
    }
  }

  Future<void> _clockOut(Map<String, dynamic> emp) async {
    final emp_id   = _val(emp, ['emp_id', 'EMP_ID', 'empid', 'EMPID']);
    final empName  = _val(emp, ['emp_name', 'EMP_NAME', 'empname', 'EMPNAME']);

    debugPrint('🔴 [CLOCK-OUT] ===== START =====');
    debugPrint('🔴 [CLOCK-OUT] Employee: $empName | ID: $emp_id');

    final String? selfieBase64 = await _captureSelfie();

    if (selfieBase64 == null || selfieBase64.isEmpty) {
      debugPrint('❌ [CLOCK-OUT] Selfie capture failed or cancelled');
      _showSnack('📸 Selfie required to clock out', const Color(0xFFB42318));
      return;
    }

    final selfieSizeKB = selfieBase64.length / 1024;
    if (selfieSizeKB > 50) {
      debugPrint('⚠️ [CLOCK-OUT] Selfie base64 is ${selfieSizeKB.toStringAsFixed(1)} KB - may be too large');
      _showSnack(
        '⚠️ Selfie too large (${selfieSizeKB.toStringAsFixed(0)} KB). Please try again.',
        const Color(0xFFB45309),
      );
      return;
    }

    debugPrint('✅ [CLOCK-OUT] Selfie captured successfully (${selfieBase64.length} chars, ${selfieSizeKB.toStringAsFixed(1)} KB)');

    setState(() => _clockOutLoading.add(emp_id));

    try {
      final loginVM = Get.find<LoginViewModel>();
      final user    = loginVM.currentUser.value;
      final prefs   = await SharedPreferences.getInstance();

      final companyCode = user?.company_code?.toString()
          ?? prefs.getString('company_code')
          ?? prefs.getString('companyCode')
          ?? '';

      debugPrint('🔴 [CLOCK-OUT] company_code: "$companyCode"');

      debugPrint('🔴 [CLOCK-OUT] Fetching location…');
      final pos = await _getLocation();
      final lat = pos?.latitude.toStringAsFixed(7)  ?? '';
      final lng = pos?.longitude.toStringAsFixed(7) ?? '';
      debugPrint('🔴 [CLOCK-OUT] Location → lat="$lat" lng="$lng"');

      final now = DateTime.now();
      final attendanceId = _attendanceIds[emp_id] ?? await _buildAttendanceId(emp_id: emp_id);
      final attendanceOutDate = DateFormat('dd-MMM-yyyy').format(now);
      final attendanceOutTime = DateFormat('HH:mm:ss').format(now);

      final elapsedSeconds = _elapsedSeconds[emp_id] ?? 0;
      final totalTime = _formatElapsedTime(elapsedSeconds);

      debugPrint('🔴 [CLOCK-OUT] Using ID: $attendanceId');
      debugPrint('🔴 [CLOCK-OUT] Date: $attendanceOutDate | Time: $attendanceOutTime');
      debugPrint('🔴 [CLOCK-OUT] Total Time Worked: $totalTime');

      final body = {
        'attendance_out_id':   attendanceId,
        'attendance_out_date': attendanceOutDate,
        'attendance_out_time': attendanceOutTime,
        'emp_id':              emp_id,
        'lat_out':             lat,
        'lng_out':             lng,
        'total_distance':      '0',
        'address':             '',
        'total_time':          totalTime,
        'reason':              'Manual Clock-Out',
        'clock_out_image':     selfieBase64,
        'company_code':        companyCode,
        'location_name':       '',
        'battery_used':        '',
        'attendance_mode':     'online',
        'posted':              0,
      };

      final bodyJson = jsonEncode(body);
      debugPrint('📦 [CLOCK-OUT] Total request body size: ${(bodyJson.length / 1024).toStringAsFixed(1)} KB');

      debugPrint('╔══ CLOCK OUT POST ══════════════════════════════');
      debugPrint('║ URL: $_kClockOutUrl');
      debugPrint('║ Employee: $empName ($emp_id)');
      debugPrint('║ ID: $attendanceId');
      debugPrint('║ Total Time: $totalTime');
      debugPrint('║ Selfie Size: ${(selfieBase64.length / 1024).toStringAsFixed(1)} KB');
      debugPrint('║ LatLng: $lat, $lng');
      debugPrint('╚════════════════════════════════════════════════');

      final result = await _postOrQueue(_kClockOutUrl, body);
      final int statusCode = result['code'];
      final String respBody = result['body'];

      debugPrint('🔴 [CLOCK-OUT] Response Status: $statusCode');
      debugPrint('🔴 [CLOCK-OUT] Response Body: $respBody');

      if (statusCode == -1) {
        _resetTimer(emp_id);
        _showSnack(
          '📴 Offline — $empName clock-out saved at $attendanceOutTime (Total: $totalTime), will sync automatically',
          const Color(0xFFB45309),
        );
      } else if (statusCode == 200 || statusCode == 201) {
        debugPrint('✅ [CLOCK-OUT] SUCCESS for $empName at $attendanceOutTime');

        _resetTimer(emp_id);

        _showSnack(
          '✅ $empName clocked out at $attendanceOutTime (Total: $totalTime) with selfie',
          const Color(0xFF1F9D78),
        );
      } else {
        debugPrint('❌ [CLOCK-OUT] FAILED — status $statusCode');
        _showSnack(
          'Clock-out failed ($statusCode): ${_serverMsg(respBody)}',
          const Color(0xFFB42318),
        );
      }
    } catch (e, stack) {
      debugPrint('❌ [CLOCK-OUT] EXCEPTION: $e');
      debugPrint('❌ [CLOCK-OUT] Stack: $stack');
      _showSnack('Clock-out error: $e', const Color(0xFFB42318));
    } finally {
      if (mounted) setState(() => _clockOutLoading.remove(emp_id));
      debugPrint('🔴 [CLOCK-OUT] ===== END =====');
    }
  }

  String _serverMsg(String body) {
    try {
      final j = jsonDecode(body);
      final m = (j['status'] ?? j['error'] ?? '').toString();
      return m.length > 80 ? '${m.substring(0, 80)}…' : m;
    } catch (_) {
      return '';
    }
  }

  void _showSnack(String msg, Color bg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg,
            style: const TextStyle(
                color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500)),
        backgroundColor: bg,
        behavior:        SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin:    const EdgeInsets.all(16),
        duration:  const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _fetchEmployees() async {
    debugPrint('📋 [FETCH] _fetchEmployees called');
    setState(() { _loading = true; _error = ''; });

    final loginVM = Get.find<LoginViewModel>();
    final user    = loginVM.currentUser.value;
    final prefs   = await SharedPreferences.getInstance();

    final emp_id = user?.emp_id?.toString()
        ?? prefs.get('emp_id')?.toString()
        ?? prefs.getString('userId')
        ?? '';
    final companyCode = user?.company_code?.toString()
        ?? prefs.getString('company_code')
        ?? prefs.getString('companyCode')
        ?? '';

    debugPrint('📋 [FETCH] emp_id: "$emp_id" | companyCode: "$companyCode"');

    final uri = Uri.parse(_kEmployeesUrl).replace(queryParameters: {
      'emp_id':       emp_id,
      'company_code': companyCode,
    });

    debugPrint('📋 [FETCH] URL: $uri');

    try {
      final response = await _buildClient().get(
        uri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));

      debugPrint('📋 [FETCH] Status: ${response.statusCode}');
      final raw = response.body;
      debugPrint('📋 [FETCH] Body: ${raw.length > 800 ? raw.substring(0, 800) : raw}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        List<dynamic> items = [];
        if (decoded is List) {
          items = decoded;
        } else if (decoded is Map) {
          if (decoded['items'] is List) {
            items = decoded['items'];
          } else if (decoded['data'] is List) {
            items = decoded['data'];
          } else if (decoded.containsKey('emp_id') ||
              decoded.containsKey('EMP_ID') ||
              decoded.containsKey('empid') ||
              decoded.containsKey('emp_name')) {
            items = [decoded];
          }
        }

        final list = items
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();

        debugPrint('📋 [FETCH] Employees: ${list.length}');
        await prefs.setString(_kEmployeesCacheKey, jsonEncode(list));
        _syncPending();

        if (!mounted) return;
        setState(() {
          _all      = list;
          _filtered = List.from(list);
          _loading  = false;
        });
        _applySearch();
      } else {
        if (await _loadEmployeesFromCache(prefs)) return;
        if (!mounted) return;
        setState(() {
          _error   = 'Error ${response.statusCode}';
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('❌ [FETCH] Exception: $e');
      if (await _loadEmployeesFromCache(prefs)) return;
      if (!mounted) return;
      setState(() {
        _error   = 'Exception:\n$e';
        _loading = false;
      });
    }
  }

  Future<bool> _loadEmployeesFromCache(SharedPreferences prefs) async {
    final cached = prefs.getString(_kEmployeesCacheKey);
    if (cached == null || cached.isEmpty) return false;
    try {
      final list = (jsonDecode(cached) as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      debugPrint('📦 [FETCH] Offline — showing cached employees (${list.length})');
      if (!mounted) return true;
      setState(() {
        _all      = list;
        _filtered = List.from(list);
        _loading  = false;
        _error    = '';
      });
      _applySearch();
      return true;
    } catch (e) {
      debugPrint('⚠️ [FETCH] Cached data corrupt: $e');
      return false;
    }
  }

  void _applySearch() {
    final q = _searchCtrl.text.trim().toLowerCase();
    setState(() {
      _filtered = q.isEmpty
          ? List.from(_all)
          : _all.where((e) {
        final name = _val(e, ['emp_name', 'EMP_NAME', 'empname', 'EMPNAME']).toLowerCase();
        final id   = _val(e, ['emp_id',   'EMP_ID',   'empid',   'EMPID']).toLowerCase();
        return name.contains(q) || id.contains(q);
      }).toList();
    });
  }

  String _val(Map<String, dynamic> w, List<String> keys) {
    for (final k in keys) {
      final v = w[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString();
    }
    return '—';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _EmpGradientHeader(
            title:    'Employee attendance',
            subtitle: '${_filtered.length} employee(s)',
            loading:  _loading,
          ),

          if (!_loading && _error.isEmpty)
            _EmpSearchBar(controller: _searchCtrl),

          Expanded(
            child: _loading
                ? const _EmpLoadingView()
                : _error.isNotEmpty
                ? _EmpErrorView(message: _error, onRetry: _fetchEmployees)
                : _filtered.isEmpty
                ? const _EmpEmptyView()
                : RefreshIndicator(
              color:     _teal,
              onRefresh: _fetchEmployees,
              child: ListView.builder(
                padding:   const EdgeInsets.fromLTRB(16, 8, 16, 24),
                itemCount: _filtered.length,
                itemBuilder: (_, i) {
                  final emp = _filtered[i];
                  final emp_id = _val(emp, ['emp_id', 'EMP_ID', 'empid', 'EMPID']);
                  return _EmployeeCard(
                    emp:             emp,
                    valFn:           _val,
                    clockInLoading:  _clockInLoading.contains(emp_id),
                    clockOutLoading: _clockOutLoading.contains(emp_id),
                    isClockedIn:     _isClockedIn[emp_id] ?? false,
                    elapsedTime:     _elapsedSeconds[emp_id] ?? 0,
                    onClockIn:  () => _clockIn(emp),
                    onClockOut: () => _clockOut(emp),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmpGradientHeader extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool   loading;

  const _EmpGradientHeader({
    required this.title,
    required this.subtitle,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    return AppBanner(
      eyebrow: 'TimeKeeper',
      title: title,
      subtitle: subtitle,
      leading: BannerBackButton(onTap: () => Get.back()),
      action: loading ? const BannerPill(label: 'Loading…', dot: Color(0xFF93C5FD)) : null,
    );
  }
}

class _EmpSearchBar extends StatelessWidget {
  final TextEditingController controller;
  const _EmpSearchBar({required this.controller});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: TextField(
        controller: controller,
        style: const TextStyle(fontSize: 14, color: Color(0xFF0F1F1B)),
        decoration: InputDecoration(
          hintText:   'Search by name or ID…',
          hintStyle:  const TextStyle(color: Color(0xFF7A8984), fontSize: 14),
          prefixIcon: const Icon(Icons.search_rounded,
              color: Color(0xFF5B6B66), size: 20),
          suffixIcon: ValueListenableBuilder(
            valueListenable: controller,
            builder: (_, v, __) => v.text.isNotEmpty
                ? IconButton(
              icon: const Icon(Icons.close_rounded,
                  size: 18, color: Color(0xFF5B6B66)),
              onPressed: () => controller.clear(),
            )
                : const SizedBox.shrink(),
          ),
          filled:         true,
          fillColor:      Colors.white,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   const BorderSide(color: Color(0xFFE3E8E6)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:   const BorderSide(color: Color(0xFF0B6B57), width: 1.5),
          ),
        ),
      ),
    );
  }
}

class _EmployeeCard extends StatelessWidget {
  final Map<String, dynamic> emp;
  final String Function(Map<String, dynamic>, List<String>) valFn;
  final bool         clockInLoading;
  final bool         clockOutLoading;
  final bool         isClockedIn;
  final int          elapsedTime;
  final VoidCallback onClockIn;
  final VoidCallback onClockOut;

  static const _teal      = Color(0xFF0B6B57);
  static const _tealLight = Color(0xFFE1F2EC);
  static const _textDark  = Color(0xFF0F1F1B);

  const _EmployeeCard({
    required this.emp,
    required this.valFn,
    required this.clockInLoading,
    required this.clockOutLoading,
    required this.isClockedIn,
    required this.elapsedTime,
    required this.onClockIn,
    required this.onClockOut,
  });

  String _formatElapsedTime(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final empName   = valFn(emp, ['emp_name',   'EMP_NAME',   'empname',   'EMPNAME']);
    final emp_id    = valFn(emp, ['emp_id',     'EMP_ID',     'empid',     'EMPID']);
    final entryTime = valFn(emp, ['entry_time', 'ENTRY_TIME', 'entrytime', 'ENTRYTIME']);
    final endTime   = valFn(emp, ['end_time',   'END_TIME',   'endtime',   'ENDTIME']);

    final nameParts = empName.trim().split(' ');
    final initials  = nameParts.length >= 2
        ? '${nameParts[0][0]}${nameParts[1][0]}'.toUpperCase()
        : empName.isNotEmpty ? empName[0].toUpperCase() : '??';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color:        Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color:        _teal.withOpacity(0.06),
            blurRadius:   14,
            spreadRadius: 0,
            offset:       const Offset(0, 4),
          ),
          BoxShadow(
            color:      Colors.black.withOpacity(0.03),
            blurRadius: 5,
            offset:     const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width:  46,
                  height: 46,
                  decoration: const BoxDecoration(
                    color: _tealLight,
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text(
                      initials,
                      style: const TextStyle(
                        color:      _teal,
                        fontWeight: FontWeight.w700,
                        fontSize:   16,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        empName,
                        style: const TextStyle(
                          fontSize:   15,
                          fontWeight: FontWeight.w700,
                          color:      _textDark,
                          height:     1.2,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (isClockedIn) ...[
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: _tealLight,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.timer, size: 12, color: _teal),
                              const SizedBox(width: 4),
                              Text(
                                _formatElapsedTime(elapsedTime),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: _teal,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),

          const Divider(height: 1, thickness: 1, color: Color(0xFFF4F6F5)),

          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              children: [
                _EmpDetailRow(
                  icon:  Icons.tag_rounded,
                  label: 'Employee ID',
                  value: emp_id,
                ),
                _EmpDetailRow(
                  icon:  Icons.login_rounded,
                  label: 'Entry Time',
                  value: entryTime,
                ),
                _EmpDetailRow(
                  icon:   Icons.logout_rounded,
                  label:  'End Time',
                  value:  endTime,
                  isLast: true,
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: (isClockedIn || clockInLoading) ? null : onClockIn,
                    icon: clockInLoading
                        ? const SizedBox(
                      width:  14,
                      height: 14,
                      child:  CircularProgressIndicator(
                        strokeWidth: 2,
                        color:       Color(0xFF0B6B57),
                      ),
                    )
                        : const Icon(Icons.login_rounded, size: 16),
                    label: Text(clockInLoading ? 'Posting…' : 'Clock In'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF0B6B57),
                      side: const BorderSide(
                          color: Color(0xFF0B6B57), width: 1.5),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      textStyle: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: (!isClockedIn || clockOutLoading) ? null : onClockOut,
                    icon: clockOutLoading
                        ? const SizedBox(
                      width:  14,
                      height: 14,
                      child:  CircularProgressIndicator(
                        strokeWidth: 2,
                        color:       Color(0xFFB42318),
                      ),
                    )
                        : const Icon(Icons.logout_rounded, size: 16),
                    label: Text(clockOutLoading ? 'Posting…' : 'Clock Out'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFB42318),
                      side: const BorderSide(
                          color: Color(0xFFB42318), width: 1.5),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      textStyle: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmpDetailRow extends StatelessWidget {
  final IconData icon;
  final String   label;
  final String   value;
  final bool     isLast;
  const _EmpDetailRow({
    required this.icon,
    required this.label,
    required this.value,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: const Color(0xFF7A8984)),
          const SizedBox(width: 7),
          SizedBox(
            width: 82,
            child: Text(
              label,
              style: const TextStyle(
                fontSize:   12,
                color:      Color(0xFF5B6B66),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize:   12,
                color:      Color(0xFF0F1F1B),
                fontWeight: FontWeight.w500,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmpLoadingView extends StatelessWidget {
  const _EmpLoadingView();
  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(
              color: Color(0xFF0B6B57), strokeWidth: 2.5),
          SizedBox(height: 14),
          Text('Loading employees…',
              style: TextStyle(color: Color(0xFF5B6B66), fontSize: 13)),
        ],
      ),
    );
  }
}

class _EmpErrorView extends StatelessWidget {
  final String       message;
  final VoidCallback onRetry;
  const _EmpErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.wifi_off_rounded, size: 48, color: Color(0xFF7A8984)),
            const SizedBox(height: 12),
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFF5B6B66), fontSize: 14)),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon:  const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0B6B57),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
                textStyle: const TextStyle(
                    fontWeight: FontWeight.w600, fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmpEmptyView extends StatelessWidget {
  const _EmpEmptyView();
  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off_rounded, size: 48, color: Color(0xFF7A8984)),
          SizedBox(height: 12),
          Text('No employees found',
              style: TextStyle(color: Color(0xFF5B6B66), fontSize: 14)),
        ],
      ),
    );
  }
}
