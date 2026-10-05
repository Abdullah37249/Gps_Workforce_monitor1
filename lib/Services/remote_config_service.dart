import 'package:flutter/foundation.dart';
import 'wf_server.dart';

class RemoteConfigService {
  // v10.5 (audit 6 / DEAD CODE): no Firebase Remote Config any more. Every request goes to our
  // server (WfApi); these URLs are only the labels the old call sites still pass to the WfApi
  // adapters, which ignore them. The Pakistan +05:00 time-zone rule is gone (server zones).

  // Default values (used when offline or fetch fails)
  static const Map<String, dynamic> _defaults = {
    // Base URL — v7: our server only; Firebase can no longer point the app
    // at another server (see getApiBaseUrl).
    'api_base_url': WfServer.mobile,

    // Clock-in is blocked unless the device time-zone offset is in this
    // comma-separated list (e.g. "+05:00" or "+05:00,+04:00").
    'allowed_timezone_offsets': '+05:00',

    // Auth & Company Endpoints
    'company_validation_endpoint': '/registeredcompanies/get/',
    'login_endpoint': '/loginget/get/',
    'sign_in_endpoint': '/sign_in/post/',
    'geofence_endpoint': '/geofenceinfo/get',

    // Attendance Endpoints
    'attendance_in_endpoint': '/attendanceinpost/post/',
    'attendance_out_endpoint': '/attendanceout/post/',
    'attendance_data_endpoint': '/attendancedata1/get',
    'attendance_serial_endpoint': '/attendanceinserial/get/',

    // Location Endpoints
    'location_endpoint': '/location/post/',
    'emplocation_endpoint': '/emplocation/post/',
    'location_bulk_endpoint': '${WfServer.mobile}/locations',

    // Leave Endpoints
    'leave_endpoint': '/leavetable/post/',
    'leaves_get_endpoint': '/leaves/get',

    // Task Endpoints
    'task_endpoint': '/tasks/post/',
    'task_get_endpoint': '/task/get',
    'tasks_created_endpoint': '/tasks/created/',
    'task_update_endpoint': '/taskupdate/put',

    // Other Endpoints
    'break_endpoint': '/employeebreak/post/',
    'salary_slip_endpoint': '/salaryslip/get',
    'geofence_post_endpoint': '/geofencepost/post/',
    'fakegps_endpoint': '/fakegps/post/',

    // ── Selfie Endpoints ──────────────────────────────────────────────────────
    'selfie_policy_endpoint': '/auto_clockout_notification/get/',
    'selfie_post_endpoint': '/selfiepost/post/',

    // ── Interval Selfie Endpoints ─────────────────────────────────────────────
    'presencecheck_get_endpoint': '/presencecheck/get/',
    'presencecheckpost_selfie_endpoint': '/presencecheckpost/selfie/',

    // ── Overtime Endpoint ─────────────────────────────────────────────────────
    'maxot_endpoint': '/maxot/get',

    // ── Logout Endpoints ──────────────────────────────────────────────────────
    'logout_check_endpoint': '/logout/get',
    'logout_update_endpoint': '/updatelogout/put',

    // App Configuration
    'api_timeout_seconds': 30,
    'maintenance_mode': false,
    'force_update_version': '',
    'enable_analytics': true,
  };


  // ============================================================
  // HELPER METHODS
  // ============================================================

  static String _removeTrailingSlash(String url) {
    return url.replaceAll(RegExp(r'/$'), '');
  }

  // ============================================================
  // BASE URL GETTERS
  // ============================================================

  /// v7 (owner 2026-09-30): everything the app collects goes to our server only.
  /// The base is fixed in the app; a Firebase Remote Config value is ignored.
  static const String ourServer = WfServer.mobile;
  static String getApiBaseUrl() => ourServer;

  // v8.1: the old next-phase base is gone — the app talks only to our server (WfServer, v10.7).

  static String getLocationBulkUrl() {
    return '${WfServer.mobile}/locations';
  }

  // ============================================================
  // AUTH & COMPANY URLS
  // ============================================================

  static String getCompanyValidationUrl(String companyCode) {
    return '${WfServer.mobile}/company';
  }

  static String getLoginApiUrl(String companyCode) {
    return '${WfServer.mobile}/auth/sign-in';
  }


  static String getAttendanceVerifyUrl() {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    return '$baseUrl/attendanceverify/post/';
  }

