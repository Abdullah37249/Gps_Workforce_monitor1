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
