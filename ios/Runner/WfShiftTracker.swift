import CoreLocation
import Foundation
import UIKit

/// iOS shift tracking (Android twin: the native LocationMonitorService + the "Shift Active"
/// foreground service). Runs ONLY between clock-in and clock-out.
///
/// - Standard updates with allowsBackgroundLocationUpdates keep the app process running while it
///   is in the background, so the Dart tracker loop (LocationBulkTracker) and the upload timers
///   keep working. Each fix is also written here as a JSON line (wf_track/points.jsonl) which
///   Dart drains into the SAME points queue (dedup, seq / clientRef, upload).
/// - Significant-change monitoring is the fallback: after the employee swipes the app away (or
///   iOS ends it), iOS relaunches the app in the background on a ~500 m move; restore() then
///   starts the standard updates again and the fix is written for Dart.
/// Needs "Always" location for the background; with "When In Use" only it works while open.
final class WfShiftTracker: NSObject, CLLocationManagerDelegate {
  static let shared = WfShiftTracker()

  private let manager = CLLocationManager()
  private let lock = NSLock()
  private let maxBytes = 2_000_000
  private let kOn = "wf_shift_tracking_on"
  private let kFilter = "wf_shift_tracking_filter_m"
  private let kAskedAlways = "wf_shift_asked_always"
  /// 22 Oct (trip test): a parked phone got no fix (distance filter) and the shift showed 20-min
  /// gaps. iOS now reports every fix; one is kept when it moved [minMove] m or [stillSeconds] passed.
  private var minMove: Double = 10
  private let stillSeconds: TimeInterval = 60
  private var lastKept: CLLocation?
  /// 22 Oct (owner): after a swipe-away iOS wakes the app only on a ~500 m move. A 150 m region
  /// around the last kept fix wakes it on leaving (works with the app swiped away, no extra GPS).
  private let fenceId = "wf_shift_fence"
  /// 24 Oct (owner's drive): 150 m woke the app once in 8 min — 100 m wakes it more often.
  private let fenceRadius: CLLocationDistance = 100
  private var fenceCenter: CLLocation?
  /// 23 Oct (prod data): iOS 17+ background activity session — keeps updates alive while in the
  /// background (shown as the location indicator). Kept as Any to build on iOS 15.5.
  private var bgSession: Any?
  private let kLastKeptMs = "wf_shift_last_kept_ms"
  /// 24 Oct (owner's drive): a background wake got ~1 min before iOS paused the app again. Ask iOS
  /// for its extra background time on each wake so more fixes are kept and sent.
  private var bgTask: UIBackgroundTaskIdentifier = .invalid

  private override init() {
    super.init()
    manager.delegate = self
    manager.activityType = .otherNavigation
    manager.pausesLocationUpdatesAutomatically = false
    manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
  }

  var isOn: Bool { UserDefaults.standard.bool(forKey: kOn) }

  /// Clock-in (or the Dart tracker making sure it runs). Returns the location access:
  /// "always" | "asking" | "whenInUse" | "denied".
  func start(distanceFilter: Double?) -> String {
    let d = UserDefaults.standard
    d.set(true, forKey: kOn)
    if let f = distanceFilter, f > 0 { d.set(f, forKey: kFilter) }
    let status = manager.authorizationStatus
    var access = "always"
    switch status {
    case .notDetermined:
      manager.requestAlwaysAuthorization(); access = "asking"
    case .authorizedWhenInUse:
      if d.bool(forKey: kAskedAlways) { access = "whenInUse" } else {
        d.set(true, forKey: kAskedAlways)
        manager.requestAlwaysAuthorization()   // iOS shows the "Change to Always Allow" prompt once
        access = "asking"
      }
    case .denied, .restricted: access = "denied"
    default: break
    }
    begin()
    return access
  }

  /// Clock-out (every path: manual, shift end, remote / server stop).
  func stop() {
    UserDefaults.standard.set(false, forKey: kOn)
    manager.stopUpdatingLocation()
    manager.stopMonitoringSignificantLocationChanges()
    if #available(iOS 17.0, *) { (bgSession as? CLBackgroundActivitySession)?.invalidate() }
    bgSession = nil
    UserDefaults.standard.removeObject(forKey: kLastKeptMs)
    clearFence()
    manager.allowsBackgroundLocationUpdates = false
    manager.showsBackgroundLocationIndicator = false
  }

  /// App launch (also a background relaunch by a significant change): still clocked in → go on.
  /// Build 97: this launch already reported a swipe-away (APP_CLOSED_BY_USER) — no APP_KILLED too.
  var closedByUserFound = false

