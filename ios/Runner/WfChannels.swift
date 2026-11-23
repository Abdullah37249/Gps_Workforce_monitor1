import Flutter
import LocalAuthentication
import UIKit

/// iOS handlers for the app's Android MethodChannels. Each answers in the shape the Dart side
/// expects, with a real iOS fact where one exists and a safe "nothing wrong" value otherwise.
/// Methods with no iOS meaning answer notImplemented (Dart treats that as "not available").
enum WfChannels {
  private static let p = "com.metaxperts.GPS_Workforce_Monitor/"

  static func register(messenger m: FlutterBinaryMessenger, app: AppDelegate) {
    channel(p + "location_monitor", m) { call, r in
      switch call.method {
      case "startMonitoring", "stopMonitoring": r(true)
      case "isBatteryOptimizationIgnored": r(true)      // iOS has no battery optimisation list
      case "isBackgroundRestricted": r(UIApplication.shared.backgroundRefreshStatus == .denied)
      case "openDeveloperSettings": openSettings(); r(nil)
      case "cancelAllScheduled", "scheduleIntervalSelfieAlarms", "showLegacyAndroidWarning": r(nil)
      default: r(FlutterMethodNotImplemented)
      }
    }
    channel(p + "auto_time_check", m) { call, r in
      switch call.method {
      // iOS does not tell apps whether "Set Automatically" is on; the server time check still runs
      case "timeCheck": r(WfClock.evidence())
      case "clockEvidence": r(WfClock.evidence())
      case "openDateTimeSettings": openSettings(); r(nil)
      default: r(FlutterMethodNotImplemented)        // ringerMode, checkPermissionStates, …
      }
    }
    channel(p + "gps_fraud", m) { call, r in
      // no public satellite count on iOS; mock detection uses geolocator's isMocked
      // (CLLocation.sourceInformation, iOS 15+)
      call.method == "getSatelliteCount" ? r(-1) : r(FlutterMethodNotImplemented)
    }
    channel(p + "net_monitor", m) { call, r in
      switch call.method {
      case "snapshot": r(WfNetMonitor.shared.snapshot())
      case "drain": r(WfNetMonitor.shared.drain())
      case "devDrain": r(WfDevFacts.drain())
      case "freeStorageMb": r(freeBytes().map { $0 / 1_048_576 })
      default: r(FlutterMethodNotImplemented)        // integrity: Android only
      }
    }
    FlutterEventChannel(name: p + "net_events", binaryMessenger: m).setStreamHandler(WfNetMonitor.shared)
    channel("metaxperts/storage_info", m) { call, r in
      switch call.method {
      case "getStorageInfo":
        let gb = 1_073_741_824.0
        let total = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity.map(Double.init) ?? 0
        let free = Double(freeBytes() ?? 0)
        r(["total_gb": total / gb, "free_gb": free / gb, "used_gb": max(0, total - free) / gb,
           "total_ram_gb": Double(ProcessInfo.processInfo.physicalMemory) / gb])
      case "getAndroidId": r(nil)
      default: r(FlutterMethodNotImplemented)
      }
    }
    channel(p + "secure", m) { [weak app] call, r in
      guard call.method == "secure" else { r(FlutterMethodNotImplemented); return }
      app?.setSecure(call.arguments as? Bool ?? false); r(nil)
    }
    channel(p + "biometric_kind", m) { call, r in
      guard call.method == "appBiometricLabel" else { r(FlutterMethodNotImplemented); return }
      let ctx = LAContext()
      var e: NSError?
      guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e) else { r(nil); return }
      switch ctx.biometryType {
      case .faceID: r("Use face")
      case .touchID: r("Use fingerprint")
      default: r(nil)
      }
    }
    channel(p + "bio_vault", m) { call, r in WfBioVault.handle(call, r) }
    channel(p + "app_usage", m) { call, r in
      switch call.method {
      case "dataSince", "trafficTotal": r(nil)        // no per-app traffic API on iOS
      default: r(FlutterMethodNotImplemented)
      }
    }
    channel("com.metaxperts.gwm/exit_reason", m) { call, r in
      call.method == "getExitReasons" ? r([Any]()) : r(FlutterMethodNotImplemented)
    }
    // Shift tracking (WfShiftTracker): started at clock-in, stopped at every clock-out
    let service = FlutterMethodChannel(name: "com.metaxperts.gps_workforce/service", binaryMessenger: m)
    service.setMethodCallHandler { call, r in
      switch call.method {
      case "getBatteryMode": r("UNRESTRICTED")
      case "requestBatteryOptimization": r(nil)
      case "startService":
        let a = call.arguments as? [String: Any]
        r(WfShiftTracker.shared.start(distanceFilter: (a?["distanceFilter"] as? NSNumber)?.doubleValue))
      case "stopService": WfShiftTracker.shared.stop(); r(nil)
      case "isTracking": r(WfShiftTracker.shared.isOn)
      case "drainPoints": r(WfShiftTracker.shared.drain())
      default: r(FlutterMethodNotImplemented)
      }
    }
    // Build 99: the tracker clocked the phone out (location access removed / Location Services off) —
    // Dart makes the clock-out row and sends it now (WfNativeClockOut.listenIos)
    WfShiftTracker.shared.onAutoClockOut = { service.invokeMethod("autoClockOut", arguments: nil) }
  }

  private static func channel(_ name: String, _ m: FlutterBinaryMessenger, _ h: @escaping FlutterMethodCallHandler) {
    FlutterMethodChannel(name: name, binaryMessenger: m).setMethodCallHandler(h)
  }

  private static func openSettings() {
    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
  }

  private static func freeBytes() -> Int64? {
    (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
  }
}
