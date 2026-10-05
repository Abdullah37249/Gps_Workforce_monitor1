// v9.3: the app's permanent GetX registrations in ONE place — used at start (main.dart)
// and again after a full sign-out wipe (Services/wf_wipe.dart), so the next sign-in works.
import 'package:get/get.dart';

import 'Repositories/LoginRepositories/login_repository.dart';
import 'Services/fcm_service.dart';
import 'Services/play_integrity_service.dart';
import 'ViewModels/attendance_out_view_model.dart';
import 'ViewModels/attendance_view_model.dart';
import 'ViewModels/location_view_model.dart';
import 'ViewModels/login_view_model.dart';

LoginViewModel registerAppBindings() {
  Get.put(LoginRepository(), permanent: true);
  Get.put(LocationViewModel(), permanent: true);
  Get.put(AttendanceViewModel(), permanent: true);
  Get.put(AttendanceOutViewModel(), permanent: true);
  Get.put(PlayIntegrityService(), permanent: true);
  // v9.1: read with Get.find on Home (violation banner) — built on first use, rebuilt if removed
  final loginVM = Get.put(LoginViewModel(), permanent: true);
  Get.put(FcmService(), permanent: true); // FCM token + real-time sync
  return loginVM;
}
