import 'package:intl/intl.dart';
import '../Services/wf_today.dart';

class AttendanceModel {
  dynamic attendance_in_id;
  String? emp_id;
  dynamic emp_name;
  dynamic job;
  dynamic lat_in;
  dynamic lng_in;
  dynamic city;
  dynamic address;
  dynamic location_name; // ← ADDED

  dynamic attendance_in_date;
  dynamic attendance_in_time;
  String? profile;
  String? company_code;
  String? attendance_mode;   // 'online' | 'offline' — connectivity at clock-in
  /// v10.6 (audit 2): the exact instant, UTC ISO — written when the record is made; sent as `at`.
  /// Rows saved before 10.6 have none (the local date / time text is read as before).
  String? at_utc;

  int posted;

  AttendanceModel({
    this.attendance_in_id,
    this.emp_id,
    this.emp_name,
    this.job,
    this.lat_in,
    this.lng_in,
    this.city,
    this.address,
    this.location_name, // ← ADDED
    this.attendance_in_date,
    this.attendance_in_time,
    this.profile,
    this.company_code,
    this.attendance_mode,
    this.at_utc,
    this.posted = 0,
  });

  factory AttendanceModel.fromMap(Map<dynamic, dynamic> json) {
    return AttendanceModel(
      attendance_in_id: json['attendance_in_id'],
      emp_id: json['emp_id'],
      emp_name: json['emp_name'],
      job: json['job'],
      lat_in: json['lat_in'],
      lng_in: json['lng_in'],
      city: json['city'],
      address: json['address'],
      location_name: json['location_name'], // ← ADDED
      attendance_in_date: json['attendance_in_date'],
      attendance_in_time: json['attendance_in_time'],
      profile: json['profile'],
      company_code: json['company_code'],
      attendance_mode: json['attendance_mode'],
      at_utc: json['at_utc'] as String?,
      posted: json['posted'] ?? 0,
    );
  }

  Map<String, dynamic> toMap() {
    String dateString;
    if (attendance_in_date is DateTime) {
      dateString = DateFormat('dd-MMM-yyyy').format(attendance_in_date);
    } else if (attendance_in_date is String) {
      dateString = attendance_in_date;
    } else {
      // UI (15 Oct): last known company day, phone day as fallback.
      dateString = DateFormat('dd-MMM-yyyy').format(WfToday.lastCompanyToday ?? DateTime.now());
    }

    String timeString;
    if (attendance_in_time is DateTime) {
      timeString = DateFormat('HH:mm:ss').format(attendance_in_time);
    } else if (attendance_in_time is String) {
      timeString = attendance_in_time;
    } else {
      timeString = DateFormat('HH:mm:ss').format(DateTime.now());
    }

    return {
      'attendance_in_id': attendance_in_id,
      'emp_id': emp_id,
      'emp_name': emp_name,
      'job': job,
      'lat_in': lat_in,
      'lng_in': lng_in,
      'city': city,
      'address': address,
      'location_name': location_name, // ← ADDED
      'attendance_in_date': dateString,
      'attendance_in_time': timeString,
      'profile': profile,
      'company_code': company_code,
      'attendance_mode': attendance_mode,
      'at_utc': at_utc ?? (attendance_in_time is DateTime ? (attendance_in_time as DateTime).toUtc().toIso8601String() : null),
      'posted': posted,
    };
  }
}