  static String getSignInUrl() {
    return '${WfServer.mobile}/auth/sign-in';
  }

  static String getGeofenceUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/config';
  }

  // ============================================================
  // ATTENDANCE URLS
  // ============================================================

  static String getAttendanceInUrl() {
    return '${WfServer.mobile}/attendance/clock-in';
  }

  static String getAttendanceOutUrl() {
    return '${WfServer.mobile}/attendance/clock-out';
  }

  static String getAttendanceDataUrl(String userId) {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['attendance_data_endpoint'] as String);
    return '$baseUrl$endpoint/get/$userId';
  }

  static String getAttendanceSerialUrl(String empId, String companyCode) {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['attendance_in_endpoint'] as String);
    final serialEndpoint = endpoint.replaceFirst('/post/', '/get');
    return '$baseUrl$serialEndpoint/$empId?company_code=$companyCode';
  }

  // ============================================================
  // LOCATION URLS
  // ============================================================

  static String getLocationUrl() {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['location_endpoint'] as String);
    return '$baseUrl$endpoint';
  }

  static String getEmpLocationUrl() {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['emplocation_endpoint'] as String);
    return '$baseUrl$endpoint';
  }

  // ============================================================
  // LEAVE URLS
  // ============================================================

  static String getLeaveUrl() {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['leave_endpoint'] as String);
    return '$baseUrl$endpoint';
  }

  static String getLeavesGetUrl(String empId, String companyCode) {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['leaves_get_endpoint'] as String);
    return '$baseUrl$endpoint?emp_id=$empId&company_code=$companyCode';
  }

  // ============================================================
  // TASK URLS
  // ============================================================

  static String getTaskUrl() {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['task_endpoint'] as String);
    return '$baseUrl$endpoint';
  }

  static String getTaskGetUrl(String empId, String companyCode) {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['task_get_endpoint'] as String);
    return '$baseUrl$endpoint?emp_id=$empId&company_code=$companyCode';
  }

  static String getTasksCreatedUrl(String assignedBy) {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['tasks_created_endpoint'] as String);
    return '$baseUrl$endpoint?assigned_by=$assignedBy';
  }

  static String getTaskUpdateUrl() {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['task_update_endpoint'] as String);
    return '$baseUrl$endpoint';
  }

  // ============================================================
  // OTHER URLS
  // ============================================================

  static String getBreakUrl() {
    return '${WfServer.mobile}/events';
  }

  static String getSalarySlipUrl(String empId, String companyCode) {
    final baseUrl = _removeTrailingSlash(getApiBaseUrl());
    final endpoint = (_defaults['salary_slip_endpoint'] as String);
    return '$baseUrl$endpoint?emp_id=$empId&company_code=$companyCode';
  }

  static String getGeofencePostUrl() {
    return '${WfServer.mobile}/events';
  }

  static String getFakeGpsUrl() {
    return '${WfServer.mobile}/events';
  }

  // ============================================================
  // SELFIE URLS
  // ============================================================

  static String getSelfiePolicyUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/config';
  }

  static String getSelfiePostUrl() {
    return '${WfServer.mobile}/files';
  }

  // ── INTERVAL SELFIE URLS (presencecheck) ─────────────────────────────────

  static String getPresenceCheckGetUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/config';
  }

  static String getPresenceCheckPostSelfieUrl({
    required String empId,
    required String empName,
    required String companyCode,
    required String imageMimeType,
    required double lat,
    required double lng,
    required String capturedAt,
  }) {
    return '${WfServer.mobile}/files';
  }


  // ============================================================
  // OVERTIME URL
  // ============================================================

  static String getMaxOtUrl(String depId) {
    return '${WfServer.mobile}/config';
  }

  // ============================================================
  // LOGOUT URLS
  // ============================================================

  static String getLogoutCheckUrl(String empId, String companyCode) {
    return '${WfServer.mobile}/heartbeat';
  }

  static String getLogoutUpdateUrl() {
    return '${WfServer.mobile}/heartbeat';
  }

  // ============================================================
  // CONFIGURATION GETTERS
  // ============================================================

  static int getApiTimeout() {
    return _defaults['api_timeout_seconds'] as int;
  }




  // ============================================================
  // REFRESH METHOD
  // ============================================================


  // ============================================================
  // DEBUG METHOD - Get all config
  // ============================================================

}