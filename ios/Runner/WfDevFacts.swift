import Foundation

/// Device facts for the server's device events (Android twin: WfDeviceEvents.kt facts.jsonl).
/// Dart drains them with "devDrain" and classifies them (lib/Services/wf_device_events.dart).
/// 22 Oct (owner): iOS records the swipe-away (task_removed → APP_SWIPED_AWAY), sent on the next
/// launch — also the background relaunch by the wake-up fence or a significant move.
enum WfDevFacts {
  private static let lock = NSLock()

  private static func file() -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("wf_dev_ios")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("facts.jsonl")
  }

  static func record(_ kind: String, _ extra: [String: Any] = [:]) {
    var f: [String: Any] = extra
    f["kind"] = kind
    f["at"] = ISO8601DateFormatter().string(from: Date())
    f["elapsedMs"] = Int64(ProcessInfo.processInfo.systemUptime * 1000)
    f["source"] = "os_callback"
    guard let d = try? JSONSerialization.data(withJSONObject: f), let line = String(data: d, encoding: .utf8) else { return }
    lock.lock(); defer { lock.unlock() }
    let url = file()
    let text = ((try? String(contentsOf: url, encoding: .utf8)) ?? "") + line + "\n"
    try? text.write(to: url, atomically: true, encoding: .utf8)
  }

  static func drain() -> [String] {
    lock.lock(); defer { lock.unlock() }
    let url = file()
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    try? FileManager.default.removeItem(at: url)
    return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
  }
}

import CoreLocation
import UIKit

/// 24 Oct (owner): iOS twin of the Android location / power facts, in the SAME fact formats so Dart
/// classifies them the same way (location_mode → LOCATION_SERVICES_OFF, permission →
/// LOCATION_PERMISSION_CHANGED / LOCATION_ACCURACY / BACKGROUND_LOCATION, power_save → BATTERY_MODE,
/// process_start with boot ids → PHONE_REBOOT). Each is recorded only when it CHANGED since the last
/// check (kept in UserDefaults), so a change made while the app was killed is reported at the next launch.
enum WfIosStateFacts {
  private static let d = UserDefaults.standard
  private static let kServices = "wf_ios_fact_services_on"
  private static let kPerm = "wf_ios_fact_perm"          // "fine|coarse|background"
  private static let kLowPower = "wf_ios_fact_low_power"
  private static let kBoot = "wf_ios_fact_boot_id"
  private static let kBgRefresh = "wf_ios_fact_bg_refresh"

  /// Location Services + this app's permission. Called from the authorisation callback and at launch.
  static func checkLocation(_ m: CLLocationManager) {
    DispatchQueue.global(qos: .utility).async {
      // locationServicesEnabled() must not run on the main thread
      let on = CLLocationManager.locationServicesEnabled()
      if d.object(forKey: kServices) == nil || d.bool(forKey: kServices) != on {
        let first = d.object(forKey: kServices) == nil
        d.set(on, forKey: kServices)
        if !(first && on) { WfDevFacts.record("location_mode", ["enabled": on]) }
      }
      let s = m.authorizationStatus
      let any = on && (s == .authorizedAlways || s == .authorizedWhenInUse)
      let fine = any && m.accuracyAuthorization == .fullAccuracy
      let bg = on && s == .authorizedAlways
      let now = "\(fine)|\(any)|\(bg)"
      let prev = d.string(forKey: kPerm)
      if prev != now {
        d.set(now, forKey: kPerm)
        if prev != nil { WfDevFacts.record("permission", ["fine": fine, "coarse": any, "background": bg, "prev": prev!]) }
      }
    }
  }

  /// Low Power Mode (Android: battery saver) and Background App Refresh.
  static func checkPower() {
    let low = ProcessInfo.processInfo.isLowPowerModeEnabled
    if d.object(forKey: kLowPower) == nil ? low : d.bool(forKey: kLowPower) != low {
      WfDevFacts.record("power_save", ["on": low])
    }
    d.set(low, forKey: kLowPower)
    DispatchQueue.main.async {
      let st = UIApplication.shared.backgroundRefreshStatus
      let v = st == .available ? "available" : (st == .denied ? "denied" : "restricted")
      if d.string(forKey: kBgRefresh) != v {
        if d.string(forKey: kBgRefresh) != nil || v != "available" {
          WfDevFacts.record("ios_bg_refresh", ["status": v])
        }
        d.set(v, forKey: kBgRefresh)
      }
    }
  }

  /// At launch: the boot time identifies the boot; a new one → PHONE_REBOOT (Dart, process_start).
  static func checkBoot() {
    var tv = timeval()
    var size = MemoryLayout<timeval>.size
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return }
    let bootId = "\(tv.tv_sec)"
    let prev = d.string(forKey: kBoot)
    d.set(bootId, forKey: kBoot)
    guard let p = prev, p != bootId else { return }
    let bootAt = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(tv.tv_sec)))
    WfDevFacts.record("process_start", ["bootId": bootId, "prevBootId": p, "bootAt": bootAt, "platform": "ios"])
  }
}
