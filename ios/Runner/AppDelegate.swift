import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var secureCover: UIView?
  private var secureOn = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    // flutter_local_notifications / firebase_messaging: show notifications while the app is open
    UNUserNotificationCenter.current().delegate = self
    if let controller = window?.rootViewController as? FlutterViewController {
      WfChannels.register(messenger: controller.binaryMessenger, app: self)
    }
    WfNetMonitor.shared.start()
    // Build 97 (D-186 full, MOBILE_API §38): swiped away last time → APP_CLOSED_BY_USER now, with the
    // stop window (the swipe → this open); the relaunch gap (APP_KILLED) is then not sent as well
    let closedMs = UserDefaults.standard.double(forKey: AppDelegate.kClosedByUserMs)
    if closedMs > 0 {
      UserDefaults.standard.removeObject(forKey: AppDelegate.kClosedByUserMs)
      WfDevFacts.record("ios_closed_by_user", ["stoppedFromMs": Int64(closedMs),
                                               "stoppedToMs": Int64(Date().timeIntervalSince1970 * 1000)])
      WfShiftTracker.shared.closedByUserFound = true
    }
    // still clocked in (also a background relaunch by a significant location change): go on tracking
    WfShiftTracker.shared.restore()
    // 24 Oct (owner): reboot / Low Power / Background App Refresh changes as device events
    WfIosStateFacts.checkBoot()
    WfIosStateFacts.checkPower()
    NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { _ in
      WfIosStateFacts.checkPower()
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // 22 Oct (owner): swiped away from the app switcher during a shift → APP_SWIPED_AWAY
  static let kClosedByUserMs = "wf_ios_closed_by_user_ms"

  override func applicationWillTerminate(_ application: UIApplication) {
    // Build 97 (§38): the last moment the app was known to run; reported at the next open
    UserDefaults.standard.set(Date().timeIntervalSince1970 * 1000, forKey: AppDelegate.kClosedByUserMs)
    if WfShiftTracker.shared.isOn {
      WfDevFacts.record("task_removed", ["clockedIn": true])
      // 24 Oct (owner): the next open asks the employee not to swipe the app away (WfSwipeNotice)
      UserDefaults.standard.set(true, forKey: "flutter.wf_ios_swiped_notice")
    }
    super.applicationWillTerminate(application)
  }

  // ── secure screen (Android FLAG_SECURE): cover the app in the app switcher ──
  // Build 97 (owner 23 Nov): the company switch "Allow screenshots in app" off → on for the whole app;
  // iOS cannot block a screenshot, so the content is hidden while the screen is recorded / mirrored
  // (UIScreen.isCaptured) and in the app switcher — as far as iOS allows.
  private var captureCover: UIView?
  private var captureObserved = false

  func setSecure(_ on: Bool) {
    secureOn = on
    if !on { removeCover() }
    if !captureObserved {
      captureObserved = true
      NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        self?.updateCaptureCover()
      }
    }
    updateCaptureCover()
  }

  private func updateCaptureCover() {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      if self.secureOn && UIScreen.main.isCaptured, self.captureCover == nil, let w = self.window {
        let v = UIView(frame: w.bounds)
        v.backgroundColor = .systemBackground
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let label = UILabel()
        label.text = "Screen recording is not allowed in this app."
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(label)
        NSLayoutConstraint.activate([
          label.centerXAnchor.constraint(equalTo: v.centerXAnchor),
          label.centerYAnchor.constraint(equalTo: v.centerYAnchor),
          label.leadingAnchor.constraint(greaterThanOrEqualTo: v.leadingAnchor, constant: 24),
          label.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -24),
        ])
        w.addSubview(v)
        self.captureCover = v
      } else if !(self.secureOn && UIScreen.main.isCaptured) {
        self.captureCover?.removeFromSuperview()
        self.captureCover = nil
      }
    }
  }

  override func applicationWillResignActive(_ application: UIApplication) {
    super.applicationWillResignActive(application)
    guard secureOn, secureCover == nil, let w = window else { return }
    let v = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    v.frame = w.bounds
    v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    w.addSubview(v)
    secureCover = v
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    removeCover()
  }

  private func removeCover() { secureCover?.removeFromSuperview(); secureCover = nil }
}