  func restore() {
    guard isOn else { return }
    // 23 Oct (prod data): a new process while clocked in means iOS ended the app (swipe, memory,
    // or suspended then killed). The stop window (last kept fix → now) goes to the server.
    let last = UserDefaults.standard.double(forKey: kLastKeptMs)
    let nowMs = Date().timeIntervalSince1970 * 1000
    if last > 0, nowMs - last > 180_000, !closedByUserFound {
      WfDevFacts.record("ios_relaunch", ["stoppedFromMs": Int64(last), "stoppedToMs": Int64(nowMs)])
    }
    begin()
    extendIfBackground()
  }

  private func extendIfBackground() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.bgTask == .invalid, UIApplication.shared.applicationState != .active else { return }
      self.bgTask = UIApplication.shared.beginBackgroundTask(withName: "wf_shift_wake") { [weak self] in
        guard let self = self else { return }
        UIApplication.shared.endBackgroundTask(self.bgTask)
        self.bgTask = .invalid
      }
    }
  }

  private func begin() {
    let status = manager.authorizationStatus
    guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }
    let f = UserDefaults.standard.double(forKey: kFilter)
    minMove = f > 0 ? f : 10
    manager.distanceFilter = kCLDistanceFilterNone
    let always = status == .authorizedAlways
    // background updates only with "Always" — with "When In Use" iOS would show the blue pill
    // and stop at suspension anyway
    manager.allowsBackgroundLocationUpdates = always
    manager.showsBackgroundLocationIndicator = always
    manager.startUpdatingLocation()
    if always, bgSession == nil, #available(iOS 17.0, *) { bgSession = CLBackgroundActivitySession() }
    if always && CLLocationManager.significantLocationChangeMonitoringAvailable() {
      manager.startMonitoringSignificantLocationChanges()
    }
  }

  func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
    WfIosStateFacts.checkLocation(m)   // 24 Oct: reported clocked in or not (Android does the same)
    if isOn { begin() }
  }

  func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard isOn else { stop(); return }
    for l in locations where l.horizontalAccuracy >= 0 {
      if let k = lastKept, l.distance(from: k) < minMove, l.timestamp.timeIntervalSince(k.timestamp) < stillSeconds { continue }
      lastKept = l
      UserDefaults.standard.set(l.timestamp.timeIntervalSince1970 * 1000, forKey: kLastKeptMs)
      moveFence(to: l)
      var p: [String: Any] = [
        "lat": l.coordinate.latitude, "lng": l.coordinate.longitude,
        "acc": l.horizontalAccuracy, "alt": l.altitude,
        "atMs": Int64(l.timestamp.timeIntervalSince1970 * 1000),
      ]
      if l.speed >= 0 { p["speed"] = l.speed }
      if l.speedAccuracy >= 0 { p["speedAcc"] = l.speedAccuracy }
      if l.course >= 0 { p["course"] = l.course }
      if l.courseAccuracy >= 0 { p["courseAcc"] = l.courseAccuracy }
      if let d = try? JSONSerialization.data(withJSONObject: p), let s = String(data: d, encoding: .utf8) {
        append(s)
      }
    }
  }

  func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

  // ── 150 m wake-up fence ──
  private func moveFence(to l: CLLocation) {
    guard manager.authorizationStatus == .authorizedAlways,
          CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self),
          l.horizontalAccuracy <= 100 else { return }
    if let c = fenceCenter, l.distance(from: c) < 30 { return }   // still inside: keep it
    let r = CLCircularRegion(center: l.coordinate, radius: min(fenceRadius, manager.maximumRegionMonitoringDistance), identifier: fenceId)
    r.notifyOnExit = true
    r.notifyOnEntry = false
    manager.startMonitoring(for: r)   // same id: replaces the old fence
    fenceCenter = l
  }

  private func clearFence() {
    for r in manager.monitoredRegions where r.identifier == fenceId { manager.stopMonitoring(for: r) }
    fenceCenter = nil
  }

  /// Left the fence (iOS relaunches a swiped-away app in the background for this): go on tracking.
  func locationManager(_ m: CLLocationManager, didExitRegion region: CLRegion) {
    guard region.identifier == fenceId else { return }
    fenceCenter = nil
    if isOn { begin(); extendIfBackground() } else { clearFence() }
  }

  func locationManager(_ m: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
    if region?.identifier == fenceId { fenceCenter = nil }
  }

  // ── points.jsonl (WfNetMonitor's pattern) ──
  private func file() -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("wf_track")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("points.jsonl")
  }

  private func append(_ line: String) {
    lock.lock(); defer { lock.unlock() }
    let f = file()
    var text = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
    if text.utf8.count > maxBytes {
      let lines = text.split(separator: "\n")
      text = lines.suffix(lines.count / 2).joined(separator: "\n") + "\n"
    }
    text += line + "\n"
    try? text.write(to: f, atomically: true, encoding: .utf8)
  }

  func drain() -> [String] {
    lock.lock(); defer { lock.unlock() }
    let f = file()
    guard let text = try? String(contentsOf: f, encoding: .utf8) else { return [] }
    try? FileManager.default.removeItem(at: f)
    return text.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
  }
}
