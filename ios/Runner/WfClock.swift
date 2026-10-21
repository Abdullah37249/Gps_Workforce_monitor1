import Foundation

/// Android WfNative.clockEvidence on iOS: monotonic ms since boot (includes sleep) and a boot id.
enum WfClock {
  static func evidence() -> [String: Any] {
    let elapsed = Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
    var tv = timeval()
    var size = MemoryLayout<timeval>.stride
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    let boot: String
    if sysctl(&mib, 2, &tv, &size, nil, 0) == 0 {
      boot = "i\(tv.tv_sec)"
    } else {
      boot = "t\((Int64(Date().timeIntervalSince1970 * 1000) - elapsed) / 60000)"
    }
    return ["elapsedMs": elapsed, "bootId": boot]
  }

  static func utcNow() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date())
  }
}
