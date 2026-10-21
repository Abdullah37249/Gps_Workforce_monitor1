import Foundation
import Flutter
import Network

/// iOS twin of WfNetMonitor.kt: NWPathMonitor facts, stored as JSON lines (facts.jsonl) that
/// Dart drains; the EventChannel only pings Dart to drain. Unknown facts are left out (null).
final class WfNetMonitor: NSObject, FlutterStreamHandler {
  static let shared = WfNetMonitor()
  private let monitor = NWPathMonitor()
  private let queue = DispatchQueue(label: "wf.net")
  private let lock = NSLock()
  private var path: NWPath?
  private var lastCore: String?
  private var started = false
  private var sink: FlutterEventSink?
  private let maxBytes = 300_000

  func start() {
    lock.lock(); defer { lock.unlock() }
    if started { return }
    started = true
    monitor.pathUpdateHandler = { [weak self] p in self?.changed(p) }
    monitor.start(queue: queue)
  }

  private func changed(_ p: NWPath) {
    path = p
    let m = snapshot()
    var core = m; core.removeValue(forKey: "elapsedMs"); core.removeValue(forKey: "at")
    let coreJson = json(core)
    if coreJson == lastCore { return }
    lastCore = coreJson
    append(json(m))
    DispatchQueue.main.async { self.sink?(true) }
  }

  func snapshot() -> [String: Any] {
    let p = path ?? monitor.currentPath
    var transport = "none"
    var underlying: String?
    if p.status == .satisfied {
      let wifi = p.usesInterfaceType(.wifi), cell = p.usesInterfaceType(.cellular)
      if p.usesInterfaceType(.other) && (wifi || cell) {
        transport = "vpn"; underlying = wifi ? "wifi" : "cellular"
      } else if wifi { transport = "wifi" }
      else if cell { transport = "cellular" }
      else if p.usesInterfaceType(.wiredEthernet) { transport = "ethernet" }
      else if p.usesInterfaceType(.other) { transport = "vpn" }
    }
    var m: [String: Any] = ["transport": transport, "at": WfClock.utcNow()]
    if let u = underlying { m["underlying"] = u }
    // iOS has no "validated" flag; a satisfied path is the closest fact
    if transport != "none" { m["validated"] = p.status == .satisfied }
    for (k, v) in WfClock.evidence() { m[k] = v }
    return m
  }

  private func json(_ m: [String: Any]) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: m, options: [.sortedKeys]) else { return "{}" }
    return String(data: d, encoding: .utf8) ?? "{}"
  }

  private func file() -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("wf_net")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("facts.jsonl")
  }

  private func append(_ line: String) {
    lock.lock(); defer { lock.unlock() }
    let f = file()
    var text = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
    if text.utf8.count > maxBytes {   // keep the newest half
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

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events; return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? { sink = nil; return nil }
}
