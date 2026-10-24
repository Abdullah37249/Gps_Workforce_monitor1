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
  override func applicationWillTerminate(_ application: UIApplication) {
    if WfShiftTracker.shared.isOn {
      WfDevFacts.record("task_removed", ["clockedIn": true])
      // 24 Oct (owner): the next open asks the employee not to swipe the app away (WfSwipeNotice)
      UserDefaults.standard.set(true, forKey: "flutter.wf_ios_swiped_notice")
    }
    super.applicationWillTerminate(application)
  }

  // ── secure screen (Android FLAG_SECURE): cover the app in the app switcher ──
  func setSecure(_ on: Bool) { secureOn = on; if !on { removeCover() } }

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
